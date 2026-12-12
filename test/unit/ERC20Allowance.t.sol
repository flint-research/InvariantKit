// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20Allowance, IAllowanceSource} from "../../src/erc20/ERC20Allowance.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {Test} from "forge-std/Test.sol";

contract ERC20AllowanceTest is Test {
    address private constant OWNER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);

    TestAsset private token;
    IAllowanceSource private source;

    function setUp() public {
        token = new TestAsset();
        source = IAllowanceSource(address(token));
    }

    function testFuzz_finiteSpend(uint128 approved, uint128 seed) public {
        uint256 spent = uint256(seed) % (uint256(approved) + 1);
        token.fund(OWNER, approved);
        _approve(approved);
        ERC20Allowance.Snapshot memory beforeSpend = ERC20Allowance.capture(source, OWNER, SPENDER);
        vm.prank(SPENDER);
        assertTrue(token.transferFrom(OWNER, SPENDER, spent));
        ERC20Allowance.checkSpend(beforeSpend, spent, ERC20Allowance.MaxApproval.Decrement);
        ERC20Allowance.checkSpend(beforeSpend, spent, ERC20Allowance.MaxApproval.Preserve);
    }

    function test_maximumApprovalPolicyIsExplicit() public {
        uint256 maximum = type(uint256).max;
        _approve(maximum);
        ERC20Allowance.Snapshot memory beforeSpend = ERC20Allowance.capture(source, OWNER, SPENDER);
        ERC20Allowance.checkSpend(beforeSpend, 1, ERC20Allowance.MaxApproval.Preserve);
        vm.expectRevert(_mismatch(maximum - 1, maximum));
        this.checkSpend(beforeSpend, 1, ERC20Allowance.MaxApproval.Decrement);

        _approve(maximum - 1);
        ERC20Allowance.checkSpend(beforeSpend, 1, ERC20Allowance.MaxApproval.Decrement);
        vm.expectRevert(_mismatch(maximum, maximum - 1));
        this.checkSpend(beforeSpend, 1, ERC20Allowance.MaxApproval.Preserve);
    }

    function test_unspentAllowanceAfterDelegatedTransferFails() public {
        _approve(9);
        ERC20Allowance.Snapshot memory beforeSpend = ERC20Allowance.capture(source, OWNER, SPENDER);
        vm.expectRevert(_mismatch(5, 9));
        this.checkSpend(beforeSpend, 4, ERC20Allowance.MaxApproval.Preserve);
    }

    function test_excessSpendUsesCustomErrorInsteadOfUnderflow() public {
        _approve(1);
        ERC20Allowance.Snapshot memory beforeSpend = ERC20Allowance.capture(source, OWNER, SPENDER);
        vm.expectRevert(abi.encodeWithSelector(ERC20Allowance.SpendExceedsAllowance.selector, OWNER, SPENDER, 1, 2));
        this.checkSpend(beforeSpend, 2, ERC20Allowance.MaxApproval.Decrement);
    }

    function test_exactSpendExhaustsApproval() public {
        token.fund(OWNER, 7);
        _approve(7);
        ERC20Allowance.Snapshot memory beforeSpend = ERC20Allowance.capture(source, OWNER, SPENDER);
        vm.prank(SPENDER);
        assertTrue(token.transferFrom(OWNER, SPENDER, 7));
        ERC20Allowance.checkSpend(beforeSpend, 7, ERC20Allowance.MaxApproval.Preserve);
        ERC20Allowance.checkApproval(source, OWNER, SPENDER, 0);
    }

    function checkSpend(ERC20Allowance.Snapshot memory snapshot, uint256 spent, ERC20Allowance.MaxApproval policy)
        external
        view
    {
        ERC20Allowance.checkSpend(snapshot, spent, policy);
    }

    function _approve(uint256 amount) private {
        vm.prank(OWNER);
        assertTrue(token.approve(SPENDER, amount));
    }

    function _mismatch(uint256 expected, uint256 observed) private view returns (bytes memory) {
        return abi.encodeWithSelector(
            ERC20Allowance.AllowanceMismatch.selector, address(token), OWNER, SPENDER, expected, observed
        );
    }
}
