// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CustomAdapter} from "../../foundry/CustomCampaign.sol";
import {TransitionEvidence as E} from "../../foundry/TransitionEvidence.sol";
import {Test} from "forge-std/Test.sol";

contract ProbeAdapter is CustomAdapter {
    error InvalidState();

    uint256 private pending = 2;
    bool private valid = true;
    bool private immutable stuck;

    constructor(address target, bool stalled) CustomAdapter(target) {
        stuck = stalled;
    }

    function checkState() public view override {
        if (!valid) revert InvalidState();
    }

    function remaining() public view override returns (uint256) {
        return pending;
    }

    function _closeOne() internal override {
        if (!stuck) --pending;
    }

    function actProbe(uint256 seed) external {
        _exercise(_probe, seed);
    }

    function _probe(uint256 seed) private returns (address, E.Outcome) {
        if (seed == 0) valid = false;
        return (seed == 1 ? address(this) : subject, E.Outcome.Changed);
    }
}

contract CustomCampaignTest is Test {
    ProbeAdapter private adapter;

    function setUp() public {
        adapter = new ProbeAdapter(address(this), false);
    }

    function test_requiresDeployedSubject() public {
        vm.expectRevert(CustomAdapter.MissingSubject.selector);
        new ProbeAdapter(address(0), false);
    }

    function test_onlyCheckedSubjectOutcomesCount() public {
        vm.expectRevert(ProbeAdapter.InvalidState.selector);
        adapter.actProbe(0);
        vm.expectRevert(E.WrongTransitionTarget.selector);
        adapter.actProbe(1);
        assertEq(adapter.counts(adapter.actProbe.selector).attempts, 0);
        adapter.actProbe(2);
        assertEq(adapter.counts(adapter.actProbe.selector).changed, 1);
    }

    function test_everyCloseoutStepMustMakeProgress() public {
        ProbeAdapter stuck = new ProbeAdapter(address(this), true);
        vm.expectRevert(abi.encodeWithSelector(CustomAdapter.NoProgress.selector, 2, 2));
        stuck.finish(100);
    }

    function test_closeoutIsRestrictedBoundedAndSeparateFromActionCounts() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert(CustomAdapter.OnlyCampaign.selector);
        adapter.finish(2);
        vm.expectRevert(abi.encodeWithSelector(CustomAdapter.CloseoutLimit.selector, 1));
        adapter.finish(1);
        assertEq(adapter.remaining(), 2);
        adapter.finish(2);
        assertEq(adapter.remaining(), 0);
        adapter.finish(0);
        assertEq(adapter.counts(adapter.actProbe.selector).attempts, 0);
    }
}
