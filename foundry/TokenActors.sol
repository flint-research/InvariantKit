// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TransitionEvidence as E} from "./TransitionEvidence.sol";
import {CommonBase} from "forge-std/Base.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Each operation can choose an owner, a delegate and a separate recipient.
abstract contract TokenActors is CommonBase {
    error InsufficientActors();
    error InvalidActor(address user);

    address[] internal actors;
    mapping(address => uint256) internal position;
    mapping(bytes4 => uint256) public completed;

    address private immutable controller = msg.sender;
    address private measuredTarget;
    mapping(bytes4 => E.Counts) private observations;

    function measure(address target) external {
        require(msg.sender == controller && measuredTarget == address(0) && target != address(0));
        measuredTarget = target;
    }

    function counts(bytes4 action) external view returns (E.Counts memory) {
        return observations[action];
    }

    function _observe(address actual, E.Outcome outcome, function() internal view verify) internal {
        if (measuredTarget == address(0)) return;
        verify();
        E.observe(observations[msg.sig], measuredTarget, actual, outcome);
    }

    constructor(address token, address[] memory users) {
        if (users.length < 3) revert InsufficientActors();
        for (uint256 i; i < users.length; ++i) {
            address user = users[i];
            if (user == address(0) || user == token || user == address(this) || position[user] != 0) {
                revert InvalidActor(user);
            }
            position[user] = i + 1;
        }
        actors = users;
    }

    modifier record() {
        _;
        ++completed[msg.sig];
    }

    function _others(address owner, uint256 seed) internal view returns (address delegate, address recipient) {
        uint256 n = actors.length;
        uint256 first = seed % (n - 1);
        uint256 second = (seed / (n - 1)) % (n - 2);
        if (second >= first) ++second;
        return (actors[(position[owner] + first) % n], actors[(position[owner] + second) % n]);
    }
}

abstract contract TokenCampaign is Test {
    error MissingTokenAction(bytes4 action);
    error TokenCampaignAlreadyStarted();

    TokenActors private actions;
    bytes4[] private required;

    function _targetTokenActions(TokenActors target, bytes4[] memory selectors) internal {
        if (address(actions) != address(0)) revert TokenCampaignAlreadyStarted();
        actions = target;
        required = selectors;
        targetContract(address(target));
        targetSelector(FuzzSelector({addr: address(target), selectors: selectors}));
    }

    E.Context private context;

    function _measureTokenActions(string memory propertyId, string memory target, address deployed) internal {
        actions.measure(deployed);
        context = E.Context(propertyId, target, deployed, address(actions));
    }

    function _requireTransition(bytes4 selector, E.Check memory spec) internal {
        E.endSequence(context, spec, actions.counts(selector));
    }

    function afterInvariant() public virtual {
        for (uint256 i; i < required.length; ++i) {
            if (actions.completed(required[i]) == 0) revert MissingTokenAction(required[i]);
        }
    }
}
