# Test a contract with application-specific rules

What should a job escrow owe after a reviewer approves one of two jobs? The answer depends on when money moves. In [this escrow](../examples/escrow/src/JobEscrow.sol), approval leaves both amounts in custody until a worker claims or a payer receives a refund.

Write those rules in a project-owned Solidity adapter. Describe the actions and their expected outcomes in a local JSON file. InvariantKit generates a Foundry test and the documents needed to measure it. The CLI and bundled catalog stay the same for each application.

## Run both worked examples

From a clean checkout, use Foundry v1.5.1, Python 3.10 or later and Bash. Foundry needs solc 0.8.20. The root dependency install supplies forge-std 1.9.7 to both projects.

```sh
forge soldeer install --config-location foundry
python -m pip install .
export FOUNDRY_PROFILE=default
(cd examples/escrow && bash ../../ci/check-custom.sh generated/Escrow)
(cd examples/reservations && bash ../../ci/check-custom.sh generated/Booking)
```

The [CI script](../ci/check-custom.sh) builds each project, checks generated files, compares the compiled ABI with the reviewed inventory, runs seeds `0x11`, `0x22` and `0x33`, then checks the saved evidence again. Each example writes three reports, three companions under `evidence/` and `transitions.xml` to its own `out/reports/` directory. The script runs the local Forge suite, including the control tests. Only run it in a trusted project.

| Project | Model and boundary checks | End of each sequence |
| --- | --- | --- |
| [Job escrow](../examples/escrow/campaign.json) | [Two job slots](../examples/escrow/test/EscrowAdapter.sol), separate payer, reviewer and workers. Approve at deadline minus one second, deny approval at equality and later, refund unapproved jobs at equality or later. Compare exact payment, custody, reported obligations and the other job. Deny a second claim. | Claim approved jobs and refund remaining funded jobs in at most two steps. Assumes time can advance and the participants can accept native payments. |
| [Reservations](../examples/reservations/campaign.json) | [Two places](../examples/reservations/test/BookingAdapter.sol), a third request at capacity, owner-only cancellation before expiry, permissionless expiry at equality and reuse by another owner. An elapsed booking occupies its place until released. | Advance time and have a keeper expire any remaining bookings in at most two steps. |

Each seed must complete 32 sequences of 128 calls, with at least 100 returns per selector, zero handler reverts and zero discards. Every sequence must include all eight escrow outcomes or all seven registry outcomes for its project. Inspect `minimum_per_sequence` in the companion to see the least observed count across sequences.

The [escrow controls](../examples/escrow/test/EscrowControls.t.sol) check that a one-unit short payment fails even when the reported obligations still match the contract balance. The [registry controls](../examples/reservations/test/BookingControls.t.sol) check that deleting a booking without releasing capacity fails.

## Add a third application

The following walkthrough starts from an empty example folder inside this checkout. For a separate Foundry project, point `invariantkit-foundry/` at this checkout's `foundry/` and `forge-std/` at your installation. Use a single forge-std version. The [example configuration](../examples/escrow/foundry.toml) sets `fail_on_revert = true` and grants write access to `./cache/invariantkit` for evidence collection.

```sh
mkdir -p examples/counter/src
cp examples/escrow/foundry.toml examples/counter/
cd examples/counter
```

Save the following as `src/Counter.sol`.

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

