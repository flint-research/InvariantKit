// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20Campaign, ERC20Handler} from "../../foundry/ERC20Campaign.sol";
import {TransitionEvidence as E} from "../../foundry/TransitionEvidence.sol";
import {TokenActors, TokenCampaign} from "../../foundry/TokenActors.sol";
import {ERC20Allowance} from "../../src/erc20/ERC20Allowance.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

contract ERC20InvariantTest is ERC20Campaign {
    TestAsset private subject;
    address[] private users;

    function setUp() public {
        subject = new TestAsset();
        users.push(makeAddr("Alice"));
        users.push(makeAddr("Bob"));
        users.push(makeAddr("Carol"));
        users.push(makeAddr("Dave"));
        subject.fund(users[0], 100);
        subject.fund(users[1], 500);
        subject.fund(address(this), 1_000);
        vm.prank(users[0]);
        subject.approve(users[1], 40);
        _startERC20Campaign(IERC20(address(subject)), users, 100, ERC20Allowance.MaxApproval.Preserve);
    }

    function test_existingAllowanceCanBeSpentAndReplaced() public {
        tokenHandler.spendFinite(0, 0, 9, 1);
        assertEq(subject.allowance(users[0], users[1]), 30);
        assertEq(subject.balanceOf(users[2]), 10);
        tokenHandler.spendMax(0, 0, 9);
        assertEq(subject.allowance(users[0], users[1]), type(uint256).max);
        tokenHandler.revoke(0, 0, 9);
        assertEq(subject.allowance(users[0], users[1]), 0);
        tokenHandler.transfer(0, 0, 79);
        assertEq(subject.balanceOf(users[0]), 0);
        tokenHandler.transferEdges(0, type(uint256).max, type(uint256).max);
        invariant_tokenAccounting();
        afterInvariant();
    }

    function test_mismatchedMaxApprovalPolicyFails() public {
        ERC20Handler other =
            new ERC20Handler(IERC20(address(subject)), users, 100, ERC20Allowance.MaxApproval.Decrement);
        other.spendMax(0, 0, 0);
        vm.expectPartialRevert(ERC20Allowance.AllowanceMismatch.selector);
        other.checkModel();
    }

    function test_detectsUnexpectedBalancesEvenWhenSupplyMatches() public {
        vm.prank(users[0]);
        subject.transfer(users[1], 1);
        vm.expectRevert(abi.encodeWithSelector(ERC20Handler.BalanceMismatch.selector, users[0], 100, 99));
        tokenHandler.checkModel();
    }

    function test_detectsUnrelatedSupplyChange() public {
        subject.fund(address(this), 1);
        vm.expectPartialRevert(ERC20Handler.SupplyMismatch.selector);
        tokenHandler.checkModel();
    }

    function test_rejectsUnfundedOrDuplicateActorsAndZeroCap() public {
        TestAsset empty = new TestAsset();
        vm.expectRevert(ERC20Handler.NoActorFunds.selector);
        new ERC20Handler(IERC20(address(empty)), users, 1, ERC20Allowance.MaxApproval.Preserve);
        vm.expectRevert(ERC20Handler.InvalidTransferLimit.selector);
        new ERC20Handler(IERC20(address(subject)), users, 0, ERC20Allowance.MaxApproval.Preserve);
        users[3] = users[2];
        vm.expectPartialRevert(TokenActors.InvalidActor.selector);
        new ERC20Handler(IERC20(address(subject)), users, 1, ERC20Allowance.MaxApproval.Preserve);
    }

    function test_denialCanReturnFalseButNeverTrue() public {
        bytes memory spend = abi.encodeCall(IERC20.transferFrom, (users[0], users[2], 1));
        vm.mockCall(address(subject), spend, abi.encode(false));
        tokenHandler.revoke(0, 0, 0);
        invariant_tokenAccounting();
        vm.mockCall(address(subject), spend, abi.encode(true));
        vm.expectRevert(ERC20Handler.RevokedSpendAccepted.selector);
        tokenHandler.revoke(0, 0, 0);
    }

    function test_checkedOutcomesExcludeSetupApprovalAndNoOps() public {
        tokenHandler.measure(address(subject));
        tokenHandler.transferEdges(0, 0, 0);
        tokenHandler.revoke(0, 0, 0);
        assertEq(tokenHandler.counts(tokenHandler.transferEdges.selector).noOp, 1);
        assertEq(tokenHandler.counts(tokenHandler.transferEdges.selector).changed, 0);
        assertEq(tokenHandler.counts(tokenHandler.revoke.selector).denied, 1);
        assertEq(tokenHandler.counts(tokenHandler.revoke.selector).changed, 0);
        assertEq(tokenHandler.counts(IERC20.approve.selector).attempts, 0);
        assertEq(tokenHandler.counts(tokenHandler.transfer.selector).changed, 0);
        tokenHandler.transfer(0, 0, 0);
        assertEq(tokenHandler.counts(tokenHandler.transfer.selector).changed, 1);
    }

    function test_wrongAssetIsRejectedEvenWithMatchingSelector() public {
        tokenHandler.measure(address(new TestAsset()));
        vm.expectRevert(E.WrongTransitionTarget.selector);
        tokenHandler.transfer(0, 0, 0);
        assertEq(tokenHandler.counts(tokenHandler.transfer.selector).attempts, 0);
        assertEq(subject.balanceOf(users[0]), 100);
    }

    function test_successfulReturnWithoutMovementFailsBeforeCredit() public {
        tokenHandler.measure(address(subject));
        vm.mockCall(address(subject), abi.encodeWithSelector(IERC20.transfer.selector), abi.encode(true));
        vm.expectPartialRevert(ERC20Handler.BalanceMismatch.selector);
        tokenHandler.transfer(0, 0, 0);
        assertEq(tokenHandler.counts(tokenHandler.transfer.selector).changed, 0);
    }

    function test_denialWithUnexpectedStateFailsBeforeCredit() public {
        tokenHandler.measure(address(subject));
        vm.prank(users[1]);
        subject.transfer(users[2], 1);
        vm.expectPartialRevert(ERC20Handler.BalanceMismatch.selector);
        tokenHandler.revoke(0, 0, 0);
        assertEq(tokenHandler.counts(tokenHandler.revoke.selector).denied, 0);
    }

    function test_requiresEveryAction() public {
        tokenHandler.transfer(1, 0, 1);
        vm.expectPartialRevert(TokenCampaign.MissingTokenAction.selector);
        this.afterInvariant();
    }
}
