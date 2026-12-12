"""Review normalized results without importing traces or Forge failure messages."""

import re

from .documents import validate

STATUSES = ("pass", "fail", "inconclusive", "not_attempted", "error")


def _selector_counts(metrics):
    # Forge includes discarded attempts in selector counts. An early return still counts.
    return {
        item["name"]: (item["calls"], item["calls"] - item["reverts"] - item["discards"])
        for item in metrics.get("selectors", [])
    }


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
    observed = _selector_counts(after)
    lost = []
    for name, (calls, returns) in _selector_counts(before).items():
        new_calls, new_returns = observed.get(name, (0, 0))
        if (calls and not new_calls) or (returns and not new_returns):
            lost.append(name)
    if lost:
        regressions.append("lost_selectors")
    return regressions, sorted(lost)


def _counts(row):
    metrics = row.get("metrics", {})
    return {key: metrics[key] for key in ("runs", "calls", "reverts") if key in metrics}


def summarize(report, baseline=None):
    validate("result", report)
    current = {row["id"]: row for row in report["results"]}
    previous = {}
    if baseline is not None:
        validate("result", baseline)
        previous = {row["id"]: row for row in baseline["results"]}

    counts = dict.fromkeys(STATUSES, 0)
    results = []
    for identifier in sorted(current.keys() | previous.keys()):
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
        results.append(item)

    ok = counts["pass"] == len(current) and not any(item["regressions"] for item in results)
    return {"ok": ok, "counts": counts, "results": results}


def _details(item):
    notes = [item["reason"]] if item["reason"] else []
    for regression in item["regressions"]:
        if regression == "lost_pass":
            continue  # The previous and current status columns already show this.
        if regression == "lost_selectors":
            lost = item["lost_selectors"]
            # Keep CI output bounded and render only inert characters in Markdown.
            names = [re.sub(r"[^a-zA-Z0-9._:/-]", "?", name[-120:]) for name in lost[:3]]
            if len(lost) > len(names):
                names.append(f"+{len(lost) - len(names)} more")
            notes.append("lost selector coverage for " + ", ".join(names))
        elif regression in ("fewer_calls", "fewer_runs"):
            field = regression.removeprefix("fewer_")
            notes.append(f"{field} down from {item['baseline_metrics'][field]}")
        else:
            notes.append(regression.replace("_", " "))
    return ", ".join(notes) or "-"


def render_summary(summary, *, markdown=False):
    items = summary["results"]
    comparing = "baseline_status" in items[0]
    totals = ", ".join(f"{count} {key}" for key, count in summary["counts"].items() if count)
    regressed = sum(bool(item["regressions"]) for item in items)
    if regressed:
        totals += f", {regressed} regressed"
    verdict = "passed" if summary["ok"] else "needs attention"
    heading = f"InvariantKit {verdict} ({totals})"
    columns = ["Property", *(["Previous"] if comparing else []), "Status", "Runs", "Calls", "Reverts", "Details"]
    rows = []
    for item in items:
        row = [item["id"]]
        if comparing:
            row.append(item["baseline_status"] or "new")
        row.append(item["status"] or "missing")
        row.extend(str(item["metrics"].get(key, "-")) for key in ("runs", "calls", "reverts"))
        row.append(_details(item))
        rows.append(row)

    if markdown:
        table = [columns, ["---"] * len(columns), *rows]
        lines = [f"## {heading}", "", *("| " + " | ".join(row) + " |" for row in table)]
    else:
        widths = [max(map(len, column)) for column in zip(columns, *rows)]
        lines = [heading, ""]
        for row in [columns, *rows]:
            lines.append("  ".join(value.ljust(width) for value, width in zip(row, widths)).rstrip())
    return "\n".join(lines) + "\n"
