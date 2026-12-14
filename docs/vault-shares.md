# Test vault shares across owners

A vault share transfer moves a claim on assets. The vault should keep the same asset balance, reported assets and outstanding supply through the transfer. When the new holder redeems, the vault burns those shares and pays assets to that holder. A donation of the underlying token exercises a different operation.

## Choose a campaign

Use [ERC4626Campaign](../foundry/ERC4626Campaign.sol) for direct-custody accounting without share transfers. Existing callers can keep `_startVaultCampaign` and their two-actor minimum.

For share coverage, inherit [ERC4626ShareCampaign](../foundry/ERC4626ShareCampaign.sol). Deploy the vault and fund at least three distinct local actors with its underlying token. Keep outside holders separate. In `setUp()`, start the campaign as in [LocalVaultTest](../examples/openzeppelin/test/LocalVault.t.sol).

```solidity
_startVaultShareCampaign(
    IERC4626(address(subject)),
    users,
    VaultConfig({
        maxAssets: 1_000e6,
        maxShares: 1_000e9,
        maxDonation: 10e6,
        shareApproval: ERC20Allowance.MaxApproval.Preserve
    }),
    SharePolicy.Transferable
);
```

These example caps use six asset decimals and nine share decimals. Use base units for each token, set `maxDonation` to zero to disable donations and keep `fail_on_revert = true`. The two bundled share campaigns and the OpenZeppelin example use a depth of 128. Each sequence must reach every selected action, a third-party entry and a delegated exit. A short sequence can be inconclusive.

| Policy | Required share behavior |
| --- | --- |
| `SharePolicy.Transferable` | Exact direct and delegated transfers, denial after revocation and an immediate redemption by a different holder |
| `SharePolicy.Restricted` | Direct and delegated attempts with positive amounts must revert or return false, even with sufficient approval. The recipient redemption action is omitted. |
| `MaxApproval.Preserve` | Delegated transfers and exits leave an unlimited approval intact |
| `MaxApproval.Decrement` | Delegated transfers and exits deduct the shares spent even from an unlimited approval |

Both modes require ordinary approval replacement, working vault entries and exits, a common conversion rate and immediate redemption. A denial check verifies the outcome and tracked state. It accepts either form of rejection without requiring a particular revert selector. Conditional allowlists, transfer fees, asynchronous exits and rebasing shares need a model for their specific rules.

## What the handler checks

[VaultShareHandler](../foundry/VaultShareHandler.sol) extends the vault handler. The campaign's `handler` and `shareHandler` point to the same instance. Deposits and mints credit its share ledger. Withdrawals and redemptions debit it. The sum of modeled balances and pre-existing outside shares must match supply. Actor asset balances plus vault custody must equal their initial total.

| Randomized action | Evidence |
| --- | --- |
| `transferShares` | A funded holder sends a positive amount to another actor. The handler checks both balance deltas, supply, custody and permissions. |
| `spendFiniteShares` | The holder replaces a maximum approval with a finite amount. The handler checks the replacement before a distinct spender transfers to a third actor. A successful spend consumes the exact amount. |
| `spendMaxShares` | The spender uses maximum approval under the configured spending policy. |
| `revokeShares` | A previously sufficient approval becomes zero. A rejected transfer must preserve all tracked balances and approvals. |
| `depositTransferRedeem` | A holder deposits, transfers a positive amount capped by newly issued shares, and the recipient redeems exactly that amount for a positive asset payout. |

Approvals persist between actions. A delegated exit with insufficient allowance gets a checked replacement before spending. The share campaign checks every tracked owner/spender pair, including pairs unrelated to the selected transfer. Keep the actor set small because this check grows quadratically.

The linked action runs all three legs in order inside one randomized handler call. It checks accounting after each leg, so a later burn cannot hide a bad transfer. The route requires a deposit large enough to issue shares and a share cap large enough to redeem for a positive payout. Inputs without a fundable, non-dust deposit are skipped. The standalone deposit, transfer and redeem gates still need their own successful calls. Closing positions cannot satisfy those gates.

## Run and inspect the evidence

From the repository root, after installing the dependencies in the [README](../README.md), run the positive and negative fixtures.

```sh
forge test --match-path test/invariant/VaultShares.t.sol
```

The [local tests](../test/invariant/VaultShares.t.sol) include a short-credit fixture. A transfer of ten debits the sender by ten but credits the intended recipient with nine. Supply stays constant. The test expects the exact recipient error. A second fixture moves one unit of the underlying asset during a share transfer while both share deltas remain correct. Other tests cover unexpected transfer success, permission changes on a false return, dust inputs and the two maximum approval policies.

The [OpenZeppelin plan](../examples/openzeppelin/transitions.json) records ten vault checks across seven writes. The finite approval and its spend share one handler call. Adding their counts together would count the call twice. In the [three-seed report](transition-evidence.md), inspect `erc4626.shares.recipient` for linked completions, `erc4626.shares.revoked` for denials and `minimum_per_sequence` for the lowest count in any sequence.

Existing catalog IDs `erc4626.fixed-rate.campaign`, `erc4626.fee-vault.campaign` and `openzeppelin.erc4626` remain stable. The OpenZeppelin fixture now targets the derived handler, so its selector references use `VaultShareHandler.sol:VaultShareHandler`. Rebuild its inventory and generate new evidence when adopting the new plan. The bundled share fixtures have their own IDs, `erc4626.transferable-shares.campaign` and `erc4626.restricted-shares.campaign`.
