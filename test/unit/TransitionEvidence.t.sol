// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TransitionEvidence as E} from "../../foundry/TransitionEvidence.sol";
import {TokenActors} from "../../foundry/TokenActors.sol";
import {Test} from "forge-std/Test.sol";

contract EarlyReturnHandler is TokenActors {
    constructor(address[] memory users) TokenActors(address(1), users) {}

    function move() external record {
        return;
    }
}

contract TransitionEvidenceTest is Test {
    E.Counts private counts;
    address private constant TARGET = address(1);

    function observe(address actual, E.Outcome outcome) external {
        E.observe(counts, TARGET, actual, outcome);
    }

    function finish(E.Outcome required) external {
        E.Context memory context = E.Context("local.move", "Token.sol:Token#asset@v1", TARGET, address(this));
        E.Check memory spec = E.Check("Handler.move", "move()", "holder", "funded", "balances checked", required);
        E.endSequence(context, spec, counts);
    }

    function test_earlyReturnPassesLegacyCountButCannotEarnTransitionCredit() public {
        address[] memory users = new address[](3);
        users[0] = address(2);
        users[1] = address(3);
        users[2] = address(4);
        EarlyReturnHandler handler = new EarlyReturnHandler(users);
        handler.measure(TARGET);
        handler.move();
        assertEq(handler.completed(handler.move.selector), 1);
        counts = handler.counts(handler.move.selector);
        assertEq(counts.attempts, 0);
        vm.expectPartialRevert(E.MissingTransition.selector);
        this.finish(E.Outcome.Changed);
    }

    function test_attemptsAndSkipsCannotSatisfyAnyGate() public {
        this.observe(TARGET, E.Outcome.Attempted);
        this.observe(TARGET, E.Outcome.Skipped);
        assertEq(counts.skipped, 1);
        assertEq(counts.attempts, 1);
        for (uint256 i = 1; i <= 3; ++i) {
            vm.expectPartialRevert(E.MissingTransition.selector);
            this.finish(E.Outcome(i));
        }
    }

    function test_wrongTargetDoesNotEarnCredit() public {
        vm.expectRevert(E.WrongTransitionTarget.selector);
        this.observe(address(2), E.Outcome.Changed);
        assertEq(counts.attempts, 0);
        assertEq(counts.changed, 0);
    }

    function test_eachGateRequiresItsOwnOutcome() public {
        this.observe(TARGET, E.Outcome.Denied);
        this.finish(E.Outcome.Denied);
        vm.expectPartialRevert(E.MissingTransition.selector);
        this.finish(E.Outcome.NoOp);
        this.observe(TARGET, E.Outcome.NoOp);
        this.finish(E.Outcome.NoOp);
        vm.expectPartialRevert(E.MissingTransition.selector);
        this.finish(E.Outcome.Changed);
        this.observe(TARGET, E.Outcome.Changed);
        this.finish(E.Outcome.Changed);
        assertEq(counts.attempts, 3);
    }

    function test_attemptedAndSkippedAreInvalidRequirements() public {
        vm.expectRevert(E.InvalidTransition.selector);
        this.finish(E.Outcome.Attempted);
        vm.expectRevert(E.InvalidTransition.selector);
        this.finish(E.Outcome.Skipped);
    }
}
