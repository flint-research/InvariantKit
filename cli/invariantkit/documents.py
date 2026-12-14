import json
import math
from functools import cache
from importlib.resources import files
from pathlib import Path

from jsonschema import Draft202012Validator
from referencing import Registry, Resource

MAX_INPUT_BYTES = 64 * 1024 * 1024


class DocumentError(ValueError):
    pass


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise DocumentError("duplicate JSON object key")
        result[key] = value
    return result


def _finite_float(value):
    number = float(value)
    if not math.isfinite(number):
        raise DocumentError("JSON numbers must be finite")
    return number


def _reject_constant(_value):
    raise DocumentError("JSON numbers must be finite")


def read_json(path: Path):
    if not path.is_file():
        raise DocumentError("expected a readable JSON file")
    with path.open("rb") as source:
        data = source.read(MAX_INPUT_BYTES + 1)
    if len(data) > MAX_INPUT_BYTES:
        raise DocumentError("JSON input exceeds 64 MiB")

    return decode_json(data)


def decode_json(data):
    try:
        return json.loads(
            data, object_pairs_hook=_unique_object, parse_float=_finite_float, parse_constant=_reject_constant
        )
    except json.JSONDecodeError as error:
        raise DocumentError(f"invalid JSON at line {error.lineno}, column {error.colno}") from error
    except DocumentError:
        raise
    except (ValueError, RecursionError) as error:
        raise DocumentError("JSON encoding or nesting is unsupported") from error


def _resource(folder: str, filename: str):
    resource = files("invariantkit").joinpath(folder).joinpath(filename)
    return json.loads(resource.read_text(encoding="utf-8"))


@cache
def _validator(kind: str):
    schema = _resource("schemas", f"{kind}.schema.json")
    Draft202012Validator.check_schema(schema)
    # Resolve shared target definitions from the wheel, never from a network location.
    registry = Registry()
    if kind in {"inventory", "campaign"}:
        mapping = _resource("schemas", "mapping.schema.json")
        registry = registry.with_resource(mapping["$id"], Resource.from_contents(mapping))
    return Draft202012Validator(schema, registry=registry)


def _validate_result(row) -> None:
    # The schema checks shapes. A saved report also needs internally consistent evidence.
    status, reason = row["status"], row["reason"]
    binding = row.get("test")
    forge_status = row.get("forge_status")
    metrics = row.get("metrics")
    if (binding is None) != (reason == "missing_binding"):
        raise DocumentError("inconsistent result binding")
    if status in {"not_attempted", "error"}:
        expected = {"test_skipped": {"Skipped"}, "invalid_test_result": {None, "Success", "Failure"}}
        if metrics is not None or forge_status not in expected.get(reason, {None}):
            raise DocumentError("unexpected execution evidence")
        return
    if status == "inconclusive":
        expected_status = "Failure" if reason == "coverage_gate_failed" else "Success"
        if forge_status != expected_status:
            raise DocumentError("inconsistent coverage outcome")
    if binding["kind"] == "unit":
        if metrics is not None or reason in {"empty_campaign", "all_calls_reverted", "required_calls_not_met"}:
            raise DocumentError("unexpected unit test metrics or outcome")
        return

    invariant = binding["kind"] == "invariant"
    if invariant and not {"calls", "reverts"} <= metrics.keys():
        raise DocumentError("missing invariant counters")
    if not invariant and metrics.keys() != {"runs"}:
        raise DocumentError("unexpected fuzz counters")
    if any(type(metrics[key]) is not int for key in metrics if key != "selectors"):
        raise DocumentError("invalid result counter")
    if invariant and metrics["reverts"] > metrics["calls"]:
        raise DocumentError("more reverts than calls")

    selectors = metrics.get("selectors", [])
    if len({s["name"] for s in selectors}) != len(selectors):
        raise DocumentError("duplicate selector names")
    for selector in selectors:
        if not selector["name"].isprintable() or any(
            type(selector[key]) is not int for key in ("calls", "reverts", "discards")
        ):
            raise DocumentError("invalid selector metric")
        if selector["reverts"] + selector["discards"] > selector["calls"]:
            raise DocumentError("inconsistent selector counters")

    if forge_status == "Success":
        empty = metrics["runs"] == 0 or metrics.get("calls") == 0
        reverted = invariant and not empty and metrics["calls"] == metrics["reverts"]
        if empty != (reason == "empty_campaign") or reverted != (reason == "all_calls_reverted"):
            raise DocumentError("result does not match campaign counters")
        if reason == "required_calls_not_met" and "selectors" not in metrics:
            raise DocumentError("missing selector evidence")
        if reason == "missing_selector_metrics" and "selectors" in metrics:
            raise DocumentError("unexpected selector evidence")


def validate_schema(kind: str, data) -> None:
    error = next(_validator(kind).iter_errors(data), None)
    if error is not None:
        path = ascii(list(error.absolute_path))[:160]
        raise DocumentError(f"invalid {kind} at {path} ({error.validator})")


def validate(kind: str, data) -> None:
    if kind == "campaign":
        from .scaffold import campaign_documents

        campaign_documents(data)
        return

    validate_schema(kind, data)
    if kind in {"plan", "evidence"}:
        from .evidence import validate_evidence, validate_plan

        if kind == "plan":
            validate_plan(data)
        else:
            validate_evidence(data)
        return

    if kind in {"inventory", "mapping"}:
        from .inventory import validate_inventory, validate_mapping

        if kind == "inventory":
            validate_inventory(data)
        else:
            validate_mapping(data)
        return

    if kind == "policy":
        groups = [data.get("invariant", {}), data.get("fuzz", {}), *data.get("required_properties", {}).values()]
        for group in groups:
            if any(type(value) is not int or not name.isprintable() for name, value in group.items()):
                raise DocumentError("policy requires printable names and integer limits")
        return

    entries = data["definitions" if kind == "definition" else "results"]
    ids = {entry["id"] for entry in entries}
    if len(ids) != len(entries):
        raise DocumentError(f"duplicate {kind} IDs")
    if kind == "result":
        for entry in entries:
            _validate_result(entry)


def load_catalog(path: Path | None = None):
    data = _resource("data", "catalog.json") if path is None else read_json(path)
    validate("definition", data)
    return data


def canonical_json(data) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, allow_nan=False) + "\n").encode("utf-8")
