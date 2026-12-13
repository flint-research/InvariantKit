import json

import pytest

from invariantkit.cli import main
from invariantkit.discovery import discover
from invariantkit.documents import DocumentError, canonical_json, validate
from invariantkit.reporting import build_report


def _invariant():
    return {
        "status": "Success",
        "kind": {
            "Invariant": {
                "runs": 2,
                "calls": 5,
                "reverts": 0,
                "metrics": {
                    "Handler.pay": {"calls": 3, "reverts": 0, "discards": 0},
                    "Handler.mint": {"calls": 2, "reverts": 0, "discards": 0},
                },
            }
        },
        "reason": "private",
        "counterexample": {"calldata": "private"},
    }


@pytest.fixture
def suites():
    return {
        "test/Vault.t.sol:Vault": {
            "test_results": {
                "invariant_total()": _invariant(),
                "test_a()": {"status": "Skipped", "kind": {"Unit": {"gas": 1}}},
                "test_b(uint256)": {"status": "Failure", "kind": {"Fuzz": {"runs": 7}}},
            }
        }
    }


def test_default_catalog_is_reusable_and_detects_a_lost_selector(suites):
    catalog = discover(suites)
    validate("definition", catalog)
    assert b"private" not in canonical_json(catalog)
    [entry] = catalog["definitions"]
    assert entry["forge"] == {
        "suite": "test/Vault.t.sol:Vault",
        "test": "invariant_total()",
        "kind": "invariant",
        "coverage": {"required_calls": {"Handler.mint": 1, "Handler.pay": 1}},
    }
    assert build_report(catalog, suites)["results"][0]["status"] == "pass"
    observed = suites["test/Vault.t.sol:Vault"]["test_results"]["invariant_total()"]
    del observed["kind"]["Invariant"]["metrics"]["Handler.pay"]
    assert build_report(catalog, suites)["results"][0]["reason"] == "required_calls_not_met"
    assert build_report(catalog, {})["results"][0]["reason"] == "test_missing"


def test_repeated_kind_filter_keeps_failed_and_skipped_tests(suites, tmp_path, capsys):
    source = tmp_path / "run.json"
    source.write_bytes(canonical_json(suites))
    assert main(["init", str(source), "--kind", "unit", "--kind", "fuzz"]) == 0
    catalog = json.loads(capsys.readouterr().out)
    rows = build_report(catalog, suites)["results"]
    assert {row["test"]["kind"]: row["reason"] for row in rows} == {"unit": "test_skipped", "fuzz": "forge_failure"}


def test_ids_are_stable_across_order_overloads_and_duplicate_suite_names(suites):
    [original] = discover(suites)["definitions"]
    suites["other/Vault.t.sol:Vault"] = {"test_results": {"invariant_total()": _invariant()}}
    tests = suites["test/Vault.t.sol:Vault"]["test_results"]
    tests["invariant_total(uint256)"] = _invariant()
    tests["_$" * 100 + "()"] = _invariant()
    full = discover(suites)
    assert len({entry["id"] for entry in full["definitions"]}) == 4
    assert original in full["definitions"]
    assert canonical_json(full) == canonical_json(discover(dict(reversed(list(suites.items())))))


def test_discovery_does_not_invent_missing_selector_metrics(suites):
    del suites["test/Vault.t.sol:Vault"]["test_results"]["invariant_total()"]["kind"]["Invariant"]["metrics"]
    assert "coverage" not in discover(suites)["definitions"][0]["forge"]


def test_large_selector_set_requires_explicit_opt_out(suites):
    metrics = suites["test/Vault.t.sol:Vault"]["test_results"]["invariant_total()"]["kind"]["Invariant"]
    metrics["calls"] = 65
    metrics["metrics"] = {str(i): {"calls": 1, "reverts": 0, "discards": 0} for i in range(65)}
    with pytest.raises(DocumentError, match="--no-selectors"):
        discover(suites)
    assert "coverage" not in discover(suites, include_selectors=False)["definitions"][0]["forge"]


@pytest.mark.parametrize(
    "extra",
    [
        {"broken": {}},
        {"broken": {"test_results": {"a()": None}}},
        {"broken": {"test_results": {"a()": {"status": "Success", "kind": {"Other": {}}}}}},
        {"broken": {"test_results": {"setUp()": {"status": "Failure", "kind": {"Unit": {}}}}}},
        {"broken": {"test_results": {"a()": {"status": "Success", "kind": {"Invariant": {"calls": 1}}}}}},
        {"bad\nname": {"test_results": {"a()": _invariant()}}},
    ],
)
def test_discovery_fails_instead_of_emitting_a_partial_catalog(suites, extra):
    with pytest.raises(DocumentError):
        discover(suites | extra)


def test_no_matching_tests_writes_nothing(tmp_path, capsys):
    source = tmp_path / "empty.json"
    source.write_text("{}", encoding="utf-8")
    assert main(["init", str(source)]) == 2
    captured = capsys.readouterr()
    assert captured.out == ""
    assert "no matching tests" in captured.err
