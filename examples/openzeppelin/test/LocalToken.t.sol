// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {LocalAsset} from "./LocalVault.t.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
import {ERC20Campaign} from "invariantkit-foundry/ERC20Campaign.sol";
import {ERC20Allowance} from "invariantkit/erc20/ERC20Allowance.sol";

contract LocalTokenTest is ERC20Campaign {
    function setUp() public {
        LocalAsset subject = new LocalAsset();
        address[] memory users = new address[](3);
        users[0] = makeAddr("Alice");
        users[1] = makeAddr("Bob");
        users[2] = makeAddr("Carol");
        subject.transfer(users[0], 50_000e6);
        subject.transfer(users[1], 20e6);

        _startERC20Campaign(IERC20(address(subject)), users, 1_000e6, ERC20Allowance.MaxApproval.Preserve);
    }
}
