// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {LiquidationChecks as L} from "../../src/lending/LiquidationChecks.sol";
import {Test} from "forge-std/Test.sol";

contract LiquidationChecksTest is Test {
    function test_mixedDecimalsAndFeeOnBonusOnly() public pure {
        // Six-decimal debt at $1, eighteen-decimal collateral at $2,000, in 10^-18 dollar ticks.
        L.Position memory start = L.Position(1_800e6, 1 ether);
        L.Prices memory prices = L.Prices(1e12, 2_000);
        L.Settlement memory result = L.quote(start, prices, _policy(), 800e6);
        assertEq(result.toLiquidator, 0.416 ether);
        assertEq(result.toTreasury, 0.004 ether);
        L.check(start, L.Position(1_000e6, 0.58 ether), prices, _policy(), result);
    }

    function test_thresholdEqualityIsHealthy() public {
        vm.expectRevert(abi.encodeWithSelector(L.HealthyPosition.selector, 800, 1000));
        this.quote(L.Position(800, 1000), L.Prices(1, 1), _policy(), 1);
    }

    function test_oddDebtCloseFactorRoundsDown() public {
        L.quote(L.Position(801, 1000), L.Prices(1, 1), _policy(), 400);
        vm.expectRevert(abi.encodeWithSelector(L.InvalidRepayment.selector, 401, 400));
        this.quote(L.Position(801, 1000), L.Prices(1, 1), _policy(), 401);
    }

    function test_zeroRepayment() public {
        vm.expectRevert(abi.encodeWithSelector(L.InvalidRepayment.selector, 0, 400));
        this.quote(L.Position(801, 1000), L.Prices(1, 1), _policy(), 0);
    }

    function test_rejectsDustAndInsufficientCollateral() public {
        vm.expectRevert(abi.encodeWithSelector(L.InvalidSeizure.selector, 0, 4));
        this.quote(L.Position(100, 4), L.Prices(1, 20), _policy(), 1);
        vm.expectRevert(abi.encodeWithSelector(L.InvalidSeizure.selector, 52, 4));
        this.quote(L.Position(100, 4), L.Prices(1, 1), _policy(), 50);
    }

    function test_rejectsWrongDebtAndCollateralSeparately() public {
        vm.expectRevert(abi.encodeWithSelector(L.DebtMismatch.selector, 600, 601));
        this.check(L.Position(601, 685), L.Settlement(300, 312, 3));
        vm.expectRevert(abi.encodeWithSelector(L.CollateralMismatch.selector, 685, 686));
        this.check(L.Position(600, 686), L.Settlement(300, 312, 3));
    }

    function test_correctGrossSeizureCannotHideWrongRecipient() public {
        vm.expectRevert(abi.encodeWithSelector(L.LiquidatorProceedsMismatch.selector, 312, 315));
        this.check(L.Position(600, 685), L.Settlement(300, 315, 0));
        vm.expectRevert(abi.encodeWithSelector(L.TreasuryProceedsMismatch.selector, 3, 0));
        this.check(L.Position(600, 685), L.Settlement(300, 312, 0));
    }

    function test_inputsAreBoundedBeforeMultiplication() public {
        L.Position memory position = L.Position(type(uint128).max, type(uint128).max);
        L.Prices memory prices = L.Prices(type(uint112).max, type(uint112).max);
        L.quote(position, prices, L.Policy(1, 5000, 10000, 10000), position.debt / 2);

        vm.expectRevert(L.InvalidPolicy.selector);
        this.quote(position, prices, L.Policy(8000, 5000, 500, 10001), 1);
        vm.expectRevert(L.InvalidPrices.selector);
        this.quote(position, L.Prices(10, 0), _policy(), 1);
        vm.expectRevert(L.InvalidPrices.selector);
        this.quote(position, L.Prices(type(uint256).max, 1), _policy(), 1);
        vm.expectRevert(L.PositionOutOfRange.selector);
        this.quote(L.Position(type(uint256).max, 1), prices, _policy(), 1);
    }

    function testFuzz_seizureRoundsOnceBeforeSplitting(uint96 paymentSeed, uint16 bonusSeed, uint16 feeSeed)
        public
        pure
    {
        uint256 payment = uint256(paymentSeed) + 10;
        uint256 bonus = bonusSeed % 10001;
        uint256 fee = feeSeed % 10001;
        L.Settlement memory quote_ =
            L.quote(L.Position(2 * payment, 2 * payment), L.Prices(7, 9), L.Policy(7000, 5000, bonus, fee), payment);
        uint256 seized = quote_.toLiquidator + quote_.toTreasury;
        uint256 numerator = payment * 7 * (10_000 + bonus);
        assertLe(seized * 90_000, numerator);
        assertGt((seized + 1) * 90_000, numerator);
        assertEq(quote_.toTreasury, (seized - payment * 7 / 9) * fee / 10_000);
    }

    function _policy() private pure returns (L.Policy memory) {
        return L.Policy(8000, 5000, 500, 2000);
    }

    function quote(L.Position memory position, L.Prices memory prices, L.Policy memory policy, uint256 repaid)
        external
        pure
    {
        L.quote(position, prices, policy, repaid);
    }

    function check(L.Position memory afterPosition, L.Settlement memory observed) external pure {
        L.check(L.Position(900, 1000), afterPosition, L.Prices(1, 1), _policy(), observed);
    }
}
