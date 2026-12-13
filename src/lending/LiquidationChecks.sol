// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice One collateral, one debt asset, no write-off. Both prices use the same quote ticks per token base unit.
/// @dev Snapshot debt on the same accrual basis before and after the operation.
library LiquidationChecks {
    uint256 private constant BPS = 10_000;

    struct Position {
        uint256 debt;
        uint256 collateral;
    }

    struct Prices {
        uint256 debt;
        uint256 collateral;
    }

    struct Policy {
        uint256 thresholdBps;
        uint256 closeFactorBps;
        uint256 bonusBps;
        uint256 protocolShareOfBonusBps;
    }

    struct Settlement {
        uint256 repaid;
        uint256 toLiquidator;
        uint256 toTreasury;
    }

    error InvalidPolicy();
    error InvalidPrices();
    error PositionOutOfRange();
    error HealthyPosition(uint256 debtValue, uint256 collateralValue);
    error InvalidRepayment(uint256 repaid, uint256 limit);
    error InvalidSeizure(uint256 seized, uint256 available);
    error DebtMismatch(uint256 expected, uint256 observed);
    error CollateralMismatch(uint256 expected, uint256 observed);
    error LiquidatorProceedsMismatch(uint256 expected, uint256 observed);
    error TreasuryProceedsMismatch(uint256 expected, uint256 observed);

    /// @dev The close factor, gross seizure and fee round down separately. Fees apply only to the bonus.
    function quote(Position memory position, Prices memory prices, Policy memory policy, uint256 repaid)
        internal
        pure
        returns (Settlement memory)
    {
        if (
            policy.thresholdBps == 0 || policy.thresholdBps > BPS || policy.closeFactorBps == 0
                || policy.closeFactorBps > BPS || policy.bonusBps > BPS || policy.protocolShareOfBonusBps > BPS
        ) {
            revert InvalidPolicy();
        }
        // 128-bit positions * 112-bit prices * at most 20,000 fit in a uint256.
        if (
            prices.debt == 0 || prices.collateral == 0 || prices.debt > type(uint112).max
                || prices.collateral > type(uint112).max
        ) revert InvalidPrices();
        if (position.debt > type(uint128).max || position.collateral > type(uint128).max) {
            revert PositionOutOfRange();
        }

        uint256 debtValue = position.debt * prices.debt;
        uint256 collateralValue = position.collateral * prices.collateral;
        if (debtValue * BPS <= collateralValue * policy.thresholdBps) {
            revert HealthyPosition(debtValue, collateralValue);
        }
        uint256 limit = position.debt * policy.closeFactorBps / BPS;
        if (repaid == 0 || repaid > limit) revert InvalidRepayment(repaid, limit);

        uint256 paidValue = repaid * prices.debt;
        uint256 seized = paidValue * (BPS + policy.bonusBps) / (prices.collateral * BPS);
        if (seized == 0 || seized > position.collateral) revert InvalidSeizure(seized, position.collateral);
        uint256 bonus = seized - paidValue / prices.collateral;
        uint256 fee = bonus * policy.protocolShareOfBonusBps / BPS;
        return Settlement(repaid, seized - fee, fee);
    }

    /// @dev Supply observed token deltas, independently of the market's accounting and return values.
    function check(
        Position memory beforePosition,
        Position memory afterPosition,
        Prices memory prices,
        Policy memory policy,
        Settlement memory observed
    ) internal pure {
        Settlement memory expected = quote(beforePosition, prices, policy, observed.repaid);
        uint256 debt = beforePosition.debt - observed.repaid;
        if (afterPosition.debt != debt) revert DebtMismatch(debt, afterPosition.debt);
        uint256 collateral = beforePosition.collateral - expected.toLiquidator - expected.toTreasury;
        if (afterPosition.collateral != collateral) revert CollateralMismatch(collateral, afterPosition.collateral);
        if (observed.toLiquidator != expected.toLiquidator) {
            revert LiquidatorProceedsMismatch(expected.toLiquidator, observed.toLiquidator);
        }
        if (observed.toTreasury != expected.toTreasury) {
            revert TreasuryProceedsMismatch(expected.toTreasury, observed.toTreasury);
        }
    }
}
