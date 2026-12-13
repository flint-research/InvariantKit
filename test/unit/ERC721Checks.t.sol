// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721Checks, IERC721State} from "../../src/erc721/ERC721Checks.sol";
import {TestCollection} from "../fixtures/TestCollection.sol";
import {Test} from "forge-std/Test.sol";

contract ERC721ChecksTest is Test {
    TestCollection private collection;
    IERC721State private token;
    address private recipient;
    address private delegate;

    function setUp() public {
        collection = new TestCollection();
        token = IERC721State(address(collection));
        recipient = makeAddr("recipient");
        delegate = makeAddr("delegate");
        collection.mint(address(this), 7);
        collection.mint(recipient, 8);
        collection.approve(delegate, 7);
    }

    function check(ERC721Checks.Snapshot memory snapshot) external view {
        ERC721Checks.checkTransfer(snapshot);
    }

    function test_selfTransferMustClearApproval() public {
        ERC721Checks.Snapshot memory snapshot = ERC721Checks.capture(token, 7, address(this));
        vm.expectRevert(abi.encodeWithSelector(ERC721Checks.WrongApproval.selector, 7, address(0), delegate));
        this.check(snapshot);
        collection.transferFrom(address(this), address(this), 7);
        ERC721Checks.checkTransfer(snapshot);
    }

    function test_existingRecipientBalanceAndWrongDelta() public {
        ERC721Checks.Snapshot memory snapshot = ERC721Checks.capture(token, 7, recipient);
        vm.prank(delegate);
        collection.transferFrom(address(this), recipient, 7);
        ERC721Checks.checkTransfer(snapshot);
        collection.mint(recipient, 9);
        vm.expectRevert(abi.encodeWithSelector(ERC721Checks.WrongBalance.selector, recipient, 2, 3));
        this.check(snapshot);
    }
}
