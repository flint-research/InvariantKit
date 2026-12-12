// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice Fixed-rate reward schedules. Time is in seconds and all amounts use reward token base units.
library RewardChecks {
    struct Schedule {
        uint256 start;
        uint256 end;
        uint256 rate;
    }

    struct Budget {
        uint256 funded;
        uint256 released;
        uint256 paid;
        uint256 claimable;
        uint256 custody;
    }

    error InvalidSchedule();
    error ReversedInterval(uint256 from, uint256 to);
    error AccountOvercredited(uint256 entitlement, uint256 paid, uint256 claimable);
    error MissingRewards(uint256 missing, uint256 allowedDust);
    error EmissionExceedsFunding(uint256 released, uint256 funded);
    error ExcessLiabilities(uint256 released, uint256 paid, uint256 claimable);
    error CustodyMismatch(uint256 expected, uint256 observed);

    /// @dev Intersect [from, to) with the schedule. The caller decides how to handle zero stake.
    function emission(Schedule memory schedule, uint256 from, uint256 to) internal pure returns (uint256) {
        if (schedule.end <= schedule.start || schedule.rate > type(uint256).max / (schedule.end - schedule.start)) {
            revert InvalidSchedule();
        }
        if (from > to) revert ReversedInterval(from, to);
        if (from < schedule.start) from = schedule.start;
        if (to > schedule.end) to = schedule.end;
        return to > from ? (to - from) * schedule.rate : 0;
    }

    /// @dev Entitlement is the independent cumulative allocation, including previous payments.
    function checkAccount(uint256 entitlement, uint256 paid, uint256 claimable, uint256 allowedDust) internal pure {
        if (paid > entitlement || claimable > entitlement - paid) {
            revert AccountOvercredited(entitlement, paid, claimable);
        }
        uint256 missing = entitlement - paid - claimable;
        if (missing > allowedDust) revert MissingRewards(missing, allowedDust);
    }

    /// @dev No new funding, administrative withdrawals, rebases or fees over the observation window.
    function checkBudget(Budget memory budget) internal pure {
        if (budget.released > budget.funded) revert EmissionExceedsFunding(budget.released, budget.funded);
        if (budget.paid > budget.released || budget.claimable > budget.released - budget.paid) {
            revert ExcessLiabilities(budget.released, budget.paid, budget.claimable);
        }
        uint256 expected = budget.funded - budget.paid;
        if (budget.custody != expected) revert CustodyMismatch(expected, budget.custody);
    }
}
