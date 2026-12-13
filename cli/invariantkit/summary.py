"""Review normalized results without importing traces or Forge failure messages."""

import re

from .documents import validate
from .evidence import compare_evidence, provenance_fields
from .policy import evaluate_policy, selector_counts

STATUSES = ("pass", "fail", "inconclusive", "not_attempted", "error")


def _compare(previous, current):
    if current is None:
        return ["missing_property"], []
    if "test" in previous and previous["test"] != current.get("test"):
        return ["binding_changed"], []
    if previous["status"] != "pass":
        return [], []
    regressions = [] if current["status"] == "pass" else ["lost_pass"]
    if current.get("forge_status") != "Success" or current["status"] == "error":
        return regressions, []

    before = previous.get("metrics", {})
    after = current.get("metrics", {})
    regressions += [f"fewer_{key}" for key in ("runs", "calls") if after.get(key, 0) < before.get(key, 0)]
    observed = selector_counts(after)
    lost = []
    for name, (calls, returns) in selector_counts(before).items():
        new_calls, new_returns = observed.get(name, (0, 0))
        if (calls and not new_calls) or (returns and not new_returns):
            lost.append(name)
    if lost:
        regressions.append("lost_selectors")
    return regressions, sorted(lost)


def _counts(row):
    metrics = row.get("metrics", {})
    return {key: metrics[key] for key in ("runs", "calls", "reverts") if key in metrics}


def summarize(report, baseline=None, policy=None, *, plan=None, evidence=None, baseline_evidence=None):
    validate("result", report)
    current = {row["id"]: row for row in report["results"]}
    previous = {}
    if baseline is not None:
        validate("result", baseline)
        previous = {row["id"]: row for row in baseline["results"]}

    violations = evaluate_policy(current, policy) if policy is not None else {}
    transitions = {}
    if plan:
        transitions = plan.check(report, evidence, violations)
        if baseline is not None:
            old_issues = {}
            plan.check(baseline, baseline_evidence, old_issues)
            differences = compare_evidence(plan, [baseline_evidence, evidence], baseline=True)
            for prop, issues in old_issues.items():
                if any(
                    i["rule"] in {"missing_evidence", "incompatible_evidence", "different_transition_gate"}
                    for i in issues
                ):
                    differences[prop] = {"rule": "incompatible_evidence", "fields": ["baseline_evidence"]}
            for prop, difference in differences.items():
                violations.setdefault(prop, []).append(difference)
    counts = dict.fromkeys(STATUSES, 0)
    results = []
    for identifier in sorted(current.keys() | previous.keys() | violations.keys()):
        row = current.get(identifier)
        old = previous.get(identifier)
        item = {"id": identifier, "status": None, "reason": None, "metrics": {}, "regressions": []}
        if row:
            counts[row["status"]] += 1
            item.update(status=row["status"], reason=row["reason"], metrics=_counts(row))
        if baseline is not None:
            item["baseline_status"] = old["status"] if old else None
            if old:
                item["baseline_metrics"] = _counts(old)
                item["regressions"], lost = _compare(old, row)
                if lost:
                    item["lost_selectors"] = lost
        if identifier in transitions:
            item["transitions"] = transitions[identifier]
        if identifier in violations:
            item["policy_violations"] = violations[identifier]
        results.append(item)

    ok = not violations and counts["pass"] == len(current) and not any(item["regressions"] for item in results)
    summary = {"ok": ok, "counts": counts, "results": results}
    if plan and evidence:
        summary["provenance"] = provenance_fields(evidence)
    return summary


def _safe_name(name):
    return re.sub(r"[^a-zA-Z0-9._:/-]", "?", name[-120:])


