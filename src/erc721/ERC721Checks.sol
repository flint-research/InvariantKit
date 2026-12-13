// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IERC721State {
    function balanceOf(address holder) external view returns (uint256);
    function ownerOf(uint256 id) external view returns (address);
    function getApproved(uint256 id) external view returns (address);
    function isApprovedForAll(address holder, address operator) external view returns (bool);
}

/// @notice Ownership and approval checks for existing token IDs.
library ERC721Checks {
    struct Snapshot {
        IERC721State token;
        uint256 id;
        address owner;
        address recipient;
        uint256 ownerBalance;
        uint256 recipientBalance;
    }

    error WrongOwner(uint256 id, address expected, address observed);
    error WrongApproval(uint256 id, address expected, address observed);
    error WrongBalance(address holder, uint256 expected, uint256 observed);
    error WrongOperator(address holder, address operator, bool expected);

    function capture(IERC721State token, uint256 id, address recipient) internal view returns (Snapshot memory) {
        address owner = token.ownerOf(id);
        return Snapshot(token, id, owner, recipient, token.balanceOf(owner), token.balanceOf(recipient));
    }

    /// @dev The recipient keeps the token. Self-transfers also clear the token-specific approval.
    function checkTransfer(Snapshot memory beforeTransfer) internal view {
        IERC721State token = beforeTransfer.token;
        checkToken(token, beforeTransfer.id, beforeTransfer.recipient, address(0));
        if (beforeTransfer.owner == beforeTransfer.recipient) {
            checkBalance(token, beforeTransfer.owner, beforeTransfer.ownerBalance);
        } else {
            checkBalance(token, beforeTransfer.owner, beforeTransfer.ownerBalance - 1);
            checkBalance(token, beforeTransfer.recipient, beforeTransfer.recipientBalance + 1);
        }
    }

    function checkToken(IERC721State token, uint256 id, address owner, address approved) internal view {
        address observed = token.ownerOf(id);
        if (observed != owner) revert WrongOwner(id, owner, observed);
        observed = token.getApproved(id);
        if (observed != approved) revert WrongApproval(id, approved, observed);
    }

    function checkBalance(IERC721State token, address holder, uint256 expected) internal view {
        uint256 observed = token.balanceOf(holder);
        if (observed != expected) revert WrongBalance(holder, expected, observed);
    }

    function checkOperator(IERC721State token, address holder, address operator, bool expected) internal view {
        if (token.isApprovedForAll(holder, operator) != expected) revert WrongOperator(holder, operator, expected);
    }
}
