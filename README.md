# InvariantKit

Test Solidity contracts with reusable Foundry campaigns for ERC-20, ERC-721, ERC-1155 and ERC-4626, or define a campaign for your own contract. Run a trusted project from the CLI or review saved Forge JSON. Check coverage per seed and export Markdown, JSON or JUnit XML.

## Run the suite

Use Foundry v1.5.1 and Python 3.10 or newer. Foundry uses Solidity 0.8.20 for the fixtures.

```sh
forge soldeer install --config-location foundry
python -m pip install '.[test]'
forge fmt --check
forge test
python -m pytest
```

The default Foundry profile runs 64 sequences of 64 calls per campaign. The two vault share campaigns use 128 calls per sequence to cover the additional actions. The `ci` profile runs 256 sequences of 128 calls. Set `FOUNDRY_PROFILE=ci` to use it. In PowerShell, set `$env:FOUNDRY_PROFILE = 'ci'`.

## See which operations your tests cover

Run `invariantkit map` against local build artifacts before testing. For example, from a project with an existing Forge build, inventory the project or select one contract.

```sh
invariantkit map out
invariantkit map out --target src/Ledger.sol:Ledger --format json > ledger-inventory.json
```

Supply a reviewed mapping to distinguish randomized actions, setup calls and gaps. Add `--baseline` and `--strict` to catch new writes and removed bindings in CI. The map runs offline. It reports declared usage and leaves execution unknown.

The [OpenZeppelin example](docs/operation-map.md) maps 18 writes across four contracts. It distinguishes vault share transfers from movements of the underlying token, even when their signatures match.

## Check what changed in each sequence

The [transition evidence guide](docs/transition-evidence.md) shows how to count verified state changes, denials, intentional no-ops and skipped inputs separately. The examples enforce 22 checks across four campaigns. With the examples built, run this from `examples/openzeppelin`.

```sh
invariantkit run --definitions catalog.json --policy coverage.json \
  --plan transitions.json --inventory inventory.json \
  --seed 0x20 --seed 0x721 --seed 0x4626 --out-dir out/reports
```

Each seed gets a version 1.0 report and a companion in `out/reports/evidence/`. A missing transition on any seed fails the check. The original call and return policies still work on their own.

## Add a custom application

Describe the reviewed actions in `campaign.json` and write the expected behavior in a Solidity adapter. The [custom campaign guide](docs/custom-campaigns.md) walks through a new contract from scratch. Two standalone projects exercise [job escrow](examples/escrow/) and [reservation rules](examples/reservations/) with the same interface.

```sh
cd examples/escrow
forge build
invariantkit scaffold campaign.json --check
bash ../../ci/check-custom.sh generated/Escrow
```

Use `invariantkit scaffold campaign.json` for a read-only preview. The generator verifies the compiled ABI and keeps your adapter separate from the generated tests and reporting files.

## Use your own Foundry tests

Install the CLI with `python -m pip install .` from this checkout. In your Foundry project, run the suite once and save the tests you want to track.

```sh
forge test --json > forge.json
invariantkit init forge.json > catalog.json
invariantkit validate definition catalog.json
invariantkit report forge.json --definitions catalog.json > report.json
invariantkit summary report.json
```

Review and commit `catalog.json`. On later runs, reuse that file and skip `init`. Regenerating the catalog on every run hides deleted tests. A filtered run only describes the tests it contains.

`init` selects invariant campaigns by default. To include every supported kind, use `--kind invariant --kind fuzz --kind unit`. The ID includes a digest of the suite and full test signature, so overloads and identically named contracts in different files stay separate. You can rename IDs before saving your baseline.

Each recorded selector gets a minimum of one call. Use `--no-selectors` to choose the required handlers yourself. Review the generated bindings, add any selectors the run missed, and fill in the protocol assumptions. Forge counts a handler that returns early. Check completed actions in `afterInvariant()` as the [vault campaign](test/invariant/VaultInvariant.t.sol) does.

### Run a reviewed catalog

From the root of a trusted Foundry project, run the catalog you saved above.

