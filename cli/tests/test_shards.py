import json

import pytest

from invariantkit.cli import main
from invariantkit.discovery import discover, discover_runs
from invariantkit.documents import DocumentError, canonical_json, load_catalog
from invariantkit.reporting import build_report, build_report_from_runs


@pytest.fixture
def shards():
    suite = "test/unit/OracleChecks.t.sol:OracleChecksTest"
    unit = {"status": "Success", "kind": {"Unit": {"gas": 99}}, "traces": "excluded"}
    fuzz = {"status": "Failure", "kind": {"Fuzz": {"runs": 9}}, "counterexample": "excluded"}
    return [
        {suite: {"test_results": {"test_chainlinkReadUsesUpdatedAt()": unit}}},
        {suite: {"test_results": {"testFuzz_maxAgeIsInclusive(uint128,uint128)": fuzz}}},
    ]


def _combined(shards):
    name = next(iter(shards[0]))
    return {name: {"test_results": shards[0][name]["test_results"] | shards[1][name]["test_results"]}}


def test_shards_match_a_single_run_even_when_one_test_fails(shards):
    whole = _combined(shards)
    kinds = ["unit", "fuzz"]
    catalog = discover(whole, kinds)
    assert discover_runs(reversed(shards), kinds) == catalog
    assert discover_runs(shards, ["unit"]) == discover(whole, ["unit"])
    assert build_report_from_runs(catalog, reversed(shards)) == build_report(catalog, whole)
    assert build_report_from_runs(load_catalog(), shards) == build_report(load_catalog(), whole)
    only = build_report_from_runs(load_catalog(), shards, ["oracle.chainlink.updated-at"])
    assert only["results"][0]["status"] == "pass"


@pytest.mark.parametrize("conflict", ["duplicate", "setup", "invalid"])
def test_conflicting_inputs_rejected_in_both_orders(shards, conflict):
    name = next(iter(shards[0]))
    if conflict == "duplicate":
        other = shards[0]
    elif conflict == "setup":
        other = {name: {"test_results": {"setUp()": {"status": "Failure", "kind": {"Unit": {}}}}}}
    else:
        other = {"bad": {}}
    for runs in ([other, shards[0]], [shards[0], other]):
        with pytest.raises(DocumentError):
            build_report_from_runs(load_catalog(), runs)
        with pytest.raises(DocumentError):
            discover_runs(runs, ["unit"])


def test_failed_setup_alone_stays_an_error_when_combined_with_other_suites(shards):
    other = {"test/invariant/Staking.t.sol:StakingInvariantTest": {"test_results": {"setUp()": {"status": "Failure"}}}}
    result = build_report_from_runs(load_catalog(), [*shards, other], ["staking.rewards.campaign"])
    assert result["results"][0]["reason"] == "setup_failed"


def test_shard_cli_is_order_independent_and_writes_no_partial_output(shards, tmp_path, capsys):
    files = []
    for index, shard in enumerate(shards):
        path = tmp_path / f"{index}.json"
        path.write_bytes(canonical_json(shard))
        files.append(str(path))
    assert main(["init", *files, "--kind", "fuzz", "--kind", "unit"]) == 0
    catalog = tmp_path / "catalog.json"
    catalog.write_text(capsys.readouterr().out, encoding="utf-8")
    outputs = []
    for order in (files, files[::-1]):
        assert main(["report", *order, "--definitions", str(catalog)]) == 1
        outputs.append(capsys.readouterr().out)
    assert outputs[0] == outputs[1] and "excluded" not in outputs[0]
    assert {row["status"] for row in json.loads(outputs[0])["results"]} == {"pass", "fail"}
    assert main(["report", *files, files[0]]) == 2
    captured = capsys.readouterr()
    assert "duplicate" in captured.err and not captured.out
