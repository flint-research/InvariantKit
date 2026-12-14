// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CustomAdapter} from "invariantkit-foundry/CustomCampaign.sol";
import {TransitionEvidence as E} from "invariantkit-foundry/TransitionEvidence.sol";
import {JobEscrow} from "../src/JobEscrow.sol";

abstract contract EscrowAdapter is CustomAdapter {
    address internal constant PAYER = address(0x1001);
    address internal constant REVIEWER = address(0x1002);
    uint256 private constant BUDGET = 1_000_000 ether;
    JobEscrow internal immutable escrow;

    // Amounts, deadlines, roles and expected payments come from fixture inputs.
    enum Status {
        Empty,
        Funded,
        Approved,
        Paid,
        Refunded
    }

    struct Record {
        uint256 id;
        uint256 amount;
        uint256 deadline;
        Status status;
    }
    Record[2] internal ledger;
    uint256[2] private earned;
    uint256 private balance = BUDGET;
    uint256 private issued;

    error WrongJob(uint256 id);
    error WrongPayment(address actor);
    error WrongCustody(uint256 expected, uint256 observed);

    constructor() CustomAdapter(address(new JobEscrow(PAYER, REVIEWER))) {
        escrow = JobEscrow(subject);
        vm.deal(PAYER, BUDGET);
    }

    function _worker(uint256 slot) private pure returns (address) {
        return address(uint160(0x2001 + slot));
    }

    function _pending(uint256 slot) private view returns (bool) {
        Status state = ledger[slot].status;
        return state == Status.Funded || state == Status.Approved;
    }

    function remaining() public view override returns (uint256 count) {
        for (uint256 i; i < 2; ++i) {
            if (_pending(i)) ++count;
        }
    }

    function checkState() public view override {
        require(escrow.payer() == PAYER && escrow.reviewer() == REVIEWER, "roles");
        uint256 due;
        for (uint256 i; i < 2; ++i) {
            Record memory job = ledger[i];
            if (_worker(i).balance != earned[i]) revert WrongPayment(_worker(i));
            if (job.id == 0) continue;
            (address worker, uint256 amount, uint256 deadline, JobEscrow.Stage stage) = escrow.jobs(job.id);
            if (
                worker != _worker(i) || amount != job.amount || deadline != job.deadline
                    || uint256(stage) != uint256(job.status)
            ) revert WrongJob(job.id);
            if (_pending(i)) due += job.amount;
        }
        if (PAYER.balance != balance) revert WrongPayment(PAYER);
        if (REVIEWER.balance != 0) revert WrongPayment(REVIEWER);
        if (subject.balance != due) revert WrongCustody(due, subject.balance);
        require(escrow.outstanding() == due, "reported obligations");
        require(balance + earned[0] + earned[1] + due == BUDGET, "conservation");
    }

    function _atLeast(uint256 time) private {
        if (vm.getBlockTimestamp() < time) vm.warp(time);
    }

    function _claim(uint256 slot) private {
        Record storage job = ledger[slot];
        vm.prank(_worker(slot));
        escrow.claim(job.id);
        earned[slot] += job.amount;
        job.status = Status.Paid;
        checkState();
    }

    function _refund(uint256 slot) private {
        Record storage job = ledger[slot];
        vm.prank(PAYER);
        escrow.refund(job.id);
        balance += job.amount;
        job.status = Status.Refunded;
        checkState();
    }

    function _settle(uint256 slot) private {
        if (ledger[slot].status == Status.Approved) {
            _claim(slot);
        } else if (ledger[slot].status == Status.Funded) {
            _atLeast(ledger[slot].deadline);
            _refund(slot);
        }
    }

    function _closeOne() internal override {
        _settle(_pending(0) ? 0 : 1);
    }

    function _fund(uint256 slot, uint256 seed) private {
        _settle(slot);
        uint256 amount = 1 + slot * 1 ether + seed % 1 ether;
        uint256 deadline = vm.getBlockTimestamp() + 2 + (seed >> 128) % 7 days;
        uint256 id = ++issued;
        vm.prank(PAYER);
        escrow.fund{value: amount}(id, _worker(slot), deadline);
        ledger[slot] = Record(id, amount, deadline, Status.Funded);
        balance -= amount;
        checkState();
    }

    function _funded(uint256 slot, uint256 seed) private returns (Record memory) {
        if (ledger[slot].status != Status.Funded || ledger[slot].deadline <= vm.getBlockTimestamp()) {
            _fund(slot, seed);
        }
        return ledger[slot];
    }

    function _approve(uint256 slot) private {
        vm.prank(REVIEWER);
        escrow.approve(ledger[slot].id);
        ledger[slot].status = Status.Approved;
        checkState();
    }

    function _actFundPair(uint256 seed) internal returns (address, E.Outcome) {
        _settle(0);
        _settle(1);
        _fund(0, seed);
        _fund(1, seed >> 64);
        return (address(escrow), E.Outcome.Changed);
    }

    function _actApprove(uint256 seed) internal returns (address, E.Outcome) {
        uint256 slot = seed % 2;
        Record memory job = _funded(slot, seed);
        _atLeast(job.deadline - 1);
        bytes memory request = abi.encodeCall(JobEscrow.refund, (job.id));
        _expectDenied(PAYER, request, abi.encodeWithSelector(JobEscrow.TooEarly.selector));
        _approve(slot);
        _atLeast(job.deadline);
        _expectDenied(PAYER, request, abi.encodeWithSelector(JobEscrow.WrongStage.selector));
        return (address(escrow), E.Outcome.Changed);
    }

    function _actClaim(uint256 seed) internal returns (address, E.Outcome) {
        uint256 slot = seed % 2;
        if (!_pending(1 - slot)) _fund(1 - slot, seed >> 1);
        if (ledger[slot].status != Status.Approved) {
            _funded(slot, seed);
            _approve(slot);
        }
        _atLeast(ledger[slot].deadline);
        _claim(slot);
        return (address(escrow), E.Outcome.Changed);
    }

    function _actReplay(uint256 seed) internal returns (address, E.Outcome) {
        uint256 slot = seed % 2;
        if (ledger[slot].status != Status.Paid) _actClaim(seed);
        _expectDenied(
            _worker(slot),
            abi.encodeCall(JobEscrow.claim, (ledger[slot].id)),
            abi.encodeWithSelector(JobEscrow.WrongStage.selector)
        );
        return (address(escrow), E.Outcome.Denied);
    }

    function _actWrongReviewer(uint256 seed) internal returns (address, E.Outcome) {
        uint256 slot = seed % 2;
        Record memory job = _funded(slot, seed);
        _expectDenied(
            _worker(slot),
            abi.encodeCall(JobEscrow.approve, (job.id)),
            abi.encodeWithSelector(JobEscrow.Unauthorized.selector)
        );
        return (address(escrow), E.Outcome.Denied);
    }

    function _actDeadline(uint256 seed) internal returns (address, E.Outcome) {
        Record memory job = _funded(seed % 2, seed);
        _atLeast(job.deadline);
        _expectDenied(
            REVIEWER, abi.encodeCall(JobEscrow.approve, (job.id)), abi.encodeWithSelector(JobEscrow.TooLate.selector)
        );
        return (address(escrow), E.Outcome.Denied);
    }

    function _actRefund(uint256 seed) internal returns (address, E.Outcome) {
        Record memory job = _funded(seed % 2, seed);
        _atLeast(job.deadline);
        _refund(seed % 2);
        return (address(escrow), E.Outcome.Changed);
    }

    function _actLateRefund(uint256 seed) internal returns (address, E.Outcome) {
        Record memory job = _funded(seed % 2, seed);
        _atLeast(job.deadline + 1);
        _expectDenied(
            REVIEWER, abi.encodeCall(JobEscrow.approve, (job.id)), abi.encodeWithSelector(JobEscrow.TooLate.selector)
        );
        _refund(seed % 2);
        return (address(escrow), E.Outcome.Changed);
    }
}
