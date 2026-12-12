// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20Allowance, IAllowanceSource} from "../../src/erc20/ERC20Allowance.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {CommonBase} from "forge-std/Base.sol";
import {Test} from "forge-std/Test.sol";

contract AllowanceInvariantTest is Test {
    address private constant OWNER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant OPERATOR = address(0xCA11);
    uint256 private constant FUNDING = 1_000_000 ether;

    TestAsset private token;
    AllowanceHandler private handler;

    function setUp() public {
        token = new TestAsset();
        token.fund(OWNER, FUNDING);
        handler = new AllowanceHandler(token, OWNER, SPENDER, OPERATOR);
        targetContract(address(handler));
    }

    function invariant_allowancesAndBalancesMatchModel() public view {
        IAllowanceSource source = IAllowanceSource(address(token));
        ERC20Allowance.checkApproval(source, OWNER, SPENDER, handler.remaining());
        ERC20Allowance.checkApproval(source, OWNER, OPERATOR, type(uint256).max);
        assertEq(token.balanceOf(SPENDER), handler.finitePaid());
        assertEq(token.balanceOf(OPERATOR), handler.unlimitedPaid());
        assertEq(token.balanceOf(OWNER), FUNDING - handler.finitePaid() - handler.unlimitedPaid());
        assertEq(token.totalSupply(), FUNDING);
    }

    function afterInvariant() public view {
        assertGt(handler.finitePaid(), 0, "no finite spend");
        assertGt(handler.unlimitedPaid(), 0, "no unlimited spend");
        assertGt(handler.denials(), 0, "no rejected spend after revocation");
    }

    function test_reapprovalAfterRevocation() public {
        handler.approve(99);
        handler.spend(19);
        assertEq(handler.remaining(), 80);
        handler.revoke();
        assertEq(handler.remaining(), 0);
        assertEq(handler.finitePaid(), 20);
        handler.approve(9);
        handler.spend(9);
        handler.spendUnlimited(7);
        assertEq(handler.remaining(), 0);
        assertEq(handler.finitePaid(), 30);
        invariant_allowancesAndBalancesMatchModel();
        this.afterInvariant();
    }
}

contract AllowanceHandler is CommonBase {
    uint256 private constant MAX_SPEND = 1_000 ether;

    TestAsset private immutable token;
    address private immutable owner;
    address private immutable spender;
    address private immutable operator;

    uint256 public remaining;
    uint256 public finitePaid;
    uint256 public unlimitedPaid;
    uint256 public denials;

    constructor(TestAsset token_, address owner_, address spender_, address operator_) {
        token = token_;
        owner = owner_;
        spender = spender_;
        operator = operator_;
        remaining = MAX_SPEND;
        vm.startPrank(owner_);
        require(token_.approve(spender_, remaining));
        require(token_.approve(operator_, type(uint256).max));
        vm.stopPrank();
    }

    function approve(uint256 seed) external {
        _approve(1 + seed % MAX_SPEND);
    }

    function spend(uint256 seed) external {
        if (remaining == 0) _approve(MAX_SPEND);
        uint256 amount = 1 + seed % remaining;
        _transfer(spender, amount);
        remaining -= amount;
        finitePaid += amount;
    }

    function spendUnlimited(uint256 seed) external {
        uint256 amount = 1 + seed % MAX_SPEND;
        _transfer(operator, amount);
        unlimitedPaid += amount;
    }

    function revoke() external {
        _approve(0);

        // A funded owner rules out an unrelated insufficient-balance rejection.
        require(token.balanceOf(owner) > 0);
        vm.prank(spender);
        try token.transferFrom(owner, spender, 1) returns (bool accepted) {
            require(!accepted);
        } catch {}
        ++denials;
    }

    function _approve(uint256 amount) private {
        vm.prank(owner);
        require(token.approve(spender, amount));
        remaining = amount;
        ERC20Allowance.checkApproval(IAllowanceSource(address(token)), owner, spender, amount);
    }

    function _transfer(address delegate, uint256 amount) private {
        ERC20Allowance.Snapshot memory beforeSpend =
            ERC20Allowance.capture(IAllowanceSource(address(token)), owner, delegate);
        vm.prank(delegate);
        require(token.transferFrom(owner, delegate, amount));
        ERC20Allowance.checkSpend(beforeSpend, amount, ERC20Allowance.MaxApproval.Preserve);
    }
}
