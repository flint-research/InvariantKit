// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC4626ShareCampaign} from "../../foundry/ERC4626ShareCampaign.sol";
import {VaultConfig} from "../../foundry/VaultHandler.sol";
import {VaultShareHandler, SharePolicy} from "../../foundry/VaultShareHandler.sol";
import {ERC20Allowance} from "../../src/erc20/ERC20Allowance.sol";
import {ERC20Transfer} from "../../src/erc20/ERC20Transfer.sol";
import {FixedRateVault} from "../fixtures/FixedRateVault.sol";
import {FeeVault} from "../fixtures/FeeVault.sol";
import {
    RestrictedShareVault,
    DecrementingShareVault,
    ShortCreditVault,
    CustodyDriftVault,
    MutatingDenialVault
} from "../fixtures/ShareVaults.sol";
import {TestAsset} from "../fixtures/TestERC20.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

abstract contract VaultShareFixture is ERC4626ShareCampaign {
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);
    address internal constant CAROL = address(0xCA201);

    function _users(FixedRateVault subject) internal returns (address[] memory users) {
        users = new address[](3);
        users[0] = ALICE;
        users[1] = BOB;
        users[2] = CAROL;
        TestAsset token = TestAsset(address(subject.asset()));
        for (uint256 i; i < users.length; ++i) {
            token.fund(users[i], 1_000_000);
        }
        token.fund(address(this), 1_050);
        token.approve(address(subject), 1_050);
        subject.deposit(1_000, ALICE);
        subject.deposit(50, address(this));
    }

    function _config(ERC20Allowance.MaxApproval approval) internal pure returns (VaultConfig memory) {
        return VaultConfig(1000, 1000, 0, approval);
    }

    function _fixture(FixedRateVault subject, SharePolicy policy, ERC20Allowance.MaxApproval approval)
        internal
        returns (VaultShareHandler prepared)
    {
        address[] memory users = _users(subject);
        IERC4626 target = IERC4626(address(subject));
        prepared = new VaultShareHandler(target, users, _config(approval), policy);
        _approveVault(target, users);
        prepared.checkAccounting();
    }
}

