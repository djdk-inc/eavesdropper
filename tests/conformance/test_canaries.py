import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
CANARIES = {
    "no-comments": ("canary.py", "# a comment\nVALUE = 1\n"),
    "no-comments-swift": ("canary.swift", "// a comment\nlet value = 1\n"),
    "no-comments-typescript": ("canary.ts", "// a comment\nconst value = 1;\n"),
}


def scan(path: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(ROOT / ".venv/bin/ast-grep"), "scan", "--config", str(ROOT / "sgconfig.yml"), str(path)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )


def test_every_rule_has_a_canary() -> None:
    assert sorted(path.stem for path in (ROOT / "rules").glob("*.yml")) == sorted(CANARIES)


def test_every_rule_rejects_its_canary(tmp_path: Path) -> None:
    for rule, (name, source) in CANARIES.items():
        canary = tmp_path / name
        canary.write_text(source)
        result = scan(canary)
        assert result.returncode != 0, f"{rule} let its canary through"
        assert rule in result.stdout + result.stderr


def test_a_marked_exception_passes(tmp_path: Path) -> None:
    canary = tmp_path / "marked.swift"
    canary.write_text("let value = 1 // exception: mirrors the wire format\n")
    assert scan(canary).returncode == 0