contract Counter {
    uint256 public total;

    function add(uint256 amount) external {
        total += amount;
    }
}
```

Build and list the operations to review.

```sh
forge build --skip test
invariantkit map out --target src/Counter.sol:Counter
```

Save the review as `campaign.json`. Use the exact source path, contract name and canonical ABI signatures from the map.

```json
{
  "schema_version": "1.0",
  "name": "Count",
  "property": "counter.total",
  "target": {
    "source": "src/Counter.sol",
    "contract": "Counter",
    "instance": "local",
    "version": "v1"
  },
  "assumptions": ["The counter starts at zero. Each addition is between 1 and 1000."],
  "closeout_steps": 0,
  "bindings": {
    "total()": {"observation": ["CountAdapter.checkState"]}
  },
  "actions": {
    "actAdd": {
      "id": "counter.add",
      "operation": "add(uint256)",
      "role": "caller",
      "precondition": "positive bounded input",
      "postcondition": "total increases by the input",
      "outcome": "changed"
    }
  }
}
```

```sh
invariantkit validate campaign campaign.json
invariantkit scaffold campaign.json
invariantkit scaffold campaign.json --write
```

`validate` checks the document alone. `scaffold` reads `out/` or an explicit `--artifacts PATH` and previews a diff offline. It rejects missing targets, unreviewed writes, stale signatures, unresolved links and read-only actions. The first write creates the following files.

| Path | Who maintains it |
| --- | --- |
| `test/CountAdapter.sol` | You. The generator creates this file only when missing. The initial version fails setup with `MissingSubject()`. |
| `test/CountGenerated.t.sol` | InvariantKit generates the handler, selector list, outcome requirements and invariant test. |
| `generated/Count/` | InvariantKit generates `mapping.json`, `inventory.json`, `catalog.json` and `transitions.json`. |

Replace the entire contents of `test/CountAdapter.sol` with the following code.

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CustomAdapter} from "invariantkit-foundry/CustomCampaign.sol";
import {TransitionEvidence as E} from "invariantkit-foundry/TransitionEvidence.sol";
import {Counter} from "../src/Counter.sol";

abstract contract CountAdapter is CustomAdapter {
    uint256 private expected;

    constructor() CustomAdapter(address(new Counter())) {}

    function _actAdd(uint256 seed) internal returns (address, E.Outcome) {
        uint256 amount = 1 + seed % 1000;
        Counter counter = Counter(subject);
        counter.add(amount);
        expected += amount;
        return (address(counter), E.Outcome.Changed);
    }

    function checkState() public view override {
        require(Counter(subject).total() == expected, "wrong total");
    }

    function remaining() public pure override returns (uint256) {
        return 0;
    }

    // This model never has pending work.
    function _closeOne() internal pure override {}
}
```

The model computes `expected` from earlier inputs. The contract's getter provides only the observed value. The counter has no obligations to settle, so the bound is zero.

```sh
forge build
invariantkit scaffold campaign.json --check
invariantkit run --definitions generated/Count/catalog.json \
  --plan generated/Count/transitions.json --inventory generated/Count/inventory.json \
  --seed 0x11 --seed 0x22 --out-dir out/reports
```

Expect a passing `counter.total` and a `counter.add` measurement for each seed. To require a specific call budget, add a [project coverage policy](../examples/escrow/coverage.json) with your own property ID and pass `--policy coverage.json`.

## Keep the review and implementation in sync

- One [campaign](../cli/invariantkit/schemas/campaign.schema.json) describes one primary deployed target and one property. Use `instance` to distinguish deployments and update `version` when the reviewed implementation changes. Deploy supporting contracts in your adapter.
- Use an upper-case initial for the campaign name and `act` followed by an upper-case initial for each handler. Use only ASCII letters and digits. Each action needs its own ID and a matching internal hook such as `_actAdd(uint256)`. Multiple scenarios may exercise the same ABI operation.
- Use [mapping roles](operation-map.md) for setup, observations, callbacks, closeout and explicit gaps. The generator derives the randomized action bindings. Review exclusions and unmodeled writes separately.
- A hook prepares its precondition, performs the call, checks the effect and returns the actual subject address and outcome. The wrapper checks the model before recording credit. For exact denials, `_expectDenied` compares the full revert bytes and checks the model on both sides. A helper call to prepare the fixture earns no separate credit.
- Choose `changed`, `denied` or `no_op`. A skipped input or an attempt alone cannot satisfy any of these. Plain Forge requires at least one of each declared outcome per sequence. The [evidence runner](transition-evidence.md) also enforces `min_per_sequence` and `min_per_seed` if you raise either above one.
- `remaining()` counts outstanding work. Each `_closeOne()` must strictly reduce that number, with the model still valid. The bound measures steps under the declared time and actor assumptions. It gives no guarantee that a real participant will act.

After a change, build the target with `forge build --skip test` and preview again. When a managed file would change, review the diff and run `invariantkit scaffold campaign.json --write --accept DIGEST` with the printed digest. Changing either the proposed or existing bytes invalidates that preview. Add any new hooks to the adapter yourself. Commit the review, adapter, policy and generated files together.

`--check` returns 1 for missing or stale outputs or a remaining `UnimplementedAdapter` marker. Invalid input returns 2. Run `forge build` and the campaign as well. A file comparison cannot establish that the hooks compile, that the chosen target implements the intended rules, or that the model checks every relevant effect.