```sh
invariantkit run --definitions catalog.json --out-dir out/reports
invariantkit run --definitions catalog.json --seed 0x20 --seed 0x721 --out-dir out/reports
```

With no `--seed`, Forge uses the selected profile and the report is named `default.json`. Repeat `--seed` for a comparison. The CLI converts each hexadecimal seed to lowercase without leading zeros and rejects duplicates. Each run has separate temporary replay directories. To debug a failing seed, rerun it directly with `forge test --fuzz-seed 0x20`.

Use `--policy policy.json` for coverage requirements or `--timeout 300` for a five-minute limit per invocation. Without `--definitions`, the command uses the catalog for this repository. For example, run `invariantkit run` from the InvariantKit root to check the bundled campaigns.

The command exits 1 if Forge fails anywhere in the suite, including tests outside the catalog, or if a selected property misses its checks. It continues through later seeds when Forge supplies valid test results. Invalid input, a timeout or unusable Forge output exits 2. Run `forge test` directly for compiler diagnostics. The CLI keeps raw output out of the report.

`--out-dir` saves one normalized report per seed after all runs have been processed. It replaces files with the same names. Use a fresh directory per CI job so a failed invocation cannot leave older results looking current. The reports contain selected properties only. Keep the command exit status or its `--format json` output for the full suite verdict.

## Use the Foundry campaigns

Run the [OpenZeppelin examples](examples/openzeppelin/test) after installing forge-std at the repository root. Each example deploys contracts locally.

```sh
cd examples/openzeppelin
npm ci --ignore-scripts
forge test
```

To adapt the test, install forge-std and use both remappings below in your project. Set `fail_on_revert = true` in your Foundry invariant profile so a failed handler check fails the campaign.

```text
invariantkit/=lib/invariantkit/src/
invariantkit-foundry/=lib/invariantkit/foundry/
```

### ERC-20 transfers

Inherit [ERC20Campaign](foundry/ERC20Campaign.sol) and call `_startERC20Campaign` as in [LocalToken.t.sol](examples/openzeppelin/test/LocalToken.t.sol). Supply at least three distinct local accounts, at least one with tokens, a positive transfer cap in base units and the maximum approval policy. The campaign snapshots all actor balances and pairwise allowances, including existing approvals. It checks direct, self and zero transfers, finite and maximum approvals, delegated spending and a denied spend after revocation.

Use a token with exact transfers, replaceable approvals, boolean returns and constant supply. The campaign accepts a revert or a `false` return for a denied spend and verifies the state afterwards. Fee tokens and rebases need a separate model.

### ERC-721 collections

Inherit [ERC721Campaign](foundry/ERC721Campaign.sol) and call `_startERC721Campaign` with at least three distinct local accounts and a nonempty array of unique, already minted IDs. The [example](examples/openzeppelin/test/LocalCollection.t.sol) includes ID zero, the largest uint256 and an untracked token. Each selected token must belong to an actor. Use accounts without code, keep other IDs stationary and disable minting and burning during the run.

The campaign checks ownership, balances, token approvals and operator permissions after each action. It exercises self-transfers, delegated transfers and revoked permissions. A test receiver first rejects delivery, then verifies custody and cleared approval during receipt. The handler also checks the callback count, operator, sender, ID and data before transferring the token onward.

Keep actor sets small. The handlers check every actor pair after each call. Use enough depth for all five actions to complete in each sequence. The examples use 128. For a single transfer where the recipient keeps the NFT, use the [standalone checks](src/erc721/ERC721Checks.sol).

```solidity
import {ERC721Checks, IERC721State} from "invariantkit/erc721/ERC721Checks.sol";

ERC721Checks.Snapshot memory beforeTransfer =
    ERC721Checks.capture(IERC721State(address(collection)), id, recipient);
collection.transferFrom(beforeTransfer.owner, recipient, id);
ERC721Checks.checkTransfer(beforeTransfer);
```

### ERC-1155 inventories

