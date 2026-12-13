// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IERC1155State {
    function balanceOf(address holder, uint256 id) external view returns (uint256);
    function balanceOfBatch(address[] calldata holders, uint256[] calldata ids) external view returns (uint256[] memory);
}

/// @notice Compare exact balances before and after a batch transfer. Supply the arrays in transfer order.
library ERC1155Checks {
    error InvalidBatch();
    error BalanceMismatch(address holder, uint256 id, uint256 expected, uint256 actual);
    error BatchLengthMismatch(uint256 expected, uint256 actual);
    error BatchValueMismatch(uint256 index, uint256 expected, uint256 actual);
    error AmountExceedsBalance(uint256 id, uint256 available, uint256 amount);

    struct Snapshot {
        IERC1155State token;
        address from;
        address to;
        uint256 count;
        uint256[] ids;
        uint256[] expectedFrom;
        uint256[] expectedTo;
    }

    /// @dev For small test batches. Account for repeated IDs in order, even when they are not adjacent.
    function capture(IERC1155State token, address from, address to, uint256[] memory ids, uint256[] memory amounts)
        internal
        view
        returns (Snapshot memory snapshot)
    {
        if (ids.length == 0 || ids.length != amounts.length || from == address(0) || to == address(0)) {
            revert InvalidBatch();
        }
        snapshot.token = token;
        snapshot.from = from;
        snapshot.to = to;
        snapshot.ids = new uint256[](ids.length);
        snapshot.expectedFrom = new uint256[](ids.length);
        snapshot.expectedTo = new uint256[](ids.length);
        for (uint256 i; i < ids.length; ++i) {
            uint256 id = ids[i];
            uint256 index;
            while (index < snapshot.count && snapshot.ids[index] != id) ++index;
            if (index == snapshot.count) {
                ++snapshot.count;
                snapshot.ids[index] = id;
                snapshot.expectedFrom[index] = token.balanceOf(from, id);
                snapshot.expectedTo[index] = token.balanceOf(to, id);
            }
            uint256 available = snapshot.expectedFrom[index];
            if (amounts[i] > available) revert AmountExceedsBalance(id, available, amounts[i]);
            // A self-transfer makes each debit available again for the next entry.
            if (from != to) {
                snapshot.expectedFrom[index] -= amounts[i];
                snapshot.expectedTo[index] += amounts[i];
            }
        }
    }

    function checkTransfer(Snapshot memory snapshot) internal view {
        for (uint256 i; i < snapshot.count; ++i) {
            checkBalance(snapshot.token, snapshot.from, snapshot.ids[i], snapshot.expectedFrom[i]);
            checkBalance(snapshot.token, snapshot.to, snapshot.ids[i], snapshot.expectedTo[i]);
        }
    }

    function checkBalance(IERC1155State token, address holder, uint256 id, uint256 expected) internal view {
        uint256 observed = token.balanceOf(holder, id);
        if (observed != expected) revert BalanceMismatch(holder, id, expected, observed);
    }

    /// @notice Check every returned slot against its corresponding single-account query.
    function checkBatch(IERC1155State token, address[] memory holders, uint256[] memory ids) internal view {
        if (holders.length != ids.length) revert InvalidBatch();
        uint256[] memory observed = token.balanceOfBatch(holders, ids);
        if (observed.length != ids.length) revert BatchLengthMismatch(ids.length, observed.length);
        for (uint256 i; i < ids.length; ++i) {
            uint256 expected = token.balanceOf(holders[i], ids[i]);
            if (observed[i] != expected) revert BatchValueMismatch(i, expected, observed[i]);
        }
    }
}
