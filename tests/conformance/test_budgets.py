import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
READERS = {"gate.full_seconds": "scripts/gate.py"}


def test_every_budget_is_read_by_a_check() -> None:
    budgets = tomllib.loads((ROOT / "budgets.toml").read_text(encoding="utf-8"))
    names = {f"{table}.{key}" for table, values in budgets.items() for key in values}
    assert names == set(READERS)
    for name, reader in READERS.items():
        assert name.split(".")[-1] in (ROOT / reader).read_text(encoding="utf-8")
