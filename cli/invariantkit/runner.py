"""Run Forge in the current project and retain only normalized results."""

import os
import re
import subprocess
from contextlib import nullcontext
from pathlib import Path
from tempfile import TemporaryDirectory

from .collection import collect, provenance, staging_directory
from .documents import DocumentError, canonical_json, read_json, validate
from .matrix import compare_runs, render_matrix
from .reporting import FORGE_STATUSES, build_report, forge_suites
from .summary import render_summary, summarize


def _seeds(values):
    seeds = []
    for value in values:
        if not re.fullmatch(r"0[xX][0-9a-fA-F]{1,64}", value):
            raise DocumentError("use a hexadecimal Forge seed with 0x and up to 64 digits")
        seed = hex(int(value, 16))
        if seed in seeds:
            raise DocumentError(f"duplicate Forge seed {seed}")
        seeds.append(seed)
    return seeds or ["default"]


def _execute(label, workspace, timeout, staging):
    command = ["forge", "test", "--json"]
    if label != "default":
        command.extend(["--fuzz-seed", label])
    # Forge replays saved failures before trying the new seed. Isolate both kinds of replay.
    env = dict(os.environ)
    env["INVARIANTKIT_EVIDENCE_DIR"] = str(staging) if staging else ""
    env["FOUNDRY_INVARIANT_FAILURE_PERSIST_DIR"] = str(workspace / label / "invariant")
    env["FOUNDRY_FUZZ_FAILURE_PERSIST_DIR"] = str(workspace / label / "fuzz")
    raw = workspace / "forge.json"
    try:
        with raw.open("wb") as stream:
            completed = subprocess.run(
                command,
                check=False,
                stdout=stream,
                stderr=subprocess.DEVNULL,
                stdin=subprocess.DEVNULL,
                timeout=timeout,
                env=env,
            )
    except FileNotFoundError as error:
        raise DocumentError("forge executable missing from PATH") from error
    except OverflowError as error:
        raise DocumentError("Forge timeout exceeds the platform limit") from error
    except subprocess.TimeoutExpired as error:
        raise DocumentError(f"Forge run {label} timed out after {timeout} seconds") from error

    try:
        data = read_json(raw)
        suites = forge_suites(data)
    except DocumentError as error:
        raise DocumentError(
            f"Forge run {label} exited {completed.returncode} with unusable results ({error}). "
            "Run forge test locally for diagnostics."
        ) from error

    failures = 0
    for suite in suites.values():
        for test in suite.values():
            status = test.get("status") if isinstance(test, dict) else None
            if not isinstance(status, str) or status not in FORGE_STATUSES:
                raise DocumentError(f"Forge run {label} has an invalid test status")
            failures += status == "Failure"
    return data, {"exit_code": completed.returncode, "failed_tests": failures}


def run_forge(catalog, seeds, *, policy=None, out_dir=None, timeout=None, inputs=(), plan=None):
    labels = _seeds(seeds)
    if timeout is not None and timeout <= 0:
        raise DocumentError("timeout must be positive")
    if policy is not None:
        validate("policy", policy)
    outputs = [Path(f"{label}.json") for label in labels]
    if plan:
        outputs += [Path("evidence") / name for name in outputs]
    if out_dir is not None:
        if plan and (out_dir / "evidence").is_symlink():
            raise DocumentError("evidence output directory must not be a symlink")
        protected = {path.resolve() for path in inputs if path is not None}
        for name in outputs:
            path = out_dir / name
            if path.resolve() in protected:
                raise DocumentError("output would replace an input document")
        out_dir.mkdir(parents=True, exist_ok=True)

    forge = {}
    companions = {}
    metadata = provenance(timeout) if plan else None
    with TemporaryDirectory(prefix="invariantkit-") as directory:
        workspace = Path(directory)

        if plan:
            (workspace / "evidence").mkdir()

        def reports():
            for label in labels:
                with staging_directory() if plan else nullcontext() as directory:
                    raw, forge[label] = _execute(label, workspace, timeout, directory)
                    report = build_report(catalog, raw)
                    del raw
                    if plan:
                        companions[label] = collect(plan, report, Path(directory), metadata, label)
                        if out_dir is not None:
                            (workspace / "evidence" / f"{label}.json").write_bytes(canonical_json(companions[label]))
                if out_dir is not None:
                    (workspace / f"{label}.json").write_bytes(canonical_json(report))
                yield label, report

        if len(labels) == 1:
            _, report = next(reports())
            result = summarize(report, policy=policy, plan=plan, evidence=companions.get(labels[0]))
        else:
            result = compare_runs(reports(), policy, plan=plan, companions=companions)
        # A filtered catalog must never turn a failing Forge invocation green.
        result["forge"] = forge
        if any(run["exit_code"] or run["failed_tests"] for run in forge.values()):
            result["ok"] = False

        if out_dir is not None:
            # Only publish after every input validated. Replace each file on its own filesystem.
            with TemporaryDirectory(dir=out_dir) as staging:
                if plan:
                    (out_dir / "evidence").mkdir(exist_ok=True)
                for name in outputs:
                    pending = Path(staging) / name.name
                    pending.write_bytes((workspace / name).read_bytes())
                    pending.replace(out_dir / name)
        return result


def render_run(result, *, markdown=False):
    render = render_matrix if "runs" in result else render_summary
    text = render(result, markdown=markdown)
    for label, run in result["forge"].items():
        if run["exit_code"] or run["failed_tests"]:
            text += (
                f"\nForge {label} exited {run['exit_code']}. Failed tests in the full suite = {run['failed_tests']}.\n"
            )
    return text
