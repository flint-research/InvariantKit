"""Compare repeated runs of the same suite. Never pool evidence across runs."""

import re
from collections import defaultdict
from pathlib import Path

from .documents import DocumentError, read_json
from .evidence import compare_evidence, provenance_fields
from .summary import describe_result, render_table, render_transitions, summarize


def _validate_label(label):
    if not re.fullmatch(r"(?:[a-zA-Z0-9][a-zA-Z0-9._-]{0,47}|0x[0-9a-fA-F]{1,64})", label):
        raise DocumentError("invalid run label, use a hex seed or 1 to 48 alphanumeric characters with . _ -")


def read_runs(inputs):
    for entry in inputs:
        label, _, filename = entry.partition("=")
        if not filename:
            raise DocumentError("expected LABEL=FILE")
        _validate_label(label)
        try:
            yield label, read_json(Path(filename))
        except (DocumentError, OSError) as exc:
            raise DocumentError(f"run {label}: {exc}") from exc


def _status(outcomes, groups):
    if len(groups) > 1:
        return "binding_changed"
    statuses = {row["status"] if row else None for row in outcomes.values()}
    if None in statuses:
        return "incomplete"
    if len(statuses) > 1:
        return "mixed"
    if statuses != {"pass"}:
        return "nonpass"
    if any("policy_violations" in row for row in outcomes.values()):
        return "below_policy"
    return "pass"


def compare_runs(runs, policy=None, *, plan=None, companions=None):
    if companions is None:
        companions = {}
    labels = set()
    outcomes = defaultdict(dict)
    bindings = defaultdict(lambda: defaultdict(list))
    for label, report in runs:
        _validate_label(label)
        if label in labels:
            raise DocumentError("duplicate matrix run label")
        labels.add(label)
        try:
            summary = summarize(report, policy=policy, plan=plan, evidence=companions.get(label))
        except DocumentError as exc:
            raise DocumentError(f"run {label}: {exc}") from exc
        for row in report["results"]:
            if "test" in row:
                test = row["test"]
                key = (test["suite"], test["test"], test["kind"])
                bindings[row["id"]][key].append(label)
        for item in summary["results"]:
            outcomes[item["id"]][label] = {k: v for k, v in item.items() if k not in {"id", "regressions"}}

    if len(labels) < 2:
        raise DocumentError("matrix needs at least two reports")
    if companions.keys() - labels:
        raise DocumentError("unexpected evidence label")
    if plan:
        for prop, issue in compare_evidence(plan, companions.values()).items():
            for cell in outcomes[prop].values():
                cell.setdefault("policy_violations", []).append(issue)
    labels = sorted(labels)
    results = []
    for identifier, by_label in sorted(outcomes.items()):
        # Only expose the grouping. Suite paths and test signatures need not appear in CI summaries.
        groups = sorted(sorted(group) for group in bindings[identifier].values())
        cells = {label: by_label.get(label) for label in labels}
        result = {"id": identifier, "status": _status(cells, groups), "outcomes": cells}
        if len(groups) > 1:
            result["binding_groups"] = groups
        results.append(result)
    matrix = {"ok": all(row["status"] == "pass" for row in results), "runs": labels, "results": results}
    if plan:
        matrix["provenance"] = {key: provenance_fields(doc) for key, doc in companions.items()}
    return matrix


def _range(cells, key):
    values = [cell["metrics"][key] for cell in cells if cell and key in cell["metrics"]]
    if not values:
        return "-"
    low, high = min(values), max(values)
    return str(low) if low == high else f"{low}..{high}"


def render_matrix(matrix, *, markdown=False):
    verdict = "passed" if matrix["ok"] else "needs attention"
    heading = f"InvariantKit matrix {verdict} ({', '.join(matrix['runs'])})"
    if "provenance" in matrix:
        observed = [
            f"{label}={matrix['provenance'].get(label, {}).get('seed') or 'unknown'}" for label in matrix["runs"]
        ]
        heading += " | recorded seeds " + ", ".join(observed)
    columns = ["Property", "Result", "Passed", "Runs", "Calls", "Details"]
    rows = []
    for item in matrix["results"]:
        details = []
        passed = 0
        if "binding_groups" in item:
            details.append("bindings " + " / ".join(", ".join(group) for group in item["binding_groups"]))
        for label, cell in item["outcomes"].items():
            if not cell or not cell["status"]:
                details.append(f"{label} missing")
                continue
            if cell["status"] == "pass" and "policy_violations" not in cell:
                passed += 1
                continue
            details.append(f"{label} {cell['status']} ({describe_result(cell)})")
        cells = item["outcomes"].values()
        rows.append(
            [
                item["id"],
                item["status"],
                f"{passed}/{len(cells)}",
                _range(cells, "runs"),
                _range(cells, "calls"),
                ", ".join(details) or "-",
            ]
        )
    return render_table(heading, columns, rows, markdown=markdown) + render_transitions(
        matrix["results"], markdown=markdown
    )
