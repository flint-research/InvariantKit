# Security

For a security issue in InvariantKit, use GitHub's private vulnerability reporting when it is available. Include the affected version, property ID, expected observation, and the smallest local fixture that reproduces the issue.

A passing campaign records what held for the selected checks and inputs. Share normalized reports when possible. Review raw Forge output before sharing it because it can contain traces, addresses, and calldata.

`invariantkit run` executes the Forge binary on your PATH in the current project. Use it only in a checkout you trust. It inherits the selected Foundry profile, project permissions and environment. Its temporary directories isolate saved failures between seeds. They do not sandbox the test code.

For local ABI inventories, use `map` with prebuilt artifacts. Mapping references and deployment versions are declarations supplied by the reviewer.

For offline review, use `init`, `report`, `summary` and `matrix` with saved results. These commands do not execute Forge.
