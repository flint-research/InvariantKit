// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TransitionEvidence as E} from "invariantkit-foundry/TransitionEvidence.sol";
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
        _measureTokenActions(
            "openzeppelin.erc1155",
            "test/LocalInventory.t.sol:LocalInventory#local-inventory@oz-5.2.0",
            address(subject)
        );
    }

    function afterInvariant() public override {
        super.afterInvariant();
        _requireTransition(
            multiTokenHandler.transfer.selector,
            E.Check(
                "ERC1155Handler.transfer",
                "safeTransferFrom(address,address,uint256,uint256,bytes)",
                "holder",
                "positive amount within balance",
                "exact ID deltas for distinct recipients, self balances unchanged",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            multiTokenHandler.receiveSingle.selector,
            E.Check(
                "ERC1155Handler.receiveSingle",
                "safeTransferFrom(address,address,uint256,uint256,bytes)",
                "operator",
                "approved operator and accepting receiver",
                "single receipt and tracked balances after forwarding",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            multiTokenHandler.receiveBatch.selector,
            E.Check(
                "ERC1155Handler.receiveBatch",
                "safeBatchTransferFrom(address,address,uint256[],uint256[],bytes)",
                "operator",
                "approved batch with a repeated ID",
                "ordered callback and exact aggregate balance deltas",
                E.Outcome.Changed
            )
        );
    }
}
