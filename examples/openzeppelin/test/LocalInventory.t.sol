// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import {IERC1155} from "forge-std/interfaces/IERC1155.sol";
import {ERC1155Campaign} from "invariantkit-foundry/ERC1155Campaign.sol";

contract LocalInventory is ERC1155 {
    constructor(address[] memory users, uint256[] memory ids) ERC1155("") {
        _mint(users[0], ids[0], 500, "");
        _mint(users[0], ids[1], 40, "");
        _mint(users[1], ids[2], 1000, "");
    }
}

contract LocalInventoryTest is ERC1155Campaign {
    function setUp() public {
        address[] memory users = new address[](3);
        users[0] = makeAddr("Alice");
        users[1] = makeAddr("Bob");
        users[2] = makeAddr("Carol");
        uint256[] memory ids = new uint256[](3);
        ids[0] = 0;
        ids[1] = 42;
        ids[2] = type(uint256).max;
        LocalInventory subject = new LocalInventory(users, ids);
        _startERC1155Campaign(IERC1155(address(subject)), users, ids, 100);
    }
}
