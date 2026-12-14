// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TransitionEvidence as E} from "./TransitionEvidence.sol";
import {CommonBase} from "forge-std/Base.sol";
import {Test} from "forge-std/Test.sol";

/// @notice Project-owned adapters implement the model, checked actions and one closeout step.
abstract contract CustomAdapter is CommonBase {
    error MissingSubject();
    error UnexpectedOutcome();
    error OnlyCampaign();
    error CloseoutLimit(uint256 remaining);
    error NoProgress(uint256 beforeStep, uint256 afterStep);

    address public immutable subject;
    address private immutable campaign;
    mapping(bytes4 => E.Counts) private observations;

    constructor(address target) {
        if (target.code.length == 0) revert MissingSubject();
        subject = target;
        campaign = msg.sender;
    }

    /// @dev Compare the deployed application to independent expected state.
    function checkState() public view virtual;

    /// @dev Count outstanding obligations. Each closeout step must reduce this count.
    function remaining() public view virtual returns (uint256);

    function _closeOne() internal virtual;

    function counts(bytes4 action) external view returns (E.Counts memory) {
        return observations[action];
    }

    /// @dev For applications with an exact revert contract. Check the same ledger on both sides.
    function _expectDenied(address actor, bytes memory request, bytes memory expectedRevert) internal {
        checkState();
        vm.prank(actor);
        (bool success, bytes memory reason) = subject.call(request);
        if (success || expectedRevert.length == 0 || keccak256(reason) != keccak256(expectedRevert)) {
            revert UnexpectedOutcome();
        }
        checkState();
    }

    function _exercise(function(uint256) internal returns (address, E.Outcome) step, uint256 seed) internal {
        (address actual, E.Outcome outcome) = step(seed);
        checkState();
        E.observe(observations[msg.sig], subject, actual, outcome);
    }

    /// @dev The bound counts resolver steps, not elapsed time or EVM calls.
    function finish(uint256 limit) external {
        if (msg.sender != campaign) revert OnlyCampaign();
        checkState();
        uint256 pending = remaining();
        for (uint256 i; pending != 0 && i < limit; ++i) {
            _closeOne();
            checkState();
            uint256 next = remaining();
            if (next >= pending) revert NoProgress(pending, next);
            pending = next;
        }
        if (pending != 0) revert CloseoutLimit(pending);
    }
}

/// @notice Register a single model and one checked outcome per randomized selector.
abstract contract CustomCampaign is Test {
    error InvalidCampaign();

    CustomAdapter private adapter;
    E.Context private context;
    uint256 private closeoutSteps;
    bytes4[] private actions;
    E.Check[] private checks;

    function _register(bytes4 action, E.Check memory spec) internal {
        if (address(adapter) != address(0)) revert InvalidCampaign();
        for (uint256 i; i < actions.length; ++i) {
            if (actions[i] == action) revert InvalidCampaign();
        }
        actions.push(action);
        checks.push(spec);
    }

    function _startCustomCampaign(CustomAdapter model, string memory propertyId, string memory target, uint256 limit)
        internal
    {
        if (actions.length == 0 || address(adapter) != address(0)) revert InvalidCampaign();
        adapter = model;
        context = E.Context(propertyId, target, model.subject(), address(model));
        closeoutSteps = limit;
        targetContract(address(model));
        targetSelector(FuzzSelector({addr: address(model), selectors: actions}));
        model.checkState();
    }

    function invariant_customState() public view {
        adapter.checkState();
    }

    function afterInvariant() public {
        // Closeout cannot supply a missing randomized observation.
        for (uint256 i; i < actions.length; ++i) {
            E.endSequence(context, checks[i], adapter.counts(actions[i]));
        }
        adapter.finish(closeoutSteps);
    }
}
