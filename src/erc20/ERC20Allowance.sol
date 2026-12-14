// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IAllowanceSource {
    function allowance(address owner, address spender) external view returns (uint256);
}

library ERC20Allowance {
    enum MaxApproval {
        Decrement,
        Preserve
    }

    struct Snapshot {
        IAllowanceSource token;
        address owner;
        address spender;
        uint256 approved;
    }

    error AllowanceMismatch(address token, address owner, address spender, uint256 expected, uint256 observed);
    error SpendExceedsAllowance(address owner, address spender, uint256 approved, uint256 spent);

    function capture(IAllowanceSource token, address owner, address spender) internal view returns (Snapshot memory) {
        return Snapshot(token, owner, spender, token.allowance(owner, spender));
    }

    function checkApproval(IAllowanceSource token, address owner, address spender, uint256 expected) internal view {
        uint256 observed = token.allowance(owner, spender);
        if (observed != expected) revert AllowanceMismatch(address(token), owner, spender, expected, observed);
    }

    /// @dev Call after a successful delegated spend. Use the amount charged to the allowance in token base units.
    function checkSpend(Snapshot memory beforeSpend, uint256 spent, MaxApproval policy)
        internal
        view
        returns (uint256 remaining)
    {
        uint256 approved = beforeSpend.approved;
        if (spent > approved) {
            revert SpendExceedsAllowance(beforeSpend.owner, beforeSpend.spender, approved, spent);
        }
        bool unlimited = policy == MaxApproval.Preserve && approved == type(uint256).max;
        remaining = unlimited ? approved : approved - spent;
        checkApproval(beforeSpend.token, beforeSpend.owner, beforeSpend.spender, remaining);
    }
}
