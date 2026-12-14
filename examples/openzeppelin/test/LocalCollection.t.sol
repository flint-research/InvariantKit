// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TransitionEvidence as E} from "invariantkit-foundry/TransitionEvidence.sol";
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
        _measureTokenActions(
            "openzeppelin.erc721",
            "test/LocalCollection.t.sol:LocalCollection#local-collection@oz-5.2.0",
            address(subject)
        );
    }

    function afterInvariant() public override {
        super.afterInvariant();
        _requireTransition(
            nftHandler.transferApproved.selector,
            E.Check(
                "ERC721Handler.transferApproved",
                "transferFrom(address,address,uint256)",
                "approved delegate",
                "token approval without operator rights",
                "new owner, cleared approval and updated balances",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            nftHandler.transferAsOperator.selector,
            E.Check(
                "ERC721Handler.transferAsOperator",
                "safeTransferFrom(address,address,uint256)",
                "operator",
                "operator rights without token approval",
                "new owner, cleared approval and updated balances",
                E.Outcome.Changed
            )
        );
        _requireTransition(
            nftHandler.revoke.selector,
            E.Check(
                "ERC721Handler.revoke",
                "transferFrom(address,address,uint256)",
                "revoked delegate",
                "token and operator permissions revoked",
                "rejection preserves ownership, permissions and balances",
                E.Outcome.Denied
            )
        );
        _requireTransition(
            nftHandler.safeTransfer.selector,
            E.Check(
                "ERC721Handler.safeTransfer",
                "safeTransferFrom(address,address,uint256,bytes)",
                "approved delegate",
                "approved token and accepting receiver",
                "receipt data and custody verified before forwarding",
                E.Outcome.Changed
            )
        );
    }
}
