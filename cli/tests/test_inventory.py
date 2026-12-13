import copy
import json
import subprocess

import pytest

from invariantkit.artifacts import parse_abi
from invariantkit.cli import main
from invariantkit.documents import DocumentError, canonical_json, read_json
from invariantkit.inventory import build_inventory, render_inventory


def write(path, data):
    path.write_bytes(canonical_json(data))
    return path


def function(name, *types, mode="nonpayable"):
    return {"type": "function", "name": name, "inputs": [{"type": t} for t in types], "stateMutability": mode}


def artifact(name, abi, source="src/Example.sol"):
    return {
        "metadata": {"settings": {"compilationTarget": {source: name}}},
        "bytecode": {"object": "0x1234"},
        "abi": abi,
    }


@pytest.fixture
def project(tmp_path):
    out = tmp_path / "out"
    out.mkdir()
    target = artifact("Ledger", [function("pay", "address", "uint"), function("quote", "uint", mode="view")])
    file = write(out / "Ledger.json", target)
    review = {
        "schema_version": "1.0",
        "target": {"source": "src/Example.sol", "contract": "Ledger", "instance": "blue", "version": "v1"},
        "assumptions": ["No fees.", "Amounts use base units."],
        "bindings": {
            "pay(address,uint256)": {"action": ["LedgerHandler.send", "LedgerHandler.refund"]},
            "quote(uint256)": {"observation": ["LedgerHandler.check"]},
        },
    }
    return file, write(tmp_path / "review.json", review)


def test_no_forge_or_project_execution_and_valid_inventory(project, monkeypatch, capsys):
    file, mapping = project
    monkeypatch.chdir(file.parent.parent)
    monkeypatch.setenv("PATH", "")
    monkeypatch.setattr(subprocess, "Popen", lambda *a, **k: pytest.fail("unexpected process"))
    assert main(["map", "--mapping", str(mapping), "--strict", "--format", "json"]) == 0
    data = json.loads(capsys.readouterr().out)
    assert data["execution"] == "unknown"
    assert data["counts"]["actions"] == data["counts"]["writes"] == data["counts"]["reads"] == 1
    assert data["issues"] == data["changes"] == []
    assert str(file.parent) not in json.dumps(data)
    saved = write(file.parent.parent / "saved.json", data)
    assert main(["validate", "inventory", str(saved)]) == 0
    assert main(["validate", "mapping", str(mapping)]) == 0
    assert main(["map", "--baseline", str(saved), "--mapping", str(mapping), "--strict"]) == 0
    assert "Execution is unknown" in capsys.readouterr().out


def test_new_write_and_removed_mapping_break_strict_ci_without_overwriting_baseline(project, tmp_path, capsys):
    file, mapping = project
    saved = write(tmp_path / "baseline.json", build_inventory([file], mappings=[mapping]))
    original = saved.read_bytes()
    target = read_json(file)
    target["abi"].append(function("close"))
    write(file, target)
    review = read_json(mapping)
    del review["bindings"]["pay(address,uint256)"]
    write(mapping, review)
    args = ["map", str(file), "--mapping", str(mapping), "--baseline", str(saved), "--format", "json"]
    assert main(args + ["--strict"]) == 1
    result = json.loads(capsys.readouterr().out)
    assert result["counts"]["unreviewed"] == 2
    assert {issue["name"] for issue in result["issues"]} == {"close()", "pay(address,uint256)"}
    assert [change["kind"] for change in result["changes"]] == ["operation_added", "binding_removed"]
    assert main(args) == 0
    assert result == json.loads(capsys.readouterr().out)
    assert saved.read_bytes() == original


def test_multiple_roles_and_exclusions_do_not_inflate_action_counts(tmp_path):
    functions = [function(f"item{i}") for i in range(7)]
    functions += [
        {"type": "constructor", "inputs": [{"type": "address"}], "stateMutability": "payable"},
        {"type": "receive", "stateMutability": "payable"},
        {"type": "fallback", "stateMutability": "nonpayable"},
    ]
    file = write(tmp_path / "Shop.json", functions)
    review = {
        "schema_version": "1.0",
        "target": {"source": "Shop.json", "contract": "Shop", "instance": "sale", "version": "1"},
        "assumptions": [],
        "bindings": {
            "constructor(address)": {"setup": ["makeShop"]},
            "item0()": {"action": ["buy", "swap"], "closeout": ["exit"]},
            "item1()": {"unmodeled": "Pending a pricing rule."},
            "item2()": {"callback": ["receipt"]},
            "item3()": {"setup": ["seed"]},
            "item4()": {"excluded": {"reason": "Manual migration", "reviewer": "maintainers"}},
            "item5()": {"closeout": ["settle"]},
            "receive()": {"action": ["payment"]},
        },
    }
    mapping = write(tmp_path / "mapping.json", review)
    result = build_inventory([file], mappings=[mapping])
    assert result["counts"] == {
        "writes": 9,
        "reads": 0,
        "actions": 2,
        "setup_only": 1,
        "other_reviewed": 2,
        "unmodeled": 1,
        "excluded": 1,
        "unreviewed": 2,
    }
    assert [note["name"] for note in result["issues"]] == ["fallback()", "item6()"]
    assert "excluded by maintainers" in render_inventory(result)
    for name in ("constructor(address)", "receive()", "fallback()"):
        assert result["targets"][0]["operations"][name]["selector"] is None


