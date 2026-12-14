// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC4626Campaign} from "./ERC4626Campaign.sol";
import {VaultConfig} from "./VaultHandler.sol";
import {SharePolicy, VaultShareHandler} from "./VaultShareHandler.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

/// @notice Opt into exact share transfers or checked transfer denials on a direct-custody vault.
abstract contract ERC4626ShareCampaign is ERC4626Campaign {
    VaultShareHandler internal shareHandler;

    function _startVaultShareCampaign(
        IERC4626 subject,
        address[] memory users,
        VaultConfig memory config,
        SharePolicy policy
    ) internal {
        if (address(handler) != address(0)) revert CampaignAlreadyStarted();
        shareHandler = new VaultShareHandler(subject, users, config, policy);
        _approveVault(subject, users);
        bytes4[] memory extra = new bytes4[](policy == SharePolicy.Transferable ? 5 : 4);
        extra[0] = shareHandler.transferShares.selector;
        extra[1] = shareHandler.spendFiniteShares.selector;
        extra[2] = shareHandler.spendMaxShares.selector;
        extra[3] = shareHandler.revokeShares.selector;
        if (policy == SharePolicy.Transferable) extra[4] = shareHandler.depositTransferRedeem.selector;
        _targetVaultActions(shareHandler, config.maxDonation != 0, extra);
    }
}
