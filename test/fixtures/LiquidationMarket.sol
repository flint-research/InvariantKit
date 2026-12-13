// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {TestAsset} from "./TestERC20.sol";

/// @dev Local fixed-term loans. Debt tokens are worth 10 ticks. The fixture controls the collateral price.
contract LiquidationMarket {
    error Healthy();
    error CloseFactor();

    TestAsset public immutable collateral;
    TestAsset public immutable cash;
    address public immutable treasury;
    uint256 public price = 20;
    uint256 public totalDebt;
    mapping(address => uint256) public posted;
    mapping(address => uint256) public owed;

    constructor(TestAsset collateral_, TestAsset cash_, address treasury_) {
        collateral = collateral_;
        cash = cash_;
        treasury = treasury_;
    }

    function setPrice(uint256 price_) external {
        require(price_ >= 15 && price_ <= 20);
        price = price_;
    }

    function open(uint256 amount) external {
        require(price == 20 && amount > 0 && posted[msg.sender] == 0);
        uint256 loan = amount * 7 / 5;
        posted[msg.sender] = amount;
        owed[msg.sender] = loan;
        totalDebt += loan;
        require(collateral.transferFrom(msg.sender, address(this), amount));
        require(cash.transfer(msg.sender, loan));
    }

    function close() external {
        uint256 loan = owed[msg.sender];
        uint256 amount = posted[msg.sender];
        totalDebt -= loan;
        delete owed[msg.sender];
        delete posted[msg.sender];
        require(cash.transferFrom(msg.sender, address(this), loan));
        require(collateral.transfer(msg.sender, amount));
    }

    function liquidate(address borrower, uint256 payment) external {
        uint256 loan = owed[borrower];
        if (loan * 50 <= posted[borrower] * price * 4) revert Healthy();
        if (payment == 0 || payment > loan / 2) revert CloseFactor();
        uint256 seized = payment * 21 / (price * 2);
        require(seized != 0);
        uint256 fee = (seized - payment * 10 / price) / 5;
        owed[borrower] -= payment;
        posted[borrower] -= seized;
        totalDebt -= payment;
        require(cash.transferFrom(msg.sender, address(this), payment));
        require(collateral.transfer(msg.sender, seized - fee));
        require(collateral.transfer(treasury, fee));
    }
}
