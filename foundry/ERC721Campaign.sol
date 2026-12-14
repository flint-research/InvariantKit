// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721Checks, IERC721State} from "../src/erc721/ERC721Checks.sol";
import {TransitionEvidence as E} from "./TransitionEvidence.sol";
import {TokenActors, TokenCampaign} from "./TokenActors.sol";
import {IERC721, IERC721TokenReceiver} from "forge-std/interfaces/IERC721.sol";

/// @dev Reject with the wrong return value first. A successful callback must observe the completed transfer.
contract CampaignReceiver is IERC721TokenReceiver {
    IERC721 private immutable token;
    address private immutable handler;
    bool private accepting;
    uint256 public callbacks;
    bytes32 public receipt;

    constructor(IERC721 subject) {
        token = subject;
        handler = msg.sender;
    }

    function setAccepting(bool value) external {
        require(msg.sender == handler);
        accepting = value;
    }

    function onERC721Received(address operator, address from, uint256 id, bytes calldata data)
        external
        returns (bytes4)
    {
        require(msg.sender == address(token));
        ++callbacks;
        receipt = keccak256(abi.encode(operator, from, id, data));
        if (!accepting) return bytes4(0);
        require(token.ownerOf(id) == address(this) && token.balanceOf(address(this)) == 1, "receiver custody");
        require(token.getApproved(id) == address(0), "receiver approval");
        return this.onERC721Received.selector;
    }
}

