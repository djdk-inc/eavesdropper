import re
import subprocess
import sys
import tomllib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest
from pytest import MonkeyPatch

from scripts import inputs, swift
from scripts.build import next_version
from scripts.gate import FULL, LIGHT, budget, comment_rules, plan_for, pushed_ranges
from scripts.inputs import ROOT, tool
from tests.support.product import acceptance, requests, status

NULL = "0" * 40
HEX64 = re.compile(r"^[0-9a-f]{64}$")
CANARIES = {
    "python": ("canary.py", "# a comment\nVALUE = 1\n"),
    "swift": ("canary.swift", "// a comment\nlet value = 1\n"),
    "typescript": ("canary.ts", "// a comment\nconst value = 1;\n"),
}


def scan(path: Path) -> subprocess.CompletedProcess[str]:
    args = [str(ROOT / ".venv/bin/ast-grep"), "scan", "--inline-rules", comment_rules(), str(path)]
    return subprocess.run(args, cwd=ROOT, capture_output=True, text=True, check=False)


def tracked_text() -> dict[str, str]:
    names = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split()
    suffixes = (".toml", ".py", ".json", ".swift", ".ts", ".sh", ".patch")
    skip = ("uv.lock", "tests/test_repo.py")
    return {
        name: (ROOT / name).read_text(encoding="utf-8")
        for name in names
        if name.endswith(suffixes) and name not in skip
    }


def defined_in(pattern: str) -> set[str]:
    return {name for name, text in tracked_text().items() if re.search(pattern, text, flags=re.MULTILINE)}


def test_every_comment_rule_rejects_its_canary(tmp_path: Path) -> None:
    assert sorted(tool("gate")["comments"]) == sorted(CANARIES)
    for language, (name, source) in CANARIES.items():
        (tmp_path / name).write_text(source)
        result = scan(tmp_path / name)
        assert result.returncode != 0 and f"no-comments-{language}" in result.stdout + result.stderr


def test_a_marked_exception_passes(tmp_path: Path) -> None:
    (tmp_path / "marked.swift").write_text("let value = 1 // exception: mirrors the wire format\n")
    assert scan(tmp_path / "marked.swift").returncode == 0


def test_every_directive_is_enforced_or_explained() -> None:
    spec = tool("directives")
    enforced, prose = spec["enforced"], spec["prose"]
    assert sorted(int(n) for n in [*enforced, *prose]) == list(range(1, spec["through"] + 1))
    assert [path for paths in enforced.values() for path in paths if not (ROOT / path).exists()] == []


def test_every_shipped_or_started_fr_is_named_by_a_test() -> None:
    corpus = "\n".join(
        p.read_text(encoding="utf-8") for d in ("tests/e2e", "tests/swift") for p in (ROOT / d).rglob("*.*")
    )
    tracked = [fr for fr, body in requests().items() if status(body) in ("done", "in progress")]
    assert [fr for fr in tracked if f"{fr}:" not in corpus and f'"{fr}"' not in corpus] == []


def test_the_fr_parser_skips_examples() -> None:
    sample = "```md\n### FR-000: example\n- **Status:** done\n```\n\n### FR-001: real\n\n- **Status:** done\n"
    assert list(requests(sample)) == ["FR-001"]


def test_fr1_has_the_lines_its_live_test_checks() -> None:
    from tests.e2e.fr1 import KEYS

    assert len(acceptance("FR-1")) == len(KEYS)


def test_gate_selection() -> None:
    assert plan_for(("README.md", "assets/icon.png", "evals/e2e.jsonl"), False).selection == "none"
    assert plan_for(("tests/e2e/lanes.py", "tests/support/app.py"), False).steps == LIGHT
    for path in ("src/swift/Eavesdropper/main.swift", "scripts/gate.py", "pyproject.toml", "x"):
        assert plan_for((path,), False).steps == FULL
    assert plan_for(None, False).selection == "full"


def test_pushed_ranges_use_the_default_for_a_new_branch() -> None:
    assert pushed_ranges(f"refs/heads/a {'1' * 40} refs/heads/a {NULL}", "origin/main") == [("origin/main", "1" * 40)]
    assert pushed_ranges("garbage", "origin/main") is None


