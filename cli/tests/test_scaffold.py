import json
import re
import subprocess
from pathlib import Path

import pytest

from invariantkit.cli import main
from invariantkit.documents import canonical_json, load_catalog, read_json
from invariantkit.evidence import TransitionPlan

CONFIG = Path("campaign.json")
ABI = Path("out/Ledger.json")
ADAPTER = Path("test/TinyAdapter.sol")
SUITE = Path("test/TinyGenerated.t.sol")
DOCS = Path("generated/Tiny")


def save(path, data):
    path.write_bytes(canonical_json(data))


def scaffold(*args):
    return main(["scaffold", str(CONFIG), *args])


def snapshot():
    return {path: path.read_bytes() for root in (DOCS, SUITE.parent) for path in root.glob("*")}


@pytest.fixture
def project(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    ABI.parent.mkdir()
    fn = {"type": "function", "name": "write", "inputs": [{"type": "uint256"}], "stateMutability": "nonpayable"}
    save(ABI, {"sourceName": "src/Ledger.sol", "contractName": "Ledger", "abi": [fn]})
    action = {
        "id": "tiny.write",
        "operation": "write(uint256)",
        "role": "owner",
        "precondition": "new value",
        "postcondition": "stored value equals input",
        "outcome": "changed",
    }
    config = {
        "schema_version": "1.0",
        "name": "Tiny",
        "property": "tiny.ledger",
        "target": {"source": "src/Ledger.sol", "contract": "Ledger", "instance": "blue", "version": "v1"},
        "assumptions": ["The owner can write."],
        "closeout_steps": 0,
        "actions": {
            "actWrite": action,
            "actRepeat": {**action, "id": "tiny.repeat", "precondition": "unchanged input", "outcome": "no_op"},
        },
    }
    save(CONFIG, config)
    return config


def test_preview_is_offline_and_explicit_write_starts_incomplete(project, monkeypatch, capsys):
    monkeypatch.setattr(subprocess, "Popen", lambda *a, **k: pytest.fail("unexpected process"))
    monkeypatch.setenv("PATH", "")
    assert main(["validate", "campaign", str(CONFIG)]) == 0
    assert scaffold("--artifacts", str(ABI)) == 0
    output = capsys.readouterr().out
    assert "TinyHandler" in output and "actRepeat" in output and "--write --accept" in output
    assert not DOCS.exists() and not ADAPTER.parent.exists()
    assert scaffold("--check") == 1
    assert scaffold("--write") == 0
    assert len(snapshot()) == 6
    assert "CustomAdapter(address(0))" in ADAPTER.read_text()
    assert "revert UnimplementedAdapter()" in ADAPTER.read_text()
    assert scaffold("--check") == 1
    mapping = read_json(DOCS / "mapping.json")
    assert mapping["bindings"]["write(uint256)"]["action"] == ["TinyHandler.actRepeat", "TinyHandler.actWrite"]
    inventory = read_json(DOCS / "inventory.json")
    assert inventory["execution"] == "unknown"
    plan = TransitionPlan(read_json(DOCS / "transitions.json"), load_catalog(DOCS / "catalog.json"), inventory)
    assert plan.requirements["tiny.repeat"]["target"] == "src/Ledger.sol:Ledger#blue@v1"
    assert plan.requirements["tiny.repeat"]["min_per_sequence"] == 1
    assert "E.Outcome.NoOp" in SUITE.read_text()


def test_key_order_has_no_effect_and_adapter_is_create_only(project):
    assert scaffold("--write") == 0
    ADAPTER.write_bytes(b"// handwritten changes\r\n")
    expected = snapshot()
    CONFIG.write_text(json.dumps(project))
    assert scaffold("--check") == 0
    SUITE.unlink()
    assert scaffold("--check") == 1
    assert scaffold("--write") == 0
    assert snapshot() == expected


def test_review_pins_both_sides_of_every_replacement(project, capsys):
    assert scaffold("--write") == 0
    ADAPTER.write_text("// project owned")
    before = snapshot()
    project["actions"]["actWrite"]["role"] = "new owner"
    save(CONFIG, project)
    assert scaffold("--write") == 1
    assert snapshot() == before

    def preview():
        capsys.readouterr()
        assert scaffold() == 0
        return re.search(r"--accept ([0-9a-f]{64})", capsys.readouterr().out)[1]

    digest = preview()
    assert scaffold("--accept", digest) == 2
    SUITE.write_text("// local edit")
    changed = snapshot()
    assert scaffold("--write", "--accept", digest) == 1
    assert snapshot() == changed
    second = preview()
    project["closeout_steps"] = 1
    save(CONFIG, project)
    assert scaffold("--write", "--accept", second) == 1
    assert snapshot() == changed
    assert scaffold("--write", "--accept", preview()) == 0
    assert scaffold("--check") == 0
    assert ADAPTER.read_bytes() == before[ADAPTER]
    assert "new owner" in SUITE.read_text()


@pytest.mark.parametrize("value", ["../Tiny", "Tiny\n", "A.l", "Custom", "123", "Ｆoo"])
def test_name_cannot_change_paths_or_shadow_base(project, value):
    save(CONFIG, {**project, "name": value})
    assert scaffold("--write") == 2
    assert not ADAPTER.parent.exists() and not DOCS.parent.exists()


@pytest.mark.parametrize("value", ["actWrite() {}", "actFoo\n", "act1", "finish", "act_Seed", "actÄ"])
def test_only_safe_action_identifiers(project, value):
    project["actions"][value] = project["actions"].pop("actWrite")
    save(CONFIG, project)
    assert main(["validate", "campaign", str(CONFIG)]) == 2


@pytest.mark.parametrize("error", ["duplicate", "limit", "fraction", "spoof", "label", "outcome", "conflict"])
def test_invalid_reviews_fail_before_write(project, error):
    action = project["actions"]["actWrite"]
    if error == "duplicate":
        action["id"] = "tiny.repeat"
    elif error == "limit":
        action["min_per_sequence"] = 1.0
    elif error == "fraction":
        project["closeout_steps"] = 1.0
    elif error == "spoof":
        project["bindings"] = {"write(uint256)": {"action": ["FakeHandler.actWrite"]}}
    elif error == "label":
        action["role"] = "owner\x00bad"
    elif error == "outcome":
        action["outcome"] = "attempted"
    else:
        project["bindings"] = {"write(uint256)": {"unmodeled": "later"}}
    save(CONFIG, project)
    assert main(["validate", "campaign", str(CONFIG)]) == 2
    assert scaffold("--write") == 2
    assert not ADAPTER.parent.exists() and not DOCS.parent.exists()


@pytest.mark.parametrize("case", ["missing", "new", "read", "wrong_source"])
def test_abi_must_match_review_before_any_output(project, case):
    artifact = read_json(ABI)
    fn = artifact["abi"][0]
    if case == "missing":
        artifact["abi"].clear()
    elif case == "new":
        artifact["abi"].append({**fn, "name": "reset"})
    elif case == "read":
        fn["stateMutability"] = "view"
    else:
        artifact["sourceName"] = "src/Other.sol"
    save(ABI, artifact)
    assert scaffold("--write") == 2
    assert not ADAPTER.parent.exists() and not DOCS.parent.exists()


def test_text_is_escaped_as_utf8_bytes(project):
    label = 'owner "é" \\'
    project["actions"]["actWrite"]["role"] = label
    save(CONFIG, project)
    assert scaffold("--write") == 0
    assert r"owner \x22\xc3\xa9\x22 \x5c" in SUITE.read_text()
    assert read_json(DOCS / "transitions.json")["requirements"][1]["role"] == label


@pytest.mark.parametrize("link", [ADAPTER, SUITE, DOCS, DOCS.parent, SUITE.parent])
def test_symlinks_are_rejected_even_if_dangling(project, link):
    link.parent.mkdir(parents=True, exist_ok=True)
    link.symlink_to(Path.cwd() / "outside")
    assert scaffold("--write") == 2
    assert not Path("outside").exists()
    assert not (DOCS / "catalog.json").exists()


def test_cannot_overwrite_input(project):
    path = DOCS / "mapping.json"
    path.parent.mkdir(parents=True)
    save(path, project)
    assert main(["scaffold", str(path), "--write"]) == 2
    assert read_json(path) == project
    assert not SUITE.exists()
