"""Apply a versioned coverage policy to normalized Forge evidence."""

from .documents import DocumentError, validate


def selector_counts(metrics):
    # Forge counts discarded attempts per selector. A normal return can still be an early return.
    return {
        item["name"]: (item["calls"], item["calls"] - item["reverts"] - item["discards"])
        for item in metrics.get("selectors", [])
    }


def _rate(issues, limits, rule, numerator, denominator):
    if rule in limits and numerator * 10_000 > limits[rule] * denominator:
        issues.append({"rule": rule, "numerator": numerator, "denominator": denominator, "maximum": limits[rule]})


def _check(row, limits, required):
    issues = []
    metrics = row.get("metrics", {})
    for field in ("runs", "calls"):
        rule = "min_" + field
        if rule in limits and metrics[field] < limits[rule]:
            issues.append({"rule": rule, "observed": metrics[field], "minimum": limits[rule]})

    if "max_revert_bps" in limits:
        _rate(issues, limits, "max_revert_bps", metrics["reverts"], metrics["calls"])
    if not required and not {"min_returns_per_selector", "max_discard_bps"}.intersection(limits):
        return issues

    selectors = metrics.get("selectors")
    if not selectors:
        return issues + [{"rule": "missing_selector_metrics"}]
    attempts = sum(s["calls"] for s in selectors)
    discards = sum(s["discards"] for s in selectors)
    reverts = sum(s["reverts"] for s in selectors)
    # Forge excludes discarded inputs from the campaign call count.
    if attempts - discards != metrics["calls"] or reverts != metrics["reverts"]:
        return issues + [{"rule": "inconsistent_selector_totals"}]
    _rate(issues, limits, "max_discard_bps", discards, attempts)

    counts = selector_counts(metrics)
    for name in sorted(counts.keys() | required.keys()):
        minimum = max(limits.get("min_returns_per_selector", 0), required.get(name, 0))
        observed = counts.get(name, (0, 0))[1]
        if observed < minimum:
            issues.append({"rule": "min_returns", "selector": name, "observed": observed, "minimum": minimum})
    return issues


def evaluate_policy(current, policy):
    validate("policy", policy)
    required = policy.get("required_properties", {})
    missing = required.keys() - current.keys()
    kinds = {row.get("test", {}).get("kind") for row in current.values()}
    for kind in ("fuzz", "invariant"):
        if kind in policy and kind not in kinds and not missing:
            raise DocumentError(f"coverage policy has no matching {kind} tests in this report")

    violations = {key: [{"rule": "missing_property"}] for key in missing}
    for identifier, row in current.items():
        if row["status"] != "pass":
            continue  # Non-passing rows already fail the summary, even without a policy.
        limits = policy.get(row["test"]["kind"], {})
        issues = _check(row, limits, required.get(identifier, {}))
        if issues:
            violations[identifier] = issues
    return violations
