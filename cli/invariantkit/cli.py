import argparse
import sys
from pathlib import Path

from . import __version__
from .discovery import discover_runs
from .documents import DocumentError, canonical_json, load_catalog, read_json, validate
from .matrix import compare_runs, read_runs, render_matrix
from .reporting import FORGE_KINDS, build_report_from_runs
from .summary import render_summary, summarize


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="invariantkit")
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    commands = parser.add_subparsers(dest="command", required=True)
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

    validation = commands.add_parser("validate", help="Validate a catalog, report or coverage policy")
    validation.add_argument("kind", choices=("definition", "result", "policy"))
    validation.add_argument("file", type=Path)

    reporting = commands.add_parser("report", help="Convert saved Forge JSON results to a single report")
    reporting.add_argument("forge_json", type=Path, nargs="+", help="One Forge JSON file or several disjoint shards")
    reporting.add_argument("--definitions", type=Path)
    reporting.add_argument("--id", action="append", default=[], help="Select a property ID. Repeat to select more.")

    summary = commands.add_parser("summary", help="Review a saved report and check for coverage regressions")
    summary.add_argument("report", type=Path)
    summary.add_argument("--baseline", type=Path, help="Compare against a previous InvariantKit report")
    matrix = commands.add_parser("matrix", help="Compare repeated runs of the same properties")
    matrix.add_argument(
        "runs", metavar="LABEL=FILE", nargs="+", help="A unique label and a normalized report for each run"
    )
    for command in (summary, matrix):
        command.add_argument("--policy", type=Path, help="Enforce coverage limits and required property IDs per report")
        command.add_argument("--format", choices=("text", "markdown", "json"), default="text")

    args = parser.parse_args(argv)
    try:
        if args.command == "validate":
            validate(args.kind, read_json(args.file))
            return 0

        if args.command == "init":
            catalog = discover_runs(map(read_json, args.forge_json), args.kind, include_selectors=not args.no_selectors)
            sys.stdout.buffer.write(canonical_json(catalog))
            return 0

        if args.command in {"summary", "matrix"}:
            policy = read_json(args.policy) if args.policy is not None else None
            if args.policy is not None and policy is None:
                raise DocumentError("expected an object for the baseline or policy")
            if args.command == "matrix":
                result = compare_runs(read_runs(args.runs), policy)
                render = render_matrix
            else:
                baseline = read_json(args.baseline) if args.baseline is not None else None
                if args.baseline is not None and baseline is None:
                    raise DocumentError("expected an object for the baseline or policy")
                result = summarize(read_json(args.report), baseline, policy)
                render = render_summary
            if args.format == "json":
                sys.stdout.buffer.write(canonical_json(result))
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
