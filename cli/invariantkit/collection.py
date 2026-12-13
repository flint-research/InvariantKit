"""Opt-in Forge transport. Only the trusted project runner uses this module."""

import os
import re
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

from . import __version__
from .documents import MAX_INPUT_BYTES, DocumentError, decode_json
from .evidence import COUNTERS, OUTCOMES, binding_hash, digest


def _probe(*args, timeout):
    try:
        return subprocess.run(
            ["forge", *args],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
            timeout=timeout,
        ).stdout
    except (OSError, OverflowError, subprocess.SubprocessError) as error:
        raise DocumentError("could not read Forge version or effective configuration") from error


def provenance(timeout):
    version = re.match(rb"forge ([a-zA-Z0-9._+-]+) \(([0-9a-f]+) ", _probe("-V", timeout=timeout))
    if not version:
        raise DocumentError("unrecognized Forge version")
    config = decode_json(_probe("config", "--json", timeout=timeout))
    if (
        not isinstance(config, dict)
        or not isinstance(config.get("invariant"), dict)
        or not isinstance(config.get("fuzz"), dict)
    ):
        raise DocumentError("missing Forge configuration")
    settings = config["invariant"]
    if not {"runs", "depth", "fail_on_revert"} <= settings.keys():
        raise DocumentError("incomplete invariant profile")
    profile = {k: settings[k] for k in ("runs", "depth", "fail_on_revert")}
    profile["name"] = os.environ.get("FOUNDRY_PROFILE", "default")
    profile["invariant_sha256"] = digest({k: v for k, v in settings.items() if k != "failure_persist_dir"})
    seed = config["fuzz"].get("seed")
    compiler = config.get("solc")
    return {
        "profile": profile,
        "forge_version": (version[1] + b"+" + version[2]).decode("ascii"),
        "solc_version": compiler if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", str(compiler)) else None,
        "invariantkit_version": __version__,
        "seed": hex(int(seed, 16)) if re.fullmatch(r"0x[0-9a-fA-F]{1,64}", str(seed)) else None,
    }


def staging_directory():
    root = Path("cache/invariantkit")
    if root.resolve() != Path.cwd() / root:
        raise DocumentError("evidence staging directory must be local to the project")
    root.mkdir(exist_ok=True, parents=True)
    return TemporaryDirectory(dir=root.resolve())


def _measure(path, runs):
    # Forge 1.5.1 replays the final sequence for traces. Accept only an exact terminal
    # replay, then independently reconcile the retained records with selector returns.
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_INPUT_BYTES:
        raise DocumentError("invalid transition stream")
    totals = dict.fromkeys(COUNTERS, 0)
    build = gate = minimum = previous = None
    with path.open("rb") as stream:
        for index in range(runs):
            line = stream.readline(256)
            if not re.fullmatch(rb"0x[0-9a-f]{64} [123](?: [0-9]{1,20}){5}\n", line):
                raise DocumentError("malformed or incomplete transition stream")
            fingerprint, code, *numbers = line.split()
            if index and (fingerprint != build or code != gate):
                raise DocumentError("inconsistent transition build or gate")
            build, gate = fingerprint, code
            counts = dict(zip(COUNTERS, map(int, numbers)))
            value = counts[OUTCOMES[int(gate) - 1]]
            if value == 0 or sum(counts[k] for k in OUTCOMES) > counts["attempts"]:
                raise DocumentError("impossible sequence outcome")
            for key, count in counts.items():
                totals[key] += count
            minimum = min(value, minimum) if index else value
            previous = line
        if not runs or stream.readline(256) != previous or stream.read(1):
            raise DocumentError("missing or unexpected terminal Forge replay")
    return {
        "build_sha256": build[2:].decode("ascii"),
        "gate": OUTCOMES[int(gate) - 1],
        "sequences": runs,
        "minimum_per_sequence": minimum,
        **totals,
    }


def collect(plan, report, directory, metadata, label):
    measurements = {}
    rows = {item["id"]: item for item in report["results"]}
    for name, spec in plan.requirements.items():
        row = rows[spec["property"]]
        key = binding_hash(spec)
        path = directory / ("0x" + key)
        if row["status"] == "pass" and path.exists():
            measurements[name] = {"binding_sha256": key, **_measure(path, row["metrics"]["runs"])}
    return {
        "schema_version": "1.0",
        "report_sha256": digest(report),
        **plan.digests,
        **metadata,
        "seed": metadata["seed"] if label == "default" else label,
        "measurements": measurements,
    }