Inherit [ERC1155Campaign](foundry/ERC1155Campaign.sol) and call `_startERC1155Campaign` with at least three distinct local accounts without code, at least two unique IDs and a positive per-ID cap in token units. Seed each ID with a positive balance on at least one actor. The [example](examples/openzeppelin/test/LocalInventory.t.sol) starts with unequal holdings and one empty account.

Use tokens that transfer exact amounts without minting or burning during the run. The handler checks every tracked actor and ID against individual and batched balance queries. It exercises self-transfers, repeated IDs, zero entries, operator transfers, revocation and rejected receipts. The receiver expects a single callback for a single transfer and one batch callback preserving the original ID, amount and data order for a three-entry batch.

For a small batch where the recipient keeps the tokens, use the [standalone checks](src/erc1155/ERC1155Checks.sol). For example, sending amounts `[5, 1, 2]` for IDs `[7, 9, 7]` moves seven units of ID 7. A self-transfer can reuse the same balance for each entry.

```solidity
import {ERC1155Checks, IERC1155State} from "invariantkit/erc1155/ERC1155Checks.sol";

ERC1155Checks.Snapshot memory snapshot =
    ERC1155Checks.capture(IERC1155State(address(token)), owner, recipient, ids, amounts);
token.safeBatchTransferFrom(owner, recipient, ids, amounts, "");
ERC1155Checks.checkTransfer(snapshot);
```

### ERC-4626 vaults

[ERC4626Campaign](foundry/ERC4626Campaign.sol) runs deposits, mints, withdrawals, redemptions, caller and round-trip conversion checks, and optional donations. It models actor balances and existing outside shares, checks delegated exits, then redeems all tracked positions after each sequence. The [example](examples/openzeppelin/test/LocalVault.t.sol) uses a six-decimal asset, nine-decimal shares, unequal starting balances and an existing shareholder.

For the original accounting campaign, inherit `ERC4626Campaign`. Deploy your local vault and fund at least two distinct actors in `setUp()`, then call `_startVaultCampaign`. Set asset and share caps independently in base units. Set `maxDonation` to zero to disable donations. The harness approves the vault and each delegate on behalf of the local test actors. Keep those actors separate from external holders.

Use this campaign for synchronous vaults with direct custody, retained fees, a common conversion rate rounded down and immediate full redemption. Yield, rebases, external fee recipients and strategy custody need a different accounting model. The [cross-contract campaign](test/invariant/VaultStrategyTreasury.t.sol) shows how to track assets held by a strategy.

For [vault share coverage](docs/vault-shares.md), inherit `ERC4626ShareCampaign` and call `_startVaultShareCampaign` with at least three actors. Choose transferable or restricted shares explicitly. The OpenZeppelin example exercises all seven vault writes. It requires the recipient to redeem freshly transferred shares within the same randomized action. A separate check verifies that a revoked spender cannot move shares.

## Property packs

