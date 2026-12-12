// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {RewardChecks as R} from "../../src/staking/RewardChecks.sol";
import {StakingPool} from "../fixtures/StakingPool.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {CommonBase} from "forge-std/Base.sol";
import {Test} from "forge-std/Test.sol";

contract StakingInvariantTest is Test {
    // Divisible by every possible total stake (1..12), giving an exact reference without rounding slack.
    uint256 private constant RATE = 27_720;
    uint256 private constant DURATION = 1 days;

    TestAsset private principal;
    TestAsset private reward;
    StakingPool private pool;
    StakingHandler private handler;

    function setUp() public {
        principal = new TestAsset();
        reward = new TestAsset();
        uint256 start = block.timestamp + 10;
        pool = new StakingPool(principal, reward, start, start + DURATION, RATE);
        reward.fund(address(pool), RATE * DURATION);
        handler = new StakingHandler(pool, R.Schedule(start, start + DURATION, RATE));
        for (uint256 i; i < 3; ++i) {
            address who = handler.actor(i);
            principal.fund(who, 4);
            vm.prank(who);
            require(principal.approve(address(pool), type(uint256).max));
        }
        handler.stake(0, 0);
        targetContract(address(handler));
    }

    function invariant_rewardsAndPrincipalReconcile() public view {
        uint256 paid;
        uint256 claimable;
        uint256 principalSum;
        for (uint256 i; i < 3; ++i) {
            address who = handler.actor(i);
            uint256 stake = handler.balance(who);
            assertEq(pool.staked(who), stake);
            assertEq(principal.balanceOf(who) + stake, 4);
            principalSum += stake;
            uint256 received = reward.balanceOf(who);
            uint256 earned = pool.earned(who);
            R.checkAccount(handler.entitlement(who), received, earned, 0);
            paid += received;
            claimable += earned;
        }
        assertEq(pool.totalStaked(), principalSum);
        assertEq(principal.balanceOf(address(pool)), principalSum);
        R.checkBudget(R.Budget(RATE * DURATION, handler.released(), paid, claimable, reward.balanceOf(address(pool))));
        assertEq(paid + claimable, handler.released());
    }

    function afterInvariant() public {
        assertGt(handler.released(), 0, "no active emissions");
        assertGt(handler.withdrawn(), 0, "no unstaking");
        assertGt(handler.claimed(), 0, "no paid claims");
        for (uint256 i; i < 3; ++i) {
            address who = handler.actor(i);
            uint256 amount = pool.staked(who);
            if (amount > 0) handler.unstake(i, amount - 1);
            handler.claim(i);
            assertEq(pool.earned(who), 0);
        }
        assertEq(pool.totalStaked(), 0);
        invariant_rewardsAndPrincipalReconcile();
    }

    function test_noRetroactiveRewardOnJoinAndNoDoubleClaim() public {
        handler.advance(19); // Ten active seconds.
        handler.stake(1, 0);
        handler.advance(9);
        handler.claim(1);
        handler.claim(1);
        assertEq(reward.balanceOf(handler.actor(1)), RATE * 5);
        assertEq(pool.earned(handler.actor(0)), RATE * 15);
        invariant_rewardsAndPrincipalReconcile();
    }

    function test_idleIntervalDoesNotReachNextStaker() public {
        handler.unstake(0, 0);
        handler.advance(99);
        handler.stake(2, 1);
        handler.advance(9);
        handler.claim(2);
        assertEq(reward.balanceOf(handler.actor(2)), RATE * 10);
        this.afterInvariant();
    }

    function test_endClampsAccrualAndPrincipalStillExits() public {
        for (uint256 i; i < 14; ++i) {
            handler.advance(2 hours - 1);
        }
        handler.unstake(0, 0);
        handler.claim(0);
        assertEq(reward.balanceOf(handler.actor(0)), RATE * DURATION);
        this.afterInvariant();
    }
}

contract StakingHandler is CommonBase {
    StakingPool private immutable pool;
    R.Schedule private schedule;
    uint256 private total;
    mapping(address => uint256) public balance;
    mapping(address => uint256) public entitlement;
    uint256 public released;
    uint256 public withdrawn;
    uint256 public claimed;

    constructor(StakingPool pool_, R.Schedule memory schedule_) {
        pool = pool_;
        schedule = schedule_;
    }

    function actor(uint256 index) public pure returns (address) {
        return address(uint160(0xB100 + index % 3));
    }

    function stake(uint256 index, uint256 seed) external {
        address who = actor(index);
        if (balance[who] == 4) return;
        uint256 amount = 1 + seed % (4 - balance[who]);
        vm.prank(who);
        pool.stake(amount);
        balance[who] += amount;
        total += amount;
    }

    function unstake(uint256 index, uint256 seed) external {
        address who = actor(index);
        uint256 available = balance[who];
        if (available == 0) return;
        uint256 amount = 1 + seed % available;
        vm.prank(who);
        pool.unstake(amount);
        balance[who] -= amount;
        total -= amount;
        withdrawn += amount;
    }

    function advance(uint256 seed) external {
        uint256 until = block.timestamp + 1 + seed % 2 hours;
        uint256 amount = R.emission(schedule, block.timestamp, until);
        // Allocate each interval directly to its participants, without using the pool's index.
        if (total > 0) {
            released += amount;
            for (uint256 i; i < 3; ++i) {
                address who = actor(i);
                entitlement[who] += amount * balance[who] / total;
            }
        }
        vm.warp(until);
    }

    function claim(uint256 index) external {
        address who = actor(index);
        TestAsset token = pool.reward();
        uint256 beforeBalance = token.balanceOf(who);
        vm.prank(who);
        pool.claim();
        claimed += token.balanceOf(who) - beforeBalance;
    }
}
