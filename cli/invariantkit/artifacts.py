"""Read local Solidity build outputs. No source resolution or project execution."""

import re
from pathlib import PurePosixPath, PureWindowsPath

from Cryptodome.Hash import keccak

from .documents import DocumentError, decode_json, read_json

_IDENTIFIER = re.compile(r"[a-zA-Z_$][a-zA-Z0-9_$]*")
_ARRAY = r"(?:\[(?:[1-9][0-9]*)?\])*"
_TYPE = re.compile(r"([a-z0-9]+)(" + _ARRAY + r")")
_ALIASES = {"uint": "uint256", "int": "int256", "fixed": "fixed128x18", "ufixed": "ufixed128x18", "byte": "bytes1"}
_SCALARS = {"address", "bool", "string", "bytes", "function"}
_SCALARS.update(f"bytes{size}" for size in range(1, 33))
_SCALARS.update(f"{prefix}{size}" for prefix in ("int", "uint") for size in range(8, 257, 8))
_FIXED = re.compile(r"u?fixed([0-9]{1,3})x([0-9]{1,2})")


def _identifier(name):
    if not isinstance(name, str) or not _IDENTIFIER.fullmatch(name):
        raise DocumentError("invalid Solidity identifier")
    return name


def project_source(value):
    if not isinstance(value, str) or not value.isprintable() or not value.strip() or PureWindowsPath(value).anchor:
        raise DocumentError("expected a project-relative source path")
    path = PurePosixPath(value.replace("\\", "/"))
    if not path.parts or ".." in path.parts or ":" in str(path):
        raise DocumentError("expected a project-relative source path")
    return str(path)


def _array(value):
    if not isinstance(value, list) or not all(isinstance(item, dict) for item in value):
        raise DocumentError("expected an array of ABI entries")
    return value


def _type(param, depth=0):
    raw = param.get("type")
    match = _TYPE.fullmatch(raw) if isinstance(raw, str) and len(raw) <= 1024 else None
    if not match or depth > 32:
        raise DocumentError("invalid or deeply nested ABI type")
    base, suffix = match.groups()
    if base == "tuple":
        parts = _array(param.get("components"))
        return "(" + ",".join(_type(child, depth + 1) for child in parts) + ")" + suffix
    if "components" in param:
        raise DocumentError("unexpected components on a scalar ABI type")
    base = _ALIASES.get(base, base)
    if base not in _SCALARS:
        fixed = _FIXED.fullmatch(base)
        if not fixed or "uint" + fixed[1] not in _SCALARS or not 1 <= int(fixed[2]) <= 80:
            raise DocumentError("unsupported ABI type")
    return base + suffix


def selector(signature):
    return "0x" + keccak.new(digest_bits=256, data=signature.encode("ascii")).hexdigest()[:8]


def _flag(item, field):
    value = item.get(field, False)
    if not isinstance(value, bool):
        raise DocumentError("expected boolean ABI flag")
    return value


def _operation(item, kind, signature):
    mutability = item.get("stateMutability")
    if mutability is None:
        mutability = "view" if _flag(item, "constant") else "payable" if _flag(item, "payable") else "nonpayable"
    if mutability not in ("pure", "view", "payable", "nonpayable"):
        raise DocumentError("invalid state mutability")
    if kind != "function" and mutability in ("pure", "view"):
        raise DocumentError("invalid mutability on a special entry point")
    if kind == "receive" and mutability != "payable":
        raise DocumentError("receive must be payable")
    return {
        "type": kind,
        "mutability": mutability,
        "selector": selector(signature) if kind == "function" else None,
        "outputs": [_type(arg) for arg in _array(item.get("outputs", []))],
    }


def parse_abi(abi):
    operations, events, errors = {}, {}, {}
    special = set()
    for item in _array(abi):
        kind = item.get("type")
        if kind in ("constructor", "receive", "fallback"):
            if kind in special:
                raise DocumentError("duplicate special entry point")
            special.add(kind)
            name = kind
        elif kind in ("function", "event", "error"):
            name = _identifier(item.get("name"))
        else:
            raise DocumentError("unknown ABI entry kind")
        inputs = _array(item.get("inputs", []))
        if kind in ("receive", "fallback") and inputs:
            raise DocumentError("unexpected inputs on receive or fallback")
        signature = name + "(" + ",".join(_type(arg) for arg in inputs) + ")"
        if len(signature) > 4096:
            raise DocumentError("ABI signature exceeds 4096 characters")
        if kind == "event":
            group = events
            value = {"anonymous": _flag(item, "anonymous"), "indexed": [_flag(arg, "indexed") for arg in inputs]}
        elif kind == "error":
            group = errors
            value = selector(signature)
        else:
            group = operations
            value = _operation(item, kind, signature)
        # Repeated identical error declarations appear in some compiler outputs.
        if signature in group and (group[signature] != value or kind == "function"):
            raise DocumentError(f"duplicate or conflicting ABI entry {signature}")
        group[signature] = value
    return {"operations": operations, "events": events, "errors": errors}