def test_changed_assumptions_and_weaker_bindings_fail_even_if_every_write_reviewed(project, tmp_path, capsys):
    file, mapping = project
    saved = write(tmp_path / "baseline.json", build_inventory([file], mappings=[mapping]))
    review = read_json(mapping)
    review["bindings"]["pay(address,uint256)"] = {"setup": ["LedgerTest.setUp"]}
    review["assumptions"][0] = "Fees may apply."
    write(mapping, review)
    assert main(["map", str(file), "--mapping", str(mapping), "--baseline", str(saved), "--strict"]) == 1
    output = capsys.readouterr().out
    assert "binding changed pay(address,uint256)" in output
    assert "assumption removed No fees." in output
    assert "assumption added Fees may apply." in output


def test_changed_signature_leaves_stale_binding_and_new_write(project, tmp_path):
    file, mapping = project
    baseline = write(tmp_path / "before.json", build_inventory([file], mappings=[mapping]))
    target = read_json(file)
    target["abi"][0]["inputs"][1]["type"] = "uint128"
    target["abi"][1]["outputs"] = [{"type": "uint"}]
    write(file, target)
    result = build_inventory([file], mappings=[mapping], baseline=baseline)
    assert {change["kind"] for change in result["changes"]} == {
        "operation_removed",
        "operation_added",
        "operation_changed",
    }
    assert {issue["kind"] for issue in result["issues"]} == {"unreviewed_write", "stale_binding"}


def test_order_independence_across_inputs_abi_and_review_references(project, tmp_path):
    file, mapping = project
    second = write(tmp_path / "Other.json", artifact("Other", [function("pay", "address", "uint")]))
    review = read_json(mapping)
    review["target"]["contract"] = "Other"
    other_map = write(tmp_path / "second-map.json", review)
    first = build_inventory([file, second], mappings=[mapping, other_map])
    review["assumptions"].reverse()
    review["bindings"]["pay(address,uint256)"]["action"].reverse()
    write(other_map, review)
    target = read_json(file)
    target["abi"].reverse()
    write(file, target)
    last = build_inventory([second, file], mappings=[other_map, mapping])
    assert canonical_json(first) == canonical_json(last)
    assert render_inventory(first) == render_inventory(last)
    assert render_inventory(first, markdown=True) == render_inventory(last, markdown=True)


def test_logical_instances_and_versions_are_distinct(project, tmp_path):
    file, mapping = project
    extra = read_json(mapping)
    extra["target"]["instance"] = "red"
    extra["bindings"].clear()
    other = write(tmp_path / "red.json", extra)
    first = build_inventory([file], mappings=[other, mapping])
    assert first["counts"]["writes"] == 2
    assert first["counts"]["actions"] == first["counts"]["unreviewed"] == 1
    assert first["issues"][0]["target"] == "src/Example.sol:Ledger#red@v1"
    saved = write(tmp_path / "old.json", first)
    extra["target"]["version"] = "v2"
    write(other, extra)
    second = build_inventory([file], mappings=[other, mapping], baseline=saved)
    assert [r["kind"] for r in second["changes"]] == ["target_removed", "target_added"]


def test_raw_abi_tuples_arrays_overloads_events_and_errors(tmp_path):
    arg = {
        "type": "tuple[][2]",
        "components": [{"type": "address"}, {"type": "tuple", "components": [{"type": "int"}]}],
    }
    data = [
        {"type": "function", "name": "quote", "inputs": [arg], "outputs": [arg], "stateMutability": "pure"},
        function("quote", "bytes32", mode="view"),
        {"type": "event", "name": "Booked", "inputs": [{"type": "address", "indexed": True}, {"type": "uint256"}]},
        {"type": "error", "name": "Rejected", "inputs": [arg]},
    ]
    result = build_inventory([write(tmp_path / "Prices.abi.json", data)])
    item = result["targets"][0]
    assert item["kind"] == "abi_only" and item["target"]["contract"] == "Prices"
    assert result["counts"]["writes"] == 0 and result["counts"]["reads"] == 2
    assert item["operations"]["quote((address,(int256))[][2])"]["outputs"] == ["(address,(int256))[][2]"]
    assert "quote(bytes32)" in item["operations"]
    assert item["events"]["Booked(address,uint256)"]["indexed"] == [True, False]
    assert "Rejected((address,(int256))[][2])" in item["errors"]


