import copy
from xml.etree import ElementTree as ET

import pytest

from invariantkit.cli import main
from invariantkit.documents import canonical_json
from invariantkit.junit import render_junit
from invariantkit.matrix import compare_runs
from invariantkit.summary import summarize


def xml(result):
    root = ET.fromstring(render_junit(result))
    assert root.tag == "testsuites"
    for element in (root, *root):
        assert int(element.get("tests")) == len(element.findall(".//testcase"))
        assert int(element.get("failures")) == len(element.findall(".//failure"))
        assert int(element.get("errors")) == len(element.findall(".//error"))
    assert result["ok"] == (root.get("failures") == root.get("errors") == "0")
    return root


def test_summary_emits_all_properties_and_metrics(baseline, tmp_path, capsys):
    path = tmp_path / "report.json"
    path.write_bytes(canonical_json(baseline))
    assert main(["summary", str(path), "--format", "junit"]) == 0
    output = capsys.readouterr().out
    assert output == render_junit(summarize(baseline)).decode()
    root = xml(summarize(baseline))
    assert root.get("tests") == "2"
    assert root.find(".//testcase[@name='token.campaign']/system-out").text == "runs=2 calls=10 reverts=1"
    assert "Token.t.sol" not in output


def test_failed_baseline_and_missing_rows_are_failures(baseline):
    current = copy.deepcopy(baseline)
    current["results"].pop()
    current["results"][0]["metrics"]["runs"] = 1
    root = xml(summarize(current, baseline))
    assert [issue.get("type") for issue in root.iter("failure")] == ["missing_property", "regression"]


def test_matrix_assigns_failure_to_the_right_seed(baseline, tmp_path, capsys):
    short = copy.deepcopy(baseline)
    short["results"][1]["metrics"]["runs"] = 1
    policy = {"schema_version": "1.0", "fuzz": {"min_runs": 100}}
    for file, value in (("a", baseline), ("b", short), ("policy", policy)):
        (tmp_path / file).write_bytes(canonical_json(value))
    command = ["matrix", f"a={tmp_path / 'a'}", f"b={tmp_path / 'b'}", "--policy", str(tmp_path / "policy")]
    assert main([*command, "--format", "junit"]) == 1
    result = compare_runs([("b", short), ("a", baseline)], policy)
    assert capsys.readouterr().out == render_junit(result).decode()
    root = xml(result)
    assert root.get("tests") == "4" and root.get("failures") == "1"
    assert root[0].get("failures") == "0"
    assert root[1].get("name") == "InvariantKit.b"
    assert root[1].find(".//failure").get("type") == "below_policy"


def test_binding_drift_and_missing_cell_fail_without_disclosing_paths(baseline):
    changed = copy.deepcopy(baseline)
    changed["results"][0]["test"]["suite"] = "private<path>"
    changed["results"].pop()
    result = compare_runs([("a", baseline), ("b", changed)])
    root = xml(result)
    assert root.get("failures") == "3"
    assert b"private" not in render_junit(result)


@pytest.mark.parametrize(
    ("status", "reason", "tag"),
    [
        ("error", "setup_failed", "error"),
        ("inconclusive", "coverage_gate_failed", "failure"),
        ("not_attempted", "test_missing", "failure"),
        ("fail", "forge_failure", "failure"),
    ],
)
def test_nonpassing_outcomes_cannot_appear_green(baseline, status, reason, tag):
    row = baseline["results"][0]
    row.update(status=status, reason=reason)
    if status in {"error", "not_attempted"}:
        del row["forge_status"], row["metrics"]
    else:
        row["forge_status"] = "Failure"
    root = xml(summarize(baseline))
    assert root.find(f".//{tag}").get("type") == status


def test_untracked_forge_failure_is_visible(baseline):
    result = summarize(baseline)
    result.update(ok=False, forge={"0x20": {"exit_code": 1, "failed_tests": 1}})
    root = xml(result)
    assert root.get("tests") == "3"
    assert root.find(".//testcase[@name='forge']/failure").get("type") == "forge_suite"
