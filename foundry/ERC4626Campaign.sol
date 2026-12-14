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

    /// @dev Call once after funding actors. Initial shares held outside the actor set must stay constant.
    function _startVaultCampaign(IERC4626 subject, address[] memory users, VaultConfig memory config) internal {
        if (address(handler) != address(0)) revert CampaignAlreadyStarted();
        _targetVaultActions(_prepareHandler(subject, users, config), config.maxDonation != 0, new bytes4[](0));
    }

    function _targetVaultActions(VaultHandler prepared, bool donations, bytes4[] memory extra) internal {
        if (address(handler) != address(0)) revert CampaignAlreadyStarted();
        handler = prepared;
        vault = handler.vault();
        asset = IERC20(vault.asset());
        uint256 base = donations ? 6 : 5;
        requiredActions = new bytes4[](base + extra.length);
        for (uint256 i; i < extra.length; ++i) {
            requiredActions[base + i] = extra[i];
        }
        requiredActions[0] = handler.deposit.selector;
        requiredActions[1] = handler.mint.selector;
        requiredActions[2] = handler.withdraw.selector;
        requiredActions[3] = handler.redeem.selector;
        requiredActions[4] = handler.checkConversions.selector;
        if (donations) requiredActions[5] = handler.donate.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: requiredActions}));
        invariant_vaultAccounting();
    }

    function _prepareHandler(IERC4626 subject, address[] memory users, VaultConfig memory config)
        internal
        returns (VaultHandler prepared)
    {
        prepared = new VaultHandler(subject, users, config);
        _approveVault(subject, users);
    }

    function _approveVault(IERC4626 subject, address[] memory users) internal {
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
        handler.checkAccounting();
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
        assertEq(vault.totalSupply(), handler.outsideShares(), "unredeemed actor shares");
        invariant_vaultAccounting();
    }
}
