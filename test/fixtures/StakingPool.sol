// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TestAsset} from "./TestERC20.sol";

/// @dev The pool checkpoints a global reward index lazily. Idle emissions stay in custody.
contract StakingPool {
    uint256 private constant SCALE = 1e18;
    TestAsset public immutable principal;
    TestAsset public immutable reward;
    uint256 public immutable end;
    uint256 public immutable rate;
    uint256 public totalStaked;
    uint256 private lastUpdate;
    uint256 private index;
    mapping(address => uint256) public staked;
    mapping(address => uint256) private checkpoint;
    mapping(address => uint256) private pending;

    constructor(TestAsset principal_, TestAsset reward_, uint256 start_, uint256 end_, uint256 rate_) {
        principal = principal_;
        reward = reward_;
        lastUpdate = start_;
        end = end_;
        rate = rate_;
    }

    function stake(uint256 amount) external {
        _settle(msg.sender);
        totalStaked += amount;
        staked[msg.sender] += amount;
        require(principal.transferFrom(msg.sender, address(this), amount));
    }

    function unstake(uint256 amount) external {
        _settle(msg.sender);
        totalStaked -= amount;
        staked[msg.sender] -= amount;
        require(principal.transfer(msg.sender, amount));
    }

    function claim() external {
        _settle(msg.sender);
        uint256 amount = pending[msg.sender];
        pending[msg.sender] = 0;
        require(reward.transfer(msg.sender, amount));
    }

    function earned(address who) public view returns (uint256) {
        return pending[who] + staked[who] * (_currentIndex() - checkpoint[who]) / SCALE;
    }

    function _currentIndex() private view returns (uint256) {
        uint256 until = block.timestamp < end ? block.timestamp : end;
        if (totalStaked == 0 || until <= lastUpdate) return index;
        return index + (until - lastUpdate) * rate * SCALE / totalStaked;
    }

    function _settle(address who) private {
        pending[who] = earned(who);
        index = _currentIndex();
        checkpoint[who] = index;
        if (block.timestamp > lastUpdate) lastUpdate = block.timestamp < end ? block.timestamp : end;
    }
}
