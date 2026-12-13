// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721} from "forge-std/interfaces/IERC721.sol";
import {ERC721Campaign} from "invariantkit-foundry/ERC721Campaign.sol";

contract LocalCollection is ERC721 {
    constructor(address[] memory users, uint256[] memory ids) ERC721("Tickets", "TKT") {
        for (uint256 i; i < ids.length; ++i) {
            _mint(users[i % users.length], ids[i]);
        }
        _mint(users[0], 123); // A stationary token, outside the transfer set.
    }
}

contract LocalCollectionTest is ERC721Campaign {
    function setUp() public {
        address[] memory users = new address[](3);
        users[0] = makeAddr("Alice");
        users[1] = makeAddr("Bob");
        users[2] = makeAddr("Carol");
        uint256[] memory ids = new uint256[](3);
        ids[0] = 0;
        ids[1] = 42;
        ids[2] = type(uint256).max;
        LocalCollection subject = new LocalCollection(users, ids);
        _startERC721Campaign(IERC721(address(subject)), users, ids);
    }
}