| Pack | Checks and assumptions | Foundry example |
| --- | --- | --- |
| ERC-20 transfers | Supply, per-actor balances, finite and maximum allowances and rejected spends. | [Transfer campaign](test/invariant/ERC20.t.sol) |
| ERC-721 | Ownership, balances, cleared approvals, operators, safe receipt and rollback. | [Collection campaign](test/invariant/ERC721.t.sol) |
| ERC-1155 | Single and batch balance queries, repeated IDs, operator permissions, callbacks and rollback. | [Inventory campaign](test/invariant/ERC1155.t.sol) |
| ERC-20 allowance | Approval replacement, revocation and delegated spending. Choose whether the maximum allowance decreases on spend. | [Allowance campaign](test/invariant/Allowance.t.sol) |
| ERC-4626 | Preview bounds, exact asset and share deltas, delegated share allowances and caller-independent conversions. Take the preview and action in the same transaction as the same caller. | [Vault campaigns](test/invariant/VaultInvariant.t.sol) |
| ERC-4626 shares | Approval replacement, direct and delegated transfers, verified denials and recipient redemption. | [Vault share campaigns](test/invariant/VaultShares.t.sol) |
| Accounting | Balance changes, absolute tolerance in base units, and supply reconciliation over the full holder set. Fixtures cover fees, rebases, and transfers that return `false`. | [Token accounting](test/invariant/TokenAccounting.t.sol) |
| Oracle | Answer bounds in raw feed units, maximum age in seconds, and expected decimals. Supply these values for your protocol. | [Oracle checks](test/unit/OracleChecks.t.sol) |
| Constant-product AMM | Reserve deltas, custody, and the fee-adjusted product for a V2-style swap with one input and one output. The fee stays in the pool. | [Swap campaign](test/invariant/SwapPool.t.sol) |
| Lending | Debt changes, borrow limits, and total debt. Keep debt snapshots on a common accrual basis and valuations in the same unit. | [Lending campaign](test/invariant/LendingMarket.t.sol) |
| Liquidation | Strict eligibility, close factor, collateral seizure, bonus and treasury share. Reconcile both recipients against observed token deltas. | [Two borrowers and changing prices](test/invariant/Liquidation.t.sol) |
| Staking | Compare paid and pending rewards with each staker’s time-weighted allocation. Check principal and reward custody separately. | [Staking campaign](test/invariant/Staking.t.sol) |
| Access control | Ownership, membership, role admins, and rejected actions. Hash the protected fields before and after a denied call. | [Authority campaign](test/invariant/Authority.t.sol) |
| Upgradeability | Full ERC-1967 slot words, preserved application state, and initializer versions. The local fixture uses direct implementation upgrades. | [Proxy campaign](test/invariant/ProxyUpgrade.t.sol) |
| Cross-contract | Conserved assets and reported custody across an explicit holder set. Use one token per boundary and list each holder once in ascending address order. | [Vault, strategy, and treasury](test/invariant/VaultStrategyTreasury.t.sol) |

If the repository is at `lib/invariantkit` in your Foundry project, add `invariantkit/=lib/invariantkit/src/` to `remappings.txt`. The Solidity libraries under `src/` have no Foundry dependency.

```solidity
import {ERC4626Preview} from "invariantkit/erc4626/ERC4626Preview.sol";

uint256 preview = vault.previewDeposit(assets);
uint256 shares = vault.deposit(assets, receiver);
ERC4626Preview.checkDeposit(preview, shares);
```

For a delegated token transfer, capture the allowance before the call and check it after success. This example assumes the caller of `transferFrom` is the test contract. If a handler impersonates a spender, pass that address to `capture`.

```solidity
import {ERC20Allowance, IAllowanceSource} from "invariantkit/erc20/ERC20Allowance.sol";

ERC20Allowance.Snapshot memory approval =
    ERC20Allowance.capture(IAllowanceSource(address(token)), owner, address(this));
require(token.transferFrom(owner, receiver, amount));
ERC20Allowance.checkSpend(approval, amount, ERC20Allowance.MaxApproval.Preserve);
```

`Preserve` leaves `type(uint256).max` unchanged. Use `Decrement` for tokens that spend down every approval. Pass the amount charged to the allowance in base units. For a delegated vault withdrawal, use the number of shares burned.

### Liquidation amounts and rounding

[LiquidationChecks](src/lending/LiquidationChecks.sol) takes prices in a common quote unit per **base unit** of each token. For a six-decimal debt token worth $1 and eighteen-decimal collateral worth $2,000, use `Prices(1e12, 2000)` in units of 10⁻¹⁸ dollars. With a 5% bonus and a 20% protocol share of the bonus, an $800 payment removes 0.42 collateral. The liquidator receives 0.416 and the treasury receives 0.004. [Worked test](test/unit/LiquidationChecks.t.sol)

Use debt snapshots with the same accrued interest. A position exactly at the threshold is healthy. The checker floors the close limit, gross seizure and fee separately. It rejects dust with zero seizure, insufficient collateral and write-offs. Positions must fit 128 bits and prices 112 bits. Larger values fail before multiplication.

### Staking and reward schedules

