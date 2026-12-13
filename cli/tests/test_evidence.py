"""Checked outcomes are independent of Forge return counts and run labels."""

import json
import subprocess
from copy import deepcopy
from pathlib import Path
from xml.etree import ElementTree as ET

import pytest

from invariantkit import __version__
from invariantkit.cli import main
from invariantkit.collection import _measure, collect
from invariantkit.documents import DocumentError, canonical_json, read_json, validate
from invariantkit.evidence import TransitionPlan, binding_hash, digest
from invariantkit.matrix import compare_runs
from invariantkit.reporting import build_report
from invariantkit.summary import summarize

EXAMPLE = Path(__file__).resolve().parents[2] / "examples" / "openzeppelin"
CATALOG = read_json(EXAMPLE / "catalog.json")
INVENTORY = read_json(EXAMPLE / "inventory.json")
PLAN = read_json(EXAMPLE / "transitions.json")
SPEC = PLAN["requirements"][0]
PROPERTY = SPEC["property"]
NAME = SPEC["id"]
BUILD = "a" * 64
PROFILE = {"name": "default", "runs": 2, "depth": 10, "fail_on_revert": True, "invariant_sha256": "1" * 64}
METADATA = {
    "profile": PROFILE,
    "seed": None,
    "forge_version": "1.5.1",
    "solc_version": "0.8.20",
    "invariantkit_version": __version__,
}
LINE = f"0x{BUILD} 1 2 2 0 0 0\n"
SECOND = f"0x{BUILD} 1 1 1 0 0 1\n"


def _write(path, data):
    path.write_bytes(canonical_json(data))
    return str(path)


def _forge():
    suites = {}
    for entry in CATALOG["definitions"]:
        spec = entry["forge"]
        metrics = {key: {"calls": 4, "discards": 0, "reverts": 0} for key in spec["coverage"]["required_calls"]}
        test = {
            "status": "Success",
            "kind": {"Invariant": {"runs": 2, "calls": 4 * len(metrics), "reverts": 0, "metrics": metrics}},
        }
        suites[spec["suite"]] = {"test_results": {spec["test"]: test}}
    return suites


def _plan(**updates):
    return {"schema_version": "1.0", "requirements": [{**SPEC, **updates}]}


@pytest.fixture
def pair(tmp_path):
    plan = TransitionPlan(_plan(), CATALOG, INVENTORY)
    report = build_report(CATALOG, _forge())
    (tmp_path / ("0x" + binding_hash(SPEC))).write_text(LINE + SECOND + SECOND)
    doc = collect(plan, report, tmp_path, METADATA, "0x1")
    return plan, report, doc


def _args(tmp_path, plan):
    return [
        "--plan",
        _write(tmp_path / "plan.json", plan),
        "--inventory",
        str(EXAMPLE / "inventory.json"),
        "--definitions",
        str(EXAMPLE / "catalog.json"),
    ]


def _issues(result):
    return next(row for row in result["results"] if row["id"] == PROPERTY)["policy_violations"]


def test_example_maps_all_four_campaigns():
    plan = TransitionPlan(PLAN, CATALOG, INVENTORY)
    assert len(plan.requirements) == 22 and len(plan.tests) == 4
    assert {spec["outcome"] for spec in plan.requirements.values()} == {"changed", "denied", "no_op"}


@pytest.mark.parametrize(
    "changes",
    [
        {"target": "test/LocalVault.t.sol:LocalVault#local-vault@oz-5.2.0"},
        {"action": "LocalTokenTest.setUp"},
        {
            "operation": "approve(address,uint256)",
            "target": "test/LocalVault.t.sol:LocalVault#local-vault@oz-5.2.0",
            "action": "ERC4626Campaign._approveVault",
        },
        {"operation": "balanceOf(address)", "action": "ERC20Handler.checkModel"},
        {"property": "openzeppelin.erc721"},
        {"outcome": "skipped"},
        {"outcome": "attempted"},
        {"min_per_seed": 1.0},
        {"min_per_sequence": 0},
        {"role": "owner\x00malformed"},
    ],
)
def test_unreviewed_or_uncheckable_requirements_never_start(changes):
    with pytest.raises(DocumentError):
        TransitionPlan(_plan(**changes), CATALOG, INVENTORY)


