"""Static, target-specific operation maps. A binding is a review decision, never execution evidence."""

from .artifacts import project_source, read_artifacts, selector
from .documents import DocumentError, read_json, validate
from .summary import render_table

_COUNTS = ("writes", "reads", "actions", "setup_only", "other_reviewed", "unmodeled", "excluded", "unreviewed")


def _contract(target):
    return f"{target['source']}:{target['contract']}"


def _identity(item):
    target = item["target"]
    return f"{_contract(target)}#{target['instance']}@{target['version']}"


def validate_mapping(item):
    source = item["target"]["source"]
    if project_source(source) != source:
        raise DocumentError("use normalized project-relative source paths")
    texts = list(item["assumptions"])
    for binding in item["bindings"].values():
        for value in binding.values():
            if isinstance(value, list):
                texts.extend(value)
            elif isinstance(value, dict):
                texts.extend(value.values())
            else:
                texts.append(value)
    if any(not text.isprintable() or text != text.strip() for text in texts):
        raise DocumentError("mapping notes and references must be printable and trimmed")


def _review(item):
    return {
        "target": item["target"],
        "assumptions": sorted(item["assumptions"]),
        "bindings": {
            name: {key: sorted(value) if isinstance(value, list) else value for key, value in binding.items()}
            for name, binding in item["bindings"].items()
        },
    }


def _category(binding):
    if not binding:
        return "unreviewed"
    if "action" in binding:
        return "actions"
    if binding.keys() == {"setup"}:
        return "setup_only"
    if "unmodeled" in binding:
        return "unmodeled"
    if "excluded" in binding:
        return "excluded"
    return "other_reviewed"


def _note(target, kind, name=""):
    return {"target": target, "kind": kind, "name": name}


def _summarize(targets):
    counts = dict.fromkeys(_COUNTS, 0)
    issues = []
    for item in sorted(targets, key=_identity):
        target = _identity(item)
        bindings = item["bindings"]
        for name, operation in sorted(item["operations"].items()):
            binding = bindings.get(name, {})
            if operation["type"] == "constructor":
                if binding.keys() - {"setup", "excluded", "unmodeled"}:
                    raise DocumentError("constructors cannot be mapped as runtime actions")
                continue
            if operation["mutability"] in ("view", "pure"):
                counts["reads"] += 1
                continue
            if "observation" in binding:
                raise DocumentError(f"write cannot be bound as an observation: {name}")
            counts["writes"] += 1
            category = _category(binding)
            counts[category] += 1
            if category == "unreviewed":
                issues.append(_note(target, "unreviewed_write", name))
        for name in sorted(bindings.keys() - item["operations"].keys()):
            issues.append(_note(target, "stale_binding", name))
        for link in sorted(item["unresolved_links"]):
            issues.append(_note(target, "unresolved_link", link))
    return counts, issues


def validate_inventory(data):
    targets = data["targets"]
    if len({_identity(item) for item in targets}) != len(targets):
        raise DocumentError("duplicate inventory target")
    for item in targets:
        validate_mapping(item)
        special = set()
        for signature, op in item["operations"].items():
            kind = op["type"]
            if kind == "function":
                if selector(signature) != op["selector"]:
                    raise DocumentError("inconsistent function selector")
            else:
                if kind in special or op["selector"] is not None or not signature.startswith(kind + "("):
                    raise DocumentError("inconsistent special entry point")
                if kind != "constructor" and signature != kind + "()":
                    raise DocumentError("invalid special entry point signature")
                if op["mutability"] in ("view", "pure") or (kind == "receive" and op["mutability"] != "payable"):
                    raise DocumentError("invalid special entry point mutability")
                special.add(kind)
        if any(selector(sig) != value for sig, value in item["errors"].items()):
            raise DocumentError("inconsistent error selector")
    counts, issues = _summarize(targets)
    if any(type(n) is not int for n in data["counts"].values()) or data["counts"] != counts or data["issues"] != issues:
        raise DocumentError("inconsistent inventory counts or issues")


def _load_mappings(paths):
    mappings = {}
    for arg in paths:
        files = sorted(arg.glob("*.json")) if arg.is_dir() else [arg]
        if not files:
            raise DocumentError("no mapping JSON files found")
        for path in files:
            item = read_json(path)
            validate("mapping", item)
            key = _identity(item)
            if key in mappings:
                raise DocumentError(f"duplicate mapping for {key}")
            mappings[key] = item
    return list(mappings.values())