def test_the_recorder_is_sandboxed_with_no_network() -> None:
    entitlements = tool("eavesdropper")["entitlements"]
    assert entitlements["com.apple.security.app-sandbox"] is True
    assert [key for key in entitlements if key.startswith("com.apple.security.network.")] == []


def test_only_the_calendar_helper_touches_the_network() -> None:
    recorder = ROOT / "src/swift/Eavesdropper"
    networked = [path.name for path in recorder.glob("*.swift") if "URLSession" in path.read_text(encoding="utf-8")]
    assert networked == ["main.swift"]
    assert "network-selftest" in (recorder / "main.swift").read_text(encoding="utf-8")


def test_every_permission_has_a_usage_description() -> None:
    recorder = tool("eavesdropper")["recorder"]
    for key in ("NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription", "NSAppleEventsUsageDescription"):
        assert str(recorder.get(key, "")).startswith("Eavesdropper ")
    assert recorder["LSUIElement"] is True


def test_every_input_is_pinned_by_sha256() -> None:
    spec = tool("eavesdropper")
    pins = [*spec["models"]["files"].values(), spec["fluidaudio"]["sha256"], *tool("e2e")["kokoro"]["files"].values()]
    assert all(HEX64.match(pin) for pin in pins)
    assert "/resolve/" in spec["models"]["url"] and re.search(r"/[0-9a-f]{40}/$", spec["models"]["url"])


def test_each_value_lives_in_one_place() -> None:
    version = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"]
    assert defined_in(rf"\b{re.escape(version)}\b") == {"pyproject.toml"}
    assert defined_in(r"-emit-module-path") == {"scripts/swift.py"}
    assert defined_in(r"com\.djdk\.eavesdropper\.calendar") == {"pyproject.toml"}
    assert defined_in(r"^(full|cold)_seconds\s*=") == {"pyproject.toml"}
    assert not (ROOT / "Package.swift").exists()


def test_release_refuses_a_major_bump() -> None:
    args = [sys.executable, "scripts/build.py", "release", "major", "--dry-run"]
    result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, check=False)
    assert result.returncode != 0 and "named release" in result.stdout + result.stderr


def test_versions() -> None:
    assert next_version("0.8.3", "minor") == "0.9.0"
    assert next_version("0.8.3", "patch") == "0.8.4"


def test_a_download_with_the_wrong_hash_is_rejected_and_not_cached(tmp_path: Path, monkeypatch: MonkeyPatch) -> None:
    monkeypatch.setattr(inputs, "CACHE", tmp_path / "cache")
    (tmp_path / "file").write_bytes(b"tampered")
    with pytest.raises(inputs.InputError, match="sha256"):
        inputs.download((tmp_path / "file").as_uri(), "0" * 64)
    assert [path.name for path in (tmp_path / "cache").iterdir() if not path.name.endswith(".lock")] == []


def test_a_download_is_cached_by_its_hash(tmp_path: Path, monkeypatch: MonkeyPatch) -> None:
    monkeypatch.setattr(inputs, "CACHE", tmp_path / "cache")
    source = tmp_path / "file"
    source.write_bytes(b"model")
    pin = inputs.sha256(source)
    first = inputs.download(source.as_uri(), pin)
    source.unlink()
    assert inputs.download(source.as_uri(), pin) == first and first.read_bytes() == b"model"


def test_a_source_edit_changes_the_module_fingerprint() -> None:
    folder = ROOT / "work/test-fingerprint"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "a.swift").write_text("let a = 1\n")
    module = swift.Module("Probe", "library", folder.relative_to(ROOT))
    before = swift.fingerprint(module, ["swiftc"], {}, [])
    assert swift.fingerprint(module, ["swiftc"], {}, []) == before
    (folder / "a.swift").write_text("let a = 2\n")
    assert swift.fingerprint(module, ["swiftc"], {}, []) != before
    assert swift.fingerprint(module, ["swiftc"], {}, ["dep-changed"]) != swift.fingerprint(module, ["swiftc"], {}, [])


