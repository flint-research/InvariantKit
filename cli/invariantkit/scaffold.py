"""Generate Foundry bindings from one local review. Never import or execute the project."""

import difflib
import hashlib
from copy import deepcopy
from pathlib import Path
from tempfile import TemporaryDirectory

from .artifacts import selector
from .documents import MAX_INPUT_BYTES, DocumentError, canonical_json, read_json, validate, validate_schema
from .evidence import TransitionPlan
from .inventory import _identity, inventory_from_reviews

_OUTCOME = {"changed": "Changed", "denied": "Denied", "no_op": "NoOp"}
_STUB = "UnimplementedAdapter"


def campaign_documents(data):
    """Validate and translate a campaign into the existing 1.0 document formats."""
    validate_schema("campaign", data)
    if type(data["closeout_steps"]) is not int:
        raise DocumentError("closeout_steps must be an integer")
    name = data["name"]
    if name == "Custom":
        raise DocumentError("CustomAdapter is reserved by the Foundry base class")
    bindings = deepcopy(data.get("bindings", {}))
    if any("action" in item for item in bindings.values()):
        raise DocumentError("declare randomized actions in actions, not bindings")
    mapping = {key: data[key] for key in ("schema_version", "target", "assumptions")}
    mapping["bindings"] = bindings
    plan = {"schema_version": "1.0", "requirements": []}
    source = f"test/{name}Generated.t.sol"
    calls = {}
    selectors = set()
    for method, action in sorted(data["actions"].items()):
        signature = selector(f"{method}(uint256)")
        if signature in selectors:
            raise DocumentError("duplicate handler selector")
        selectors.add(signature)
        ref = f"{name}Handler.{method}"
        bindings.setdefault(action["operation"], {}).setdefault("action", []).append(ref)
        calls[f"{source}:{ref}"] = 1
        plan["requirements"].append(
            {
                "min_per_sequence": 1,
                "min_per_seed": 1,
                **action,
                "property": data["property"],
                "target": _identity(mapping),
                "action": ref,
            }
        )
    catalog = {
        "schema_version": "1.0",
        "definitions": [
            {
                "id": data["property"],
                "name": name,
                "category": "protocol",
                "adapter": "custom",
                "targets": [{"ref": _identity(mapping)}],
                "assumptions": data["assumptions"],
                "parameters": {"closeout_steps": data["closeout_steps"]},
                "assertion": {"kind": "custom_state_and_closeout"},
                "actions": sorted(data["actions"]),
                "forge": {
                    "suite": f"{source}:{name}InvariantTest",
                    "test": "invariant_customState()",
                    "kind": "invariant",
                    "coverage": {"required_calls": calls, "custom_errors": ["MissingTransition"]},
                },
            }
        ],
    }
    validate("mapping", mapping)
    validate("plan", plan)
    validate("definition", catalog)
    return mapping, plan, catalog


def _literal(text):
    # Quoted values are data, never Solidity expressions. Preserve their UTF-8 bytes.
    return '"' + "".join(chr(b) if 32 <= b < 127 and b not in (34, 92) else f"\\x{b:02x}" for b in text.encode()) + '"'


def _adapter(name, actions):
    hooks = "".join(
        f"""
    function _{method}(uint256 seed) internal returns (address, E.Outcome) {{
        revert {_STUB}();
    }}
"""
        for method in actions
    )
    return f"""// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {{CustomAdapter}} from "invariantkit-foundry/CustomCampaign.sol";
import {{TransitionEvidence as E}} from "invariantkit-foundry/TransitionEvidence.sol";

// Project-owned. Deploy the target, model its state and replace every stub.
abstract contract {name}Adapter is CustomAdapter {{
    error {_STUB}();

    constructor() CustomAdapter(address(0)) {{}}

    function checkState() public view override {{
        revert {_STUB}();
    }}

    function remaining() public view override returns (uint256) {{
        revert {_STUB}();
    }}

    function _closeOne() internal override {{
        revert {_STUB}();
    }}
{hooks}}}
"""