[RewardChecks](src/staking/RewardChecks.sol) clips each interval to the schedule. The fixture distributes 27,720 reward units per second, divisible by every possible nonzero total stake of 1 through 12. That makes each actor’s entitlement exact. The pool uses a cumulative reward index while the test independently allocates each elapsed interval across the actors who held stake at the time.

During idle intervals the fixture leaves rewards in custody. A later depositor cannot claim them. For other implementations, choose the idle-period policy when computing released rewards. The account check allows a configured shortfall for rounding in base units. Overpayment always fails. The budget check assumes fixed funding and tracks future and idle rewards as well as current liabilities.

## Export a report

```sh
forge test --json > forge.json
invariantkit report forge.json > invariantkit-report.json
invariantkit validate result invariantkit-report.json
```

`invariantkit list` prints the bundled property catalog. To use your own catalog, run `invariantkit validate definition catalog.json` and pass `--definitions catalog.json` to `report`. For a filtered Forge run, repeat `--id` for the definitions you expect to see. The catalog maps each property or fixture campaign to its Forge suite and test signature. [Bundled catalog](cli/invariantkit/data/catalog.json)

| Report status | Meaning |
| --- | --- |
| `pass` | Forge passed the test and the configured evidence checks held. |
| `fail` | Forge reported a test failure. |
| `inconclusive` | A recognized coverage gate failed or the campaign lacked required execution evidence. |
| `not_attempted` | The test was unbound, absent, or skipped. |
| `error` | Setup failed or the matching test record used an invalid shape. |

`report` exits 0 when every selected definition passes, 1 when a valid report has another outcome, and 2 when input or validation fails. Keep Forge's exit status when checking the entire suite. Its handler counts include early returns. The report preserves those counts and omits traces, calldata, and durations. The formatter reads files up to 64 MiB and supports Forge v1.5.1 JSON. [Definition schema](cli/invariantkit/schemas/definition.schema.json) · [Result schema](cli/invariantkit/schemas/result.schema.json)

### Combine split test runs

If separate jobs run disjoint tests, pass all saved Forge results together. For example, split this repository by directory.

```sh
forge test --match-path 'test/unit/*.sol' --json > unit.json
forge test --match-path 'test/invariant/*.sol' --json > invariant.json
invariantkit report unit.json invariant.json > report.json
invariantkit init unit.json invariant.json --kind invariant --kind fuzz --kind unit > all-tests.json
```

The 64 MiB limit applies to each input. A suite can appear in several files if the test signatures differ. A duplicate suite and signature, or a failed setup combined with test results for the same suite, exits 2 without a partial report. Missing tests are classified after all files have been read. Only combine jobs from the same commit, configuration and catalog. Forge JSON does not establish that provenance. Use the matrix command for repeated seeds.

## Compare repeated seeds

From `examples/openzeppelin`, run all four campaigns after installing the CLI and the example dependencies.

```sh
invariantkit run --definitions catalog.json --policy coverage.json --seed 0x20 --seed 0x721 --seed 0x4626 --out-dir out/reports
```

To review the saved reports later, pass each one to `matrix` with a unique label.

```sh
invariantkit matrix 0x20=out/reports/0x20.json 0x721=out/reports/0x721.json 0x4626=out/reports/0x4626.json --policy coverage.json --format markdown
```

Use the same reviewed catalog for every run. The caller supplies the labels. Reports alone cannot prove which seeds or commits produced them.

The table shows how many times each property passed and the range of runs and calls. The details identify the affected labels. Use `--format json` for individual counts, reasons and policy violations. Every run must pass independently. With `--policy`, extra calls on one seed cannot compensate for a shortfall on another.

| Matrix result | Meaning |
| --- | --- |
| `pass` | All reports pass with the same binding and meet any supplied policy. |
| `mixed` | The property has different outcomes across reports. |
| `nonpass` | Every report has the same non-passing outcome. |
| `incomplete` | A property is absent from a report or required by policy but missing from all reports. |
| `binding_changed` | An ID refers to different suites, test signatures or kinds. |
| `below_policy` | Every outcome passes but at least one report misses a coverage requirement. |

