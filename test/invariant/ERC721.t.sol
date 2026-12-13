// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721Campaign, ERC721Handler} from "../../foundry/ERC721Campaign.sol";
import {TokenActors} from "../../foundry/TokenActors.sol";
import {ERC721Checks, IERC721State} from "../../src/erc721/ERC721Checks.sol";
import {TestCollection} from "../fixtures/TestCollection.sol";
import {IERC721} from "forge-std/interfaces/IERC721.sol";

contract ERC721InvariantTest is ERC721Campaign {
    TestCollection private subject;
    address[] private users;
    uint256[] private ids;

    function setUp() public {
        users.push(makeAddr("Alice"));
        users.push(makeAddr("Bob"));
        users.push(makeAddr("Carol"));
        ids.push(0);
        ids.push(7);
        ids.push(type(uint256).max);
        subject = new TestCollection();
        subject.mint(users[0], ids[0]);
        subject.mint(users[0], ids[1]);
        subject.mint(users[1], ids[2]);
        subject.mint(users[1], 123);
        vm.startPrank(users[0]);
        subject.approve(users[2], 7);
        subject.setApprovalForAll(users[1], true);
        vm.stopPrank();
        _startERC721Campaign(IERC721(address(subject)), users, ids);
    }

    function test_existingPermissionsAndUntrackedBalances() public {
        assertEq(nftHandler.expectedApproval(7), users[2]);
        assertTrue(nftHandler.expectedOperator(users[0], users[1]));
        nftHandler.transfer(1, 0, true);
        assertEq(subject.getApproved(7), address(0));
        assertEq(subject.balanceOf(users[0]), 2);
        nftHandler.transferApproved(0, 0);
        assertEq(subject.ownerOf(0), users[2]);
        assertFalse(subject.isApprovedForAll(users[0], users[1]));
        nftHandler.transferAsOperator(2, 0);
        nftHandler.revoke(1, 0);
        nftHandler.safeTransfer(2, 1, bytes32(type(uint256).max));
        assertEq(subject.ownerOf(123), users[1]);
        invariant_collectionAccounting();
        afterInvariant();
    }

    function test_rejectsDuplicateIdsEmptySelectionAndUnknownOwner() public {
        IERC721 token = IERC721(address(subject));
        vm.expectRevert(ERC721Handler.EmptyCollection.selector);
        new ERC721Handler(token, users, new uint256[](0));
        ids.push(0);
        vm.expectRevert(abi.encodeWithSelector(ERC721Handler.DuplicateId.selector, 0));
        new ERC721Handler(token, users, ids);
        ids.pop();
        address owner = users[1];
        users[1] = makeAddr("outside");
        vm.expectRevert(abi.encodeWithSelector(ERC721Handler.UntrackedOwner.selector, type(uint256).max, owner));
        new ERC721Handler(token, users, ids);
        users.pop();
        vm.expectRevert(TokenActors.InsufficientActors.selector);
        new ERC721Handler(token, users, ids);
    }

    function test_detectsWrongOwner() public {
        vm.prank(users[0]);
        subject.transferFrom(users[0], users[1], 0);
        vm.expectPartialRevert(ERC721Checks.WrongOwner.selector);
        nftHandler.checkModel();
    }

    function test_detectsUnrelatedOperatorChange() public {
        vm.prank(users[0]);
        subject.setApprovalForAll(users[1], false);
        vm.expectPartialRevert(ERC721Checks.WrongOperator.selector);
        nftHandler.checkModel();
    }

    function test_rejectsSuccessfulTransferWithoutReceiverAcceptance() public {
        vm.mockCall(address(subject), abi.encodeWithSignature("safeTransferFrom(address,address,uint256,bytes)"), "");
        vm.expectRevert(ERC721Handler.RejectedTransferAccepted.selector);
        nftHandler.safeTransfer(0, 0, 0);
    }

    function test_rejectsSuccessfulTransferAfterRevocation() public {
        vm.mockCall(address(subject), abi.encodeCall(IERC721.transferFrom, (users[0], users[2], 0)), "");
        vm.expectRevert(ERC721Handler.RevokedTransferAccepted.selector);
        nftHandler.revoke(0, 0);
    }
}
