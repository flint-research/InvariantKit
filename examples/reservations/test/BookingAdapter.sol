// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CustomAdapter} from "invariantkit-foundry/CustomCampaign.sol";
import {TransitionEvidence as E} from "invariantkit-foundry/TransitionEvidence.sol";
import {ReservationRegistry} from "../src/ReservationRegistry.sol";

abstract contract BookingAdapter is CustomAdapter {
    address private constant KEEPER = address(0x3010);
    ReservationRegistry internal immutable registry;
    address[2] private customers;
    uint256[2] private deadlines;

    error WrongBooking(uint256 id);
    error WrongOccupancy(uint256 expected, uint256 observed);

    constructor() CustomAdapter(address(new ReservationRegistry(2))) {
        registry = ReservationRegistry(subject);
    }

    function remaining() public view override returns (uint256 count) {
        for (uint256 i; i < 2; ++i) {
            if (customers[i] != address(0)) ++count;
        }
    }

    function checkState() public view override {
        require(registry.capacity() == 2, "capacity");
        if (registry.occupied() != remaining()) revert WrongOccupancy(remaining(), registry.occupied());
        for (uint256 i; i < 2; ++i) {
            (address owner, uint256 until) = registry.bookings(i);
            if (owner != customers[i] || until != deadlines[i]) revert WrongBooking(i);
        }
        // The third identifier is only attempted when all places are occupied.
        (address extra, uint256 expiry) = registry.bookings(2);
        if (extra != address(0) || expiry != 0) revert WrongBooking(2);
    }

    function _customer(uint256 seed) private pure returns (address) {
        return address(uint160(0x3001 + (seed % 2)));
    }

    function _reserve(uint256 id, address owner, uint256 seed) private {
        uint256 until = vm.getBlockTimestamp() + 2 + (seed >> 8) % 1 days;
        vm.prank(owner);
        registry.reserve(id, until);
        customers[id] = owner;
        deadlines[id] = until;
        checkState();
    }

    function _release(uint256 id, bool cancel) private {
        if (cancel) {
            vm.prank(customers[id]);
            registry.cancel(id);
        } else {
            if (vm.getBlockTimestamp() < deadlines[id]) vm.warp(deadlines[id]);
            vm.prank(KEEPER);
            registry.expire(id);
        }
        delete customers[id];
        delete deadlines[id];
        checkState();
    }

    function _closeOne() internal override {
        _release(customers[0] != address(0) ? 0 : 1, false);
    }

    function _active(uint256 id, uint256 seed) private {
        if (customers[id] != address(0) && vm.getBlockTimestamp() >= deadlines[id]) _release(id, false);
        if (customers[id] == address(0)) _reserve(id, _customer(seed >> 1), seed);
    }

    function _actReserve(uint256 seed) internal returns (address, E.Outcome) {
        uint256 id = seed % 2;
        if (customers[id] != address(0)) _release(id, false);
        _reserve(id, _customer(seed >> 1), seed);
        return (address(registry), E.Outcome.Changed);
    }

    function _actFull(uint256 seed) internal returns (address, E.Outcome) {
        _active(0, seed);
        _active(1, ~seed);
        bytes memory request = abi.encodeCall(ReservationRegistry.reserve, (2, vm.getBlockTimestamp() + 10));
        _expectDenied(address(0x3003), request, abi.encodeWithSelector(ReservationRegistry.Full.selector));
        return (address(registry), E.Outcome.Denied);
    }

    function _actCancel(uint256 seed) internal returns (address, E.Outcome) {
        uint256 id = seed % 2;
        _active(id, seed);
        vm.warp(deadlines[id] - 1);
        _release(id, true);
        return (address(registry), E.Outcome.Changed);
    }

    function _actWrongOwner(uint256 seed) internal returns (address, E.Outcome) {
        uint256 id = seed % 2;
        _active(id, seed);
        _expectDenied(
            address(0x3003),
            abi.encodeCall(ReservationRegistry.cancel, (id)),
            abi.encodeWithSelector(ReservationRegistry.NotOwner.selector)
        );
        return (address(registry), E.Outcome.Denied);
    }

    function _actEarly(uint256 seed) internal returns (address, E.Outcome) {
        uint256 id = seed % 2;
        _active(id, seed);
        vm.warp(deadlines[id] - 1);
        _expectDenied(
            KEEPER,
            abi.encodeCall(ReservationRegistry.expire, (id)),
            abi.encodeWithSelector(ReservationRegistry.TooEarly.selector)
        );
        return (address(registry), E.Outcome.Denied);
    }

    function _actExpire(uint256 seed) internal returns (address, E.Outcome) {
        uint256 id = seed % 2;
        _active(id, seed);
        vm.warp(deadlines[id]);
        _expectDenied(
            customers[id],
            abi.encodeCall(ReservationRegistry.cancel, (id)),
            abi.encodeWithSelector(ReservationRegistry.TooLate.selector)
        );
        _release(id, false);
        return (address(registry), E.Outcome.Changed);
    }

    function _actReuse(uint256 seed) internal returns (address, E.Outcome) {
        uint256 id = seed % 2;
        _active(id, seed);
        address next = customers[id] == _customer(0) ? _customer(1) : _customer(0);
        vm.warp(deadlines[id] + 1);
        _release(id, false);
        _reserve(id, next, seed);
        return (address(registry), E.Outcome.Changed);
    }
}
