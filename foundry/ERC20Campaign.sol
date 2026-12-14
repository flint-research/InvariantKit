// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20Transfer, ITransferSource} from "../src/erc20/ERC20Transfer.sol";
import {ERC20Allowance, IAllowanceSource} from "../src/erc20/ERC20Allowance.sol";
import {TransitionEvidence as E} from "./TransitionEvidence.sol";
import {TokenActors, TokenCampaign} from "./TokenActors.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";

/// @dev All amounts are base units. Actors may start with zero balance, but at least one must hold tokens.
contract ERC20Handler is TokenActors {
    error InvalidTransferLimit();
    error NoActorFunds();
    error BalanceMismatch(address actor, uint256 expected, uint256 observed);
    error SupplyMismatch(uint256 expected, uint256 observed);
    error RevokedSpendAccepted();

    IERC20 private immutable token;
    uint256 private immutable cap;
    ERC20Allowance.MaxApproval private immutable policy;
    uint256 private immutable supply;

    mapping(address => uint256) public expectedBalance;
    mapping(address => mapping(address => uint256)) public expectedAllowance;

    constructor(IERC20 subject, address[] memory users, uint256 maxTransfer, ERC20Allowance.MaxApproval maxApproval)
        TokenActors(address(subject), users)
    {
        if (maxTransfer == 0) revert InvalidTransferLimit();
        token = subject;
        policy = maxApproval;
        cap = maxTransfer;
        supply = subject.totalSupply();
        uint256 held;
        for (uint256 i; i < users.length; ++i) {
            address owner = users[i];
            expectedBalance[owner] = subject.balanceOf(owner);
            held += expectedBalance[owner];
            for (uint256 j; j < users.length; ++j) {
                expectedAllowance[owner][users[j]] = subject.allowance(owner, users[j]);
            }
        }
        if (held == 0) revert NoActorFunds();
        if (held > supply) revert SupplyMismatch(held, supply);
    }

    function _funded(uint256 seed) private view returns (address) {
        uint256 start = seed % actors.length;
        for (uint256 i; i < actors.length; ++i) {
            address candidate = actors[(start + i) % actors.length];
            if (expectedBalance[candidate] != 0) return candidate;
        }
        revert NoActorFunds();
    }

    function _amount(address owner, uint256 seed) private view returns (uint256) {
        uint256 available = expectedBalance[owner];
        return 1 + seed % (available < cap ? available : cap);
    }

    function _approve(address owner, address spender, uint256 value) private {
        vm.prank(owner);
        require(token.approve(spender, value), "approval returned false");
        ERC20Allowance.checkApproval(IAllowanceSource(address(token)), owner, spender, value);
        expectedAllowance[owner][spender] = value;
    }

    function _move(address owner, address recipient, uint256 amount) private {
        ERC20Transfer.checkAndMove(expectedBalance, ITransferSource(address(token)), owner, recipient, amount, supply);
    }

    function transfer(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external record {
        address owner = _funded(ownerSeed);
        (, address recipient) = _others(owner, roleSeed);
        uint256 amount = _amount(owner, seed);
        vm.prank(owner);
        require(token.transfer(recipient, amount), "transfer returned false");
        _move(owner, recipient, amount);
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function transferEdges(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external record {
        address owner = _funded(ownerSeed);
        (, address recipient) = _others(owner, roleSeed);
        vm.prank(owner);
        require(token.transfer(recipient, 0), "zero transfer returned false");
        checkModel();
        uint256 amount = _amount(owner, seed);
        vm.prank(owner);
        require(token.transfer(owner, amount), "self transfer returned false");
        _observe(address(token), E.Outcome.NoOp, checkModel);
    }

    function spendFinite(uint256 ownerSeed, uint256 roleSeed, uint256 seed, uint256 approvalSeed) external record {
        address owner = _funded(ownerSeed);
        (address spender, address recipient) = _others(owner, roleSeed);
        uint256 approved = expectedAllowance[owner][spender];
        if (approved == 0 || approved == type(uint256).max || approvalSeed % 2 == 0) {
            approved = 1 + approvalSeed % (cap == type(uint256).max ? cap - 1 : cap);
            _approve(owner, spender, approved);
        }
        uint256 amount = _amount(owner, seed);
        _spend(owner, spender, recipient, amount < approved ? amount : approved);
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function spendMax(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external record {
        address owner = _funded(ownerSeed);
        (address spender, address recipient) = _others(owner, roleSeed);
        _approve(owner, spender, type(uint256).max);
        _spend(owner, spender, recipient, _amount(owner, seed));
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function _spend(address owner, address spender, address recipient, uint256 amount) private {
        vm.prank(spender);
        require(token.transferFrom(owner, recipient, amount), "delegated transfer returned false");
        if (expectedAllowance[owner][spender] != type(uint256).max || policy == ERC20Allowance.MaxApproval.Decrement) {
            expectedAllowance[owner][spender] -= amount;
        }
        _move(owner, recipient, amount);
    }

    function revoke(uint256 ownerSeed, uint256 roleSeed, uint256 seed) external record {
        address owner = _funded(ownerSeed);
        (address spender, address recipient) = _others(owner, roleSeed);
        uint256 value = _amount(owner, seed);
        _approve(owner, spender, value);
        _approve(owner, spender, 0);
        vm.prank(spender);
        try token.transferFrom(owner, recipient, value) returns (bool accepted) {
            if (accepted) revert RevokedSpendAccepted();
        } catch {}
        _observe(address(token), E.Outcome.Denied, checkModel);
    }

    function checkModel() public view {
        uint256 observed = token.totalSupply();
        if (observed != supply) revert SupplyMismatch(supply, observed);
        for (uint256 i; i < actors.length; ++i) {
            address owner = actors[i];
            observed = token.balanceOf(owner);
            if (observed != expectedBalance[owner]) revert BalanceMismatch(owner, expectedBalance[owner], observed);
            for (uint256 j; j < actors.length; ++j) {
                address spender = actors[j];
                ERC20Allowance.checkApproval(
                    IAllowanceSource(address(token)), owner, spender, expectedAllowance[owner][spender]
                );
            }
        }
    }
}

/// @notice Inherit in a Foundry test for a bool-returning, exact-transfer ERC-20 with no rebases or supply changes.
abstract contract ERC20Campaign is TokenCampaign {
    ERC20Handler internal tokenHandler;

    function _startERC20Campaign(
        IERC20 subject,
        address[] memory users,
        uint256 maxTransfer,
        ERC20Allowance.MaxApproval policy
    ) internal {
        tokenHandler = new ERC20Handler(subject, users, maxTransfer, policy);
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = tokenHandler.transfer.selector;
        selectors[1] = tokenHandler.transferEdges.selector;
        selectors[2] = tokenHandler.spendFinite.selector;
        selectors[3] = tokenHandler.spendMax.selector;
        selectors[4] = tokenHandler.revoke.selector;
        _targetTokenActions(tokenHandler, selectors);
        invariant_tokenAccounting();
    }

    function invariant_tokenAccounting() public view {
        tokenHandler.checkModel();
    }
}
