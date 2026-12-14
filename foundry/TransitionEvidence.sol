// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Vm} from "forge-std/Vm.sol";

/// @notice One observation per returned handler call for the operation under review.
/// @dev Observe a checked outcome only after verifying its precondition and postcondition.
library TransitionEvidence {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    enum Outcome {
        Attempted,
        Changed,
        Denied,
        NoOp,
        Skipped
    }

    struct Counts {
        uint256 attempts;
        uint256 changed;
        uint256 denied;
        uint256 noOp;
        uint256 skipped;
    }

    struct Context {
        string propertyId;
        string target;
        address deployed;
        address handler;
    }

    struct Check {
        string action;
        string operation;
        string role;
        string precondition;
        string postcondition;
        Outcome required;
    }

    error WrongTransitionTarget();
    error MissingTransition(bytes32 binding, Outcome required);
    error InvalidTransition();

    function observe(Counts storage counts, address expected, address actual, Outcome outcome) internal {
        if (expected == address(0) || actual != expected) revert WrongTransitionTarget();
        if (outcome == Outcome.Skipped) {
            ++counts.skipped;
            return;
        }
        ++counts.attempts;
        if (outcome == Outcome.Changed) ++counts.changed;
        if (outcome == Outcome.Denied) ++counts.denied;
        if (outcome == Outcome.NoOp) ++counts.noOp;
    }

    /// @dev The CLI uses the same NUL-separated UTF-8 fields. Labels and thresholds cannot rename a stream.
    function binding(Context memory context, Check memory spec) internal pure returns (bytes32) {
        bytes memory prefix = abi.encodePacked(context.propertyId, "\x00", context.target, "\x00", spec.action);
        return sha256(
            abi.encodePacked(
                prefix, "\x00", spec.operation, "\x00", spec.role, "\x00", spec.precondition, "\x00", spec.postcondition
            )
        );
    }

    /// @notice Enforce the floor even during plain forge test. Only the opt-in runner requests disk output.
    function endSequence(Context memory context, Check memory spec, Counts memory counts) internal {
        if (
            context.deployed == address(0) || context.handler == address(0)
                || counts.changed + counts.denied + counts.noOp > counts.attempts
        ) revert InvalidTransition();
        uint256 observed;
        if (spec.required == Outcome.Changed) observed = counts.changed;
        else if (spec.required == Outcome.Denied) observed = counts.denied;
        else if (spec.required == Outcome.NoOp) observed = counts.noOp;
        else revert InvalidTransition();

        bytes32 key = binding(context, spec);
        if (observed == 0) revert MissingTransition(key, spec.required);
        string memory directory = VM.envOr("INVARIANTKIT_EVIDENCE_DIR", string(""));
        if (bytes(directory).length == 0) return;
        bytes32 build = sha256(abi.encode(address(this).codehash, context.handler.codehash, context.deployed.codehash));
        string memory line = string.concat(
            VM.toString(build),
            " ",
            VM.toString(uint256(spec.required)),
            " ",
            VM.toString(counts.attempts),
            " ",
            VM.toString(counts.changed)
        );
        VM.writeLine(
            string.concat(directory, "/", VM.toString(key)),
            string.concat(
                line, " ", VM.toString(counts.denied), " ", VM.toString(counts.noOp), " ", VM.toString(counts.skipped)
            )
        );
    }
}
