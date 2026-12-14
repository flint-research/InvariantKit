# Measure completed transitions

A handler can return normally after skipping an input, moving tokens, making a self-transfer or checking that a revoked spender was denied. To distinguish these cases, record one observation for the operation under review and check the outcome at the end of every sequence.

## Run the four examples

Install Foundry v1.5.1, the CLI and forge-std as described in the [README](../README.md). Start from the repository root.

```sh
cd examples/openzeppelin
npm ci --ignore-scripts
forge build --quiet
invariantkit map --mapping mappings --baseline inventory.json --strict
invariantkit run --definitions catalog.json --policy coverage.json \
  --plan transitions.json --inventory inventory.json \
  --seed 0x20 --seed 0x721 --seed 0x4626 --out-dir out/reports
```

The [plan](../examples/openzeppelin/transitions.json) selects 22 checks. Each has a separate minimum per sequence and per seed. The usual [coverage policy](../examples/openzeppelin/coverage.json) still checks calls and returns. Each seed has to pass both sets of requirements.

| Campaign | Checked behavior |
| --- | --- |
| [ERC-20](../examples/openzeppelin/test/LocalToken.t.sol) | Direct, finite and maximum-approval transfers, a zero/self-transfer check and denial after revocation |
| [ERC-721](../examples/openzeppelin/test/LocalCollection.t.sol) | Approved and operator transfers, denied transfer after revocation and checked receiver delivery |
| [ERC-1155](../examples/openzeppelin/test/LocalInventory.t.sol) | Transfers between holders, single receipts and repeated-ID batch receipts. Self-transfers count separately. |
| [ERC-4626](../examples/openzeppelin/test/LocalVault.t.sol) | Deposit, mint, withdrawal, redemption, approval replacement, direct and delegated share transfers, denial after revocation and linked recipient redemption. |

The [operation map](operation-map.md) covers 18 writes. Several checks exercise the same operation under different roles. The [vault share campaign](vault-shares.md) counts a linked redemption only when the recipient redeems the amount just transferred. Setup approvals, donations of the underlying asset and cleanup redemptions earn no credit for that route.

## Review a saved run offline

Each seed keeps its version 1.0 report and a separate companion under `evidence/`. The following commands read files only. Use the same reviewed plan, inventory and catalog as the original run.

```sh
invariantkit summary out/reports/0x20.json --evidence out/reports/evidence/0x20.json \
  --definitions catalog.json --policy coverage.json --plan transitions.json --inventory inventory.json

invariantkit matrix first=out/reports/0x20.json second=out/reports/0x721.json \
  --evidence first=out/reports/evidence/0x20.json --evidence second=out/reports/evidence/0x721.json \
  --definitions catalog.json --policy coverage.json --plan transitions.json --inventory inventory.json \
  --format junit > out/reports/transitions.xml
```

For a same-seed comparison, add `--baseline PREVIOUS_REPORT --baseline-evidence PREVIOUS_COMPANION` to `summary`. Use `--format json` for machine-readable details or `--format markdown` for a CI summary. Validate a document on its own with `invariantkit validate plan transitions.json` or `invariantkit validate evidence out/reports/evidence/0x20.json`. Use a summary or matrix to verify the pairing.

- Exit 0 means the selected checks passed. Omitting the plan retains legacy behavior.
- Exit 1 covers a failed test, an inconclusive campaign, a missing requirement or incompatible evidence. A passing property can still be below policy. A missing companion or measurement earns no credit. Counts stay unknown.
- Exit 2 covers malformed inputs, a companion paired with the wrong report, inconsistent counts or a runner error. A broken export cannot replace the previous reports.

## Instrument a handler

Keep the test oracle in Solidity. Use [TransitionEvidence.sol](../foundry/TransitionEvidence.sol) in a trusted local project. No file permission is needed to enforce a gate with plain `forge test`. For CLI export, add the following entry to the existing profile in `foundry.toml` and use `fail_on_revert = true` in its invariant settings.

```toml
[profile.default]
fs_permissions = [{ access = "write", path = "./cache/invariantkit" }]
```

1. Bind the target address at deployment. Identify the logical instance with the exact source, contract, instance and version from its inventory. Map the canonical signature as an `action` and list the full handler selector under the catalog property's `forge.coverage.required_calls`.
2. Keep an `E.Counts` value per checked action, where `E` is the imported library. Call `E.observe(counts, expectedTarget, actualTarget, outcome)` once per normally returned handler input. Pass the address used for the operation. Record a skipped input before returning. Use an attempted outcome when the target was called but the postcondition remains unchecked.
3. For a checked outcome, establish the precondition, act as the declared role, call the subject and verify the resulting state against an independent expectation. Failure of a required postcondition must fail the test. For a denial, check the rejection and the relevant unchanged state. A deliberate no-op must meet the specified success and state checks.
4. Call `E.endSequence(context, check, counts)` in `afterInvariant()` before cleanup can add credit. Use the same property, target, action, operation, role, precondition and postcondition text in Solidity and the plan. Register `MissingTransition` as a coverage error in the catalog. See [LocalTokenTest](../examples/openzeppelin/test/LocalToken.t.sol) for the token campaign wrappers.
5. Declare `outcome` as `changed`, `denied` or `no_op`. Use positive integer floors. The harness requires at least one observation of its declared outcome per sequence, even without the CLI. The CLI checks that the gate matches and applies both plan floors. A new review changes the digest, so rerun the campaign when the plan changes.

An observation describes one reviewed check. For instance, the ERC-20 edge handler checks both zero and self transfers and records one valid no-op. An unverified attempt contributes only to `attempts`. Its count is `attempts - changed - denied - no_op`. Skips occur before the target call. Forge separately tracks reverted and discarded handler inputs.

## Counting and provenance

Forge v1.5.1 replays the final sequence. In a five-run probe the end hook wrote six records, with the last two identical. The exporter requires one row per reported run plus that exact terminal replay. It drops only the replay, preserving identical legitimate sequences. It checks every sequence's gate and requires the sum of attempts and skips to match selector calls minus reverts and discards. An incomplete stream or a changed replay convention fails validation. Failed and inconclusive tests contribute no measurements.

The runner uses a fresh temporary directory per seed. Only hashes and numeric counters cross the file boundary. The companion records totals, the lowest checked count in any sequence, the number of sequences, the gate and a build fingerprint for each measured transition. The fingerprint hashes the runtime code hashes of the test, handler and target. Proxy implementations and external dependencies outside those three contracts need separate review.

SHA-256 digests bind the canonical report, catalog, inventory and plan. The binding hash uses the seven UTF-8 fields from step 4, in order, separated by NUL bytes. The companion also records the Forge and InvariantKit versions, configured Solidity version when available, selected profile, effective invariant settings digest and explicit or configured seed when known. A multi-seed check requires distinct known seeds. Run labels only associate files. Comparisons flag differences in build, profile, versions or reviewed inputs.

These checks detect accidental mismatches. They rely on a trusted harness and artifact source. A digest cannot authenticate a producer or establish that a handwritten postcondition is sufficient. Keep the CI job verdict for Forge failures outside the catalog.
