// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {BookingAdapter} from "./BookingAdapter.sol";
import {BookingHandler} from "./BookingGenerated.t.sol";
import {ReservationRegistry} from "../src/ReservationRegistry.sol";

contract StaleOccupancy is ReservationRegistry {
    constructor() ReservationRegistry(2) {}

    function _release(uint256 id) internal override {
        delete bookings[id];
    }
}

contract BookingControlsTest is Test {
    BookingHandler private handler;
    ReservationRegistry private registry;

    function setUp() public {
        handler = new BookingHandler();
        registry = ReservationRegistry(handler.subject());
    }

    function test_fullCapacityAndCancellationPreserveOtherReservation() public {
        handler.actFull(0);
        assertEq(registry.occupied(), 2);
        assertEq(handler.counts(handler.actFull.selector).denied, 1);
        (address owner, uint256 expiry) = registry.bookings(1);
        handler.actWrongOwner(0);
        handler.actCancel(0);
        assertEq(registry.occupied(), 1);
        (address current, uint256 until) = registry.bookings(1);
        assertEq(current, owner);
        assertEq(until, expiry);
        handler.actReserve(0);
        assertEq(registry.occupied(), 2);
        handler.finish(2);
        assertEq(registry.occupied(), 0);
        assertEq(handler.counts(handler.actExpire.selector).attempts, 0);
    }

    function test_expiryStartsAtEquality() public {
        handler.actReserve(0);
        (, uint256 until) = registry.bookings(0);
        handler.actEarly(0);
        assertEq(vm.getBlockTimestamp(), until - 1);
        assertEq(registry.occupied(), 1);
        handler.actExpire(0);
        assertEq(vm.getBlockTimestamp(), until);
        assertEq(registry.occupied(), 0);
    }

    function test_identifierCanChangeOwnersAfterExpiry() public {
        handler.actReserve(1);
        (address first, uint256 until) = registry.bookings(1);
        handler.actReuse(1);
        (address next, uint256 expiry) = registry.bookings(1);
        assertNotEq(next, first);
        assertGt(expiry, until);
        assertEq(registry.occupied(), 1);
    }

    function test_detectsCountThatDoesNotFallAfterCancellation() public {
        handler.actReserve(0);
        vm.etch(address(registry), address(new StaleOccupancy()).code);
        vm.expectRevert(abi.encodeWithSelector(BookingAdapter.WrongOccupancy.selector, 0, 1));
        handler.actCancel(0);
        assertEq(handler.counts(handler.actCancel.selector).changed, 0);
    }
}
