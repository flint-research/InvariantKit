// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC1155} from "forge-std/interfaces/IERC1155.sol";

/// @dev The campaign empties this receiver after every accepted transfer.
contract ERC1155Receiver {
    IERC1155 private immutable token;
    address private immutable handler;
    bool private accepting;
    uint256 public callbacks;
    bytes32 public receipt;

    constructor(IERC1155 subject) {
        token = subject;
        handler = msg.sender;
    }

    function setAccepting(bool value) external {
        require(msg.sender == handler);
        accepting = value;
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == 0x4e2312e0;
    }

    function onERC1155Received(address operator, address from, uint256 id, uint256 amount, bytes calldata data)
        external
        returns (bytes4)
    {
        require(msg.sender == address(token));
        if (!accepting) return bytes4(0);
        require(token.balanceOf(address(this), id) == amount, "single receipt balance");
        ++callbacks;
        receipt = keccak256(abi.encode(operator, from, id, amount, data));
        return this.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(
        address operator,
        address from,
        uint256[] calldata ids,
        uint256[] calldata amounts,
        bytes calldata data
    ) external returns (bytes4) {
        require(msg.sender == address(token));
        if (!accepting) return bytes4(0);
        for (uint256 i; i < ids.length; ++i) {
            uint256 total;
            for (uint256 j; j < ids.length; ++j) {
                if (ids[j] == ids[i]) total += amounts[j];
            }
            require(token.balanceOf(address(this), ids[i]) == total, "batch receipt balance");
        }
        ++callbacks;
        receipt = keccak256(abi.encode(operator, from, ids, amounts, data));
        return this.onERC1155BatchReceived.selector;
    }
}
