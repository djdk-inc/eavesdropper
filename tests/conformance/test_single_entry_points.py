import re
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SKIP = {".git", ".venv", "work", "dist", ".build", ".models", "node_modules", "__pycache__", "Vendor", "models"}
SUFFIXES = {".toml", ".py", ".json", ".yml", ".swift", ".ts", ".plist", ".sh"}


def text_files() -> list[Path]:
    return [
        path
        for path in ROOT.rglob("*")
        if path.is_file()
        and not SKIP.intersection(path.relative_to(ROOT).parts)
        and path.suffix in SUFFIXES
        and path.name != "uv.lock"
        and path.parent.name != "conformance"
    ]


def defined_in(pattern: re.Pattern[str]) -> set[str]:
    return {str(path.relative_to(ROOT)) for path in text_files() if pattern.search(path.read_text(encoding="utf-8"))}


def test_the_version_lives_only_in_pyproject() -> None:
    version = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"]
    assert defined_in(re.compile(rf"\b{re.escape(str(version))}\b")) == {"pyproject.toml"}


def test_the_swift_build_graph_lives_only_in_scripts_swift() -> None:
    assert not (ROOT / "Package.swift").exists()
    assert defined_in(re.compile(r"-emit-module-path")) == {"scripts/swift.py"}


def test_bundle_identifiers_live_only_in_config() -> None:
    found = defined_in(re.compile(r"com\.djdk\.eavesdropper\.calendar"))
    assert found == {"config/EavesdropperCalendar.plist"}


def test_budget_numbers_live_only_in_budgets_toml() -> None:
    assert defined_in(re.compile(r"^full_seconds\s*=", flags=re.MULTILINE)) == {"budgets.toml"}


def test_the_directive_map_lives_only_in_enforcement_toml() -> None:
    assert defined_in(re.compile(r"^directives_through\s*=", flags=re.MULTILINE)) == {"enforcement.toml"}
