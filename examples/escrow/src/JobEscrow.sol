// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @dev Local teaching fixture. Workers and the payer are accounts that accept native payments.
contract JobEscrow {
    enum Stage {
        Unknown,
        Funded,
        Approved,
        Paid,
        Refunded
    }

    struct Job {
        address worker;
        uint256 amount;
        uint256 deadline;
        Stage stage;
    }

    error Unauthorized();
    error InvalidJob();
    error WrongStage();
    error TooLate();
    error TooEarly();

    address public immutable payer;
    address public immutable reviewer;
    mapping(uint256 => Job) public jobs;
    uint256 public outstanding;

    constructor(address payer_, address reviewer_) {
        payer = payer_;
        reviewer = reviewer_;
    }

    function fund(uint256 id, address worker, uint256 deadline) external payable {
        if (msg.sender != payer) revert Unauthorized();
        if (jobs[id].stage != Stage.Unknown || msg.value == 0 || worker == address(0) || deadline <= block.timestamp) {
            revert InvalidJob();
        }
        jobs[id] = Job(worker, msg.value, deadline, Stage.Funded);
        outstanding += msg.value;
    }

    function approve(uint256 id) external virtual {
        if (msg.sender != reviewer) revert Unauthorized();
        Job storage job = jobs[id];
        if (job.stage != Stage.Funded) revert WrongStage();
        if (block.timestamp >= job.deadline) revert TooLate();
        job.stage = Stage.Approved;
    }

    function claim(uint256 id) external {
        Job storage job = jobs[id];
        if (msg.sender != job.worker) revert Unauthorized();
        if (job.stage != Stage.Approved) revert WrongStage();
        job.stage = Stage.Paid;
        _pay(job.worker, job.amount);
    }

    function refund(uint256 id) external {
        Job storage job = jobs[id];
        if (msg.sender != payer) revert Unauthorized();
        if (job.stage != Stage.Funded) revert WrongStage();
        if (block.timestamp < job.deadline) revert TooEarly();
        job.stage = Stage.Refunded;
        _pay(payer, job.amount);
    }

    function _pay(address recipient, uint256 amount) internal virtual {
        outstanding -= amount;
        (bool sent,) = recipient.call{value: amount}("");
        require(sent, "payment failed");
    }
}
