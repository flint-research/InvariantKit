import copy
import json

import pytest

from invariantkit.cli import main
from invariantkit.documents import canonical_json
from invariantkit.matrix import compare_runs, render_matrix


def test_order_independent_runs_and_ranges(baseline):
    other = copy.deepcopy(baseline)
    other["results"][0]["metrics"]["runs"] = 4
    other["results"].reverse()
    result = compare_runs([("seed2", other), ("seed1", baseline)])
    assert result["ok"]
    assert result["runs"] == ["seed1", "seed2"]
    assert [row["id"] for row in result["results"]] == ["token.amount", "token.campaign"]
    assert canonical_json(result) == canonical_json(compare_runs([("seed1", baseline), ("seed2", other)]))
    assert "2..4" in render_matrix(result)
    assert "2/2" in render_matrix(result, markdown=True)
    assert "Token.t.sol" not in json.dumps(result)


@pytest.mark.parametrize(
    ("status", "reason", "forge_status"),
    [
        ("fail", "forge_failure", "Failure"),
        ("inconclusive", "coverage_gate_failed", "Failure"),
        ("not_attempted", "test_skipped", "Skipped"),
        ("error", "setup_failed", None),
    ],
)
def test_one_bad_seed_is_visible_even_when_other_seeds_pass(baseline, status, reason, forge_status):
    failed = copy.deepcopy(baseline)
    row = failed["results"][0]
    row.update(status=status, reason=reason)
    if status in {"not_attempted", "error"}:
        del row["metrics"]
    if forge_status:
        row["forge_status"] = forge_status
    else:
        del row["forge_status"]
    result = compare_runs([("a", baseline), ("b", failed), ("c", baseline)])
    assert not result["ok"]
    assert result["results"][1]["status"] == "mixed"
    assert result["results"][1]["outcomes"]["b"]["reason"] == reason
    assert "2/3" in render_matrix(result) and f"b {status}" in render_matrix(result)
    repeated = compare_runs([("a", failed), ("b", failed)])
    assert not repeated["ok"] and repeated["results"][1]["status"] == "nonpass"


def test_binding_drift_is_detected_without_rendering_private_paths(baseline):
    new = copy.deepcopy(baseline)
    new["results"][0]["test"]["suite"] = "private/path|<tag>"
    result = compare_runs([("z", new), ("a", baseline), ("b", new)])
    assert not result["ok"]
    assert result["results"][1]["status"] == "binding_changed"
    assert result["results"][1]["binding_groups"] == [["a"], ["b", "z"]]
    assert "bindings a / b, z" in render_matrix(result)
    assert "private/path" not in json.dumps(result)


def test_missing_property_in_first_run_or_every_run(baseline):
    subset = copy.deepcopy(baseline)
    subset["results"].pop()
    policy = {"schema_version": "1.0", "required_properties": {"vault.shares": {}}}
    result = compare_runs([("a", subset), ("b", baseline)], policy)
    assert not result["ok"]
    amount, campaign, shares = result["results"]
    assert amount["status"] == shares["status"] == "incomplete"
    assert amount["outcomes"]["a"] is None
    assert shares["outcomes"]["b"]["policy_violations"] == [{"rule": "missing_property"}]
    assert campaign["status"] == "pass"
    assert "a missing" in render_matrix(result)


def test_selector_budget_is_never_pooled(baseline):
    other = copy.deepcopy(baseline)
    selectors = other["results"][0]["metrics"]["selectors"]
    selectors[0]["calls"] -= 2
    selectors[1]["calls"] += 2
    policy = {"schema_version": "1.0", "required_properties": {"token.campaign": {"Token.mint": 4}}}
    result = compare_runs([("a", baseline), ("b", other)], policy)
    assert not result["ok"]
    row = result["results"][1]
    assert row["status"] == "below_policy"
    assert row["outcomes"]["b"]["status"] == "pass"
    assert "policy_violations" not in row["outcomes"]["a"]
    assert "b pass (Token.mint returns 3 below 4)" in render_matrix(result)


def test_cli_matrix_exit_codes_and_output(baseline, tmp_path, capsys):
    first = tmp_path / "private run.json"
    second = tmp_path / "second=run.json"
    policy = tmp_path / "policy.json"
    first.write_bytes(canonical_json(baseline))
    second.write_bytes(canonical_json(baseline))
    args = ["matrix", f"0xa={first}", f"0xb={second}"]
    assert main(args + ["--format", "markdown"]) == 0
    output = capsys.readouterr().out
    assert "## InvariantKit matrix passed" in output and "private run" not in output
    policy.write_bytes(canonical_json({"schema_version": "1.0", "fuzz": {"min_runs": 101}}))
    assert main(args + ["--policy", str(policy), "--format", "json"]) == 1
    assert json.loads(capsys.readouterr().out)["results"][0]["status"] == "below_policy"
    second.write_text("null")
    assert main(args) == 2
    captured = capsys.readouterr()
    assert not captured.out and "run 0xb" in captured.err


@pytest.mark.parametrize("invalid", ["single", "same-label", "unsafe", "malformed", "bad-json", "null-policy"])
def test_invalid_matrix_is_rejected_without_partial_output(baseline, tmp_path, capsys, invalid):
    report = tmp_path / "report.json"
    report.write_bytes(canonical_json(baseline))
    broken = tmp_path / "broken.json"
    broken.write_text("null" if invalid == "null-policy" else "{")
    args = {
        "single": [],
        "same-label": [f"seed={report}"],
        "unsafe": [f"line|<b>={report}"],
        "malformed": ["unlabeled"],
        "bad-json": [f"b={broken}"],
        "null-policy": [f"b={report}", "--policy", str(broken)],
    }
    assert main(["matrix", f"seed={report}", *args[invalid]]) == 2
    captured = capsys.readouterr()
    assert not captured.out and "invariantkit:" in captured.err
