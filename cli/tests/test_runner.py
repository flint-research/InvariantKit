import json
import os
import subprocess
from pathlib import Path

import pytest

from invariantkit.cli import main
from invariantkit.discovery import discover
from invariantkit.documents import canonical_json, read_json, validate


def _forge(status="Success"):
    return {
        "test/Example.t.sol:Test": {
            "test_results": {
                "invariant_balance()": {
                    "status": status,
                    "kind": {"Invariant": {"runs": 2, "calls": 8, "reverts": 0}},
                    "reason": "private trace",
                    "counterexample": {"data": "private calldata"},
                }
            }
        }
    }


@pytest.fixture
def args(tmp_path):
    catalog = tmp_path / "catalog.json"
    catalog.write_bytes(canonical_json(discover(_forge())))
    return ["run", "--definitions", str(catalog), "--out-dir", str(tmp_path / "reports")]


@pytest.fixture
def forge(monkeypatch):
    calls = []
    responses = []

    def execute(command, *, stdout, env, timeout, stdin, stderr, check):
        assert not check
        calls.append((command, env, timeout))
        assert stdin == stderr == subprocess.DEVNULL
        response = responses.pop(0)
        if isinstance(response, Exception):
            raise response
        code, data = response
        stdout.write(data if isinstance(data, bytes) else canonical_json(data))
        return subprocess.CompletedProcess(command, code)

    monkeypatch.setattr(subprocess, "run", execute)
    return responses, calls


def test_profile_seed_is_respected_and_only_normalized_output_is_saved(args, forge, tmp_path, capsys):
    responses, calls = forge
    responses.append((0, _forge()))
    assert main(args + ["--timeout", "60", "--format", "json"]) == 0
    assert calls[0][0] == ["forge", "test", "--json"]
    assert calls[0][2] == 60
    result = json.loads(capsys.readouterr().out)
    assert result["ok"] and result["forge"] == {"default": {"exit_code": 0, "failed_tests": 0}}
    path = tmp_path / "reports/default.json"
    validate("result", read_json(path))
    assert "private" not in path.read_text() + json.dumps(result)


def test_seeds_are_isolated_and_failing_seed_does_not_stop_later_runs(args, forge, tmp_path, capsys):
    responses, calls = forge
    responses.extend([(1, _forge("Failure")), (0, _forge())])
    second = "0x" + "f" * 64
    key = "FOUNDRY_INVARIANT_FAILURE_PERSIST_DIR"
    original = os.environ.get(key)
    assert main(args + ["--seed", "0x0020", "--seed", second, "--format", "json"]) == 1
    assert [c[0][-2:] for c in calls] == [["--fuzz-seed", "0x20"], ["--fuzz-seed", second]]
    paths = {Path(c[1][k]) for c in calls for k in (key, "FOUNDRY_FUZZ_FAILURE_PERSIST_DIR")}
    assert len(paths) == 4 and all(not path.parent.exists() for path in paths)
    assert os.environ.get(key) == original
    result = json.loads(capsys.readouterr().out)
    assert not result["ok"] and result["results"][0]["status"] == "mixed"
    assert result["forge"]["0x20"] == {"exit_code": 1, "failed_tests": 1}
    assert sorted(p.stem for p in (tmp_path / "reports").iterdir()) == ["0x20", second]


@pytest.mark.parametrize(("exit_code", "extra_failure"), [(0, True), (1, True), (1, False)])
def test_passing_catalog_cannot_mask_failed_forge_suite(args, forge, capsys, exit_code, extra_failure):
    data = _forge()
    if extra_failure:
        data["test/Example.t.sol:Test"]["test_results"]["test_other()"] = {"status": "Failure"}
    forge[0].append((exit_code, data))
    assert main(args + ["--format", "markdown"]) == 1
    output = capsys.readouterr().out
    assert "needs attention" in output and f"Forge default exited {exit_code}" in output
    assert "private" not in output


def test_policy_applies_to_each_run(args, forge, tmp_path, capsys):
    policy = tmp_path / "policy.json"
    policy.write_bytes(canonical_json({"schema_version": "1.0", "invariant": {"min_calls": 9}}))
    forge[0].extend([(0, _forge()), (0, _forge())])
    assert main(args + ["--seed", "0x0", "--seed", "0x1", "--policy", str(policy)]) == 1
    assert "below_policy" in capsys.readouterr().out


@pytest.mark.parametrize(
    "extra",
    [
        ["--seed", "1"],
        ["--seed", "0x"],
        ["--seed", "0x" + "f" * 65],
        ["--seed", "0x1; echo"],
        ["--seed", "0x10", "--seed", "0X010"],
        ["--timeout", "0"],
    ],
)
def test_invalid_options_rejected_before_launch(args, forge, extra, capsys):
    assert main(args + extra) == 2
    assert not forge[1] and not capsys.readouterr().out


@pytest.mark.parametrize(
    "problem",
    [
        (1, b"private compiler diagnostics"),
        (0, _forge("unknown")),
        (1, {"unexpected": {}}),
        FileNotFoundError(),
        subprocess.TimeoutExpired("forge", 1),
    ],
)
def test_runner_errors_never_replace_previous_reports_or_publish_partial_results(
    args, forge, problem, tmp_path, capsys
):
    out = tmp_path / "reports"
    out.mkdir()
    existing = out / "0x1.json"
    existing.write_bytes(b"previous")
    forge[0].extend([(0, _forge()), problem])
    assert main(args + ["--seed", "0x1", "--seed", "0x2"]) == 2
    output = capsys.readouterr()
    assert not output.out and output.err and "private" not in output.err
    assert existing.read_bytes() == b"previous"
    assert list(out.iterdir()) == [existing]


def test_output_cannot_replace_the_catalog(args, tmp_path, forge):
    catalog = tmp_path / "reports/default.json"
    catalog.parent.mkdir()
    catalog.write_bytes(canonical_json(discover(_forge())))
    args[2] = str(catalog)
    assert main(args) == 2
    assert not forge[1]
    validate("definition", read_json(catalog))
