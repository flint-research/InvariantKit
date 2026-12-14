// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FixedRateVault} from "./FixedRateVault.sol";
import {TestAsset} from "./TestERC20.sol";

contract RestrictedShareVault is FixedRateVault {
    error TransfersDisabled();

    constructor(TestAsset token) FixedRateVault(token) {}

    function _transfer(address from, address to, uint256 value) internal override {
        if (value != 0) revert TransfersDisabled();
        super._transfer(from, to, value);
    }
}

contract DecrementingShareVault is FixedRateVault {
    constructor(TestAsset token) FixedRateVault(token) {}

    function _spendAllowance(address owner, uint256 value) internal override {
        allowance[owner][msg.sender] -= value;
    }
}

/// @dev Preserve total supply and the sender's debit while shorting the recipient by one share.
contract ShortCreditVault is FixedRateVault {
    constructor(TestAsset token) FixedRateVault(token) {}

    function _transfer(address from, address to, uint256 value) internal override {
        super._transfer(from, to, value - 1);
        super._transfer(from, address(this), 1);
    }
}

contract MutatingDenialVault is FixedRateVault {
    constructor(TestAsset token) FixedRateVault(token) {}

    function transfer(address, uint256) external override returns (bool) {
        allowance[msg.sender][address(0xB0B)] = 0;
        return false;
    }
}

/// @dev The share deltas and supply are correct, but custody changes during an ordinary share move.
contract CustodyDriftVault is FixedRateVault {
    constructor(TestAsset token) FixedRateVault(token) {}

    function _transfer(address from, address to, uint256 value) internal override {
        super._transfer(from, to, value);
        require(asset.transfer(address(0xD12F7), 1));
    }
}
