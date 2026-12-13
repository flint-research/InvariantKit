import pytest


@pytest.fixture
def baseline():
    return {
        "schema_version": "1.0",
        "tool": {"name": "invariantkit", "version": "1.0.0"},
        "runner": "forge",
        "results": [
            {
                "id": "token.campaign",
                "test": {"suite": "Token.t.sol:Test", "test": "invariant_supply()", "kind": "invariant"},
                "forge_status": "Success",
                "status": "pass",
                "reason": None,
                "metrics": {
                    "runs": 2,
                    "calls": 10,
                    "reverts": 1,
                    "selectors": [
                        {"name": "Token.mint", "calls": 6, "reverts": 0, "discards": 1},
                        {"name": "Token.burn", "calls": 5, "reverts": 1, "discards": 0},
                    ],
                },
            },
            {
                "id": "token.amount",
                "test": {"suite": "Token.t.sol:Test", "test": "test_amount(uint256)", "kind": "fuzz"},
                "forge_status": "Success",
                "status": "pass",
                "reason": None,
                "metrics": {"runs": 100},
            },
        ],
    }
