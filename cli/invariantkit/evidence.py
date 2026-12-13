"""Offline checks for a reviewed transition plan and its per-run companion."""

import hashlib

from .documents import DocumentError, canonical_json, validate
from .policy import selector_counts

BINDING = ("property", "target", "action", "operation", "role", "precondition", "postcondition")
COUNTERS = ("attempts", "changed", "denied", "no_op", "skipped")
OUTCOMES = ("changed", "denied", "no_op")
PROVENANCE = ("profile", "forge_version", "solc_version", "invariantkit_version")


def digest(document):
    return hashlib.sha256(canonical_json(document)).hexdigest()


def binding_hash(spec):
    # Same field order and separator as TransitionEvidence.binding.
    return hashlib.sha256("\0".join(spec[field] for field in BINDING).encode()).hexdigest()


def validate_plan(plan):
    ids, bindings = set(), set()
    for spec in plan["requirements"]:
        if any(not spec[k].isprintable() or spec[k] != spec[k].strip() for k in BINDING):
            raise DocumentError("transition fields must be printable and trimmed")
        if any(type(spec[k]) is not int for k in ("min_per_seed", "min_per_sequence")):
            raise DocumentError("expected integer transition limits")
        binding = binding_hash(spec)
        if spec["id"] in ids or binding in bindings:
            raise DocumentError("duplicate transition ID or binding")
        ids.add(spec["id"])
        bindings.add(binding)


def validate_evidence(data):
    if any(type(data["profile"][k]) is not int for k in ("runs", "depth")):
        raise DocumentError("invalid profile counters")
    bindings = set()
    for row in data["measurements"].values():
        if row["binding_sha256"] in bindings:
            raise DocumentError("duplicate evidence binding")
        bindings.add(row["binding_sha256"])
        if any(type(row[k]) is not int for k in (*COUNTERS, "sequences", "minimum_per_sequence")):
            raise DocumentError("invalid transition counters")
        if sum(row[k] for k in OUTCOMES) > row["attempts"]:
            raise DocumentError("more checked outcomes than attempts")
        floor = row["minimum_per_sequence"] * row["sequences"]
        total = row[row["gate"]]
        if total < floor or (row["sequences"] == 1 and total != floor):
            raise DocumentError("inconsistent transition minimum")


