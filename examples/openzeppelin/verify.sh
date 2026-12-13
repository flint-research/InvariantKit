#!/usr/bin/env bash
# Compatibility entry point. The CLI also runs directly on systems without Bash.
set -euo pipefail

exec invariantkit run --definitions catalog.json --policy coverage.json \
    --seed 0x20 --seed 0x721 --seed 0x4626 --out-dir out/reports --format "${1:-text}"
