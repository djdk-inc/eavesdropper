import subprocess
import sys
import tomllib
from pathlib import Path

from scripts.build import next_version

ROOT = Path(__file__).resolve().parent.parent.parent


def test_release_refuses_a_major_bump() -> None:
    result = subprocess.run(
        [sys.executable, "scripts/build.py", "release", "major", "--dry-run"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode != 0
    assert "named release" in result.stdout + result.stderr


def test_minor_resets_patch() -> None:
    assert next_version("0.8.3", "minor") == "0.9.0"
    assert next_version("0.8.3", "patch") == "0.8.4"


def test_version_is_x_y_z() -> None:
    version = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"]
    assert all(part.isdigit() for part in str(version).split(".")) and len(str(version).split(".")) == 3
