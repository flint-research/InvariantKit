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
        "approve(address,uint256)": "setup",
        "deposit(uint256,address)": "action",
        "mint(uint256,address)": "action",
        "redeem(uint256,address,address)": "action",
        "transfer(address,uint256)": "unmodeled",
        "transferFrom(address,address,uint256)": "unmodeled",
        "withdraw(uint256,address,address)": "action",
    },
}


def test_reviewed_operation_baseline():
    inventory = read_json(EXAMPLE / "inventory.json")
    validate("inventory", inventory)
    assert not inventory["changes"] and not inventory["issues"]
    assert inventory["execution"] == "unknown"
    assert inventory["counts"]["writes"] == 18
    assert inventory["counts"]["actions"] == 15
    assert inventory["counts"]["setup_only"] == 1
    assert inventory["counts"]["unmodeled"] == 2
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
