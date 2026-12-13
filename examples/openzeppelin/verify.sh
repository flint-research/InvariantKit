#!/usr/bin/env bash
# Run from this directory. Keep only the normalized reports after the comparison.
set -euo pipefail

mkdir -p out/reports
raw=$(mktemp)
trap 'rm -f "$raw"' EXIT
failed=0
reports=()
for seed in 0x20 0x721 0x4626; do
    report="out/reports/$seed.json"
    # Continue after a failed test so the comparison still identifies the failing seed.
    forge test --fuzz-seed "$seed" --json > "$raw" || failed=1
    invariantkit report "$raw" --definitions catalog.json > "$report" || {
        status=$?
        if [[ $status != 1 ]]; then
            exit "$status"
        fi
        failed=1
    }
    reports+=("$seed=$report")
done

invariantkit matrix "${reports[@]}" --policy coverage.json --format "${1:-text}"
exit "$failed"
