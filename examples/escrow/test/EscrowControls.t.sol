// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {CustomAdapter} from "invariantkit-foundry/CustomCampaign.sol";
import {EscrowAdapter} from "./EscrowAdapter.sol";
import {EscrowHandler} from "./EscrowGenerated.t.sol";
import {JobEscrow} from "../src/JobEscrow.sol";

// Local controls with the same storage and roles as the fixture.
contract ShortPayment is JobEscrow {
    constructor() JobEscrow(address(0x1001), address(0x1002)) {}

    function _pay(address recipient, uint256 amount) internal override {
        super._pay(recipient, amount - 1);
    }
}

contract InclusiveApproval is JobEscrow {
    constructor() JobEscrow(address(0x1001), address(0x1002)) {}

    function approve(uint256 id) external override {
        if (block.timestamp > jobs[id].deadline) revert TooLate();
        jobs[id].stage = Stage.Approved;
    }
}

contract EscrowControlsTest is Test {
    EscrowHandler private handler;
    JobEscrow private escrow;

    function setUp() public {
        handler = new EscrowHandler();
        escrow = JobEscrow(handler.subject());
        handler.actFundPair(42);
    }

    function _snapshot(uint256 id) private view returns (bytes32) {
        (address worker, uint256 amount, uint256 deadline, JobEscrow.Stage stage) = escrow.jobs(id);
        return keccak256(abi.encode(worker, amount, deadline, stage));
    }

    function test_approvalRetainsCustodyAndClaimPaysExactlyOnce() public {
        bytes32 sibling = _snapshot(2);
        (address worker, uint256 amount, uint256 deadline,) = escrow.jobs(1);
        assertEq(amount, 43);
        assertEq(escrow.outstanding(), 1 ether + 44);
        handler.actApprove(0);
        assertEq(vm.getBlockTimestamp(), deadline);
        assertEq(address(escrow).balance, 1 ether + 44);
        assertEq(worker.balance, 0);
        handler.actClaim(0);
        assertEq(worker.balance, 43);
        handler.actReplay(0);
        assertEq(worker.balance, 43);
        assertEq(escrow.outstanding(), 1 ether + 1);
        assertEq(_snapshot(2), sibling);
        assertEq(handler.counts(handler.actReplay.selector).denied, 1);
    }

    function test_approvalDeniedAtEqualityWithoutChangingEitherJob() public {
        (,, uint256 deadline,) = escrow.jobs(1);
        bytes32 first = _snapshot(1);
        bytes32 second = _snapshot(2);
        handler.actDeadline(0);
        assertEq(vm.getBlockTimestamp(), deadline);
        assertEq(_snapshot(1), first);
        assertEq(_snapshot(2), second);
        assertEq(escrow.outstanding(), 1 ether + 44);
    }

    function test_refundAtEquality() public {
        (,, uint256 deadline,) = escrow.jobs(1);
        uint256 beforeBalance = escrow.payer().balance;
        handler.actRefund(0);
        assertEq(vm.getBlockTimestamp(), deadline);
        assertEq(escrow.payer().balance, beforeBalance + 43);
    }

    function test_refundOneSecondLate() public {
        (,, uint256 deadline,) = escrow.jobs(2);
        handler.actLateRefund(1);
        assertEq(vm.getBlockTimestamp(), deadline + 1);
        assertEq(escrow.outstanding(), 43);
    }

    function test_closeoutClaimsApprovedAndRefundsUnapproved() public {
        handler.actApprove(0);
        vm.expectRevert(abi.encodeWithSelector(CustomAdapter.CloseoutLimit.selector, 1));
        handler.finish(1);
        assertEq(handler.remaining(), 2);
        handler.finish(2);
        assertEq(handler.remaining(), 0);
        assertEq(address(escrow).balance, 0);
        assertEq(address(0x2001).balance, 43);
        assertEq(escrow.payer().balance, 1_000_000 ether - 43);
        assertEq(handler.counts(handler.actClaim.selector).attempts, 0);
        assertEq(handler.counts(handler.actRefund.selector).attempts, 0);
    }

    function test_detectsShortPaymentEvenWhenCustodyMatchesReportedTotal() public {
        vm.etch(address(escrow), address(new ShortPayment()).code);
        vm.expectRevert(abi.encodeWithSelector(EscrowAdapter.WrongPayment.selector, address(0x2001)));
        handler.actClaim(0);
        assertEq(handler.counts(handler.actClaim.selector).changed, 0);
    }

    function test_rejectsApprovalAtEquality() public {
        vm.etch(address(escrow), address(new InclusiveApproval()).code);
        vm.expectRevert(CustomAdapter.UnexpectedOutcome.selector);
        handler.actDeadline(0);
    }

    function test_unrelatedRevertCannotSatisfyDeadlineDenial() public {
        vm.mockCallRevert(
            address(escrow),
            abi.encodeCall(JobEscrow.approve, (1)),
            abi.encodeWithSelector(JobEscrow.Unauthorized.selector)
        );
        vm.expectRevert(CustomAdapter.UnexpectedOutcome.selector);
        handler.actDeadline(0);
        assertEq(handler.counts(handler.actDeadline.selector).denied, 0);
    }
}
