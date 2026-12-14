# Review contract operations offline

Use `invariantkit map` to compare a contract's public ABI with the operations your test harness is designed to exercise. The input is local JSON. The command writes to stdout and never runs the project, starts Forge, resolves imports or contacts a chain.

## Try the reviewed examples

From the repository root, install the CLI with `python -m pip install .`. If you already built the OpenZeppelin examples, skip the build steps. Otherwise, prepare the artifacts in this trusted checkout.

```sh
forge soldeer install --config-location foundry
cd examples/openzeppelin
npm ci --ignore-scripts
forge build
```

From [examples/openzeppelin](../examples/openzeppelin), run the offline comparison.

```sh
invariantkit map --mapping mappings --baseline inventory.json --strict
```

The [reviewed inventory](../examples/openzeppelin/inventory.json) has 18 writes and 37 reads. The table counts a target operation once even when several handlers can call it.

| Target | Writes | Randomized action | Setup only | Unmodeled |
| --- | ---: | ---: | ---: | ---: |
| [LocalAsset](../examples/openzeppelin/mappings/erc20.json) | 3 | 3 | 0 | 0 |
| [LocalCollection](../examples/openzeppelin/mappings/erc721.json) | 5 | 5 | 0 | 0 |
| [LocalInventory](../examples/openzeppelin/mappings/erc1155.json) | 3 | 3 | 0 | 0 |
| [LocalVault](../examples/openzeppelin/mappings/erc4626.json) | 7 | 7 | 0 | 0 |

The [vault share campaign](vault-shares.md) sets approvals in setup and exercises replacement and revocation as randomized actions. Direct and delegated transfers move existing shares. The donation action moves the underlying asset. Its transfer has the same signature as a share transfer but a different target identity. The [transition plan](transition-evidence.md) checks which actions completed in each sequence.

## Map your project

```sh
invariantkit map out
invariantkit map out --target src/Ledger.sol:Ledger --format json > candidate.json
invariantkit map Ledger.abi.json
```

Supply one or more files or directories. The default is `out`. Each file is limited to 64 MiB. Keep output files outside input directories.

- Forge artifacts use the compiler metadata's compilation target. Named artifacts may instead supply `sourceName` and `contractName`. Standard compiler JSON may contain multiple contracts under `contracts`.
- For a plain ABI array or artifact without source metadata, a single file uses its filename as the source. A directory uses the file's path relative to that directory. The default contract name is the filename without `.json` and optional `.abi`, with unsupported identifier characters replaced by underscores. Confirm the identity in the output.
- A directory scan skips debug files, symlinks, top-level `reports` and `build-info` folders and compiler source paths outside the project. Without a narrower selection it also omits dependencies, test and script folders, generated sources and known libraries, interfaces and abstract contracts. These are path and metadata filters. For an unusual layout, supply a file or select exact targets.
- A mapping file or directory selects the contracts named in the mappings. Repeat `--target SOURCE:CONTRACT` to override that selection, including test fixtures. Only matching mappings apply. A target-scoped comparison cannot detect a new contract outside that scope. To review project-wide changes, also keep an unfiltered directory inventory.
- The compiler AST can identify libraries, interfaces and abstract contracts. Without explicit kind information, the command reports the presence or absence of creation bytecode as `deployable` or `non_deployable`, or uses `abi_only`. These are hints. Deployment success, forwarding destinations and runtime dependencies require separate verification.

Each operation belongs to one source, contract, logical instance and deployment version. The canonical signature preserves overloads, nested tuples and array dimensions. The CLI computes selectors with Ethereum Keccak-256. A shared four-byte selector never merges distinct signatures.

The map keeps constructors, receive and fallback entries separate. Constructors do not count as runtime writes. Receive and fallback do. A view or pure function counts as a read. Events and custom errors appear in separate groups. JSON also preserves return types, indexed event fields, anonymous-event flags and unresolved compiler link references.

## Review a mapping

Start with the exact source and contract from the map. Give the fixture instance and deployment version stable names. Without a mapping, these default to `default` and `unversioned`. Save one mapping per target instance. The example below assumes a local ledger with three operations.

```json
{
  "schema_version": "1.0",
  "target": {
    "source": "src/Ledger.sol",
    "contract": "Ledger",
    "instance": "blue",
    "version": "v1"
  },
  "assumptions": ["Amounts use token base units."],
  "bindings": {
    "pay(address,uint256)": {"action": ["LedgerHandler.pay"]},
    "balanceOf(address)": {"observation": ["LedgerHandler.checkBalances"]},
    "settle()": {"unmodeled": "The fixture has no settlement clock yet."}
  }
}
```

Use the full canonical signature, including parentheses for zero arguments. The handler names are review references. The command does not parse handler code or infer call destinations. A target can have multiple instances that share one compiled ABI. To compare different compiled versions, map each build separately and supply the earlier inventory as a baseline.

| Binding | Meaning |
| --- | --- |
| `action` | One or more randomized actions can request this operation. |
| `setup` | A fixture or preparation step uses it. |
| `observation` | A check reads this view or pure operation. |
| `callback` | A callback uses it. |
| `closeout` | A finalization step uses it. |
| `unmodeled` | A known gap with a written explanation. |
| `excluded` | A deliberate exclusion with a reviewer and reason, such as `{"excluded":{"reviewer":"protocol-team","reason":"Migration handled separately."}}`. |

The first five roles take nonempty lists of references and can coexist. An action takes precedence in the write counts. Setup alone counts as setup only. Other combinations without an action count as other reviewed. Unmodeled and excluded bindings each stand alone and remain in the write total. Missing write bindings are unreviewed. A read without a binding remains a read. Zero writes means write coverage is inapplicable.

## Pin and compare

```sh
invariantkit validate mapping ledger.json
invariantkit map out --mapping ledger.json --format json > reviewed.json
invariantkit validate inventory reviewed.json
invariantkit map out --mapping ledger.json --baseline reviewed.json --strict --format markdown
```

Inspect the initial inventory before committing it. On subsequent runs, keep the baseline unchanged. To accept an intentional change, review a newly generated inventory and the mapping diff together. Never redirect a comparison onto its input file.

- Normal mode exits 0 after producing a valid inventory, even with review gaps.
- `--strict` exits 1 for unreviewed writes, stale bindings, unresolved library links or any difference from a supplied baseline. Explicitly reviewed gaps and exclusions remain visible. They do not earn action credit.
- Invalid input, an unknown selected target or a conflicting artifact or mapping exits 2. A missing selected artifact needs a corrected build or selection.
- `--format json` preserves the full inventory, review issues and changes. Text and Markdown show the operation table and review notes. A baseline comparison includes changes to targets, signatures, mutability, outputs, events, errors, assumptions and bindings. It does not compare implementation bytecode.

A clean comparison means the declared scope still matches the artifacts. The inventory always records `execution` as `unknown`. Use the separate [campaign workflow](../README.md#run-a-reviewed-catalog) for test outcomes.

[Mapping schema](../cli/invariantkit/schemas/mapping.schema.json) · [Inventory schema](../cli/invariantkit/schemas/inventory.schema.json)