def test_duplicate_binding_or_ambiguous_selector_rejected():
    plan = _plan()
    plan["requirements"].append({**SPEC, "id": "token.another"})
    with pytest.raises(DocumentError, match="duplicate transition"):
        TransitionPlan(plan, CATALOG, INVENTORY)
    catalog = deepcopy(CATALOG)
    item = next(d for d in catalog["definitions"] if d["id"] == PROPERTY)
    item["forge"]["coverage"]["required_calls"]["other.sol:ERC20Handler.transfer"] = 1
    with pytest.raises(DocumentError, match="unambiguous"):
        TransitionPlan(_plan(), catalog, INVENTORY)


def test_replay_is_removed_once_and_skips_stay_separate(pair):
    plan, report, doc = pair
    sample = doc["measurements"][NAME]
    assert sample["attempts"] == sample["changed"] == 3
    assert sample["skipped"] == sample["minimum_per_sequence"] == 1
    assert sample["sequences"] == 2 and sample["build_sha256"] == BUILD
    assert summarize(report, plan=plan, evidence=doc)["ok"]


@pytest.mark.parametrize(
    "stream",
    [
        LINE,
        LINE + SECOND,
        LINE + SECOND + LINE,
        LINE * 4,
        "private data\n",
        LINE + SECOND.replace(BUILD, "b" * 64) * 2,
        LINE + SECOND.replace("1 1 1", "2 1 1") * 2,
        LINE.replace("2 2", "1 2") * 3,
        LINE.replace("2 2", "2 0") * 3,
    ],
)
def test_incomplete_ambiguous_or_impossible_streams_fail_closed(tmp_path, stream):
    path = tmp_path / "input"
    path.write_text(stream)
    with pytest.raises(DocumentError) as error:
        _measure(path, 2)
    assert "private" not in str(error.value)


@pytest.mark.parametrize("gate", ["denied", "no_op"])
def test_other_outcomes_never_satisfy_changed(pair, gate):
    plan, report, doc = pair
    doc["measurements"][NAME].update(gate=gate, changed=0, **{gate: 3})
    result = summarize(report, plan=plan, evidence=doc)
    assert not result["ok"] and _issues(result)[0]["rule"] == "different_transition_gate"
    accepted = TransitionPlan(_plan(outcome=gate), CATALOG, INVENTORY)
    assert summarize(report, plan=accepted, evidence={**doc, **accepted.digests})["ok"]


def test_legacy_report_can_pass_legacy_policy_only(pair):
    plan, report, doc = pair
    policy = {"schema_version": "1.0", "invariant": {"min_returns_per_selector": 4}}
    assert summarize(report, policy=policy)["ok"]
    for missing in (None, {**doc, "measurements": {}}):
        result = summarize(report, policy=policy, plan=plan, evidence=missing)
        assert not result["ok"] and _issues(result)[0]["rule"] == "missing_evidence"


@pytest.mark.parametrize(
    "field",
    [
        "report_sha256",
        "invariantkit_version",
        "binding_sha256",
        "sequences",
        "attempts",
        "changed",
        "skipped",
        "minimum_per_sequence",
    ],
)
def test_mismatched_reports_and_counters_are_invalid(pair, field):
    plan, report, doc = pair
    sample = doc["measurements"][NAME]
    if field in doc:
        doc[field] = "2" * 64
    elif field == "binding_sha256":
        sample[field] = "3" * 64
    else:
        sample[field] += 1
    with pytest.raises(DocumentError):
        summarize(report, plan=plan, evidence=doc)


@pytest.mark.parametrize("key", ["plan_sha256", "catalog_sha256", "inventory_sha256"])
def test_changed_review_inputs_are_incompatible(pair, key):
    plan, report, doc = pair
    doc[key] = "f" * 64
    result = summarize(report, plan=plan, evidence=doc)
    assert not result["ok"] and _issues(result)[0]["fields"] == [key]


@pytest.mark.parametrize(
    "field", ["profile", "build_sha256", "solc_version", "forge_version", "duplicate_seed", "unknown_seed"]
)
def test_seed_labels_do_not_prove_compatibility(pair, field):
    plan, report, doc = pair
    other = deepcopy(doc)
    other["seed"] = "0x2"
    if field == "profile":
        other["profile"]["depth"] = 11
    elif field == "build_sha256":
        other["measurements"][NAME][field] = "b" * 64
    elif field.endswith("seed"):
        other["seed"] = None if field == "unknown_seed" else doc["seed"]
    else:
        other[field] = "9.0.0"
    result = compare_runs([("0x7", report), ("0x8", report)], plan=plan, companions={"0x7": doc, "0x8": other})
    assert not result["ok"]
    assert next(row for row in result["results"] if row["id"] == PROPERTY)["status"] == "below_policy"