/// forge-config: default.invariant.depth = 128
contract TransferableSharesTest is VaultShareFixture {
    function setUp() public {
        FixedRateVault subject = new FixedRateVault(new TestAsset());
        _startVaultShareCampaign(
            IERC4626(address(subject)),
            _users(subject),
            _config(ERC20Allowance.MaxApproval.Preserve),
            SharePolicy.Transferable
        );
    }

    function test_existingAndNewSharesUseOneLedger() public {
        handler.deposit(1, 0, 0);
        handler.mint(1, 1, 1);
        uint256 managed = vault.totalAssets();
        uint256 supply = vault.totalSupply();
        shareHandler.transferShares(0, 0, 9);
        shareHandler.spendFiniteShares(0, 0, 9, 3);
        assertEq(vault.allowance(ALICE, BOB), 3);
        assertEq(shareHandler.expectedAllowance(ALICE, BOB), 3);
        shareHandler.spendMaxShares(0, 0, 9);
        assertEq(vault.allowance(ALICE, BOB), type(uint256).max);
        assertEq(handler.expectedShares(ALICE), 1970);
        assertEq(handler.expectedShares(CAROL), 30);
        assertEq(vault.balanceOf(address(this)), 50);
        assertEq(vault.totalAssets(), managed);
        assertEq(vault.totalSupply(), supply);
        handler.redeem(1, 2, 2, 2);
        assertEq(asset.balanceOf(CAROL), 1_000_030);
        assertEq(handler.expectedShares(CAROL), 0);
        invariant_vaultAccounting();
    }

    function test_recipientRedeemsExactlyWhatItReceived() public {
        shareHandler.depositTransferRedeem(0, 0, 0);
        assertEq(handler.successes(shareHandler.depositTransferRedeem.selector), 1);
        assertEq(handler.successes(handler.deposit.selector), 0);
        assertEq(handler.successes(handler.redeem.selector), 0);
        assertEq(handler.successes(shareHandler.transferShares.selector), 0);
        assertEq(vault.balanceOf(ALICE), 1000);
        assertEq(vault.balanceOf(CAROL), 0);
        assertEq(asset.balanceOf(ALICE), 999_000);
        assertEq(asset.balanceOf(CAROL), 1_001_000);
        assertEq(vault.totalAssets(), 1050);
        assertEq(vault.totalSupply(), 1050);
        invariant_vaultAccounting();
    }

    function test_unrelatedActionsCannotSatisfyLinkedRoute() public {
        handler.deposit(1, 0, 1);
        handler.mint(1, 1, 0);
        handler.withdraw(0, 1, 0, 2);
        handler.redeem(0, 0, 0, 2);
        handler.checkConversions(1, 1);
        shareHandler.transferShares(0, 0, 9);
        shareHandler.spendFiniteShares(0, 0, 9, 3);
        shareHandler.spendMaxShares(0, 0, 9);
        shareHandler.revokeShares(0, 0, 9);
        vm.expectRevert(
            abi.encodeWithSelector(InsufficientActionCoverage.selector, shareHandler.depositTransferRedeem.selector, 0)
        );
        this.afterInvariant();
        shareHandler.depositTransferRedeem(0, 0, 0);
        this.afterInvariant();
        assertEq(vault.totalSupply(), 50);
        assertEq(handler.successes(handler.redeem.selector), 1);
    }

    function test_finiteAllowancePersistsAcrossTransferAndExit() public {
        shareHandler.spendFiniteShares(0, 0, 9, 3);
        handler.withdraw(0, 1, 0, 2);
        assertEq(vault.allowance(ALICE, BOB), 2);
        shareHandler.revokeShares(0, 0, 9);
        assertEq(shareHandler.denials(shareHandler.revokeShares.selector), 1);
        assertEq(vault.allowance(ALICE, BOB), 0);
        handler.redeem(0, 1, 0, 2);
        assertEq(vault.allowance(ALICE, BOB), type(uint256).max);
        assertEq(handler.delegatedExits(), 2);
        invariant_vaultAccounting();
    }

    function test_decrementingMaximumPolicyAppliesToTransfersAndExits() public {
        VaultShareHandler other = _fixture(
            new DecrementingShareVault(new TestAsset()), SharePolicy.Transferable, ERC20Allowance.MaxApproval.Decrement
        );
        other.spendMaxShares(0, 0, 9);
        assertEq(other.vault().allowance(ALICE, BOB), type(uint256).max - 10);
        other.withdraw(0, 1, 0, 2);
        assertEq(other.vault().allowance(ALICE, BOB), type(uint256).max - 11);
        other.checkAccounting();
    }

    function test_wrongMaximumPolicyFailsOnSpend() public {
        VaultShareHandler other = _fixture(
            new FixedRateVault(new TestAsset()), SharePolicy.Transferable, ERC20Allowance.MaxApproval.Decrement
        );
        vm.expectPartialRevert(ERC20Allowance.AllowanceMismatch.selector);
        other.spendMaxShares(0, 0, 9);
    }

    function test_feeBearingVaultPaysNewHolder() public {
        VaultShareHandler other =
            _fixture(new FeeVault(new TestAsset()), SharePolicy.Transferable, ERC20Allowance.MaxApproval.Preserve);
        other.depositTransferRedeem(0, 0, 0);
        assertGt(other.expectedAssets(CAROL), 1_000_000);
        assertLt(other.expectedAssets(CAROL), 1_001_000);
        assertEq(other.expectedShares(CAROL), 0);
        other.checkAccounting();
    }

    function test_shortCreditFailsRecipientCheckBeforeRedemption() public {
        VaultShareHandler broken = _fixture(
            new ShortCreditVault(new TestAsset()), SharePolicy.Transferable, ERC20Allowance.MaxApproval.Preserve
        );
        vm.expectRevert(abi.encodeWithSelector(ERC20Transfer.BalanceMismatch.selector, CAROL, 10, 9));
        broken.transferShares(0, 0, 9);
        vm.expectRevert(abi.encodeWithSelector(ERC20Transfer.BalanceMismatch.selector, CAROL, 1000, 999));
        broken.depositTransferRedeem(0, 0, 0);
        assertEq(broken.successes(broken.depositTransferRedeem.selector), 0);
    }

    function test_correctShareDeltasCannotHideChangedCustody() public {
        VaultShareHandler broken = _fixture(
            new CustodyDriftVault(new TestAsset()), SharePolicy.Transferable, ERC20Allowance.MaxApproval.Preserve
        );
        vm.expectRevert(bytes("vault custody"));
        broken.transferShares(0, 0, 9);
        vm.expectRevert(bytes("vault custody"));
        broken.depositTransferRedeem(0, 0, 0);
        assertEq(broken.successes(broken.depositTransferRedeem.selector), 0);
    }

    function test_dustCannotStartRecipientRoute() public {
        FeeVault subject = new FeeVault(new TestAsset());
        address[] memory users = _users(subject);
        IERC4626 target = IERC4626(address(subject));
        VaultConfig memory config = _config(ERC20Allowance.MaxApproval.Preserve);
        config.maxAssets = 1;
        VaultShareHandler other = new VaultShareHandler(target, users, config, SharePolicy.Transferable);
        _approveVault(target, users);
        uint256 beforeDeposit = subject.totalAssets();
        other.depositTransferRedeem(0, 0, 0);
        assertEq(other.successes(other.depositTransferRedeem.selector), 0);
        assertEq(other.skips(other.depositTransferRedeem.selector), 1);
        assertEq(subject.totalAssets(), beforeDeposit);
        other.deposit(0, 0, 0);
        assertEq(subject.totalAssets(), beforeDeposit + 1);
        other.checkAccounting();
    }

    function test_shareCampaignRequiresThreeDistinctRoles() public {
        address[] memory users = new address[](2);
        users[0] = ALICE;
        users[1] = BOB;
        vm.expectRevert(VaultShareHandler.ThreeShareActorsRequired.selector);
        new VaultShareHandler(vault, users, _config(ERC20Allowance.MaxApproval.Preserve), SharePolicy.Transferable);
    }

    function test_emptyPositionsEarnNoTransferCredit() public {
        handler.closePositions();
        shareHandler.transferShares(0, 0, 9);
        assertEq(handler.skips(shareHandler.transferShares.selector), 1);
        assertEq(handler.successes(shareHandler.transferShares.selector), 0);
        assertEq(handler.successes(handler.redeem.selector), 0);
    }
}