def _suite(name, plan, steps):
    functions = []
    registrations = []
    for spec in plan["requirements"]:
        method = spec["action"].split(".")[1]
        functions.append(f"""    function {method}(uint256 seed) external {{
        _exercise(_{method}, seed);
    }}""")
        fields = [_literal(spec[k]) for k in ("action", "operation", "role", "precondition", "postcondition")]
        fields.append("E.Outcome." + _OUTCOME[spec["outcome"]])
        args = ",\n                ".join(fields)
        registrations.append(f"""        _register(
            {name}Handler.{method}.selector,
            E.Check(
                {args}
            )
        );""")
    first = plan["requirements"][0]
    body = "\n\n".join(functions)
    checks = "\n".join(registrations)
    return f"""// SPDX-License-Identifier: MIT
// Generated by invariantkit scaffold. Edit the campaign or {name}Adapter.sol.
pragma solidity ^0.8.20;

import {{{name}Adapter}} from "./{name}Adapter.sol";
import {{CustomCampaign}} from "invariantkit-foundry/CustomCampaign.sol";
import {{TransitionEvidence as E}} from "invariantkit-foundry/TransitionEvidence.sol";

// forgefmt: disable-start
contract {name}Handler is {name}Adapter {{
{body}
}}

contract {name}InvariantTest is CustomCampaign {{
    function setUp() public {{
{checks}
        _startCustomCampaign(
            new {name}Handler(),
            {_literal(first["property"])},
            {_literal(first["target"])},
            {steps}
        );
    }}
}}
// forgefmt: disable-end
"""


def generate(data, artifacts):
    mapping, plan, catalog = campaign_documents(data)
    inventory = inventory_from_reviews([artifacts], [mapping])
    if inventory["issues"]:
        issue = inventory["issues"][0]
        raise DocumentError(f"review the target before generating: {issue['kind']} {issue['name']!r}")
    TransitionPlan(plan, catalog, inventory)
    name = data["name"]
    docs = {"mapping": mapping, "transitions": plan, "catalog": catalog, "inventory": inventory}
    outputs = {Path("generated", name, key + ".json"): canonical_json(doc) for key, doc in docs.items()}
    outputs[Path("test", name + "Generated.t.sol")] = _suite(name, plan, data["closeout_steps"]).encode()
    return outputs


def _existing(path):
    if any(p.is_symlink() for p in (path, *path.parents)):
        raise DocumentError("refusing a symlink in the scaffold output")
    if not path.exists():
        return None
    if not path.is_file() or path.stat().st_size > MAX_INPUT_BYTES:
        raise DocumentError(f"invalid scaffold destination {path}")
    return path.read_bytes()


def scaffold_project(campaign, artifacts, *, write=False, check=False, accept=None):
    if accept is not None and not write:
        raise DocumentError("--accept requires --write")
    data = read_json(campaign)
    outputs = generate(data, artifacts)
    name = data["name"]
    adapter = Path("test", name + "Adapter.sol")
    existing = _existing(adapter)
    if existing is None:
        outputs[adapter] = _adapter(name, sorted(data["actions"])).encode()
    unfinished = existing is None or _STUB.encode() in existing
    changes = {}
    review = hashlib.sha256()
    for path, content in sorted(outputs.items()):
        old = _existing(path)
        if path.resolve() in (campaign.resolve(), artifacts.resolve()):
            raise DocumentError("scaffold output would replace an input")
        if old == content:
            continue
        changes[path] = (old, content)
        review.update(path.as_posix().encode() + b"\0")
        review.update(b"-" if old is None else hashlib.sha256(old).digest())
        review.update(hashlib.sha256(content).digest())
    if not changes:
        if unfinished:
            print(f"Complete the adapter in {adapter} before running the campaign.")
        else:
            print("Generated files are current.")
        return int(check and unfinished)

    digest = review.hexdigest()
    replacements = any(old is not None for old, _ in changes.values())
    if not write or ((replacements or accept is not None) and accept != digest):
        for path, (old, content) in changes.items():
            before = (old or b"").decode("utf-8", errors="replace").splitlines()
            after = content.decode("utf-8").splitlines()
            for line in difflib.unified_diff(
                before, after, fromfile=str(path) if old is not None else "/dev/null", tofile=str(path), lineterm=""
            ):
                print("".join(c if c.isprintable() else "?" for c in line))
        print(f"Apply this preview with --write --accept {digest}")
        return int(write or check)

    # Finish validation and stage all bytes before touching existing managed files.
    with TemporaryDirectory(dir=".") as scratch:
        for path, (_, content) in changes.items():
            staged = Path(scratch) / path
            staged.parent.mkdir(parents=True, exist_ok=True)
            staged.write_bytes(content)
        for path, (old, _) in changes.items():
            if _existing(path) != old:
                raise DocumentError("scaffold destination changed during review")
            path.parent.mkdir(parents=True, exist_ok=True)
        for path, (old, _) in changes.items():
            staged = Path(scratch) / path
            if old is None:
                path.hardlink_to(staged)
            else:
                staged.replace(path)
            print(f"Wrote {path}")
    if unfinished:
        print(f"Complete the adapter in {adapter} before running the campaign.")
    return 0
