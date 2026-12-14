// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TransitionEvidence as E} from "invariantkit-foundry/TransitionEvidence.sol";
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
        _measureTokenActions(
            "openzeppelin.erc20", "test/LocalVault.t.sol:LocalAsset#local-token@oz-5.2.0", address(subject)
        );
    }

    function afterInvariant() public override {
        super.afterInvariant();
        _requireTransition(
            tokenHandler.transfer.selector,
            E.Check(
                "ERC20Handler.transfer",
                "transfer(address,uint256)",
                "holder",
                "positive amount within balance, distinct recipient",
                "sender and recipient deltas, allowances and supply",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            tokenHandler.transferEdges.selector,
            E.Check(
                "ERC20Handler.transferEdges",
                "transfer(address,uint256)",
                "holder",
                "zero amount to a distinct recipient",
                "zero and self transfers preserve balances, allowances and supply",
                E.Outcome.NoOp
            )
        );
        _requireTransition(
            tokenHandler.spendFinite.selector,
            E.Check(
                "ERC20Handler.spendFinite",
                "transferFrom(address,address,uint256)",
                "spender",
                "positive amount covered by finite approval",
                "exact balance deltas and allowance decrement",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            tokenHandler.spendMax.selector,
            E.Check(
                "ERC20Handler.spendMax",
                "transferFrom(address,address,uint256)",
                "spender",
                "positive amount covered by maximum approval",
                "exact balance deltas and preserved maximum approval",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            tokenHandler.revoke.selector,
            E.Check(
                "ERC20Handler.revoke",
                "transferFrom(address,address,uint256)",
                "revoked spender",
                "funded owner, approval reset to zero",
                "rejection preserves balances, zero approval and supply",
                E.Outcome.Denied
            )
        );
    }
}
