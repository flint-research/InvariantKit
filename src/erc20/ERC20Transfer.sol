// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface ITransferSource {
    function balanceOf(address user) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

/// @notice Apply an exact transfer to the caller's existing balance model and verify both legs.
library ERC20Transfer {
    error BalanceMismatch(address actor, uint256 expected, uint256 observed);
    error SupplyMismatch(uint256 expected, uint256 observed);

    function checkAndMove(
        mapping(address => uint256) storage balances,
        ITransferSource token,
        address owner,
        address recipient,
        uint256 amount,
        uint256 supply
    ) internal {
        balances[owner] -= amount;
        balances[recipient] += amount;
        checkBalance(token, owner, balances[owner]);
        checkBalance(token, recipient, balances[recipient]);
        uint256 observed = token.totalSupply();
        if (observed != supply) revert SupplyMismatch(supply, observed);
    }

    function checkBalance(ITransferSource token, address user, uint256 expected) internal view {
        uint256 observed = token.balanceOf(user);
        if (observed != expected) revert BalanceMismatch(user, expected, observed);
    }
}
