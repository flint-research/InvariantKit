// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IInventoryReceiver {
    function onERC1155Received(address operator, address from, uint256 id, uint256 amount, bytes calldata data)
        external
        returns (bytes4);
    function onERC1155BatchReceived(
        address operator,
        address from,
        uint256[] calldata ids,
        uint256[] calldata amounts,
        bytes calldata data
    ) external returns (bytes4);
}

/// @dev Local ledger with the subset of ERC-1155 used by the campaign.
contract TestInventory {
    mapping(address => mapping(uint256 => uint256)) public balanceOf;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    function fund(address user, uint256 id, uint256 value) external {
        balanceOf[user][id] += value;
    }

    function balanceOfBatch(address[] calldata holders, uint256[] calldata ids)
        external
        view
        returns (uint256[] memory balances)
    {
        require(holders.length == ids.length);
        balances = new uint256[](ids.length);
        for (uint256 i; i < ids.length; ++i) {
            balances[i] = balanceOf[holders[i]][ids[i]];
        }
    }

    function setApprovalForAll(address operator, bool allowed) external {
        isApprovedForAll[msg.sender][operator] = allowed;
    }

    function _move(address from, address to, uint256 id, uint256 amount) private {
        require(to != address(0) && (msg.sender == from || isApprovedForAll[from][msg.sender]));
        balanceOf[from][id] -= amount;
        balanceOf[to][id] += amount;
    }

    function safeTransferFrom(address from, address to, uint256 id, uint256 amount, bytes calldata data) external {
        _move(from, to, id, amount);
        if (to.code.length != 0) {
            bytes4 result = IInventoryReceiver(to).onERC1155Received(msg.sender, from, id, amount, data);
            require(result == IInventoryReceiver.onERC1155Received.selector);
        }
    }

    function safeBatchTransferFrom(
        address from,
        address to,
        uint256[] calldata ids,
        uint256[] calldata amounts,
        bytes calldata data
    ) external {
        require(ids.length == amounts.length);
        for (uint256 i; i < ids.length; ++i) {
            _move(from, to, ids[i], amounts[i]);
        }
        if (to.code.length != 0) {
            bytes4 result = IInventoryReceiver(to).onERC1155BatchReceived(msg.sender, from, ids, amounts, data);
            require(result == IInventoryReceiver.onERC1155BatchReceived.selector);
        }
    }
}
