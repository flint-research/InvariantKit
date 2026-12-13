// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC1155Campaign, ERC1155Handler} from "../../foundry/ERC1155Campaign.sol";
import {ERC1155Checks} from "../../src/erc1155/ERC1155Checks.sol";
import {TestInventory} from "../fixtures/TestInventory.sol";
import {IERC1155} from "forge-std/interfaces/IERC1155.sol";

contract ERC1155InvariantTest is ERC1155Campaign {
    TestInventory private subject;
    address[] private users;
    uint256[] private ids;

    function setUp() public {
        users.push(makeAddr("Alice"));
        users.push(makeAddr("Bob"));
        users.push(makeAddr("Carol"));
        ids.push(0);
        ids.push(7);
        ids.push(type(uint256).max);
        subject = new TestInventory();
        subject.fund(users[0], 0, 100);
        subject.fund(users[0], 7, 5);
        subject.fund(users[1], type(uint256).max, 1);
        subject.fund(address(this), 7, 9);
        vm.prank(users[0]);
        subject.setApprovalForAll(users[1], true);
        _startERC1155Campaign(IERC1155(address(subject)), users, ids, type(uint256).max);
    }

    function test_delegationReceiptsAndDepletedOwner() public {
        assertTrue(multiTokenHandler.expectedOperator(users[0], users[1]));
        multiTokenHandler.transferBatch(0, 0, 0, 99, true);
        assertEq(subject.balanceOf(users[2], 0), 100);
        assertEq(subject.balanceOf(users[2], 7), 1);
        multiTokenHandler.transfer(0, 0, 0, 10, true);
        multiTokenHandler.revoke(1, 0, 0, 0);
        assertFalse(subject.isApprovedForAll(users[0], users[1]));
        multiTokenHandler.receiveSingle(2, 0, 0, bytes32(type(uint256).max));
        multiTokenHandler.receiveBatch(0, 0, 1, bytes32(uint256(99)));
        assertEq(subject.balanceOf(address(this), 7), 9);
        invariant_multiTokenAccounting();
        afterInvariant();
    }

    function test_requiresDistinctFundedIdsAndACap() public {
        IERC1155 token = IERC1155(address(subject));
        vm.expectRevert(ERC1155Handler.InvalidSelection.selector);
        new ERC1155Handler(token, users, ids, 0);
        ids.push(0);
        vm.expectRevert(abi.encodeWithSelector(ERC1155Handler.DuplicateId.selector, 0));
        new ERC1155Handler(token, users, ids, 1);
        ids[3] = 13;
        vm.expectRevert(abi.encodeWithSelector(ERC1155Handler.UnfundedId.selector, 13));
        new ERC1155Handler(token, users, ids, 1);
    }

    function test_detectsUnrelatedBalanceAndOperatorChanges() public {
        subject.fund(users[2], 7, 1);
        vm.expectPartialRevert(ERC1155Checks.BalanceMismatch.selector);
        multiTokenHandler.checkModel();
        vm.prank(users[0]);
        subject.setApprovalForAll(users[1], false);
        vm.expectPartialRevert(ERC1155Handler.OperatorMismatch.selector);
        multiTokenHandler.checkModel();
    }

    function test_operatorCannotTransferAfterRevocation() public {
        vm.mockCall(address(subject), abi.encodePacked(IERC1155.safeTransferFrom.selector), "");
        vm.expectRevert(ERC1155Handler.RevokedTransferAccepted.selector);
        multiTokenHandler.revoke(0, 0, 0, 1);
    }

    function test_batchMustRejectWrongReceiverResponse() public {
        vm.mockCall(address(subject), abi.encodePacked(IERC1155.safeBatchTransferFrom.selector), "");
        vm.expectRevert(ERC1155Handler.RejectedTransferAccepted.selector);
        multiTokenHandler.receiveBatch(0, 0, 0, 0);
    }
}
