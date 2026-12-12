// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC4626Conversion} from "../../src/erc4626/ERC4626Conversion.sol";
import {ERC4626Flow} from "../../src/erc4626/ERC4626Flow.sol";
import {ERC4626Preview} from "../../src/erc4626/ERC4626Preview.sol";
import {FeeVault} from "../fixtures/FeeVault.sol";
import {FixedRateVault, BrokenPreviewVault} from "../fixtures/FixedRateVault.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {ERC20Allowance} from "../../src/erc20/ERC20Allowance.sol";
import {ERC4626Campaign} from "../../foundry/ERC4626Campaign.sol";
import {VaultHandler, VaultConfig} from "../../foundry/VaultHandler.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

abstract contract VaultCampaign is ERC4626Campaign {
    uint256 internal constant STARTING_ASSETS = 1_000_000 ether;

    function _start(FixedRateVault fixture, bool enableDonation) internal {
        _startVaultCampaign(IERC4626(address(fixture)), _fund(fixture), _config(enableDonation));
    }

    function _fundedHandler(FixedRateVault fixture) internal returns (VaultHandler) {
        return _prepareHandler(IERC4626(address(fixture)), _fund(fixture), _config(false));
    }

    function _config(bool donation) private pure returns (VaultConfig memory) {
        return VaultConfig(1_000 ether, 1_000 ether, donation ? 100 ether : 0, ERC20Allowance.MaxApproval.Preserve);
    }

    function _fund(FixedRateVault fixture) private returns (address[] memory users) {
        users = new address[](3);
        for (uint256 i; i < users.length; ++i) {
            users[i] = address(uint160(0xA1100 + i));
            TestAsset(address(fixture.asset())).fund(users[i], STARTING_ASSETS);
        }
    }
}

contract VaultInvariantTest is VaultCampaign {
    function setUp() public {
        _start(new FixedRateVault(new TestAsset()), false);
    }

    function test_brokenDepositPreviewFailsAtTheHandler() public {
        VaultHandler broken = _fundedHandler(new BrokenPreviewVault(new TestAsset()));
        vm.expectRevert(
            abi.encodeWithSelector(ERC4626Preview.PreviewDirection.selector, ERC4626Preview.Operation.Deposit, 2, 1)
        );
        broken.deposit(0, 0, 0);
    }

    function test_misreportedDepositFailsEvenWhenPreviewBoundHolds() public {
        VaultHandler broken = _fundedHandler(new MisreportedDepositVault(new TestAsset()));
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC4626Flow.BalanceDelta.selector, ERC4626Preview.Operation.Deposit, ERC4626Flow.Unit.Shares, 0, 1, 2
            )
        );
        broken.deposit(0, 0, 1);
    }

    function test_callerDependentConversionFailsAtTheHandler() public {
        VaultHandler broken = _fundedHandler(new CallerDependentVault(new TestAsset(), handler.actor(0)));
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC4626Conversion.CallerDependentQuote.selector, IERC4626.convertToShares.selector, 1, 2, 1
            )
        );
        broken.checkConversions(0, 0);
    }

    function test_callerIndependentRoundTripGainFails() public {
        VaultHandler broken = _fundedHandler(new InflatedConversionVault(new TestAsset()));
        vm.expectRevert(
            abi.encodeWithSelector(ERC4626Conversion.RoundTripGain.selector, IERC4626.convertToShares.selector, 1, 2)
        );
        broken.checkConversions(0, 0);
    }

    function test_rejectsDuplicateActorsBeforeApprovals() public {
        address[] memory users = new address[](2);
        users[0] = users[1] = handler.actor(0);
        vm.expectRevert(abi.encodeWithSelector(VaultHandler.InvalidActor.selector, users[0]));
        new VaultHandler(vault, users, VaultConfig(1, 1, 0, ERC20Allowance.MaxApproval.Preserve));
    }

    function test_rejectsUnfundedActor() public {
        address[] memory users = new address[](2);
        users[0] = handler.actor(0);
        users[1] = address(0xB0B);
        vm.expectRevert(abi.encodeWithSelector(VaultHandler.UnfundedActor.selector, users[1]));
        new VaultHandler(vault, users, VaultConfig(1, 1, 0, ERC20Allowance.MaxApproval.Preserve));
    }

    function test_rejectsEmptyShareBudget() public {
        address[] memory users = new address[](2);
        vm.expectRevert(VaultHandler.InvalidVaultLimits.selector);
        new VaultHandler(vault, users, VaultConfig(1, 0, 0, ERC20Allowance.MaxApproval.Preserve));
    }

    function test_skippedActionDoesNotCountAsSuccessful() public {
        handler.withdraw(0, 0, 0, 0);
        assertEq(handler.skips(handler.withdraw.selector), 1);
        assertEq(handler.successes(handler.withdraw.selector), 0);

        handler.deposit(0, 0, 0);
        handler.mint(0, 1, 1);
        handler.redeem(0, 1, 1, 1);
        handler.checkConversions(0, 0);
        vm.expectRevert(abi.encodeWithSelector(InsufficientActionCoverage.selector, handler.withdraw.selector, 1));
        this.afterInvariant();
    }

    function test_nonDelegatedActionsDoNotSatisfyRoleCoverage() public {
        handler.deposit(0, 0, 0);
        handler.mint(0, 1, 1);
        handler.withdraw(0, 0, 0, 0);
        handler.redeem(0, 1, 1, 1);
        handler.checkConversions(0, 0);

        vm.expectRevert(abi.encodeWithSelector(InsufficientRoleCoverage.selector, 0, 0));
        this.afterInvariant();
    }

    function test_closeoutCannotSatisfyMissingRedeemCoverage() public {
        handler.deposit(1, 0, 1);
        handler.mint(0, 1, 1);
        handler.withdraw(0, 0, 1, 2);
        handler.checkConversions(0, 0);
        assertGt(vault.balanceOf(handler.actor(1)), 0);

        vm.expectRevert(abi.encodeWithSelector(InsufficientActionCoverage.selector, handler.redeem.selector, 0));
        this.afterInvariant();
    }

    function test_delegatedWithdrawalPaysReceiverAndBurnsOwnerShares() public {
        handler.deposit(1, 0, 1);
        address owner = handler.actor(1);
        address delegate = handler.actor(0);
        vm.prank(owner);
        require(vault.approve(delegate, 3));

        handler.withdraw(0, 0, 1, 2);

        assertEq(vault.allowance(owner, delegate), 2);
        assertEq(handler.thirdPartyEntries(), 1);
        assertEq(handler.delegatedExits(), 1);
        assertEq(vault.balanceOf(handler.actor(1)), 1_000 ether - 1);
        assertEq(asset.balanceOf(handler.actor(2)), STARTING_ASSETS + 1);
        invariant_vaultAccounting();
    }
}

