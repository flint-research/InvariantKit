// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC1155Checks, IERC1155State} from "../src/erc1155/ERC1155Checks.sol";
import {TransitionEvidence as E} from "./TransitionEvidence.sol";
import {TokenActors, TokenCampaign} from "./TokenActors.sol";
import {ERC1155Receiver} from "./ERC1155Receiver.sol";
import {IERC1155} from "forge-std/interfaces/IERC1155.sol";

contract ERC1155Handler is TokenActors {
    error InvalidSelection();
    error DuplicateId(uint256 id);
    error UnfundedId(uint256 id);
    error OperatorMismatch(address owner, address operator, bool expected);
    error WrongCallback();
    error RejectedTransferAccepted();
    error RevokedTransferAccepted();

    IERC1155 private immutable token;
    IERC1155State private immutable state;
    ERC1155Receiver private immutable receiver;
    uint256 private immutable cap;
    uint256[] private ids;
    mapping(address => mapping(uint256 => uint256)) public expectedBalance;
    mapping(address => mapping(address => bool)) public expectedOperator;

    struct Batch {
        address owner;
        uint256[] ids;
        uint256[] amounts;
    }

    constructor(IERC1155 subject, address[] memory users, uint256[] memory tokenIds, uint256 maxAmount)
        TokenActors(address(subject), users)
    {
        if (tokenIds.length < 2 || maxAmount == 0) revert InvalidSelection();
        token = subject;
        state = IERC1155State(address(subject));
        receiver = new ERC1155Receiver(subject);
        ids = tokenIds;
        cap = maxAmount;
        for (uint256 i; i < users.length; ++i) {
            for (uint256 j; j < users.length; ++j) {
                expectedOperator[users[i]][users[j]] = subject.isApprovedForAll(users[i], users[j]);
            }
        }
        for (uint256 i; i < ids.length; ++i) {
            uint256 id = ids[i];
            for (uint256 j; j < i; ++j) {
                if (ids[j] == id) revert DuplicateId(id);
            }
            bool funded;
            for (uint256 j; j < users.length; ++j) {
                uint256 balance = subject.balanceOf(users[j], id);
                expectedBalance[users[j]][id] = balance;
                if (balance > 0) funded = true;
            }
            if (!funded) revert UnfundedId(id);
        }
    }

    function _owner(uint256 id, uint256 seed) private view returns (address) {
        uint256 start = seed % actors.length;
        for (uint256 i; i < actors.length; ++i) {
            address user = actors[(start + i) % actors.length];
            if (expectedBalance[user][id] != 0) return user;
        }
        revert UnfundedId(id);
    }

    function _amount(address owner, uint256 id, uint256 seed) private view returns (uint256) {
        uint256 balance = expectedBalance[owner][id];
        return balance == 0 ? 0 : 1 + seed % (balance < cap ? balance : cap);
    }

    /// @dev The first ID occurs twice. The sum of both legs stays within the model balance and cap.
    function _batch(uint256 seed, uint256 ownerSeed, uint256 amountSeed) private view returns (Batch memory batch) {
        uint256 index = seed % ids.length;
        uint256 id = ids[index];
        uint256 other = ids[(index + 1 + (seed / ids.length) % (ids.length - 1)) % ids.length];
        batch.owner = _owner(id, ownerSeed);
        batch.ids = new uint256[](3);
        batch.ids[0] = id;
        batch.ids[1] = other;
        batch.ids[2] = id;
        uint256 total = _amount(batch.owner, id, amountSeed);
        batch.amounts = new uint256[](3);
        batch.amounts[0] = total - total / 2;
        batch.amounts[1] = _amount(batch.owner, other, amountSeed >> 128);
        batch.amounts[2] = total / 2;
    }

    function _approve(address owner, address operator, bool allowed) private {
        vm.prank(owner);
        token.setApprovalForAll(operator, allowed);
        if (token.isApprovedForAll(owner, operator) != allowed) revert OperatorMismatch(owner, operator, allowed);
        expectedOperator[owner][operator] = allowed;
    }

    function _move(Batch memory batch, address recipient) private {
        for (uint256 i; i < batch.ids.length; ++i) {
            expectedBalance[batch.owner][batch.ids[i]] -= batch.amounts[i];
            expectedBalance[recipient][batch.ids[i]] += batch.amounts[i];
        }
    }

    function transfer(uint256 seed, uint256 ownerSeed, uint256 roleSeed, uint256 amountSeed, bool toSelf)
        external
        record
    {
        uint256 id = ids[seed % ids.length];
        address owner = _owner(id, ownerSeed);
        (, address recipient) = _others(owner, roleSeed);
        if (toSelf) recipient = owner;
        uint256 value = _amount(owner, id, amountSeed);
        vm.prank(owner);
        token.safeTransferFrom(owner, recipient, id, value, "");
        expectedBalance[owner][id] -= value;
        expectedBalance[recipient][id] += value;
        _observe(address(token), toSelf ? E.Outcome.NoOp : E.Outcome.Changed, checkModel);
    }

    function transferBatch(uint256 seed, uint256 ownerSeed, uint256 roleSeed, uint256 amountSeed, bool delegated)
        external
        record
    {
        Batch memory batch = _batch(seed, ownerSeed, amountSeed);
        (address operator, address recipient) = _others(batch.owner, roleSeed);
        if (delegated) _approve(batch.owner, operator, true);
        vm.prank(delegated ? operator : batch.owner);
        token.safeBatchTransferFrom(batch.owner, recipient, batch.ids, batch.amounts, "");
        _move(batch, recipient);
    }

    function revoke(uint256 seed, uint256 ownerSeed, uint256 roleSeed, uint256 amountSeed) external record {
        Batch memory batch = _batch(seed, ownerSeed, amountSeed);
        (address operator, address recipient) = _others(batch.owner, roleSeed);
        _approve(batch.owner, operator, true);
        _approve(batch.owner, operator, false);
        vm.prank(operator);
        try token.safeBatchTransferFrom(batch.owner, recipient, batch.ids, batch.amounts, "") {
            revert RevokedTransferAccepted();
        } catch {}
        vm.prank(operator);
        try token.safeTransferFrom(batch.owner, recipient, batch.ids[0], batch.amounts[0], "") {
            revert RevokedTransferAccepted();
        } catch {}
    }

    function receiveSingle(uint256 seed, uint256 ownerSeed, uint256 roleSeed, bytes32 payload) external record {
        uint256 id = ids[seed % ids.length];
        address owner = _owner(id, ownerSeed);
        (address operator, address recipient) = _others(owner, roleSeed);
        _approve(owner, operator, true);
        uint256 value = _amount(owner, id, uint256(payload));
        bytes memory data = abi.encode(payload);
        uint256 callbacks = receiver.callbacks();
        vm.prank(operator);
        try token.safeTransferFrom(owner, address(receiver), id, value, data) {
            revert RejectedTransferAccepted();
        } catch {}
        checkModel();

        receiver.setAccepting(true);
        vm.prank(operator);
        token.safeTransferFrom(owner, address(receiver), id, value, data);
        receiver.setAccepting(false);
        _checkReceipt(callbacks, keccak256(abi.encode(operator, owner, id, value, data)));
        ERC1155Checks.checkBalance(state, owner, id, expectedBalance[owner][id] - value);
        vm.prank(address(receiver));
        token.safeTransferFrom(address(receiver), recipient, id, value, "");
        expectedBalance[owner][id] -= value;
        expectedBalance[recipient][id] += value;
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function receiveBatch(uint256 seed, uint256 ownerSeed, uint256 roleSeed, bytes32 payload) external record {
        Batch memory batch = _batch(seed, ownerSeed, uint256(payload));
        (address operator, address recipient) = _others(batch.owner, roleSeed);
        _approve(batch.owner, operator, true);
        bytes memory data = abi.encode(payload);
        uint256 callbacks = receiver.callbacks();
        vm.prank(operator);
        try token.safeBatchTransferFrom(batch.owner, address(receiver), batch.ids, batch.amounts, data) {
            revert RejectedTransferAccepted();
        } catch {}
        checkModel();

        ERC1155Checks.Snapshot memory snapshot =
            ERC1155Checks.capture(state, batch.owner, address(receiver), batch.ids, batch.amounts);
        receiver.setAccepting(true);
        vm.prank(operator);
        token.safeBatchTransferFrom(batch.owner, address(receiver), batch.ids, batch.amounts, data);
        receiver.setAccepting(false);
        _checkReceipt(callbacks, keccak256(abi.encode(operator, batch.owner, batch.ids, batch.amounts, data)));
        ERC1155Checks.checkTransfer(snapshot);
        vm.prank(address(receiver));
        token.safeBatchTransferFrom(address(receiver), recipient, batch.ids, batch.amounts, "");
        _move(batch, recipient);
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function _checkReceipt(uint256 beforeCalls, bytes32 expected) private view {
        if (receiver.callbacks() != beforeCalls + 1 || receiver.receipt() != expected) revert WrongCallback();
    }

    function checkModel() public view {
        address[] memory holders = new address[](ids.length * actors.length);
        uint256[] memory queryIds = new uint256[](holders.length);
        for (uint256 i; i < actors.length; ++i) {
            address owner = actors[i];
            for (uint256 j; j < actors.length; ++j) {
                address operator = actors[j];
                bool allowed = expectedOperator[owner][operator];
                if (token.isApprovedForAll(owner, operator) != allowed) {
                    revert OperatorMismatch(owner, operator, allowed);
                }
            }
            for (uint256 j; j < ids.length; ++j) {
                uint256 index = i * ids.length + j;
                holders[index] = owner;
                queryIds[index] = ids[j];
                ERC1155Checks.checkBalance(state, owner, ids[j], expectedBalance[owner][ids[j]]);
            }
        }
        ERC1155Checks.checkBatch(state, holders, queryIds);
        for (uint256 i; i < ids.length; ++i) {
            ERC1155Checks.checkBalance(state, address(receiver), ids[i], 0);
        }
    }
}

/// @notice Existing ERC-1155 IDs with exact transfers and at least three test actors.
abstract contract ERC1155Campaign is TokenCampaign {
    ERC1155Handler internal multiTokenHandler;

    function _startERC1155Campaign(
        IERC1155 subject,
        address[] memory users,
        uint256[] memory tokenIds,
        uint256 maxAmount
    ) internal {
        multiTokenHandler = new ERC1155Handler(subject, users, tokenIds, maxAmount);
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = multiTokenHandler.transfer.selector;
        selectors[1] = multiTokenHandler.transferBatch.selector;
        selectors[2] = multiTokenHandler.revoke.selector;
        selectors[3] = multiTokenHandler.receiveSingle.selector;
        selectors[4] = multiTokenHandler.receiveBatch.selector;
        _targetTokenActions(multiTokenHandler, selectors);
        invariant_multiTokenAccounting();
    }

    function invariant_multiTokenAccounting() public view {
        multiTokenHandler.checkModel();
    }
}
