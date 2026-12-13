// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CommonBase} from "forge-std/Base.sol";
import {Test} from "forge-std/Test.sol";

/// @dev Each operation can choose an owner, a delegate and a separate recipient.
abstract contract TokenActors is CommonBase {
    error InsufficientActors();
    error InvalidActor(address user);

    address[] internal actors;
    mapping(address => uint256) internal position;
    mapping(bytes4 => uint256) public completed;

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

    function afterInvariant() public view {
        for (uint256 i; i < required.length; ++i) {
            if (actions.completed(required[i]) == 0) revert MissingTokenAction(required[i]);
        }
    }
}