contract FeeVaultInvariantTest is VaultCampaign {
    function setUp() public {
        _start(new FeeVault(new TestAsset()), true);
    }

    function test_delegatedFeeWithdrawalChargesSharesToAllowance() public {
        handler.deposit(1, 0, 1);
        address owner = handler.actor(1);
        address delegate = handler.actor(0);
        uint256 shares = vault.previewWithdraw(1);
        assertGt(shares, 1);
        vm.prank(owner);
        require(vault.approve(delegate, shares + 1));

        handler.withdraw(0, 0, 1, 2);

        assertEq(vault.allowance(owner, delegate), 1);
        invariant_vaultAccounting();
    }

    function test_dustDepositDoesNotCountAsThirdPartyEntry() public {
        handler.deposit(0, 0, 1);

        assertEq(handler.successes(handler.deposit.selector), 1);
        assertEq(vault.balanceOf(handler.actor(1)), 0);
        assertEq(handler.thirdPartyEntries(), 0);
        invariant_vaultAccounting();
    }
}

contract MisreportedDepositVault is FixedRateVault {
    constructor(TestAsset asset_) FixedRateVault(asset_) {}

    function deposit(uint256 assets, address receiver) public override returns (uint256 shares) {
        return super.deposit(assets, receiver) + 1;
    }
}

contract CallerDependentVault is FixedRateVault {
    address private immutable specialCaller;

    constructor(TestAsset asset_, address specialCaller_) FixedRateVault(asset_) {
        specialCaller = specialCaller_;
    }

    function convertToShares(uint256 assets) public view override returns (uint256) {
        return msg.sender == specialCaller ? assets + 1 : assets;
    }
}

contract InflatedConversionVault is FixedRateVault {
    constructor(TestAsset asset_) FixedRateVault(asset_) {}

    function convertToAssets(uint256 shares) public pure override returns (uint256) {
        return shares + 1;
    }
}
