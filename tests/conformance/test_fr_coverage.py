from pathlib import Path

from tests.support.product import ROOT, requests, status

EVIDENCE = (ROOT / "tests/e2e", ROOT / "tests/swift")


def corpus() -> str:
    files = [path for folder in EVIDENCE for path in folder.rglob("*") if path.suffix in (".py", ".swift")]
    return "\n".join(path.read_text(encoding="utf-8") for path in files)


def test_every_shipped_or_started_fr_is_named_by_a_test() -> None:
    named = corpus()
    tracked = [fr for fr, body in requests().items() if status(body) in ("done", "in progress")]
    assert [fr for fr in tracked if f"{fr}:" not in named and f'"{fr}"' not in named] == []


def test_the_parser_skips_examples() -> None:
    sample = "```md\n### FR-000: example\n- **Status:** done\n```\n\n### FR-001: real\n\n- **Status:** done\n"
    assert list(requests(sample)) == ["FR-001"]


def test_fr1_has_the_lines_its_live_test_checks() -> None:
    from tests.e2e.fr1 import KEYS
    from tests.support.product import acceptance

    assert len(acceptance("FR-1")) == len(KEYS)


def test_evidence_folders_exist() -> None:
    assert all(Path(folder).is_dir() for folder in EVIDENCE)
