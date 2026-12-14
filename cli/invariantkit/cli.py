import argparse
import sys
from pathlib import Path

from . import __version__
from .discovery import discover_runs
from .documents import DocumentError, canonical_json, load_catalog, read_json, validate
from .evidence import TransitionPlan
from .junit import render_junit
from .matrix import compare_runs, read_runs, render_matrix
from .reporting import FORGE_KINDS, build_report_from_runs
from .runner import render_run, run_forge
from .summary import render_summary, summarize


def _companion(path):
    if path is None:
        return None
    data = read_json(path)
    validate("evidence", data)
    return data


def _companions(entries):
    data = {}
    for label, doc in read_runs(entries):
        if label in data:
            raise DocumentError("duplicate evidence label")
        validate("evidence", doc)
        data[label] = doc
    return data


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="invariantkit")
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    commands = parser.add_subparsers(dest="command", required=True)
    mapping = commands.add_parser("map", help="Map local Solidity artifacts to reviewed actions without running Forge")
    mapping.add_argument(
        "artifacts", type=Path, nargs="*", default=[Path("out")], help="JSON files or directories (default: out)"
    )
    mapping.add_argument(
        "--target",
        action="append",
        default=[],
        metavar="SOURCE:CONTRACT",
        help="Select an exact target. Repeat to combine.",
    )
    mapping.add_argument(
        "--mapping",
        action="append",
        default=[],
        type=Path,
        help="Reviewed file or directory of mappings. Repeat to combine.",
    )
    mapping.add_argument("--baseline", type=Path, help="Compare against a saved JSON inventory")
    mapping.add_argument(
        "--strict",
        action="store_true",
        help="Fail for unreviewed writes, stale bindings, unresolved links or baseline changes",
    )
    mapping.add_argument("--format", choices=("text", "markdown", "json"), default="text")

    scaffold = commands.add_parser("scaffold", help="Preview or generate a project-owned Foundry campaign offline")
    scaffold.add_argument("campaign", type=Path)
    scaffold.add_argument("--artifacts", type=Path, default=Path("out"), help="Compiled local ABI file or directory")
    mode = scaffold.add_mutually_exclusive_group()
    mode.add_argument("--write", action="store_true", help="Create missing files in the current project")
    mode.add_argument("--check", action="store_true", help="Fail for stale generated files or unfinished stubs")
    scaffold.add_argument("--accept", metavar="DIGEST", help="With --write, apply the exact previewed replacements")

    init = commands.add_parser("init", help="Generate an editable property catalog from saved Forge JSON")
    init.add_argument("forge_json", type=Path, nargs="+", help="One Forge JSON file or several disjoint shards")
    init.add_argument(
        "--kind",
        choices=tuple(FORGE_KINDS),
        action="append",
        default=[],
        help="Include this test kind. Repeat to combine kinds. Defaults to invariant.",
    )
    init.add_argument("--no-selectors", action="store_true", help="Omit per-selector call requirements")

    listing = commands.add_parser("list", help="Print the property catalog as JSON")
    listing.add_argument("--definitions", type=Path)

    validation = commands.add_parser("validate", help="Validate an InvariantKit JSON document")
    validation.add_argument(
        "kind", choices=("definition", "result", "policy", "mapping", "inventory", "plan", "evidence", "campaign")
    )
    validation.add_argument("file", type=Path)

    reporting = commands.add_parser("report", help="Convert saved Forge JSON results to a single report")
    reporting.add_argument("forge_json", type=Path, nargs="+", help="One Forge JSON file or several disjoint shards")
    reporting.add_argument("--definitions", type=Path)
    reporting.add_argument("--id", action="append", default=[], help="Select a property ID. Repeat to select more.")

    summary = commands.add_parser("summary", help="Review a saved report and check for coverage regressions")
    summary.add_argument("report", type=Path)
    summary.add_argument("--baseline", type=Path, help="Compare against a previous InvariantKit report")
    summary.add_argument("--evidence", type=Path, help="Transition evidence paired with the current report")
    summary.add_argument("--baseline-evidence", type=Path, help="Transition evidence paired with --baseline")
    matrix = commands.add_parser("matrix", help="Compare repeated runs of the same properties")
    matrix.add_argument(
        "runs", metavar="LABEL=FILE", nargs="+", help="A unique label and a normalized report for each run"
    )
    matrix.add_argument("--evidence", action="append", default=[], metavar="LABEL=FILE", help="Repeat per run")
    run = commands.add_parser("run", help="Run Forge in the current trusted project and check the results")
    run.add_argument("--seed", action="append", default=[], help="Hexadecimal Forge seed. Repeat to compare runs.")
    run.add_argument("--out-dir", type=Path, help="Write normalized reports named by seed to this directory")
    run.add_argument("--timeout", type=int, help="Seconds per Forge invocation")
    for command in (summary, matrix, run):
        command.add_argument(
            "--definitions", type=Path, help="Use a reviewed catalog instead of the bundled properties"
        )
        command.add_argument("--plan", type=Path, help="Require checked transitions from this plan")
        command.add_argument("--inventory", type=Path, help="Reviewed operation inventory for --plan")
        command.add_argument("--policy", type=Path, help="Enforce coverage limits and required property IDs per report")
        command.add_argument("--format", choices=("text", "markdown", "json", "junit"), default="text")

    args = parser.parse_args(argv)
    try:
        if args.command == "validate":
            validate(args.kind, read_json(args.file))
            return 0

        if args.command == "map":
            from .inventory import build_inventory, render_inventory

            result = build_inventory(args.artifacts, mappings=args.mapping, targets=args.target, baseline=args.baseline)
            if args.format == "json":
                sys.stdout.buffer.write(canonical_json(result))
            else:
                sys.stdout.write(render_inventory(result, markdown=args.format == "markdown"))
            return int(args.strict and bool(result["issues"] or result["changes"]))

        if args.command == "scaffold":
            from .scaffold import scaffold_project

            return scaffold_project(
                args.campaign, args.artifacts, write=args.write, check=args.check, accept=args.accept
            )

        if args.command == "init":
            catalog = discover_runs(map(read_json, args.forge_json), args.kind, include_selectors=not args.no_selectors)
            sys.stdout.buffer.write(canonical_json(catalog))
            return 0

        if args.command in {"summary", "matrix", "run"}:
            policy = read_json(args.policy) if args.policy is not None else None
            if args.policy is not None and policy is None:
                raise DocumentError("expected an object for the baseline or policy")
            if (args.plan is None) != (args.inventory is None):
                raise DocumentError("supply --plan and --inventory together")
            if (
                args.command != "run"
                and not args.plan
                and (args.definitions or args.evidence or getattr(args, "baseline_evidence", None))
            ):
                raise DocumentError("offline evidence and definitions require --plan")
            if args.command == "summary" and args.baseline_evidence and not args.baseline:
                raise DocumentError("--baseline-evidence requires --baseline")
            catalog = load_catalog(args.definitions) if args.plan or args.command == "run" else None
            plan = TransitionPlan(read_json(args.plan), catalog, read_json(args.inventory)) if args.plan else None
            if args.command == "run":
                result = run_forge(
                    catalog,
                    args.seed,
                    policy=policy,
                    out_dir=args.out_dir,
                    timeout=args.timeout,
                    inputs=(args.policy, args.definitions, args.plan, args.inventory),
                    plan=plan,
                )
                render = render_run
            elif args.command == "matrix":
                result = compare_runs(read_runs(args.runs), policy, plan=plan, companions=_companions(args.evidence))
                render = render_matrix
            else:
                baseline = read_json(args.baseline) if args.baseline is not None else None
                if args.baseline is not None and baseline is None:
                    raise DocumentError("expected an object for the baseline or policy")
                result = summarize(
                    read_json(args.report),
                    baseline,
                    policy,
                    plan=plan,
                    evidence=_companion(args.evidence),
                    baseline_evidence=_companion(args.baseline_evidence),
                )
                render = render_summary
            if args.format == "json":
                sys.stdout.buffer.write(canonical_json(result))
            elif args.format == "junit":
                sys.stdout.buffer.write(render_junit(result))
            else:
                sys.stdout.write(render(result, markdown=args.format == "markdown"))
            return int(not result["ok"])

        catalog = load_catalog(args.definitions)
        if args.command == "list":
            catalog["definitions"].sort(key=lambda entry: entry["id"])
            sys.stdout.buffer.write(canonical_json(catalog))
            return 0

        report = build_report_from_runs(catalog, map(read_json, args.forge_json), args.id)
        sys.stdout.buffer.write(canonical_json(report))
        return int(any(result["status"] != "pass" for result in report["results"]))
    except (DocumentError, OSError) as error:
        print(f"invariantkit: {error}", file=sys.stderr)
        return 2
