// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";
import {ERC4626Campaign} from "invariantkit-foundry/ERC4626Campaign.sol";
import {VaultConfig} from "invariantkit-foundry/VaultHandler.sol";
import {ERC20Allowance} from "invariantkit/erc20/ERC20Allowance.sol";

contract LocalAsset is ERC20 {
    constructor() ERC20("Local Dollar", "LD") {
        _mint(msg.sender, 10_000_000e6);
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

contract LocalVault is ERC4626 {
    constructor(LocalAsset token) ERC4626(token) ERC20("Vault Share", "VS") {}

    function _decimalsOffset() internal pure override returns (uint8) {
        return 3;
    }
}

contract LocalVaultTest is ERC4626Campaign {
    function setUp() public {
        LocalAsset token = new LocalAsset();
        LocalVault subject = new LocalVault(token);
        address[] memory users = new address[](3);
        users[0] = makeAddr("Alice");
        users[1] = makeAddr("Bob");
        users[2] = makeAddr("Carol");

        token.approve(address(subject), type(uint256).max);
        subject.deposit(10_000e6, address(this));
        subject.deposit(50e6, users[0]);
        for (uint256 i; i < users.length; ++i) {
            token.transfer(users[i], (i + 1) * 1_000_000e6);
        }

        _startVaultCampaign(
            IERC4626(address(subject)),
            users,
            VaultConfig({
                maxAssets: 1_000e6,
                maxShares: 1_000e9,
                maxDonation: 10e6,
                shareApproval: ERC20Allowance.MaxApproval.Preserve
            })
        );
    }

    function test_existingShareholderSurvivesCloseout() public {
        assertEq(vault.decimals(), 9);
        assertEq(handler.expectedShares(handler.actor(0)), 50e9);
        handler.deposit(1, 0, 1);
        handler.mint(1, 2, 0);
        handler.donate(1, 0);
        handler.withdraw(1, 2, 0, 1);
        handler.redeem(1, 0, 1, 2);
        handler.checkConversions(1, 1);
        this.afterInvariant();
        assertEq(vault.totalSupply(), 10_000e9);
        assertEq(vault.balanceOf(address(this)), 10_000e9);
    }
}
