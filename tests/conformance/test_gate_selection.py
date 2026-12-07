from scripts.gate import FULL, LIGHT, plan_for, pushed_ranges

NULL = "0" * 40


def test_documents_run_nothing() -> None:
    assert plan_for(("README.md", "assets/icon.png", "evals/e2e.jsonl"), False).selection == "none"


def test_live_test_scripts_skip_the_swift_build() -> None:
    plan = plan_for(("tests/e2e/lanes.py", "tests/fixtures/e2e.toml"), False)
    assert (plan.selection, plan.steps) == ("partial", LIGHT)


def test_anything_else_runs_everything() -> None:
    for path in ("src/swift/Eavesdropper/main.swift", "scripts/gate.py", "config/Eavesdropper.entitlements", "x"):
        assert plan_for((path,), False).steps == FULL


def test_an_unknown_base_fails_closed() -> None:
    assert plan_for(None, False).selection == "full"


def test_pushed_ranges_use_the_default_for_a_new_branch() -> None:
    line = f"refs/heads/a {'1' * 40} refs/heads/a {NULL}"
    assert pushed_ranges(line, "origin/main") == [("origin/main", "1" * 40)]
    assert pushed_ranges("garbage", "origin/main") is None