def test_baseline_requires_a_matching_companion(pair):
    plan, report, doc = pair
    args = {"plan": plan, "evidence": doc, "baseline": report}
    assert not summarize(report, **args)["ok"]
    assert summarize(report, **args, baseline_evidence=doc)["ok"]
    assert not summarize(report, **args, baseline_evidence={**doc, "seed": "0x2"})["ok"]


def test_both_floors_are_per_seed(pair):
    _, report, doc = pair
    plan = TransitionPlan(_plan(min_per_sequence=2, min_per_seed=4), CATALOG, INVENTORY)
    result = summarize(report, plan=plan, evidence={**doc, **plan.digests})
    assert not result["ok"]
    assert [(i["rule"], i["observed"]) for i in _issues(result)] == [("min_per_seed", 3), ("min_per_sequence", 1)]


@pytest.mark.parametrize("kind", ["text", "markdown", "json", "junit"])
def test_one_missing_transition_fails_the_whole_matrix_without_forge_failures(pair, tmp_path, capsys, kind):
    _, report, doc = pair
    path = _write(tmp_path / "report.json", report)
    a = _write(tmp_path / "a.json", doc)
    b = _write(tmp_path / "b.json", {**doc, "seed": "0x2", "measurements": {}})
    args = [
        "matrix",
        f"a={path}",
        f"b={path}",
        "--evidence",
        f"a={a}",
        "--evidence",
        f"b={b}",
        "--format",
        kind,
        *_args(tmp_path, _plan()),
    ]
    assert main(args) == 1
    output = capsys.readouterr().out
    if kind == "json":
        result = json.loads(output)
        row = next(row for row in result["results"] if row["id"] == PROPERTY)
        assert not result["ok"] and row["status"] == "below_policy"
        assert all(cell["status"] == "pass" for cell in row["outcomes"].values())
        assert row["outcomes"]["b"]["policy_violations"][0]["rule"] == "missing_evidence"
    elif kind == "junit":
        root = ET.fromstring(output)
        assert root.get("failures") == "1" and root.get("errors") == "0"
        assert "missing evidence" in root.find("./testsuite[@name='InvariantKit.b']/testcase/failure").text
    else:
        assert "below_policy" in output and "b pass" in output and f"{NAME} changed missing evidence" in output


def test_execution_error_and_failed_invariant_keep_their_own_status(pair):
    plan, report, doc = pair
    row = next(row for row in report["results"] if row["id"] == PROPERTY)
    for status, reason in [
        ("fail", "forge_failure"),
        ("inconclusive", "coverage_gate_failed"),
        ("error", "invalid_test_result"),
    ]:
        row.update(status=status, reason=reason, forge_status="Failure")
        if status == "error":
            del row["metrics"]
        result = summarize(report, plan=plan, evidence={**doc, "report_sha256": digest(report), "measurements": {}})
        assert not result["ok"] and result["counts"][status] == 1
        assert all("policy_violations" not in item for item in result["results"])


def test_runner_pairing_isolation_and_offline_recheck(tmp_path, monkeypatch, capsys):
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("INVARIANTKIT_EVIDENCE_DIR", "untrusted")
    paths = []

    def execute(command, **kwargs):
        if command[1] == "-V":
            return subprocess.CompletedProcess(command, 0, b"forge 1.5.1 (aaaa date)")
        if command[1] == "config":
            return subprocess.CompletedProcess(
                command, 0, canonical_json({"invariant": PROFILE, "fuzz": {"seed": "0x4626"}, "solc": "0.8.20"})
            )
        path = Path(kwargs["env"]["INVARIANTKIT_EVIDENCE_DIR"])
        paths.append(path)
        assert path.parent == tmp_path / "cache" / "invariantkit"
        if command[-1] == "0x1":
            (path / ("0x" + binding_hash(SPEC))).write_text(LINE + SECOND + SECOND)
        kwargs["stdout"].write(canonical_json(_forge()))
        return subprocess.CompletedProcess(command, 0)

    monkeypatch.setattr(subprocess, "run", execute)
    args = _args(tmp_path, _plan())
    assert main(["run", *args, "--seed", "0x1", "--seed", "0x2", "--out-dir", "out", "--format", "json"]) == 1
    output = json.loads(capsys.readouterr().out)
    assert not output["ok"] and all(run["exit_code"] == 0 for run in output["forge"].values())
    assert len(set(paths)) == 2 and all(not p.exists() for p in paths)
    monkeypatch.setattr(subprocess, "run", lambda *_a, **_k: pytest.fail("offline checks must not run Forge"))
    for label in ("0x1", "0x2"):
        report = read_json(Path(f"out/{label}.json"))
        validate("result", report)
        doc = read_json(Path(f"out/evidence/{label}.json"))
        assert doc["report_sha256"] == digest(report) and doc["seed"] == label
        assert main(["summary", f"out/{label}.json", *args, "--evidence", f"out/evidence/{label}.json"]) == int(
            label == "0x2"
        )
    assert main(["summary", "out/0x1.json", *args]) == 1
    assert main(["summary", "out/0x1.json", "--evidence", "out/evidence/0x1.json"]) == 2


