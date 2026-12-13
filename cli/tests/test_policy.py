import copy
import json
from pathlib import Path

import pytest

from invariantkit.cli import main
from invariantkit.documents import DocumentError, canonical_json, load_catalog, read_json, validate
from invariantkit.summary import render_summary, summarize


@pytest.fixture
def report():
    return {
        "schema_version": "1.0",
        "tool": {"name": "invariantkit", "version": "1.1.0"},
        "runner": "forge",
        "results": [
            {
                "id": "token.campaign",
                "test": {"suite": "Token.t.sol:Test", "test": "invariant_supply()", "kind": "invariant"},
                "forge_status": "Success",
                "status": "pass",
                "reason": None,
                "metrics": {
                    "runs": 2,
                    "calls": 8,
                    "reverts": 1,
                    "selectors": [
                        {"name": "Token.mint", "calls": 6, "reverts": 0, "discards": 2},
                        {"name": "Token.burn", "calls": 4, "reverts": 1, "discards": 0},
                    ],
                },
            }
        ],
    }


def _policy(**limits):
    return {"schema_version": "1.0", "invariant": limits}


def test_inclusive_policy_counts_returns_and_uses_correct_denominators(report):
    policy = _policy(min_runs=2, min_calls=8, max_revert_bps=1250, max_discard_bps=2000, min_returns_per_selector=3)
    policy["required_properties"] = {"token.campaign": {"Token.mint": 4}}
    assert summarize(report, policy=policy)["ok"]
    policy["invariant"].update(max_revert_bps=1249, max_discard_bps=1999, min_returns_per_selector=4)
    result = summarize(report, policy=policy)
    assert not result["ok"]
    assert result["results"][0]["status"] == "pass"
    assert result["results"][0]["policy_violations"] == [
        {"rule": "max_revert_bps", "numerator": 1, "denominator": 8, "maximum": 1249},
        {"rule": "max_discard_bps", "numerator": 2, "denominator": 10, "maximum": 1999},
        {"rule": "min_returns", "selector": "Token.burn", "observed": 3, "minimum": 4},
    ]
    text = render_summary(result)
    assert "discard rate 2/10 above 1999 bps" in text
    assert "Token.burn returns 3 below 4" in text


def test_rate_comparison_cannot_round_a_violation_away(report):
    metrics = report["results"][0]["metrics"]
    metrics["calls"] = 3
    del metrics["selectors"]
    assert not summarize(report, policy=_policy(max_revert_bps=3333))["ok"]
    assert summarize(report, policy=_policy(max_revert_bps=3334))["ok"]


def test_required_selector_and_property_cannot_disappear(report):
    policy = {
        "schema_version": "1.0",
        "required_properties": {"vault.shares": {}, "token.campaign": {"Token.pay|<bad>": 1}},
    }
    result = summarize(report, policy=policy)
    assert not result["ok"]
    observed, absent = result["results"]
    assert observed["policy_violations"][0]["observed"] == 0
    assert absent["policy_violations"] == [{"rule": "missing_property"}]
    assert absent["status"] is None
    markdown = render_summary(result, markdown=True)
    assert "<bad>" not in markdown
    assert "Token.pay" in markdown and "vault.shares" in markdown


@pytest.mark.parametrize("change", ["empty", "absent", "partial", "wrong_reverts"])
def test_missing_or_unreconciled_metrics_fail_selector_policy(report, change):
    metrics = report["results"][0]["metrics"]
    if change == "empty":
        metrics["selectors"] = []
    elif change == "absent":
        del metrics["selectors"]
    elif change == "partial":
        metrics["selectors"].pop()
    else:
        metrics["reverts"] = 2
    result = summarize(report, policy=_policy(max_discard_bps=5000))
    assert not result["ok"]
    expected = "missing_selector_metrics" if change in {"empty", "absent"} else "inconsistent_selector_totals"
    assert result["results"][0]["policy_violations"] == [{"rule": expected}]


def test_fuzz_budget_and_mismatched_policy(report):
    policy = {"schema_version": "1.0", "fuzz": {"min_runs": 100}}
    with pytest.raises(DocumentError, match="no matching fuzz"):
        summarize(report, policy=policy)
    row = report["results"][0]
    row["test"]["kind"] = "fuzz"
    row["metrics"] = {"runs": 99}
    assert not summarize(report, policy=policy)["ok"]
    row["metrics"]["runs"] = 100
    assert summarize(report, policy=policy)["ok"]


@pytest.mark.parametrize(
    "policy",
    [
        {"schema_version": "1.0"},
        _policy(),
        _policy(max_revert_bps=10001),
        _policy(min_returns_per_selector=0),
        _policy(min_calls=1.0),
        _policy(min_calls=True),
        _policy(unknown=3),
        {"schema_version": "1.0", "required_properties": {"a.b": {"bad\nname": 1}}},
        {"schema_version": "1.0", "required_properties": {"Bad ID": {}}},
    ],
)
def test_invalid_policies_do_not_silently_disable_checks(policy):
    with pytest.raises(DocumentError):
        validate("policy", policy)


def test_policy_runs_with_baseline_and_preserves_input(report):
    old = copy.deepcopy(report)
    old["results"][0]["metrics"]["runs"] = 9
    current = canonical_json(report)
    result = summarize(report, old, _policy(min_calls=9))
    assert not result["ok"]
    assert result["results"][0]["regressions"] == ["fewer_runs"]
    assert result["results"][0]["policy_violations"][0]["rule"] == "min_calls"
    assert canonical_json(report) == current


def test_policy_cli_exit_codes_and_null_inputs(report, tmp_path, capsys):
    source, policy = tmp_path / "report.json", tmp_path / "policy.json"
    source.write_bytes(canonical_json(report))
    policy.write_bytes(canonical_json(_policy(min_runs=3)))
    args = ["summary", str(source), "--policy", str(policy), "--format", "json"]
    assert main(["validate", "policy", str(policy)]) == 0
    assert main(args) == 1
    assert not json.loads(capsys.readouterr().out)["ok"]
    policy.write_text("null", encoding="utf-8")
    assert main(args) == 2
    assert main(["summary", str(source), "--baseline", str(policy)]) == 2
    assert not capsys.readouterr().out


def test_ci_policy_tracks_every_bundled_property_and_known_selector():
    policy = read_json(Path(__file__).resolve().parents[2] / "ci" / "coverage.json")
    validate("policy", policy)
    bindings = {d["id"]: d["forge"] for d in load_catalog()["definitions"]}
    assert policy["required_properties"].keys() == bindings.keys()
    for identifier, required in policy["required_properties"].items():
        selectors = bindings[identifier].get("coverage", {}).get("required_calls", {})
        assert required.keys() <= selectors.keys()