class TransitionPlan:
    def __init__(self, plan, catalog, inventory):
        from .inventory import _identity

        validate("plan", plan)
        validate("definition", catalog)
        validate("inventory", inventory)
        self.digests = {
            "plan_sha256": digest(plan),
            "catalog_sha256": digest(catalog),
            "inventory_sha256": digest(inventory),
        }
        self.requirements = {spec["id"]: spec for spec in plan["requirements"]}
        self.tests = {}
        self.selectors = {}
        targets = {_identity(item): item for item in inventory["targets"]}
        definitions = {d["id"]: d.get("forge", {}) for d in catalog["definitions"]}
        for name, spec in self.requirements.items():
            target = targets.get(spec["target"], {})
            signature, action = spec["operation"], spec["action"]
            operation = target.get("operations", {}).get(signature)
            actions = target.get("bindings", {}).get(signature, {}).get("action", [])
            if not operation or operation["mutability"] in ("view", "pure") or action not in actions:
                raise DocumentError(f"{name} requires a reviewed write action on this target")
            prop = spec["property"]
            test = definitions.get(prop, {})
            required = test.get("coverage", {}).get("required_calls", {})
            matches = [key for key in required if key.rsplit(":", 1)[-1] == action]
            if test.get("kind") != "invariant" or len(matches) != 1:
                raise DocumentError(f"{name} requires an unambiguous invariant selector in the catalog")
            self.selectors[name] = matches[0]
            self.tests[prop] = {field: test[field] for field in ("suite", "test", "kind")}

    def _check_counts(self, name, measurement, row):
        if not row or row.get("status") != "pass" or row.get("test") != self.tests[row["id"]]:
            raise DocumentError(f"{name} has no matching passing invariant")
        metrics = row["metrics"]
        counts = selector_counts(metrics)
        if (
            sum(v[1] for v in counts.values()) != metrics["calls"] - metrics["reverts"]
            or sum(v["reverts"] for v in metrics.get("selectors", [])) != metrics["reverts"]
        ):
            raise DocumentError(f"{name} has inconsistent selector totals")
        returned = counts.get(self.selectors[name], (0, 0))[1]
        if measurement["sequences"] != metrics["runs"] or measurement["attempts"] + measurement["skipped"] != returned:
            raise DocumentError(f"{name} disagrees with Forge sequence or selector totals")

    def check(self, report, evidence, violations):
        """Keep failed tests distinct from unmet requirements on otherwise passing tests."""
        current = {row["id"]: row for row in report["results"]}
        measured = {}
        incompatible = []
        if evidence is not None:
            validate("evidence", evidence)
            if (
                evidence["report_sha256"] != digest(report)
                or evidence["invariantkit_version"] != report["tool"]["version"]
            ):
                raise DocumentError("evidence does not match the normalized report")
            incompatible = [k for k, v in self.digests.items() if evidence[k] != v]
            if not incompatible:
                measured = evidence["measurements"]
                if measured.keys() - self.requirements.keys():
                    raise DocumentError("unexpected transition evidence")
        results = {}
        for name, spec in self.requirements.items():
            prop = spec["property"]
            row = current.get(prop)
            sample = measured.get(name)
            if sample:
                if sample["binding_sha256"] != binding_hash(spec):
                    raise DocumentError(f"{name} has a different transition binding")
                self._check_counts(name, sample, row)
            if row and row["status"] != "pass":
                continue
            outcome = spec["outcome"]
            detail = {"transition": name, "outcome": outcome}
            if incompatible:
                issues = [{"rule": "incompatible_evidence", "fields": incompatible}]
            elif not sample:
                issues = [{"rule": "missing_evidence", **detail}]
            elif sample["gate"] != outcome:
                issues = [{"rule": "different_transition_gate", **detail, "observed": sample["gate"]}]
            else:
                results.setdefault(prop, {})[name] = sample
                issues = []
                for key, observed in (
                    ("min_per_seed", sample[outcome]),
                    ("min_per_sequence", sample["minimum_per_sequence"]),
                ):
                    if observed < spec[key]:
                        issues.append({"rule": key, **detail, "observed": observed, "minimum": spec[key]})
            for issue in issues:
                if issue not in violations.setdefault(prop, []):
                    violations[prop].append(issue)
        return results


def provenance_fields(evidence):
    return {key: value for key, value in evidence.items() if key not in {"measurements", "schema_version"}}


def compare_evidence(plan, companions, *, baseline=False):
    """Flag differences per property. Display labels never supply seed provenance."""
    problems = {}
    known = [doc for doc in companions if doc is not None]
    fields = [k for k in PROVENANCE if known and any(doc[k] != known[0][k] for doc in known)]
    seeds = [doc["seed"] for doc in known]
    if baseline:
        if len(known) < 2:
            fields.append("missing_baseline_evidence")
        elif len(set(seeds)) > 1:
            fields.append("seed")
    elif None in seeds or len(set(seeds)) < len(seeds):
        fields.append("unknown_or_duplicate_seed")
    for prop in plan.tests:
        problems[prop] = fields.copy()
    for name, spec in plan.requirements.items():
        builds = {doc["measurements"][name]["build_sha256"] for doc in known if name in doc["measurements"]}
        prop = spec["property"]
        if len(builds) > 1 and "build_sha256" not in problems[prop]:
            problems[prop].append("build_sha256")
    return {key: {"rule": "incompatible_evidence", "fields": values} for key, values in problems.items() if values}