contract ERC721Handler is TokenActors {
    error EmptyCollection();
    error DuplicateId(uint256 id);
    error UntrackedOwner(uint256 id, address owner);
    error RevokedTransferAccepted();
    error RejectedTransferAccepted();
    error WrongCallback();

    IERC721 private immutable token;
    IERC721State private immutable state;
    CampaignReceiver private immutable receiver;
    uint256[] private ids;
    mapping(uint256 => address) public expectedOwner;
    mapping(uint256 => address) public expectedApproval;
    mapping(address => uint256) public expectedBalance;
    mapping(address => mapping(address => bool)) public expectedOperator;

    constructor(IERC721 subject, address[] memory users, uint256[] memory tokenIds)
        TokenActors(address(subject), users)
    {
        if (tokenIds.length == 0) revert EmptyCollection();
        token = subject;
        state = IERC721State(address(subject));
        receiver = new CampaignReceiver(subject);
        ids = tokenIds;
        for (uint256 i; i < users.length; ++i) {
            address user = users[i];
            expectedBalance[user] = subject.balanceOf(user);
            for (uint256 j; j < users.length; ++j) {
                expectedOperator[user][users[j]] = subject.isApprovedForAll(user, users[j]);
            }
        }
        uint256[] memory held = new uint256[](users.length);
        for (uint256 i; i < ids.length; ++i) {
            uint256 id = ids[i];
            if (expectedOwner[id] != address(0)) revert DuplicateId(id);
            address owner = subject.ownerOf(id);
            if (position[owner] == 0) revert UntrackedOwner(id, owner);
            uint256 count = ++held[position[owner] - 1];
            if (count > expectedBalance[owner]) revert ERC721Checks.WrongBalance(owner, count, expectedBalance[owner]);
            expectedOwner[id] = owner;
            expectedApproval[id] = subject.getApproved(id);
        }
    }

    function _approve(uint256 id, address delegate) private {
        address owner = expectedOwner[id];
        vm.prank(owner);
        token.approve(delegate, id);
        ERC721Checks.checkToken(state, id, owner, delegate);
        expectedApproval[id] = delegate;
    }

    function _operator(address owner, address delegate, bool allowed) private {
        vm.prank(owner);
        token.setApprovalForAll(delegate, allowed);
        ERC721Checks.checkOperator(state, owner, delegate, allowed);
        expectedOperator[owner][delegate] = allowed;
    }

    function _move(uint256 id, address recipient) private {
        --expectedBalance[expectedOwner[id]];
        ++expectedBalance[recipient];
        expectedOwner[id] = recipient;
        expectedApproval[id] = address(0);
    }

    function transfer(uint256 seed, uint256 roleSeed, bool toSelf) external record {
        uint256 id = ids[seed % ids.length];
        address owner = expectedOwner[id];
        (address delegate, address recipient) = _others(owner, roleSeed);
        if (toSelf) recipient = owner;
        _approve(id, delegate);
        vm.prank(owner);
        token.transferFrom(owner, recipient, id);
        _move(id, recipient);
    }

    function transferApproved(uint256 seed, uint256 roleSeed) external record {
        uint256 id = ids[seed % ids.length];
        address owner = expectedOwner[id];
        (address delegate, address recipient) = _others(owner, roleSeed);
        _operator(owner, delegate, false);
        _approve(id, delegate);
        vm.prank(delegate);
        token.transferFrom(owner, recipient, id);
        _move(id, recipient);
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function transferAsOperator(uint256 seed, uint256 roleSeed) external record {
        uint256 id = ids[seed % ids.length];
        address owner = expectedOwner[id];
        (address delegate, address recipient) = _others(owner, roleSeed);
        _approve(id, address(0));
        _operator(owner, delegate, true);
        vm.prank(delegate);
        token.safeTransferFrom(owner, recipient, id);
        _move(id, recipient);
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function revoke(uint256 seed, uint256 roleSeed) external record {
        uint256 id = ids[seed % ids.length];
        address owner = expectedOwner[id];
        (address delegate, address recipient) = _others(owner, roleSeed);
        _operator(owner, delegate, true);
        _approve(id, delegate);
        _operator(owner, delegate, false);
        _approve(id, address(0));
        vm.prank(delegate);
        try token.transferFrom(owner, recipient, id) {
            revert RevokedTransferAccepted();
        } catch {}
        _observe(address(token), E.Outcome.Denied, checkModel);
    }

    function safeTransfer(uint256 seed, uint256 roleSeed, bytes32 payload) external record {
        uint256 id = ids[seed % ids.length];
        address owner = expectedOwner[id];
        (address delegate, address recipient) = _others(owner, roleSeed);
        _approve(id, delegate);
        bytes memory data = abi.encode(payload);
        uint256 beforeCalls = receiver.callbacks();
        vm.prank(delegate);
        try token.safeTransferFrom(owner, address(receiver), id, data) {
            revert RejectedTransferAccepted();
        } catch {}
        checkModel();
        if (receiver.callbacks() != beforeCalls) revert WrongCallback();

        receiver.setAccepting(true);
        vm.prank(delegate);
        token.safeTransferFrom(owner, address(receiver), id, data);
        receiver.setAccepting(false);
        if (
            receiver.callbacks() != beforeCalls + 1
                || receiver.receipt() != keccak256(abi.encode(delegate, owner, id, data))
        ) {
            revert WrongCallback();
        }
        ERC721Checks.checkToken(state, id, address(receiver), address(0));
        ERC721Checks.checkBalance(state, owner, expectedBalance[owner] - 1);
        vm.prank(address(receiver));
        token.transferFrom(address(receiver), recipient, id);
        _move(id, recipient);
        _observe(address(token), E.Outcome.Changed, checkModel);
    }

    function checkModel() public view {
        ERC721Checks.checkBalance(state, address(receiver), 0);
        for (uint256 i; i < ids.length; ++i) {
            uint256 id = ids[i];
            ERC721Checks.checkToken(state, id, expectedOwner[id], expectedApproval[id]);
        }
        for (uint256 i; i < actors.length; ++i) {
            address owner = actors[i];
            ERC721Checks.checkBalance(state, owner, expectedBalance[owner]);
            for (uint256 j; j < actors.length; ++j) {
                address delegate = actors[j];
                ERC721Checks.checkOperator(state, owner, delegate, expectedOperator[owner][delegate]);
            }
        }
    }
}

/// @notice Track a fixed set of existing ERC-721 IDs held by test actors. Untracked IDs must stay put.
abstract contract ERC721Campaign is TokenCampaign {
    ERC721Handler internal nftHandler;

    function _startERC721Campaign(IERC721 subject, address[] memory users, uint256[] memory tokenIds) internal {
        nftHandler = new ERC721Handler(subject, users, tokenIds);
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = nftHandler.transfer.selector;
        selectors[1] = nftHandler.transferApproved.selector;
        selectors[2] = nftHandler.transferAsOperator.selector;
        selectors[3] = nftHandler.revoke.selector;
        selectors[4] = nftHandler.safeTransfer.selector;
        _targetTokenActions(nftHandler, selectors);
        invariant_collectionAccounting();
    }

    function invariant_collectionAccounting() public view {
        nftHandler.checkModel();
    }
}