def test_selector_collision_does_not_merge_signatures():
    ops = parse_abi([function("burn", "uint256"), function("collate_propagate_storage", "bytes16")])["operations"]
    assert len(ops) == 2
    assert {op["selector"] for op in ops.values()} == {"0x42966c68"}


def test_standard_json_project_filter_explicit_override_and_links(tmp_path):
    contracts = {}
    sources = {}
    for kind, source, name in [
        ("contract", "src/Shop.sol", "Shop"),
        ("library", "src/Math.sol", "Math"),
        ("interface", "src/IPool.sol", "IPool"),
        ("contract", "test/Test.t.sol", "Helper"),
        ("contract", "src/generated/Generated.sol", "Generated"),
    ]:
        contracts[source] = {name: {"abi": [function("get", mode="view")]}}
        sources[source] = {"ast": {"nodes": [{"nodeType": "ContractDefinition", "name": name, "contractKind": kind}]}}
    contracts["src/Shop.sol"]["Shop"]["evm"] = {
        "bytecode": {"linkReferences": {"src/Math.sol": {"Math": [{"start": 1, "length": 20}]}}}
    }
    file = write(tmp_path / "compiled.json", {"contracts": contracts, "sources": sources})
    result = build_inventory([tmp_path])
    assert len(result["targets"]) == 1
    assert result["issues"][0]["kind"] == "unresolved_link"
    assert result["issues"][0]["name"] == "src/Math.sol:Math"
    explicit = build_inventory([tmp_path], targets=["test/Test.t.sol:Helper", "src/IPool.sol:IPool"])
    assert [t["kind"] for t in explicit["targets"]] == ["interface", "contract"]
    assert explicit["targets"][1]["origin"] == "test_or_script"
    assert len(build_inventory([file])["targets"]) == 5


def test_exact_selection_scopes_reviews_and_keeps_source_identity(project, tmp_path):
    file, mapping = project
    write(file.parent / "duplicate-name.json", artifact("Ledger", [function("pay")], "src/Other.sol"))
    target = build_inventory([file.parent], mappings=[mapping], targets=["src/Other.sol:Ledger"])
    assert target["counts"]["unreviewed"] == 1
    assert target["targets"][0]["target"]["source"] == "src/Other.sol"


@pytest.mark.parametrize(
    "use",
    [
        {"excluded": {"reason": "Owner only"}},
        {"excluded": {"reason": " ", "reviewer": "staff"}},
        {"excluded": {"reviewer": "staff", "reason": "manual"}, "action": ["test"]},
        {"action": []},
        {"action": ["x", "x"]},
        {"unmodeled": ""},
        {"action": ["x\ny"]},
        {"observation": ["check"]},
    ],
)
def test_bad_reviews_cannot_satisfy_strict_mode(project, use, capsys):
    file, mapping = project
    mutated = read_json(mapping)
    mutated["bindings"]["pay(address,uint256)"] = use
    write(mapping, mutated)
    assert main(["map", str(file), "--mapping", str(mapping), "--strict"]) == 2
    assert not capsys.readouterr().out


@pytest.mark.parametrize(
    "data",
    [
        {},
        {"abi": None},
        {"abi": [None]},
        [function("f", "uint7")],
        [function("f", "tuple[]")],
        [function("f", "address[0]")],
        [function("f"), function("f")],
        [{"type": "receive", "stateMutability": "view"}],
        [{"type": "function", "name": "broken|name"}],
        {"abi": [], "sourceName": "../../bad.sol"},
        {"abi": [], "metadata": "{bad"},
        {"abi": [], "metadata": {"settings": {"compilationTarget": {"a": "A", "b": "B"}}}},
    ],
)
def test_bad_artifacts_exit_two_without_partial_output(tmp_path, data, capsys):
    bad = write(tmp_path / "Bad.json", data)
    assert main(["map", str(bad), "--format", "json"]) == 2
    assert not capsys.readouterr().out