def _describe(issue):
    rule = issue["rule"]
    if rule == "incompatible_evidence":
        return "incompatible evidence (" + ", ".join(issue["fields"]) + ")"
    if "transition" in issue:
        name = f"{issue['transition']} {issue['outcome']}"
        if rule == "missing_evidence":
            return f"{name} missing evidence"
        if rule == "different_transition_gate":
            return f"{name} requires a matching gate (observed {issue['observed']})"
        scope = rule.removeprefix("min_").replace("_", " ")
        return f"{name} {issue['observed']} below {issue['minimum']} {scope}"
    if "minimum" in issue:
        label = rule.removeprefix("min_")
        if "selector" in issue:
            label = f"{_safe_name(issue['selector'])} {label}"
        return f"{label} {issue['observed']} below {issue['minimum']}"
    if "maximum" in issue:
        label = rule.removeprefix("max_").removesuffix("_bps")
        return f"{label} rate {issue['numerator']}/{issue['denominator']} above {issue['maximum']} bps"
    return rule.replace("_", " ")


def describe_result(item):
    notes = [item["reason"]] if item["reason"] else []
    for regression in item.get("regressions", []):
        if regression == "lost_pass":
            continue  # The previous and current status columns already show this.
        if regression == "lost_selectors":
            lost = item["lost_selectors"]
            # Keep CI output bounded and render only inert characters in Markdown.
            names = [_safe_name(name) for name in lost[:3]]
            if len(lost) > len(names):
                names.append(f"+{len(lost) - len(names)} more")
            notes.append("lost selector coverage for " + ", ".join(names))
        elif regression in ("fewer_calls", "fewer_runs"):
            field = regression.removeprefix("fewer_")
            notes.append(f"{field} down from {item['baseline_metrics'][field]}")
        else:
            notes.append(regression.replace("_", " "))
    violations = item.get("policy_violations", [])
    for issue in violations[:3]:
        detail = _describe(issue)
        if detail not in notes:
            notes.append(detail)
    if len(violations) > 3:
        notes.append(f"+{len(violations) - 3} more policy violations")
    return ", ".join(notes) or "-"


def render_transitions(items, *, markdown):
    rows = []
    for item in items:
        for label, cell in item.get("outcomes", {"-": item}).items():
            for name, sample in (cell or {}).get("transitions", {}).items():
                rows.append(
                    [
                        label,
                        name,
                        sample["gate"],
                        *(
                            str(sample[k])
                            for k in ("attempts", "changed", "denied", "no_op", "skipped", "minimum_per_sequence")
                        ),
                    ]
                )
    if not rows:
        return ""
    columns = ["Run", "Transition", "Gate", "Attempts", "Changed", "Denied", "No-op", "Skipped", "Min/sequence"]
    return "\n" + render_table("Checked transitions", columns, rows, markdown=markdown)


def render_summary(summary, *, markdown=False):
    items = summary["results"]
    comparing = "baseline_status" in items[0]
    totals = ", ".join(f"{count} {key}" for key, count in summary["counts"].items() if count)
    regressed = sum(bool(item["regressions"]) for item in items)
    if regressed:
        totals += f", {regressed} regressed"
    rejected = sum("policy_violations" in item for item in items)
    if rejected:
        totals += f", {rejected} below policy"
    verdict = "passed" if summary["ok"] else "needs attention"
    heading = f"InvariantKit {verdict} ({totals})"
    if "provenance" in summary:
        heading += f" | seed {summary['provenance']['seed'] or 'unknown'}"
    columns = ["Property", *(["Previous"] if comparing else []), "Status", "Runs", "Calls", "Reverts", "Details"]
    rows = []
    for item in items:
        row = [item["id"]]
        if comparing:
            row.append(item["baseline_status"] or "new")
        row.append(item["status"] or "missing")
        row.extend(str(item["metrics"].get(key, "-")) for key in ("runs", "calls", "reverts"))
        row.append(describe_result(item))
        rows.append(row)

    return render_table(heading, columns, rows, markdown=markdown) + render_transitions(items, markdown=markdown)


def render_table(heading, columns, rows, *, markdown):
    if markdown:
        table = [columns, ["---"] * len(columns), *rows]
        lines = [f"## {heading}", "", *("| " + " | ".join(row) + " |" for row in table)]
    else:
        widths = [max(map(len, column)) for column in zip(columns, *rows)]
        lines = [heading, ""]
        for row in [columns, *rows]:
            lines.append("  ".join(value.ljust(width) for value, width in zip(row, widths)).rstrip())
    return "\n".join(lines) + "\n"
