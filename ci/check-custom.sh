#!/usr/bin/env bash
# Run from the example's Foundry root. Pass the directory of generated documents.
set -euo pipefail
docs=${1:?expected a generated campaign directory}
forge fmt --check
forge build --quiet
invariantkit scaffold campaign.json --check
invariantkit map --mapping "$docs/mapping.json" --baseline "$docs/inventory.json" --strict --format markdown
common=(--definitions "$docs/catalog.json" --policy coverage.json
        --plan "$docs/transitions.json" --inventory "$docs/inventory.json")
invariantkit run "${common[@]}" --seed 0x11 --seed 0x22 --seed 0x33 --out-dir out/reports --format markdown
invariantkit matrix "${common[@]}" \
    0x11=out/reports/0x11.json 0x22=out/reports/0x22.json 0x33=out/reports/0x33.json \
    --evidence 0x11=out/reports/evidence/0x11.json \
    --evidence 0x22=out/reports/evidence/0x22.json \
    --evidence 0x33=out/reports/evidence/0x33.json \
    --format junit > out/reports/transitions.xml
