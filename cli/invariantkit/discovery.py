"""Create an editable catalog from the bindings in saved Forge results."""

import hashlib
import re

from .documents import DocumentError, validate
from .reporting import FORGE_KINDS, FORGE_STATUSES, forge_metrics, iter_suites


def _identifier(contract: str, function: str, suite: str, test: str) -> str:
    # Each ID depends only on its own binding, even for overloads or duplicate contract names.
    slug = re.sub("[^a-z0-9]+", "-", f"{contract}-{function}".lower())[:100].strip("-")
    digest = hashlib.sha256(f"{suite}\0{test}".encode()).hexdigest()[:12]
    return f"forge.{slug or 'test'}.{digest}"


def _definition(suite, test, kind, metrics, include_selectors):
    if not suite.isprintable() or not test.isprintable():
        raise DocumentError("expected printable Forge suite and test names")
    contract = suite.rsplit(":", 1)[-1]
    function = test.partition("(")[0]
    binding = {"suite": suite, "test": test, "kind": kind}
    if include_selectors and kind == "invariant" and metrics.get("selectors"):
        selectors = metrics["selectors"]
        if len(selectors) > 64:
            raise DocumentError("more than 64 selectors in a campaign, use --no-selectors and set coverage manually")
        binding["coverage"] = {"required_calls": {entry["name"]: 1 for entry in selectors}}

    return {
        "id": _identifier(contract, function, suite, test),
        "name": f"{contract}.{function}"[:160],
        "category": "protocol",
        "adapter": "forge",
        "assertion": {"kind": f"forge_{kind}"},
        "targets": [{"ref": contract[:160]}],
        "assumptions": [],
        "forge": binding,
    }


def discover(forge_result, kinds=(), *, include_selectors=True):
    return discover_runs([forge_result], kinds, include_selectors=include_selectors)


def discover_runs(runs, kinds=(), *, include_selectors=True):
    selected = set(kinds) or {"invariant"}
    definitions = []
    for suite, results in iter_suites(runs):
        for test, record in results.items():
            status = record.get("status") if isinstance(record, dict) else None
            if not isinstance(status, str) or status not in FORGE_STATUSES:
                raise DocumentError("invalid test status during discovery")
            if test == "setUp()":
                if status != "Success":
                    raise DocumentError("suite setup did not succeed, fix setup before generating a catalog")
                continue
            actual = record.get("kind")
            if not isinstance(actual, dict) or len(actual) != 1:
                raise DocumentError("expected a single Forge test kind")
            kind = next((name for name, tag in FORGE_KINDS.items() if tag in actual), None)
            if kind is None:
                raise DocumentError("unsupported Forge test kind during discovery")
            if kind in selected:
                if len(definitions) >= 1024:
                    raise DocumentError("more than 1024 matching tests, narrow the Forge run or use --kind")
                metrics = forge_metrics(kind, actual)
                definitions.append(_definition(suite, test, kind, metrics, include_selectors))

    if not definitions:
        raise DocumentError("no matching tests in Forge output, select test kinds with --kind")
    catalog = {"schema_version": "1.0", "definitions": sorted(definitions, key=lambda item: item["id"])}
    validate("definition", catalog)
    return catalog