def test_invalid_baseline_and_duplicate_targets_rejected(project, tmp_path):
    file, mapping = project
    valid = build_inventory([file], mappings=[mapping])
    for change in ("counter", "selector", "target", "execution"):
        edited = copy.deepcopy(valid)
        if change == "counter":
            edited["counts"]["actions"] = 20
        elif change == "selector":
            edited["targets"][0]["operations"]["quote(uint256)"]["selector"] = "0x00000000"
        elif change == "target":
            edited["targets"].append(edited["targets"][0])
        else:
            edited["execution"] = "pass"
        with pytest.raises(DocumentError):
            build_inventory([file], baseline=write(tmp_path / "saved.json", edited))
    with pytest.raises(DocumentError, match="duplicate mapping"):
        build_inventory([file], mappings=[mapping, mapping])
    with pytest.raises(DocumentError, match="duplicate artifact"):
        build_inventory([file, file])
    with pytest.raises(DocumentError, match="target not found"):
        build_inventory([file], targets=["missing.sol:Other"])


def test_empty_abi_is_not_presented_as_complete_write_coverage(tmp_path):
    result = build_inventory([write(tmp_path / "Empty.json", [])])
    text = render_inventory(result)
    assert "Write coverage is not applicable" in text
    assert "empty ABI" in text
    assert result["execution"] == "unknown"


def test_duplicate_json_keys_and_ambiguous_embedded_metadata_fail(tmp_path):
    path = tmp_path / "Token.json"
    path.write_text('{"abi":[], "abi":[]}')
    with pytest.raises(DocumentError, match="duplicate"):
        build_inventory([path])
    write(path, {"abi": [], "rawMetadata": '{"settings": {}, "settings": {}}'})
    with pytest.raises(DocumentError, match="duplicate"):
        build_inventory([path])


def test_directory_ignores_reports_build_info_and_external_dependencies(project):
    file, _ = project
    for name in ("reports", "build-info"):
        (file.parent / name).mkdir()
        (file.parent / name / "ignored.json").write_text("unrelated")
    write(file.parent / "External.json", artifact("External", [], "/private/source.sol"))
    write(file.parent / "Imported.json", artifact("Imported", [], "../../lib/X.sol"))
    write(file.parent / "Contract.dbg.json", {})
    assert build_inventory([file.parent]) == build_inventory([file])


def test_named_artifact_without_metadata_and_markdown_output(tmp_path):
    data = {
        "sourceName": "src/A.sol",
        "contractName": "A",
        "abi": [function("move", "address")],
        "bytecode": "0x1234",
        "deployedLinkReferences": {"lib/L.sol": {"L": [{"start": 42, "length": 20}]}},
    }
    file = write(tmp_path / "A.json", data)
    mapping = write(
        tmp_path / "review.json",
        {
            "schema_version": "1.0",
            "target": {"source": "src/A.sol", "contract": "A", "instance": "one", "version": "v1"},
            "assumptions": ["Pay | settle"],
            "bindings": {"move(address)": {"unmodeled": "open | review"}},
        },
    )
    result = build_inventory([file], mappings=[mapping])
    assert result["issues"][0]["kind"] == "unresolved_link"
    output = render_inventory(result, markdown=True)
    assert r"open \| review" in output and r"Pay \| settle" in output
    assert "unresolved link" in output


def test_strict_checks_new_writes_without_a_baseline(project, capsys):
    file, mapping = project
    data = read_json(file)
    data["abi"].append(function("newOperation", "bytes32", mode="payable"))
    write(file, data)
    assert main(["map", str(file), "--mapping", str(mapping), "--strict", "--format", "markdown"]) == 1
    assert "unreviewed write `newOperation(bytes32)`" in capsys.readouterr().out


def test_removing_one_of_two_actions_is_a_baseline_regression(project, tmp_path, capsys):
    file, mapping = project
    old = write(tmp_path / "previous.json", build_inventory([file], mappings=[mapping]))
    review = read_json(mapping)
    review["bindings"]["pay(address,uint256)"]["action"].pop()
    write(mapping, review)
    assert (
        main(["map", str(file), "--mapping", str(mapping), "--strict", "--baseline", str(old), "--format", "json"]) == 1
    )
    result = json.loads(capsys.readouterr().out)
    assert result["issues"] == []
    assert [change["kind"] for change in result["changes"]] == ["binding_changed"]


def test_directory_of_abi_files_keeps_relative_identities(tmp_path):
    for directory in ("first", "second"):
        path = tmp_path / directory
        path.mkdir()
        write(path / "my-token.abi.json", [function("pay")])
    result = build_inventory([tmp_path])
    assert [row["target"]["source"] for row in result["targets"]] == [
        "first/my-token.abi.json",
        "second/my-token.abi.json",
    ]
    assert {row["target"]["contract"] for row in result["targets"]} == {"my_token"}
