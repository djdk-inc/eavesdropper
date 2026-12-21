import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from scripts.inputs import ROOT, tool

LOG_DIR = ROOT / "work" / "gate"
DOCS = re.compile(r"(\.md$|^LICENSE$|^assets/|^evals/.*\.jsonl$)")
SCRIPTS_ONLY = re.compile(r"^tests/(e2e|support|fixtures)/")
NULL_SHA = re.compile(r"^0+$")
UV = ("uv", "run", "--frozen", "--quiet")


@dataclass(frozen=True)
class Step:
    name: str
    cmd: tuple[str, ...]


@dataclass(frozen=True)
class Plan:
    changed: tuple[str, ...]
    selection: str
    steps: tuple[Step, ...]


@dataclass(frozen=True)
class Result:
    step: Step
    code: int
    seconds: float
    log: Path


SYNC = Step("sync", ("uv", "sync", "--locked", "--quiet"))
LINT = Step("lint", ("sh", "-c", "uv run --frozen ruff check . && uv run --frozen ruff format --check ."))
PYRIGHT = Step("pyright", (*UV, "pyright"))


def comment_rules() -> str:
    spec = tool("gate")
    rules = [
        f"id: no-comments-{language}\nlanguage: {language}\nseverity: error\n"
        f"message: \"No comments in code: remove it, or mark it 'exception: <reason>'.\"\n"
        f"rule:\n  all:\n    - any: [{', '.join(f'{{kind: {kind}}}' for kind in kinds)}]\n"
        f"    - not: {{regex: '{spec['allowed']}'}}\n"
        for language, kinds in spec["comments"].items()
    ]
    return "---\n".join(rules)


AST_GREP = Step("ast-grep", (*UV, "ast-grep", "scan", "--inline-rules", comment_rules()))
CONFORMANCE = Step("conformance", (*UV, "pytest"))
TYPESCRIPT = Step(
    "typescript", ("bun", "build", "tests/support/whatsapp_guest.ts", "--target=node", "--outdir=work/typescript")
)
SWIFT = Step("swift", (*UV, "python", "scripts/build.py", "checks"))
GITLEAKS = Step("gitleaks", ("gitleaks", "git", "--redact", "--no-banner", "--no-color", "."))
LIGHT = (LINT, PYRIGHT, AST_GREP, CONFORMANCE, TYPESCRIPT, GITLEAKS)
FULL = (*LIGHT, SWIFT)


def git(args: list[str]) -> str:
    result = subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {result.stderr.strip()}")
    return result.stdout


def lines(text: str) -> list[str]:
    return [line for line in text.splitlines() if line]


def default_base() -> str:
    try:
        return git(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"]).strip() or "origin/main"
    except RuntimeError:
        return "origin/main"


def pushed_ranges(stdin: str, default: str) -> list[tuple[str, str]] | None:
    ranges: list[tuple[str, str]] = []
    for line in lines(stdin):
        parts = line.split()
        if len(parts) != 4:
            return None
        local, remote = parts[1], parts[3]
        if NULL_SHA.match(local):
            continue
        ranges.append((default if NULL_SHA.match(remote) else remote, local))
    return ranges


def changed_files(ranges: list[tuple[str, str]] | None) -> tuple[str, ...] | None:
    if ranges is None:
        return None
    try:
        committed = [path for base, head in ranges for path in lines(git(["diff", "--name-only", f"{base}...{head}"]))]
    except RuntimeError:
        return None
    working = lines(git(["diff", "--name-only", "HEAD"]))
    untracked = lines(git(["ls-files", "--others", "--exclude-standard"]))
    return tuple(sorted({*committed, *working, *untracked}))


def plan_for(changed: tuple[str, ...] | None, full: bool) -> Plan:
    if changed is None or full:
        return Plan(changed or (), "full", FULL)
    live = [path for path in changed if not DOCS.search(path)]
    if not live:
        return Plan(changed, "none", ())
    if all(SCRIPTS_ONLY.search(path) for path in live):
        return Plan(changed, "partial", LIGHT)
    return Plan(changed, "full", FULL)


def describe(plan: Plan) -> None:
    sys.stdout.write(f"{len(plan.changed)} changed files\nselection: {plan.selection}\n")
    if plan.selection == "none":
        sys.stdout.write("  nothing to run (documents only)\n")
    for step in plan.steps:
        sys.stdout.write(f"  concurrent: {step.name} — {' '.join(step.cmd)}\n")
    sys.stdout.flush()


def execute(step: Step) -> Result:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    log = LOG_DIR / f"{step.name}.log"
    started = time.monotonic()
    with log.open("w", encoding="utf-8") as handle:
        code = subprocess.run(step.cmd, cwd=ROOT, stdout=handle, stderr=subprocess.STDOUT, check=False).returncode
    seconds = time.monotonic() - started
    sys.stdout.write(f"{'PASS' if code == 0 else 'FAIL'}  {step.name:<12} {seconds:6.1f}s  {log.relative_to(ROOT)}\n")
    sys.stdout.flush()
    return Result(step, code, seconds, log)


def module_cache_warm() -> bool:
    folder = ROOT / ".build/debug/ModuleCache"
    return folder.is_dir() and any(folder.iterdir())


def budget(plan: Plan) -> tuple[str, float]:
    name = "full_seconds" if SWIFT not in plan.steps or module_cache_warm() else "cold_seconds"
    return f"gate.{name}", float(tool("gate")[name])


def run_steps(plan: Plan) -> list[Result]:
    if plan.selection == "none":
        return []
    synced = execute(SYNC)
    if synced.code != 0:
        return [synced]
    with ThreadPoolExecutor(max_workers=len(plan.steps)) as pool:
        return [synced, *pool.map(execute, plan.steps)]


def run_gate(plan: Plan) -> bool:
    describe(plan)
    name, limit = budget(plan)
    started = time.monotonic()
    results = run_steps(plan)
    wall = time.monotonic() - started
    failed = [result for result in results if result.code != 0]
    for result in failed:
        tail = "\n".join(result.log.read_text(encoding="utf-8").splitlines()[-25:])
        sys.stdout.write(f"--- {result.step.name} ({result.log.relative_to(ROOT)})\n{tail}\n")
    over = plan.selection == "full" and wall > limit
    if over:
        sys.stdout.write(f"FAIL  budget {name}: {wall:.1f}s > {limit:.0f}s (pyproject.toml)\n")
    green = not failed and not over
    named = f" (failed: {', '.join(result.step.name for result in failed)})" if failed else ""
    passed = len(results) - len(failed)
    sys.stdout.write(f"gate {'GREEN' if green else 'RED'}: {passed}/{len(results)} steps in {wall:.1f}s{named}\n")
    return green


def ranges_for(argv: list[str]) -> list[tuple[str, str]] | None:
    default = default_base()
    if "--pre-push" in argv:
        stdin = "" if sys.stdin.isatty() else sys.stdin.read()
        return pushed_ranges(stdin, default) if stdin.strip() else [(default, "HEAD")]
    base = argv[argv.index("--base") + 1] if "--base" in argv else os.environ.get("GATE_BASE", default)
    return [(base, "HEAD")]


def main(argv: list[str]) -> int:
    plan = plan_for(changed_files(ranges_for(argv)), "--full" in argv)
    if "--dry-run" in argv:
        describe(plan)
        return 0
    return 0 if run_gate(plan) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