def test_a_corrupted_cache_entry_is_downloaded_again(tmp_path: Path, monkeypatch: MonkeyPatch) -> None:
    monkeypatch.setattr(inputs, "CACHE", tmp_path / "cache")
    source = tmp_path / "file"
    source.write_bytes(b"model")
    pin = inputs.sha256(source)
    cached = inputs.download(source.as_uri(), pin)
    cached.write_bytes(b"swapped")
    assert inputs.download(source.as_uri(), pin).read_bytes() == b"model"


def test_release_refuses_missing_notes_before_touching_git(tmp_path: Path) -> None:
    args = [sys.executable, "scripts/build.py", "release", "patch", "--notes", str(tmp_path / "missing.md")]
    result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, check=False)
    assert result.returncode != 0 and "no release notes" in result.stdout + result.stderr


def test_the_documented_app_modes_are_exactly_the_ones_the_binary_handles() -> None:
    source = (ROOT / "src/swift/Eavesdropper/main.swift").read_text(encoding="utf-8")
    handled = set(re.findall(r'"(--[a-z-]+)"', source)) - {"--mic-helper"}
    line = next(
        line for line in (ROOT / "AGENTS.md").read_text(encoding="utf-8").splitlines() if "binary's modes" in line
    )
    assert set(re.findall(r"--[a-z-]+", line)) == handled


def test_the_fingerprint_covers_the_toolchain(monkeypatch: MonkeyPatch) -> None:
    folder = ROOT / "work/test-fingerprint"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "a.swift").write_text("let a = 1\n")
    module = swift.Module("Probe", "library", folder.relative_to(ROOT))
    before = swift.fingerprint(module, ["swiftc"], {}, [])
    monkeypatch.setattr(swift, "toolchain", lambda: "another Swift")
    assert swift.fingerprint(module, ["swiftc"], {}, []) != before


def test_concurrent_builds_repairing_one_cache_entry_both_get_the_pinned_file(
    tmp_path: Path, monkeypatch: MonkeyPatch
) -> None:
    monkeypatch.setattr(inputs, "CACHE", tmp_path / "cache")
    source = tmp_path / "file"
    source.write_bytes(b"model" * 100_000)
    pin = inputs.sha256(source)
    inputs.download(source.as_uri(), pin).write_bytes(b"swapped")
    with ThreadPoolExecutor(max_workers=8) as pool:
        paths = list(pool.map(inputs.download, [source.as_uri()] * 8, [pin] * 8))
    assert all(path.read_bytes() == source.read_bytes() for path in paths)


def test_the_toolchain_identity_is_stable_between_runs() -> None:
    probe = [sys.executable, "-c", "from scripts import swift; print(swift.toolchain())"]
    runs = [subprocess.run(probe, cwd=ROOT, capture_output=True, text=True, check=True).stdout for _ in range(2)]
    assert runs[0] == runs[1] and "Swift version" in runs[0]


def test_a_cold_module_cache_gets_the_cold_budget(monkeypatch: MonkeyPatch) -> None:
    full = plan_for(("src/swift/Eavesdropper/main.swift",), False)
    light = plan_for(("tests/e2e/lanes.py",), False)
    monkeypatch.setattr(swift, "module_cache_warm", lambda: False)
    assert budget(full)[0] == "gate.cold_seconds" and budget(light)[0] == "gate.full_seconds"
    monkeypatch.setattr(swift, "module_cache_warm", lambda: True)
    assert budget(full)[0] == "gate.full_seconds"


def test_a_stored_module_comes_back_after_its_outputs_are_overwritten(tmp_path: Path) -> None:
    module = swift.BY_NAME["EavesdropperCore"]
    entry = tmp_path / "store" / "key"
    for path in swift.outputs(module, tmp_path)[:2]:
        path.write_text(f"built {path.name}")
    swift.save(module, tmp_path, entry)
    swift.product(module, tmp_path).write_text("another version")
    assert swift.restore(module, tmp_path, entry)
    assert swift.product(module, tmp_path).read_text() == "built libEavesdropperCore.a"
    assert not swift.restore(module, tmp_path, tmp_path / "store" / "missing")


def test_build_caches_stay_inside_the_checkout() -> None:
    for config in ("debug", "release"):
        assert swift.out_dir(config).is_relative_to(ROOT / ".build")
    assert ".build/" in (ROOT / ".gitignore").read_text(encoding="utf-8").splitlines()