def _changes(previous, current):
    changes = []
    before = {_identity(item): item for item in previous}
    after = {_identity(item): item for item in current}
    for target in sorted(before.keys() | after.keys()):
        if target not in before or target not in after:
            changes.append(_note(target, "target_added" if target in after else "target_removed"))
            continue
        old, new = before[target], after[target]
        for field in ("kind", "origin"):
            if old[field] != new[field]:
                changes.append(_note(target, f"{field}_changed"))
        for field in ("assumptions", "unresolved_links"):
            left, right = set(old[field]), set(new[field])
            for name in sorted(left ^ right):
                change = "added" if name in right else "removed"
                changes.append(_note(target, f"{field[:-1]}_{change}", name))
        for field in ("operations", "events", "errors", "bindings"):
            a, b = old[field], new[field]
            for name in sorted(a.keys() | b.keys()):
                if a.get(name) == b.get(name):
                    continue
                change = "added" if name not in a else "removed" if name not in b else "changed"
                changes.append(_note(target, f"{field[:-1]}_{change}", name))
    return changes


def build_inventory(paths, *, mappings=(), targets=(), baseline=None):
    """Build from explicitly named targets, mapping scope, or the project artifact directory."""
    return inventory_from_reviews(paths, _load_mappings(mappings), targets, baseline)


def inventory_from_reviews(paths, reviews, targets=(), baseline=None):
    """Use the same mapping and artifact comparison for files and generated bindings."""
    reviews = [_review(item) for item in reviews]
    selected = set(targets)
    if selected:
        reviews = [item for item in reviews if _contract(item["target"]) in selected]
    mapped = {_contract(item["target"]) for item in reviews}
    artifacts = read_artifacts(paths, selected or mapped)
    for key in sorted(artifacts.keys() - mapped):
        source, contract = key.rsplit(":", 1)
        reviews.append(
            {
                "target": {"source": source, "contract": contract, "instance": "default", "version": "unversioned"},
                "assumptions": [],
                "bindings": {},
            }
        )
    items = [{**item, **artifacts[_contract(item["target"])]} for item in sorted(reviews, key=_identity)]
    counts, issues = _summarize(items)
    changes = []
    if baseline is not None:
        previous = read_json(baseline)
        validate("inventory", previous)
        changes = _changes(previous["targets"], items)
    result = {
        "schema_version": "1.0",
        "execution": "unknown",
        "targets": items,
        "counts": counts,
        "issues": issues,
        "changes": changes,
    }
    validate("inventory", result)
    return result


def _uses(binding):
    if not binding:
        return "-"
    if "excluded" in binding:
        excluded = binding["excluded"]
        return f"excluded by {excluded['reviewer']} ({excluded['reason']})"
    if "unmodeled" in binding:
        return f"unmodeled ({binding['unmodeled']})"
    return ", ".join(f"{key} ({', '.join(names)})" for key, names in sorted(binding.items()))


def render_inventory(inventory, *, markdown=False):
    def safe(value):
        if not markdown:
            return value
        return "`" + value.replace("`", "?").replace("|", "\\|") + "`"

    counts = inventory["counts"]
    lines = [
        "## InvariantKit operation map" if markdown else "InvariantKit operation map",
        "",
        "Static review only. Execution is unknown.",
        f"{counts['writes']} writes, {counts['reads']} reads. "
        + ", ".join(f"{counts[key]} {key.replace('_', ' ')}" for key in _COUNTS[2:])
        + ".",
        "",
    ]
    if not counts["writes"]:
        lines.extend(["Write coverage is not applicable.", ""])
    for item in inventory["targets"]:
        title = f"{safe(_identity(item))} ({item['kind']}, {item['origin']})"
        rows = []
        for name, op in sorted(item["operations"].items()):
            binding = item["bindings"].get(name)
            uses = _uses(binding)
            if not binding and op["type"] != "constructor" and op["mutability"] not in ("view", "pure"):
                uses = "unreviewed"
            rows.append([safe(name), op["mutability"], op["selector"] or "-", safe(uses)])
        for name in sorted(item["events"]):
            rows.append([safe(name), "event", "-", "-"])
        for name, error in sorted(item["errors"].items()):
            rows.append([safe(name), "error", error, "-"])
        if rows:
            lines.append(render_table(title, ["Entry", "Kind", "Selector", "Use"], rows, markdown=markdown))
        else:
            lines.append(title + " (empty ABI)")
        for assumption in item["assumptions"]:
            lines.append("Assumes " + safe(assumption))
        lines.append("")
    for field in ("issues", "changes"):
        if inventory[field]:
            lines.extend([f"### {field.title()}" if markdown else field.title(), ""])
            for note in inventory[field]:
                lines.append(f"- {safe(note['target'])} {note['kind'].replace('_', ' ')} {safe(note['name'] or '-')}")
            lines.append("")
    return "\n".join(lines).rstrip() + "\n"