/// forge-config: default.invariant.depth = 128
contract RestrictedSharesTest is VaultShareFixture {
    function setUp() public {
        RestrictedShareVault subject = new RestrictedShareVault(new TestAsset());
        _startVaultShareCampaign(
            IERC4626(address(subject)),
            _users(subject),
            _config(ERC20Allowance.MaxApproval.Preserve),
            SharePolicy.Restricted
        );
    }

    function test_restrictedDenialsPreserveBalancesAndApprovalPolicy() public {
        shareHandler.transferShares(0, 0, 9);
        shareHandler.spendFiniteShares(0, 0, 9, 3);
        assertEq(vault.allowance(ALICE, BOB), 13);
        assertEq(shareHandler.denials(shareHandler.spendFiniteShares.selector), 1);
        shareHandler.spendMaxShares(0, 0, 9);
        assertEq(vault.allowance(ALICE, BOB), type(uint256).max);
        assertEq(shareHandler.denials(shareHandler.transferShares.selector), 1);
        assertEq(shareHandler.denials(shareHandler.spendMaxShares.selector), 1);
        shareHandler.revokeShares(0, 0, 9);
        assertEq(vault.allowance(ALICE, BOB), 0);
        assertEq(vault.balanceOf(ALICE), 1000);
        assertEq(vault.balanceOf(CAROL), 0);
        assertEq(vault.totalAssets(), 1050);
        invariant_vaultAccounting();
        vm.expectRevert(VaultShareHandler.RestrictedShareRoute.selector);
        shareHandler.depositTransferRedeem(0, 0, 0);
    }

    function test_falseReturnCannotHideMutatedApproval() public {
        VaultShareHandler broken = _fixture(
            new MutatingDenialVault(new TestAsset()), SharePolicy.Restricted, ERC20Allowance.MaxApproval.Preserve
        );
        vm.expectPartialRevert(ERC20Allowance.AllowanceMismatch.selector);
        broken.transferShares(0, 0, 0);
        assertEq(broken.denials(broken.transferShares.selector), 0);
    }

    function test_unexpectedSuccessFailsRestrictedPolicy() public {
        VaultShareHandler other =
            _fixture(new FixedRateVault(new TestAsset()), SharePolicy.Restricted, ERC20Allowance.MaxApproval.Preserve);
        vm.expectRevert(VaultShareHandler.UnexpectedShareTransfer.selector);
        other.transferShares(0, 0, 0);
        vm.expectRevert(VaultShareHandler.UnexpectedShareTransfer.selector);
        other.spendMaxShares(0, 0, 0);
    }
}
