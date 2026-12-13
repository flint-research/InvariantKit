// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20Allowance, IAllowanceSource} from "../src/erc20/ERC20Allowance.sol";
import {ERC20Transfer, ITransferSource} from "../src/erc20/ERC20Transfer.sol";
import {VaultConfig, VaultHandler} from "./VaultHandler.sol";
import {IERC4626} from "forge-std/interfaces/IERC4626.sol";

enum SharePolicy {
    Transferable,
    Restricted
}

/// @notice Share operations use the vault handler's existing mint and burn ledger.
/// @dev Set up maximum pairwise approvals before the first accounting check.
contract VaultShareHandler is VaultHandler {
    error ThreeShareActorsRequired();
    error UnexpectedShareTransfer();
    error RestrictedShareRoute();
    error EmptyRedemption();

    SharePolicy public immutable policy;
    mapping(address => mapping(address => uint256)) public expectedAllowance;
    mapping(bytes4 => uint256) public denials;

    constructor(IERC4626 subject, address[] memory users, VaultConfig memory limits, SharePolicy sharePolicy)
        VaultHandler(subject, users, limits)
    {
        if (users.length < 3) revert ThreeShareActorsRequired();
        policy = sharePolicy;
        for (uint256 i; i < users.length; ++i) {
            for (uint256 j; j < users.length; ++j) {
                expectedAllowance[users[i]][users[j]] =
                    i == j ? subject.allowance(users[i], users[j]) : type(uint256).max;
            }
        }
    }

    function checkAccounting() public view override {
        super.checkAccounting();
        for (uint256 i; i < actors.length; ++i) {
            for (uint256 j; j < actors.length; ++j) {
                address owner = actors[i];
                address spender = actors[j];
                ERC20Allowance.checkApproval(
                    IAllowanceSource(address(vault)), owner, spender, expectedAllowance[owner][spender]
                );
            }
        }
    }

    function _approve(address owner, address spender, uint256 amount) private {
        vm.prank(owner);
        require(vault.approve(spender, amount), "share approval failed");
        expectedAllowance[owner][spender] = amount;
        checkAccounting();
    }

    // Revocations and finite approvals persist. Authorize a later delegated exit only when necessary.
    function _exitApproval(address owner, address caller, uint256 shares)
        internal
        override
        returns (ERC20Allowance.Snapshot memory)
    {
        if (owner != caller && expectedAllowance[owner][caller] < shares) {
            _approve(owner, caller, type(uint256).max);
        }
        return super._exitApproval(owner, caller, shares);
    }

    function _checkSpend(ERC20Allowance.Snapshot memory approval, uint256 spent) internal override {
        expectedAllowance[approval.owner][approval.spender] =
            ERC20Allowance.checkSpend(approval, spent, config.shareApproval);
    }

    struct Move {
        address owner;
        address spender;
        address recipient;
        uint256 shares;
    }

    function _roles(uint256 index, uint256 seed) private view returns (address spender, address recipient) {
        uint256 n = actors.length;
        uint256 first = seed % (n - 1);
        uint256 second = (seed / (n - 1)) % (n - 2);
        if (second >= first) ++second;
        spender = actor(index + 1 + first);
        recipient = actor(index + 1 + second);
    }

    function _selectMove(uint256 ownerSeed, uint256 roleSeed, uint256 seed) private returns (Move memory m) {
        uint256 start = ownerSeed % actors.length;
        for (uint256 i; i < actors.length; ++i) {
            uint256 index = (start + i) % actors.length;
            m.owner = actors[index];
            uint256 limit = _min(expectedShares[m.owner], config.maxShares);
            if (limit == 0) continue;
            (m.spender, m.recipient) = _roles(index, roleSeed);
            // A finite approval must remain distinguishable from the unlimited sentinel.
            m.shares = 1 + seed % _min(limit, type(uint256).max - 1);
            return m;
        }
        ++skips[msg.sig];
    }

    function transferShares(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external {
        Move memory m = _selectMove(ownerSeed, roleSeed, seed);
        if (m.shares != 0) _recordTransfer(m, false, policy == SharePolicy.Restricted);
    }

    function spendFiniteShares(uint256 ownerSeed, uint256 roleSeed, uint256 seed, uint256 allowanceSeed) external {
        Move memory m = _selectMove(ownerSeed, roleSeed, seed);
        if (m.shares == 0) return;
        _approve(m.owner, m.spender, type(uint256).max);
        uint256 extra = allowanceSeed % _min(m.shares, type(uint256).max - m.shares);
        _approve(m.owner, m.spender, m.shares + extra);
        _recordTransfer(m, true, policy == SharePolicy.Restricted);
    }

    function spendMaxShares(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external {
        Move memory m = _selectMove(ownerSeed, roleSeed, seed);
        if (m.shares == 0) return;
        _approve(m.owner, m.spender, type(uint256).max);
        _recordTransfer(m, true, policy == SharePolicy.Restricted);
    }

    function revokeShares(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external {
        Move memory m = _selectMove(ownerSeed, roleSeed, seed);
        if (m.shares == 0) return;
        _approve(m.owner, m.spender, m.shares);
        _approve(m.owner, m.spender, 0);
        _recordTransfer(m, true, true);
    }

    function _recordTransfer(Move memory m, bool delegated, bool denied) private {
        if (denied) {
            vm.prank(delegated ? m.spender : m.owner);
            if (delegated) {
                try vault.transferFrom(m.owner, m.recipient, m.shares) returns (bool accepted) {
                    if (accepted) revert UnexpectedShareTransfer();
                } catch {}
            } else {
                try vault.transfer(m.recipient, m.shares) returns (bool accepted) {
                    if (accepted) revert UnexpectedShareTransfer();
                } catch {}
            }
            checkAccounting();
            ++denials[msg.sig];
        } else {
            _transfer(m, delegated);
        }
        ++successes[msg.sig];
    }

    function _transfer(Move memory m, bool delegated) private {
        uint256 supply = vault.totalSupply();
        if (delegated) {
            ERC20Allowance.Snapshot memory approval =
                ERC20Allowance.capture(IAllowanceSource(address(vault)), m.owner, m.spender);
            vm.prank(m.spender);
            require(vault.transferFrom(m.owner, m.recipient, m.shares), "delegated share transfer failed");
            _checkSpend(approval, m.shares);
        } else {
            vm.prank(m.owner);
            require(vault.transfer(m.recipient, m.shares), "share transfer failed");
        }
        ERC20Transfer.checkAndMove(
            expectedShares, ITransferSource(address(vault)), m.owner, m.recipient, m.shares, supply
        );
        checkAccounting();
    }

    /// @dev A single randomized route links newly issued shares to a distinct holder's own redemption.
    function depositTransferRedeem(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external {
        if (policy != SharePolicy.Transferable) revert RestrictedShareRoute();
        address owner = actor(ownerSeed);
        (, address recipient) = _roles(ownerSeed % actors.length, roleSeed);
        uint256 limit = _min(config.maxAssets, _min(vault.maxDeposit(owner), expectedAssets[owner]));
        // Favor non-dust entries while still varying the funded amount.
        uint256 assets = limit == 0 ? 0 : limit - seed % (limit / 2 + 1);
        uint256 issued = assets == 0 ? 0 : _deposit(owner, owner, assets);
        if (issued == 0) {
            ++skips[msg.sig];
            return;
        }
        checkAccounting();
        uint256 shares = _min(issued, config.maxShares);
        _transfer(Move(owner, address(0), recipient, shares), false);
        if (_redeem(recipient, recipient, recipient, shares) == 0) revert EmptyRedemption();
        checkAccounting();
        ++successes[msg.sig];
    }
}
