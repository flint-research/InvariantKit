// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC1155Checks, IERC1155State} from "../../src/erc1155/ERC1155Checks.sol";
import {TestInventory} from "../fixtures/TestInventory.sol";
import {Test} from "forge-std/Test.sol";

contract ERC1155ChecksTest is Test {
    TestInventory private subject;
    IERC1155State private token;
    address private alice;
    address private bob;
    uint256[] private ids;

    function setUp() public {
        subject = new TestInventory();
        token = IERC1155State(address(subject));
        alice = makeAddr("Alice");
        bob = makeAddr("Bob");
        ids.push(0);
        ids.push(type(uint256).max);
        ids.push(0);
        subject.fund(alice, 0, 100);
        subject.fund(alice, type(uint256).max, 7);
        subject.fund(bob, 0, 11);
    }

    function capture(address recipient, uint256[] memory amounts)
        external
        view
        returns (ERC1155Checks.Snapshot memory)
    {
        return ERC1155Checks.capture(token, alice, recipient, ids, amounts);
    }

    function check(ERC1155Checks.Snapshot memory beforeTransfer) external view {
        ERC1155Checks.checkTransfer(beforeTransfer);
    }

    function query(address[] memory users) external view {
        ERC1155Checks.checkBatch(token, users, ids);
    }

    function testFuzz_nonAdjacentDuplicates(uint8 first, uint8 last, uint8 middle) public {
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = uint256(first) % 101;
        amounts[1] = uint256(middle) % 8;
        amounts[2] = uint256(last) % (101 - amounts[0]);
        uint256[] memory input = ids;
        ERC1155Checks.Snapshot memory beforeTransfer = ERC1155Checks.capture(token, alice, bob, input, amounts);
        assertEq(beforeTransfer.count, 2);
        input[0] = 9;
        vm.prank(alice);
        subject.safeBatchTransferFrom(alice, bob, ids, amounts, "");
        ERC1155Checks.checkTransfer(beforeTransfer);
        assertEq(subject.balanceOf(bob, 0), 11 + amounts[0] + amounts[2]);
    }

    function test_selfTransferCanReuseTheFullBalance() public {
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100;
        amounts[1] = 7;
        amounts[2] = 100;
        ERC1155Checks.Snapshot memory snapshot = this.capture(alice, amounts);
        vm.prank(alice);
        subject.safeBatchTransferFrom(alice, alice, ids, amounts, "");
        ERC1155Checks.checkTransfer(snapshot);
        vm.expectRevert(abi.encodeWithSelector(ERC1155Checks.AmountExceedsBalance.selector, 0, 0, 100));
        this.capture(bob, amounts);
    }

    function test_rejectsMismatchedArrays() public {
        vm.expectRevert(ERC1155Checks.InvalidBatch.selector);
        this.capture(bob, new uint256[](2));
        vm.expectRevert(ERC1155Checks.InvalidBatch.selector);
        this.query(new address[](1));
    }

    function test_incorrectRecipientDeltaFails() public {
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 5;
        amounts[2] = 2;
        ERC1155Checks.Snapshot memory snapshot = this.capture(bob, amounts);
        vm.prank(alice);
        subject.safeBatchTransferFrom(alice, bob, ids, amounts, "");
        subject.fund(bob, 0, 1);
        vm.expectRevert(abi.encodeWithSelector(ERC1155Checks.BalanceMismatch.selector, bob, 0, 18, 19));
        this.check(snapshot);
    }

    function test_wrongBatchLengthAndOrderFail() public {
        address[] memory users = new address[](3);
        users[0] = alice;
        users[1] = alice;
        users[2] = bob;
        this.query(users);
        bytes memory queryData = abi.encodeCall(IERC1155State.balanceOfBatch, (users, ids));
        vm.mockCall(address(subject), queryData, abi.encode(new uint256[](2)));
        vm.expectRevert(abi.encodeWithSelector(ERC1155Checks.BatchLengthMismatch.selector, 3, 2));
        this.query(users);
        uint256[] memory wrong = new uint256[](3);
        wrong[0] = 11;
        wrong[1] = 7;
        wrong[2] = 100;
        vm.mockCall(address(subject), queryData, abi.encode(wrong));
        vm.expectRevert(abi.encodeWithSelector(ERC1155Checks.BatchValueMismatch.selector, 0, 100, 11));
        this.query(users);
    }
}
