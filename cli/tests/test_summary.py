import copy
import json

import pytest

from invariantkit.cli import main
from invariantkit.documents import DocumentError, canonical_json, validate
from invariantkit.summary import render_summary, summarize


@pytest.fixture
def baseline():
    return {
        "schema_version": "1.0",
        "tool": {"name": "invariantkit", "version": "1.0.0"},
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
                    "calls": 10,
                    "reverts": 1,
                    "selectors": [
                        {"name": "Token.mint", "calls": 6, "reverts": 0, "discards": 1},
                        {"name": "Token.burn", "calls": 5, "reverts": 1, "discards": 0},
                    ],
                },
            },
            {
                "id": "token.amount",
                "test": {"suite": "Token.t.sol:Test", "test": "test_amount(uint256)", "kind": "fuzz"},
                "forge_status": "Success",
                "status": "pass",
                "reason": None,
                "metrics": {"runs": 100},
            },
        ],
    }


def test_summary_is_stable_and_ignores_routine_selector_variance(baseline):
    current = copy.deepcopy(baseline)
    selectors = current["results"][0]["metrics"]["selectors"]
    selectors[0]["calls"] -= 1
    selectors[1]["calls"] += 1
    selectors.reverse()
    current["results"].reverse()
    result = summarize(current, baseline)
    assert result == summarize(baseline, baseline)
    assert result["ok"] and result["counts"]["pass"] == 2
    assert [item["id"] for item in result["results"]] == ["token.amount", "token.campaign"]
    assert "Previous" not in render_summary(summarize(current))
    assert "Previous" in render_summary(result)


@pytest.mark.parametrize("change", ["removed", "zero", "reverted", "discarded", "mixed", "no_metrics"])
def test_lost_selector_coverage_can_regress_while_forge_still_passes(baseline, change):
    current = copy.deepcopy(baseline)
    metrics = current["results"][0]["metrics"]
    selectors = metrics["selectors"]
    if change == "removed":
        selectors.pop(0)
    elif change == "no_metrics":
        del metrics["selectors"]
    else:
        calls, reverts, discards = {
            "zero": (0, 0, 0),
            "reverted": (6, 6, 0),
            "discarded": (6, 0, 6),
            "mixed": (6, 4, 2),
        }[change]
        selectors[0].update(calls=calls, reverts=reverts, discards=discards)
        metrics["reverts"] += reverts
    result = summarize(current, baseline)
    assert not result["ok"]
    row = result["results"][1]
    assert row["status"] == "pass"
    assert row["regressions"] == ["lost_selectors"]
    assert "Token.mint" in row["lost_selectors"]
    assert "Token.mint" in render_summary(result, markdown=True)


def test_comparison_checks_budgets_and_binding_identity(baseline):
    current = copy.deepcopy(baseline)
    current["results"][0]["metrics"].update(runs=1, calls=5)
    current["results"][1]["metrics"]["runs"] = 99
    result = summarize(current, baseline)
    assert not result["ok"]
    assert result["results"][0]["regressions"] == ["fewer_runs"]
    assert result["results"][1]["regressions"] == ["fewer_runs", "fewer_calls"]
    assert "calls down from 10" in render_summary(result)
    current["results"][1]["test"]["suite"] = "Other.t.sol:Test"
    assert summarize(current, baseline)["results"][0]["regressions"] == ["binding_changed"]


def test_removed_property_fails_even_when_a_new_one_passes(baseline):
    current = copy.deepcopy(baseline)
    current["results"][0]["id"] = "accounting.campaign"
    result = summarize(current, baseline)
    assert not result["ok"]
    new, _, missing = result["results"]
    assert new["baseline_status"] is None
    assert missing["status"] is None and missing["regressions"] == ["missing_property"]
    assert result["counts"]["pass"] == 2
    current["results"].append(baseline["results"][0])
    assert summarize(current, baseline)["ok"]


def test_failure_recovery_and_persistent_failure(baseline):
    failed = copy.deepcopy(baseline)
    failed["results"][0].update(status="fail", reason="forge_failure", forge_status="Failure")
    assert summarize(failed, baseline)["results"][1]["regressions"] == ["lost_pass"]
    assert not summarize(failed)["ok"]
    assert not summarize(failed, failed)["ok"]
    assert summarize(baseline, failed)["ok"]


@pytest.mark.parametrize(
    "change",
    [
        {"runs": 0},
        {"runs": 1.0},
        {"calls": 0, "reverts": 0},
        {"calls": 10, "reverts": 10},
        {"reverts": 11},
        {"selectors": [{"name": "x", "calls": 3, "reverts": 2, "discards": 2}]},
        {"selectors": [{"name": "x", "calls": 3, "reverts": 0, "discards": 0}] * 2},
    ],
)
def test_inconsistent_pass_cannot_be_used_as_evidence(baseline, change):
    invalid = copy.deepcopy(baseline)
    invalid["results"][0]["metrics"].update(change)
    with pytest.raises(DocumentError):
        validate("result", invalid)
    with pytest.raises(DocumentError):
        summarize(baseline, invalid)


def test_invariant_requires_counters_and_fuzz_forbids_them(baseline):
    campaign, fuzz = baseline["results"]
    fuzz["metrics"]["calls"] = 8
    with pytest.raises(DocumentError, match="fuzz"):
        summarize(baseline)
    del fuzz["metrics"]["calls"]
    del campaign["metrics"]["calls"]
    with pytest.raises(DocumentError, match="invariant"):
        summarize(baseline)


def test_markdown_keeps_untrusted_names_out_of_table_syntax(baseline):
    current = copy.deepcopy(baseline)
    baseline["results"][0]["metrics"]["selectors"][0]["name"] = "A|`<img>@[a](url)"
    markdown = render_summary(summarize(current, baseline), markdown=True)
    assert all(char not in markdown for char in "<>`@[]")
    assert all(line.count("|") == 8 for line in markdown.splitlines() if line.startswith("|"))


def test_summary_command_validates_both_inputs_and_emits_exit_codes(baseline, tmp_path, capsys):
    before, after = tmp_path / "before.json", tmp_path / "after.json"
    before.write_bytes(canonical_json(baseline))
    assert main(["summary", str(before), "--format", "markdown"]) == 0
    assert "| token.campaign | pass | 2 | 10 | 1 |" in capsys.readouterr().out
    baseline["results"].pop()
    after.write_bytes(canonical_json(baseline))
    args = ["summary", str(after), "--baseline", str(before), "--format", "json"]
    assert main(args) == 1
    assert not json.loads(capsys.readouterr().out)["ok"]
    before.write_bytes(b"{}")
    assert main(args) == 2
    captured = capsys.readouterr()
    assert not captured.out and "invalid result" in captured.err