def test_unpaired_run_is_unmet_and_seed_stays_unknown(pair):
    plan, report, doc = pair
    result = compare_runs([("0x1", report), ("0x2", report)], plan=plan, companions={"0x1": doc})
    assert not result["ok"] and "0x2" not in result["provenance"]
    row = next(row for row in result["results"] if row["id"] == PROPERTY)
    assert "policy_violations" not in row["outcomes"]["0x1"]
    assert row["outcomes"]["0x2"]["policy_violations"][0]["rule"] == "missing_evidence"


def test_summary_rejects_mismatched_companion_before_rendering(pair, tmp_path, capsys):
    _, report, doc = pair
    path = _write(tmp_path / "report.json", report)
    other = _write(tmp_path / "evidence.json", {**doc, "report_sha256": "0" * 64})
    assert main(["summary", path, "--evidence", other, *_args(tmp_path, _plan())]) == 2
    output = capsys.readouterr()
    assert not output.out and "does not match" in output.err


@pytest.mark.parametrize("bad_label", ["one", "extra"])
def test_matrix_rejects_duplicate_and_unknown_evidence_labels(pair, tmp_path, bad_label):
    _, report, doc = pair
    path = _write(tmp_path / "report.json", report)
    evidence = _write(tmp_path / "evidence.json", doc)
    assert (
        main(
            [
                "matrix",
                f"one={path}",
                f"two={path}",
                "--evidence",
                f"one={evidence}",
                "--evidence",
                f"{bad_label}={evidence}",
                *_args(tmp_path, _plan()),
            ]
        )
        == 2
    )


def test_relabeling_a_precondition_cannot_reuse_measurements(pair):
    _, report, doc = pair
    plan = TransitionPlan(_plan(precondition="a different condition"), CATALOG, INVENTORY)
    with pytest.raises(DocumentError, match="different transition binding"):
        summarize(report, plan=plan, evidence={**doc, **plan.digests})


def test_per_sequence_minimum_cannot_be_pooled(pair):
    _, report, doc = pair
    plan = TransitionPlan(_plan(min_per_sequence=2), CATALOG, INVENTORY)
    doc.update(plan.digests)
    better = deepcopy(doc)
    better["seed"] = "0x2"
    better["measurements"][NAME].update(minimum_per_sequence=2, changed=4, attempts=4, skipped=0)
    result = compare_runs(
        [("first", report), ("second", report)], plan=plan, companions={"first": doc, "second": better}
    )
    row = next(row for row in result["results"] if row["id"] == PROPERTY)
    assert row["status"] == "below_policy" and row["outcomes"]["first"]["policy_violations"][0]["observed"] == 1
    assert "policy_violations" not in row["outcomes"]["second"]


def test_setup_approval_alone_cannot_back_the_share_replacement_check():
    catalog = deepcopy(CATALOG)
    inventory = deepcopy(INVENTORY)
    vault = next(t for t in inventory["targets"] if t["target"]["contract"] == "LocalVault")
    del vault["bindings"]["approve(address,uint256)"]["action"]
    inventory["counts"].update(actions=17, setup_only=1)
    validate("inventory", inventory)
    with pytest.raises(DocumentError, match="erc4626.shares.replace requires a reviewed write action"):
        TransitionPlan(PLAN, catalog, inventory)
