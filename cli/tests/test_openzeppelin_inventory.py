"""Reviewed write surface for the four local example deployments."""

from pathlib import Path

from invariantkit.documents import read_json, validate

EXAMPLE = Path(__file__).resolve().parents[2] / "examples" / "openzeppelin"

# These expectations are independent of Forge selector counts and the checked-in mapping files.
WRITES = {
    "LocalAsset": {
        "approve(address,uint256)": "action",
        "transfer(address,uint256)": "action",
        "transferFrom(address,address,uint256)": "action",
    },
    "LocalCollection": {
        "approve(address,uint256)": "action",
        "safeTransferFrom(address,address,uint256)": "action",
        "safeTransferFrom(address,address,uint256,bytes)": "action",
        "setApprovalForAll(address,bool)": "action",
        "transferFrom(address,address,uint256)": "action",
    },
    "LocalInventory": {
        "safeBatchTransferFrom(address,address,uint256[],uint256[],bytes)": "action",
        "safeTransferFrom(address,address,uint256,uint256,bytes)": "action",
        "setApprovalForAll(address,bool)": "action",
    },
    "LocalVault": {
        "approve(address,uint256)": "action",
        "deposit(uint256,address)": "action",
        "mint(uint256,address)": "action",
        "redeem(uint256,address,address)": "action",
        "transfer(address,uint256)": "action",
        "transferFrom(address,address,uint256)": "action",
        "withdraw(uint256,address,address)": "action",
    },
}


def test_reviewed_operation_baseline():
    inventory = read_json(EXAMPLE / "inventory.json")
    validate("inventory", inventory)
    assert not inventory["changes"] and not inventory["issues"]
    assert inventory["execution"] == "unknown"
    assert inventory["counts"]["writes"] == 18
    assert inventory["counts"]["actions"] == 18
    assert inventory["counts"]["setup_only"] == 0
    assert inventory["counts"]["unmodeled"] == 0
    assert {row["target"]["contract"] for row in inventory["targets"]} == WRITES.keys()
    for item in inventory["targets"]:
        writes = {
            sig
            for sig, op in item["operations"].items()
            if op["type"] == "function" and op["mutability"] in ("payable", "nonpayable")
        }
        expected = WRITES[item["target"]["contract"]]
        assert writes == expected.keys()
        for signature, role in expected.items():
            assert role in item["bindings"][signature]


def test_reviewed_actions_belong_to_the_intended_campaign():
    catalog = read_json(EXAMPLE / "catalog.json")
    inventory = read_json(EXAMPLE / "inventory.json")
    by_contract = {item["target"]["contract"]: item for item in inventory["targets"]}
    for definition in catalog["definitions"]:
        standard = definition["id"].split(".")[-1]
        mapping = read_json(EXAMPLE / "mappings" / f"{standard}.json")
        validate("mapping", mapping)
        target = by_contract[mapping["target"]["contract"]]
        assert mapping["target"] == target["target"]
        assert sorted(mapping["assumptions"]) == target["assumptions"]
        assert mapping["bindings"].keys() == target["bindings"].keys()
        allowed = {key.rsplit(":", 1)[-1] for key in definition["forge"]["coverage"]["required_calls"]}
        for signature, binding in mapping["bindings"].items():
            assert set(binding.get("action", ())) <= allowed
            assert {k: sorted(v) if isinstance(v, list) else v for k, v in binding.items()} == target["bindings"][
                signature
            ]


def test_vault_checks_cover_each_write_with_the_correct_actor_and_target():
    inventory = read_json(EXAMPLE / "inventory.json")
    vault = next(t for t in inventory["targets"] if t["target"]["contract"] == "LocalVault")
    plan = read_json(EXAMPLE / "transitions.json")
    checks = [r for r in plan["requirements"] if r["property"] == "openzeppelin.erc4626"]
    assert {r["operation"] for r in checks if r["outcome"] == "changed"} == WRITES["LocalVault"].keys()
    assert {r["target"] for r in checks} == {"test/LocalVault.t.sol:LocalVault#local-vault@oz-5.2.0"}
    for check in checks:
        assert check["action"] in vault["bindings"][check["operation"]]["action"]
        assert check["min_per_sequence"] >= 1
    assert {(c["action"], c["outcome"]) for c in checks if c["operation"].startswith("transferFrom(")} == {
        ("VaultShareHandler.spendFiniteShares", "changed"),
        ("VaultShareHandler.spendMaxShares", "changed"),
        ("VaultShareHandler.revokeShares", "denied"),
    }
    linked = next(c for c in checks if c["role"] == "new holder")
    assert linked["action"] == "VaultShareHandler.depositTransferRedeem"
    for sig in ("deposit(uint256,address)", "transfer(address,uint256)", "redeem(uint256,address,address)"):
        assert linked["action"] in vault["bindings"][sig]["action"]
    assert all(c["action"] != "VaultShareHandler.donate" for c in checks)
