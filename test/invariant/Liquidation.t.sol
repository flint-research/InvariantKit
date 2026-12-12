// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {LiquidationChecks as L} from "../../src/lending/LiquidationChecks.sol";
import {LiquidationMarket} from "../fixtures/LiquidationMarket.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {Test} from "forge-std/Test.sol";
import {CommonBase} from "forge-std/Base.sol";

contract LiquidationInvariantTest is Test {
    uint256 private constant FUNDING = 1_000_000 ether;
    address private constant TREASURY = address(0xFEE);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    TestAsset private cash;
    TestAsset private collateral;
    LiquidationMarket private market;
    LiquidationHandler private handler;

    function setUp() public {
        cash = new TestAsset();
        collateral = new TestAsset();
        market = new LiquidationMarket(collateral, cash, TREASURY);
        handler = new LiquidationHandler(market, ALICE, BOB);
        cash.fund(address(market), FUNDING);
        cash.fund(address(handler), FUNDING);
        _seed(ALICE);
        _seed(BOB);
        targetContract(address(handler));
    }

    function _seed(address borrower) private {
        collateral.fund(borrower, FUNDING);
        vm.startPrank(borrower);
        require(cash.approve(address(market), type(uint256).max));
        require(collateral.approve(address(market), type(uint256).max));
        market.open(1_000 ether);
        vm.stopPrank();
    }

    function invariant_liquidationReconciles() public view {
        uint256 outstanding = market.owed(ALICE) + market.owed(BOB);
        assertEq(market.totalDebt(), outstanding);
        assertEq(cash.balanceOf(address(market)) + outstanding, FUNDING);
        assertEq(collateral.balanceOf(address(market)), market.posted(ALICE) + market.posted(BOB));
        assertEq(cash.balanceOf(address(handler)) + handler.paid(ALICE) + handler.paid(BOB), FUNDING);
        assertEq(collateral.balanceOf(TREASURY), handler.fees());
        assertEq(collateral.balanceOf(address(handler)) + handler.fees(), handler.seized(ALICE) + handler.seized(BOB));
        _checkBorrower(ALICE);
        _checkBorrower(BOB);
    }

    function _checkBorrower(address borrower) private view {
        assertEq(cash.balanceOf(borrower), market.owed(borrower) + handler.paid(borrower));
        assertEq(collateral.balanceOf(borrower) + market.posted(borrower) + handler.seized(borrower), FUNDING);
    }

    function afterInvariant() public view {
        assertGt(handler.fees(), 0, "no fee-bearing liquidation");
        assertGt(handler.rejected(), 0, "no healthy rejection");
        assertGt(handler.renewed(), 0, "no loan renewal");
    }

    function test_repriceLiquidateAndRenew() public {
        handler.rejectHealthy(true);
        handler.liquidate(true, 0, 0);
        assertEq(market.owed(ALICE), 700 ether);
        assertEq(market.posted(ALICE), 510 ether);
        assertEq(market.owed(BOB), 1_400 ether);
        assertGt(handler.fees(), 0);
        invariant_liquidationReconciles();
        handler.renew(true, 200);
        invariant_liquidationReconciles();
        this.afterInvariant();
    }
}

contract LiquidationHandler is CommonBase {
    LiquidationMarket private immutable market;
    TestAsset private immutable collateral;
    TestAsset private immutable cash;
    address private immutable alice;
    address private immutable bob;

    mapping(address => uint256) public paid;
    mapping(address => uint256) public seized;
    uint256 public fees;
    uint256 public renewed;
    uint256 public rejected;

    constructor(LiquidationMarket market_, address alice_, address bob_) {
        market = market_;
        cash = market_.cash();
        collateral = market_.collateral();
        alice = alice_;
        bob = bob_;
        require(cash.approve(address(market_), type(uint256).max));
    }

    function renew(bool first, uint256 seed) external {
        address who = first ? alice : bob;
        market.setPrice(20);
        vm.startPrank(who);
        market.close();
        market.open(100 ether + seed % 900 ether);
        vm.stopPrank();
        ++renewed;
    }

    function rejectHealthy(bool first) external {
        address who = first ? alice : bob;
        market.setPrice(20);
        vm.expectRevert(LiquidationMarket.Healthy.selector);
        market.liquidate(who, 1 ether);
        ++rejected;
    }

    function liquidate(bool first, uint256 priceSeed, uint256 sizeSeed) external {
        address who = first ? alice : bob;
        uint256 price = 15 + priceSeed % 3;
        market.setPrice(price);
        L.Position memory beforePosition = _position(who);
        if (beforePosition.debt * 10 * 10_000 <= beforePosition.collateral * price * 8000) return;
        uint256 limit = beforePosition.debt / 2;
        uint256 payment = sizeSeed % 4 == 0 || limit <= 1 ether ? limit : 1 ether + sizeSeed % (limit - 1 ether);

        uint256 cashBefore = cash.balanceOf(address(this));
        uint256 collateralBefore = collateral.balanceOf(address(this));
        uint256 treasuryBefore = collateral.balanceOf(market.treasury());
        market.liquidate(who, payment);
        L.Settlement memory observed = L.Settlement(
            cashBefore - cash.balanceOf(address(this)),
            collateral.balanceOf(address(this)) - collateralBefore,
            collateral.balanceOf(market.treasury()) - treasuryBefore
        );
        require(observed.repaid == payment);
        L.check(beforePosition, _position(who), L.Prices(10, price), L.Policy(8000, 5000, 500, 2000), observed);
        paid[who] += observed.repaid;
        seized[who] += observed.toLiquidator + observed.toTreasury;
        fees += observed.toTreasury;
    }

    function _position(address who) private view returns (L.Position memory) {
        return L.Position(market.owed(who), market.posted(who));
    }
}
