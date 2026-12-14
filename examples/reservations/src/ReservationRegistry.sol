// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev An elapsed reservation still occupies a place until someone calls expire.
contract ReservationRegistry {
    error Full();
    error InvalidReservation();
    error NotOwner();
    error TooEarly();
    error TooLate();

    struct Booking {
        address owner;
        uint256 until;
    }

    uint256 public immutable capacity;
    uint256 public occupied;
    mapping(uint256 => Booking) public bookings;

    constructor(uint256 places) {
        capacity = places;
    }

    function reserve(uint256 id, uint256 until) external {
        if (bookings[id].owner != address(0) || until <= block.timestamp) revert InvalidReservation();
        if (occupied >= capacity) revert Full();
        bookings[id] = Booking(msg.sender, until);
        ++occupied;
    }

    function cancel(uint256 id) external {
        Booking storage booking = bookings[id];
        if (booking.owner != msg.sender) revert NotOwner();
        if (block.timestamp >= booking.until) revert TooLate();
        _release(id);
    }

    function expire(uint256 id) external {
        Booking storage booking = bookings[id];
        if (booking.owner == address(0)) revert InvalidReservation();
        if (block.timestamp < booking.until) revert TooEarly();
        _release(id);
    }

    function _release(uint256 id) internal virtual {
        delete bookings[id];
        --occupied;
    }
}
