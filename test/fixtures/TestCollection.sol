// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC721TokenReceiver} from "forge-std/interfaces/IERC721.sol";

/// @dev Only the ERC-721 operations used by the local campaign.
contract TestCollection {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public getApproved;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    function mint(address owner, uint256 id) external {
        require(owner != address(0) && ownerOf[id] == address(0));
        ownerOf[id] = owner;
        ++balanceOf[owner];
    }

    function approve(address spender, uint256 id) external {
        address owner = ownerOf[id];
        require(owner == msg.sender || isApprovedForAll[owner][msg.sender]);
        getApproved[id] = spender;
    }

    function setApprovalForAll(address spender, bool allowed) external {
        isApprovedForAll[msg.sender][spender] = allowed;
    }

    function transferFrom(address from, address to, uint256 id) public {
        require(ownerOf[id] == from && to != address(0));
        require(msg.sender == from || getApproved[id] == msg.sender || isApprovedForAll[from][msg.sender]);
        delete getApproved[id];
        ownerOf[id] = to;
        --balanceOf[from];
        ++balanceOf[to];
    }

    function safeTransferFrom(address from, address to, uint256 id) external {
        safeTransferFrom(from, to, id, "");
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public {
        transferFrom(from, to, id);
        if (to.code.length != 0) {
            bytes4 accepted = IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, data);
            require(accepted == IERC721TokenReceiver.onERC721Received.selector);
        }
    }
}