The command exits 0 for a passing matrix, 1 for any other result and 2 for invalid input. If several issues coincide, the individual outcomes remain available in JSON.

## Review changes between runs

```sh
invariantkit summary report.json
invariantkit summary report.json --baseline previous.json
invariantkit summary report.json --baseline previous.json --format json > comparison.json
```

Use a normalized report from a trusted run with the same profile and selected IDs as `previous.json`. The table shows the previous and current status, current counters and any regressions. Use `--format markdown` for a GitHub Actions job summary. The JSON summary includes every lost selector and the previous counters. Keep the original reports for future comparisons.

`summary` exits 1 if any current property does not pass. With a baseline, it also exits 1 when a property disappears or its suite, test signature or kind changes. For previously passing properties, it flags fewer runs or total calls and lost selector coverage. A selector loses coverage if its calls drop to zero, or if it previously returned and now every call reverts or is discarded. Ordinary changes in the distribution of calls between selectors are allowed. A new passing property is allowed. Invalid inputs exit 2.

Reports identify tests by binding. Changes to implementation code, assumptions or coverage thresholds under an unchanged binding still need review.

## Set a coverage policy

Use a [policy file](cli/invariantkit/schemas/policy.schema.json) to enforce a minimum amount of testing even on the first run. For example, save this as `policy.json` for the bundled lending campaign.

```json
{
  "schema_version": "1.0",
  "invariant": {
    "min_runs": 64,
    "min_calls": 4096,
    "max_revert_bps": 50,
    "max_discard_bps": 100,
    "min_returns_per_selector": 10
  },
  "required_properties": {
    "lending.liquidation.campaign": {
      "test/invariant/Liquidation.t.sol:LiquidationHandler.liquidate": 100
    }
  }
}
```

```sh
invariantkit validate policy policy.json
invariantkit summary invariantkit-report.json --policy policy.json
```

The `invariant` and `fuzz` sections apply to every test of that kind. Fuzz tests support `min_runs`. Under `required_properties`, list each expected ID with `{}` to require its presence or supply exact selector names and minimum return counts. The larger of the per-selector and global minima applies.

A return is a selector call minus reverts and discarded inputs. It can still be an early return. The revert rate uses campaign calls. The discard rate uses all selector attempts, including discarded inputs. Limits are inclusive in basis points (100 bps = 1%). Selector rules require the selector totals to reconcile with campaign calls and reverts.

A policy violation exits 1 and leaves the original Forge outcome visible. JSON output lists every violation. Combine `--policy` with `--baseline` to enforce both. An invalid policy or a rule for a test kind absent from the report exits 2. A missing required property takes precedence and exits 1.

The [repository policy](ci/coverage.json) requires every bundled ID and enforces the CI budget. It intentionally rejects the shorter default profile.

## Export JUnit XML

`run`, `summary` and `matrix` accept `--format junit`. For example, save XML for a CI test viewer with either command.

```sh
invariantkit run --definitions catalog.json --seed 0x20 --seed 0x721 --format junit > tests.xml
invariantkit summary report.json --baseline previous.json --format junit > comparison.xml
```

Each seed gets a suite and each property gets a test case. `run` adds a case named `forge` for the process and whole-suite result. Setup and invalid-result errors appear as JUnit errors. Missing tests, skipped or inconclusive properties, coverage violations and regressions appear as failures so the XML verdict agrees with the CLI. Counters appear in `system-out`. The output omits raw traces and Forge failure messages.

## Release on GitHub

The workflow checks formatting, compares the compiled example ABIs against the reviewed inventory, runs the Foundry and CLI suites and checks generated bindings against the full suite. It displays the bundled properties in the job summary and uploads their normalized report and JUnit XML. A push of a tag matching the package version, such as `v1.6.0`, builds and publishes the wheel after verification. [Workflow](.github/workflows/ci.yml)

For a new property, document its units and assumptions and add a local case that fails for the expected reason. Run both test suites before tagging a release. [Security reporting](SECURITY.md)
