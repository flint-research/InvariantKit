// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {VaultHandler, VaultConfig} from "./VaultHandler.sol";
import {Test} from "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

/// @notice Stateful tests for synchronous, direct-custody vaults with a fixed set of funded actors.
/// @dev Use fail_on_revert = true. No yield, rebases, external fee recipients or untracked transfers during a run.
abstract contract ERC4626Campaign is Test {
    error InsufficientActionCoverage(bytes4 action, uint256 skips);
    error InsufficientRoleCoverage(uint256 thirdPartyEntries, uint256 delegatedExits);
    error CampaignAlreadyStarted();

    IERC20 internal asset;
    IERC4626 internal vault;
    VaultHandler internal handler;
    bytes4[] private requiredActions;
    uint256 private outsideShares;
    uint256 private initialAssets;

    /// @dev Call once after funding actors. Initial shares held outside the actor set must stay constant.
    function _startVaultCampaign(IERC4626 subject, address[] memory users, VaultConfig memory config) internal {
        if (address(handler) != address(0)) revert CampaignAlreadyStarted();
        vault = subject;
        asset = IERC20(subject.asset());
        handler = _prepareHandler(subject, users, config);

        initialAssets = handler.expectedManagedAssets();
        outsideShares = vault.totalSupply();
        for (uint256 i; i < users.length; ++i) {
            initialAssets += handler.expectedAssets(users[i]);
            outsideShares -= handler.expectedShares(users[i]);
        }

        requiredActions = new bytes4[](config.maxDonation == 0 ? 5 : 6);
        requiredActions[0] = handler.deposit.selector;
        requiredActions[1] = handler.mint.selector;
        requiredActions[2] = handler.withdraw.selector;
        requiredActions[3] = handler.redeem.selector;
        requiredActions[4] = handler.checkConversions.selector;
        if (config.maxDonation != 0) requiredActions[5] = handler.donate.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: requiredActions}));
        invariant_vaultAccounting();
    }

    function _prepareHandler(IERC4626 subject, address[] memory users, VaultConfig memory config)
        internal
        returns (VaultHandler prepared)
    {
        prepared = new VaultHandler(subject, users, config);
        IERC20 token = IERC20(subject.asset());
        for (uint256 i; i < users.length; ++i) {
            vm.startPrank(users[i]);
            require(token.approve(address(subject), type(uint256).max), "asset approval failed");
            for (uint256 j; j < users.length; ++j) {
                if (i != j) require(subject.approve(users[j], type(uint256).max), "share approval failed");
            }
            vm.stopPrank();
        }
    }

    function invariant_vaultAccounting() public view {
        uint256 actorAssets;
        uint256 totalShares = outsideShares;
        uint256 count = handler.actorCount();
        for (uint256 i; i < count; ++i) {
            address user = handler.actor(i);
            uint256 assets = asset.balanceOf(user);
            uint256 shares = vault.balanceOf(user);
            assertEq(assets, handler.expectedAssets(user), "actor assets");
            assertEq(shares, handler.expectedShares(user), "actor shares");
            actorAssets += assets;
            totalShares += shares;
        }
        uint256 managed = asset.balanceOf(address(vault));
        assertEq(vault.totalAssets(), managed, "reported assets");
        assertEq(managed, handler.expectedManagedAssets(), "vault custody");
        assertEq(vault.totalSupply(), totalShares, "share supply");
        assertEq(managed + actorAssets, initialAssets, "conservation");
    }

    function afterInvariant() public virtual {
        for (uint256 i; i < requiredActions.length; ++i) {
            bytes4 action = requiredActions[i];
            if (handler.successes(action) == 0) revert InsufficientActionCoverage(action, handler.skips(action));
        }
        uint256 entries = handler.thirdPartyEntries();
        uint256 exits = handler.delegatedExits();
        if (entries == 0 || exits == 0) revert InsufficientRoleCoverage(entries, exits);

        handler.closePositions();
        assertEq(vault.totalSupply(), outsideShares, "unredeemed actor shares");
        invariant_vaultAccounting();
    }
}