def _identity(data, path):
    source, name = data.get("sourceName"), data.get("contractName")
    metadata = data.get("metadata", data.get("rawMetadata", {}))
    if isinstance(metadata, str):
        metadata = decode_json(metadata)
    if not isinstance(metadata, dict) or not isinstance(metadata.get("settings", {}), dict):
        raise DocumentError("invalid compiler metadata")
    targets = metadata.get("settings", {}).get("compilationTarget", {})
    if not isinstance(targets, dict) or len(targets) > 1:
        raise DocumentError("expected one compilation target per artifact")
    if targets:
        target_source, target_name = next(iter(targets.items()))
        if source not in (None, target_source) or name not in (None, target_name):
            raise DocumentError("conflicting artifact identities")
        source, name = target_source, target_name
    # A standalone ABI has no Solidity path. Its filename supplies a stable local identity.
    if name is None:
        name = re.sub(r"[^a-zA-Z0-9_$]", "_", path.stem.removesuffix(".abi"))
        if not name or name[0].isdigit():
            name = "_" + name
    return (path.as_posix() if source is None else source), name


def _contracts(data, path):
    if isinstance(data, list):
        data = {"abi": data}
    if not isinstance(data, dict):
        return
    if "abi" in data:
        yield (*_identity(data, path), data)
    elif "contracts" in data and isinstance(data["contracts"], dict):
        # Standard JSON compiler output uses a nested source -> contract -> artifact map.
        for source, contracts in data["contracts"].items():
            if not isinstance(contracts, dict):
                raise DocumentError("invalid compiler contract group")
            for name, artifact in contracts.items():
                if not isinstance(artifact, dict) or "abi" not in artifact:
                    raise DocumentError("missing ABI in compiler output")
                sources = data.get("sources", {})
                if not isinstance(sources, dict) or not isinstance(sources.get(source, {}), dict):
                    raise DocumentError("invalid compiler sources")
                yield source, name, {"ast": sources.get(source, {}).get("ast"), **artifact}


def _kind(data, name):
    ast = data.get("ast", {})
    if isinstance(ast, dict) and isinstance(ast.get("nodes"), list):
        for node in ast["nodes"]:
            if isinstance(node, dict) and node.get("nodeType") == "ContractDefinition" and node.get("name") == name:
                if node.get("abstract") and node.get("contractKind") == "contract":
                    return "abstract"
                if node.get("contractKind") in ("contract", "library", "interface"):
                    return node["contractKind"]
    if data.get("contractKind") in ("contract", "library", "interface", "abstract"):
        return data["contractKind"]
    code = data.get("bytecode")
    if isinstance(code, dict):
        code = code.get("object")
    if code is None:
        return "abi_only"
    if not isinstance(code, str):
        raise DocumentError("invalid artifact bytecode")
    # Empty bytecode alone cannot distinguish an interface from an abstract contract.
    return "non_deployable" if code in ("", "0x") else "deployable"


def _origin(source):
    parts = PurePosixPath(source).parts
    if parts[0] in ("node_modules", "dependencies", "lib"):
        return "dependency"
    if parts[0] in ("test", "tests", "script", "scripts", "foundry") or source.endswith((".t.sol", ".s.sol")):
        return "test_or_script"
    if "generated" in parts or parts[0] in ("out", "artifacts"):
        return "generated"
    return "project"


def _links(data):
    links = set()
    for entry in (
        data,
        data.get("bytecode"),
        data.get("deployedBytecode"),
        {"linkReferences": data.get("deployedLinkReferences", {})},
    ):
        if not isinstance(entry, dict):
            continue
        refs = entry.get("linkReferences", {})
        if not isinstance(refs, dict):
            raise DocumentError("invalid library link references")
        for source, names in refs.items():
            if not isinstance(names, dict):
                raise DocumentError("invalid library link references")
            for name in names:
                links.add(f"{project_source(source)}:{_identifier(name)}")
    return sorted(links)


def read_artifacts(paths, selected):
    """Select exact source:contract pairs before parsing their ABI or link tables."""
    artifacts = {}
    for arg in paths:
        directory = arg.is_dir()
        if not directory and not arg.is_file():
            raise DocumentError("expected a local artifact file or directory")
        for path in sorted(arg.rglob("*.json")) if directory else [arg]:
            if directory and (
                path.is_symlink()
                or not path.is_file()
                or path.name.endswith(".dbg.json")
                or path.relative_to(arg).parts[0] in ("reports", "build-info")
            ):
                continue
            data = read_json(path)
            found = False
            identity_path = path.relative_to(arg) if directory else PurePosixPath(path.name)
            for source, name, artifact in _contracts(data, identity_path):
                found = True
                # Forge may include imports outside the project. Never resolve or expose host paths.
                if (
                    directory
                    and isinstance(source, str)
                    and (PureWindowsPath(source).anchor or ".." in PureWindowsPath(source).parts)
                ):
                    continue
                source = project_source(source)
                key = f"{source}:{_identifier(name)}"
                if selected and key not in selected:
                    continue
                evm = artifact.get("evm", {})
                if not isinstance(evm, dict):
                    raise DocumentError("invalid EVM compiler output")
                details = {**evm, **artifact}
                kind, origin = _kind(details, name), _origin(source)
                if (
                    directory
                    and not selected
                    and (origin != "project" or kind in ("interface", "library", "abstract", "non_deployable"))
                ):
                    continue
                if key in artifacts:
                    raise DocumentError(f"duplicate artifact {key}")
                artifacts[key] = {
                    "kind": kind,
                    "origin": origin,
                    "unresolved_links": _links(details),
                    **parse_abi(details["abi"]),
                }
            if not directory and not found:
                raise DocumentError("expected a compiler artifact or ABI array")
    missing = selected - artifacts.keys()
    if missing:
        raise DocumentError(f"target not found: {min(missing)!r}")
    if not artifacts:
        raise DocumentError("no matching artifacts, supply explicit files or --target SOURCE:CONTRACT")
    return artifacts
