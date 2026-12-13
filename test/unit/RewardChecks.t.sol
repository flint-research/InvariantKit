// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {RewardChecks as R} from "../../src/staking/RewardChecks.sol";
import {Test} from "forge-std/Test.sol";

contract RewardChecksTest is Test {
    function test_clipsToStartAndEnd() public pure {
        R.Schedule memory schedule = R.Schedule(10, 20, 7);
        assertEq(R.emission(schedule, 0, 10), 0);
        assertEq(R.emission(schedule, 20, 30), 0);
        assertEq(R.emission(schedule, 0, 30), 70);
        assertEq(R.emission(schedule, 9, 11), 7);
        assertEq(R.emission(schedule, 19, 20), 7);
        assertEq(R.emission(schedule, 15, 15), 0);
    }

    function testFuzz_intervalSplitIsAdditive(uint64 start, uint64 duration, uint128 rate, uint128 split) public pure {
        R.Schedule memory schedule = R.Schedule(start, uint256(start) + duration + 1, rate);
        uint256 end = type(uint256).max;
        assertEq(R.emission(schedule, 0, split) + R.emission(schedule, split, end), (uint256(duration) + 1) * rate);
    }

    function test_invalidSchedulesAndReversedTime() public {
        vm.expectRevert(R.InvalidSchedule.selector);
        this.emission(R.Schedule(4, 4, 5), 1, 4);
        vm.expectRevert(R.InvalidSchedule.selector);
        this.emission(R.Schedule(1, 3, type(uint256).max), 1, 3);
        vm.expectRevert(abi.encodeWithSelector(R.ReversedInterval.selector, 9, 8));
        this.emission(R.Schedule(1, 20, 1), 9, 8);
    }

    function test_dustOnlyPermitsUnderpayment() public {
        R.checkAccount(100, 60, 39, 1);
        vm.expectRevert(abi.encodeWithSelector(R.MissingRewards.selector, 2, 1));
        this.account(100, 60, 38, 1);
        vm.expectRevert(abi.encodeWithSelector(R.AccountOvercredited.selector, 100, 60, 41));
        this.account(100, 60, 41, 1);
    }

    function test_paidAndStillClaimableFailsWithoutOverflow() public {
        uint256 maximum = type(uint256).max;
        vm.expectRevert(abi.encodeWithSelector(R.AccountOvercredited.selector, maximum, maximum, 1));
        this.account(maximum, maximum, 1, maximum);
        vm.expectRevert(abi.encodeWithSelector(R.ExcessLiabilities.selector, maximum, maximum, 1));
        this.budget(R.Budget(maximum, maximum, maximum, 1, 0));
    }

    function test_unreleasedFundingCannotBackPrematureRewards() public {
        R.checkBudget(R.Budget(1000, 100, 80, 20, 920));
        vm.expectRevert(abi.encodeWithSelector(R.ExcessLiabilities.selector, 100, 80, 21));
        this.budget(R.Budget(1000, 100, 80, 21, 920));
        vm.expectRevert(abi.encodeWithSelector(R.EmissionExceedsFunding.selector, 1001, 1000));
        this.budget(R.Budget(1000, 1001, 80, 20, 920));
    }

    function test_custodyIncludesFutureAndIdleEmissions() public {
        vm.expectRevert(abi.encodeWithSelector(R.CustodyMismatch.selector, 920, 20));
        this.budget(R.Budget(1000, 100, 80, 20, 20));
    }

    function emission(R.Schedule memory schedule, uint256 from, uint256 to) external pure {
        R.emission(schedule, from, to);
    }

    function account(uint256 entitlement, uint256 paid, uint256 claimable, uint256 allowedDust) external pure {
        R.checkAccount(entitlement, paid, claimable, allowedDust);
    }

    function budget(R.Budget memory value) external pure {
        R.checkBudget(value);
    }
}
