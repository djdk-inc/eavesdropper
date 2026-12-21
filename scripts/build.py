import hashlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
from pathlib import Path
from typing import Annotated, Any, Literal

import typer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from scripts import inputs, swift

ROOT = inputs.ROOT
DIST = ROOT / "dist"
APP = DIST / "Eavesdropper.app"
INSTALLED = Path("/Applications/Eavesdropper.app")
HELPER = Path("Contents/Helpers/Eavesdropper Calendar.app")
KEYCHAIN = Path.home() / "Library/Keychains/login.keychain-db"
ADHOC = "-"

cli = typer.Typer(add_completion=False, no_args_is_help=False)


def say(line: str) -> None:
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def run(args: list[str], check: bool = True, **kwargs: Any) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, check=False, **kwargs)
    if check and result.returncode != 0:
        raise typer.Exit(fail(f"{' '.join(args)}\n{result.stdout}{result.stderr}"))
    return result


def fail(message: str) -> int:
    sys.stderr.write(f"FAIL: {message}\n")
    return 1


def git(*args: str) -> str:
    return run(["git", *args]).stdout.strip()


def version() -> str:
    return str(tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"])


def stamp() -> dict[str, str]:
    commit = git("rev-parse", "--short=12", "HEAD")
    dirty = run(["git", "diff", "--quiet", "HEAD", "--"], check=False).returncode != 0
    return {
        "CFBundleShortVersionString": version(),
        "CFBundleVersion": git("rev-list", "--count", "HEAD"),
        "EavesdropperCommit": f"{commit}-dirty" if dirty else commit,
        "LSMinimumSystemVersion": swift.settings()["macos"],
    }


def info_plist(name: str, stamped: dict[str, str]) -> bytes:
    return plistlib.dumps({**swift.settings()[name], **stamped}, sort_keys=True)


def has_identity(identity: str) -> bool:
    return run(["security", "find-certificate", "-c", identity, str(KEYCHAIN)], check=False).returncode == 0


def ensure_identity(identity: str) -> None:
    if not has_identity(identity):
        with tempfile.TemporaryDirectory() as work:
            key, cert, p12 = (f"{work}/key.pem", f"{work}/cert.pem", f"{work}/id.p12")
            password = run(["openssl", "rand", "-hex", "16"]).stdout.strip()
            usage = (
                "keyUsage=critical,digitalSignature",
                "extendedKeyUsage=critical,codeSigning",
                "basicConstraints=critical,CA:false",
            )
            extensions = [arg for ext in usage for arg in ("-addext", ext)]
            req = ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650"]
            run([*req, "-subj", f"/CN={identity}", *extensions, "-keyout", key, "-out", cert])
            pkcs12 = ["openssl", "pkcs12", "-export", "-legacy"]
            run([*pkcs12, "-inkey", key, "-in", cert, "-name", identity, "-passout", f"pass:{password}", "-out", p12])
            run(["security", "import", p12, "-k", str(KEYCHAIN), "-P", password, "-T", "/usr/bin/codesign"])
        say(f"created signing identity: {identity}")
    trusted = run(["security", "find-identity", "-v", "-p", "codesigning", str(KEYCHAIN)]).stdout
    if f'"{identity}"' not in trusted:
        say(f"trusting {identity} for code signing (macOS asks for your password once)")
        pem = run(["security", "find-certificate", "-c", identity, "-p", str(KEYCHAIN)]).stdout
        with tempfile.NamedTemporaryFile("w", suffix=".pem") as handle:
            handle.write(pem)
            handle.flush()
            run(["security", "add-trusted-cert", "-r", "trustRoot", "-p", "codeSign", "-k", str(KEYCHAIN), handle.name])


def compile_app(any_swift: bool) -> Path:
    matches, want = swift.toolchain_matches()
    if not matches and not any_swift:
        raise typer.Exit(fail(f"toolchain mismatch: want '{want}' (pass --any-swift to override)"))
    epoch = git("log", "-1", "--format=%ct")
    started = time.monotonic()
    try:
        out = swift.build(swift.APP, "release", {"SOURCE_DATE_EPOCH": epoch})
    except swift.BuildError as error:
        raise typer.Exit(fail(str(error))) from error
    say(f"compiled in {time.monotonic() - started:.0f} s")
    return out


def assemble(out: Path, app: Path, identity: str) -> None:
    stamped = stamp()
    helper = app / HELPER
    shutil.rmtree(app, ignore_errors=True)
    for folder in (app / "Contents/MacOS", app / "Contents/Resources", helper / "Contents/MacOS"):
        folder.mkdir(parents=True)
    shutil.copy2(out / "Eavesdropper", app / "Contents/MacOS/Eavesdropper")
    inputs.models(app / "Contents/Resources/DiarizerModels")
    inputs.whisper_model(app / "Contents/Resources/WhisperModel")
    shutil.copy2(out / "EavesdropperCalendar", helper / "Contents/MacOS/EavesdropperCalendar")
    (app / "Contents/Info.plist").write_bytes(info_plist("recorder", stamped))
    (helper / "Contents/Info.plist").write_bytes(info_plist("calendar", stamped))
    run(["codesign", "--force", "--sign", identity, "--timestamp=none", str(helper)])
    entitlements = ROOT / ".build/Eavesdropper.entitlements"
    entitlements.write_bytes(plistlib.dumps(swift.settings()["entitlements"], sort_keys=True))
    run(["codesign", "--force", "--sign", identity, "--timestamp=none", "--entitlements", str(entitlements), str(app)])
    say(f"built {app}: Eavesdropper {stamped['CFBundleShortVersionString']} (build {stamped['CFBundleVersion']})")


def signing_identity(adhoc: bool) -> str:
    if adhoc:
        return ADHOC
    identity = swift.settings()["signing_identity"]
    ensure_identity(identity)
    return identity


def entitlements(path: Path) -> dict[str, Any]:
    xml = run(["codesign", "-d", "--entitlements", "-", "--xml", str(path)], check=False).stdout
    return plistlib.loads(xml.encode()) if xml.strip() else {}


def succeeds(*args: str | Path) -> bool:
    return run([str(arg) for arg in args], check=False).returncode == 0


def models_match(folder: Path) -> bool:
    pins: dict[str, str] = swift.settings()["models"]["files"]
    return all((folder / name).is_file() and inputs.sha256(folder / name) == pin for name, pin in pins.items())


def whisper_model_matches(folder: Path) -> bool:
    spec = swift.settings()["whisper"]["model"]
    path = folder / Path(spec["url"]).name
    return path.is_file() and inputs.sha256(path) == spec["sha256"]


def verify_app(app: Path) -> None:
    if not app.is_dir():
        raise typer.Exit(fail(f"no app at {app}: run ./build.sh build"))
    recorder, binary = entitlements(app), app / "Contents/MacOS/Eavesdropper"
    checks = {
        "recorder is sandboxed": recorder.get("com.apple.security.app-sandbox") is True,
        "recorder has no network entitlement": not any(
            key.startswith("com.apple.security.network.") for key in recorder
        ),
        "signatures are valid": succeeds("codesign", "--verify", "--deep", "--strict", app),
        "calendar helper cannot record audio": "com.apple.security.device.audio-input"
        not in entitlements(app / HELPER),
        "recorder cannot reach the network": succeeds(binary, "--network-selftest"),
        "diarizer models match their pins": models_match(app / "Contents/Resources/DiarizerModels"),
        "whisper model matches its pin": whisper_model_matches(app / "Contents/Resources/WhisperModel"),
        "version matches pyproject.toml": f"Eavesdropper {version()} " in run([str(binary), "--version"]).stdout,
    }
    for name, ok in checks.items():
        say(f"{'ok  ' if ok else 'FAIL'} {name}")
    if not all(checks.values()):
        raise typer.Exit(1)
    say(run([str(binary), "--version"]).stdout.strip())


def tree_hash(app: Path) -> str:
    digest = hashlib.sha256()
    for path in sorted(p for p in app.rglob("*") if p.is_file()):
        digest.update(str(path.relative_to(app)).encode())
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def reproducible(any_swift: bool) -> None:
    hashes: list[str] = []
    for run_name in ("a", "b"):
        shutil.rmtree(swift.out_dir("release"), ignore_errors=True)
        app = DIST / f"repro-{run_name}/Eavesdropper.app"
        assemble(compile_app(any_swift), app, ADHOC)
        hashes.append(tree_hash(app))
    if hashes[0] != hashes[1]:
        raise typer.Exit(fail(f"not reproducible: {hashes[0]} vs {hashes[1]} (dist/repro-a, dist/repro-b)"))
    for run_name in ("a", "b"):
        shutil.rmtree(DIST / f"repro-{run_name}")
    say(f"reproducible: {hashes[0]}")


def gate() -> None:
    if subprocess.run(["uv", "run", "--frozen", "python", "scripts/gate.py", "--full"], cwd=ROOT).returncode != 0:
        raise typer.Exit(1)


@cli.callback(invoke_without_command=True)
def default(ctx: typer.Context) -> None:
    if ctx.invoked_subcommand is None:
        build()


@cli.command(help="The full gate: lint, types, rules, conformance, Swift build and logic checks.")
def test() -> None:
    gate()


@cli.command(help="Build dist/Eavesdropper.app, signed with the stable local identity.")
def build(
    adhoc: Annotated[bool, typer.Option(help="Sign ad-hoc; macOS then asks for permissions again.")] = False,
    any_swift: Annotated[bool, typer.Option(help="Build with a Swift other than the pinned one.")] = False,
) -> None:
    DIST.mkdir(exist_ok=True)
    assemble(compile_app(any_swift), APP, signing_identity(adhoc))


@cli.command(help="Build every Swift target (debug) and run the logic checks.")
def checks() -> None:
    try:
        out = swift.build(swift.APP + swift.CHECKS, "debug")
    except swift.BuildError as error:
        raise typer.Exit(fail(str(error))) from error
    result = run([str(out / "DetectorChecks")], check=False)
    failures = [line for line in result.stdout.splitlines() if line.startswith("FAIL")]
    for line in failures:
        say(line)
    say(result.stdout.strip().splitlines()[-1] if result.stdout.strip() else "DetectorChecks printed nothing")
    if result.returncode != 0 or failures:
        raise typer.Exit(1)


@cli.command(help="Check the built app's isolation: sandboxed recorder, no network, valid signatures.")
def verify() -> None:
    verify_app(APP)


@cli.command(help="Gate, build, verify, then replace /Applications/Eavesdropper.app and launch it.")
def install(any_swift: Annotated[bool, typer.Option()] = False) -> None:
    gate()
    build(adhoc=False, any_swift=any_swift)
    verify_app(APP)
    bundle_id = str(swift.settings()["recorder"]["CFBundleIdentifier"])
    run(["osascript", "-e", f'tell application id "{bundle_id}" to quit'], check=False)
    deadline = time.monotonic() + 30
    while succeeds("pgrep", "-x", "Eavesdropper"):
        if time.monotonic() > deadline:
            raise typer.Exit(fail("Eavesdropper did not quit within 30 s; quit it and run install again"))
        time.sleep(0.2)
    shutil.rmtree(INSTALLED, ignore_errors=True)
    run(["ditto", str(APP), str(INSTALLED)])
    for _ in range(3):
        if run(["open", str(INSTALLED)], check=False).returncode == 0:
            break
        time.sleep(2)
    for _ in range(25):
        if run(["pgrep", "-x", "Eavesdropper"], check=False).returncode == 0:
            say(f"installed and running: {INSTALLED}")
            return
        time.sleep(0.2)
    raise typer.Exit(fail(f"{INSTALLED} did not start"))


def next_version(current: str, bump: Literal["patch", "minor"]) -> str:
    x, y, z = (int(part) for part in current.split("."))
    return f"{x}.{y + 1}.0" if bump == "minor" else f"{x}.{y}.{z + 1}"


def bumped_pyproject(text: str, new: str) -> str:
    updated, count = re.subn(r'^version = "[^"]+"', f'version = "{new}"', text, count=1, flags=re.MULTILINE)
    if count != 1:
        raise typer.Exit(fail("no version line in pyproject.toml"))
    return updated


@cli.command(help="Cut a release from main: bump, gate, reproducible ad-hoc build, tag, publish.")
def release(
    bump: Annotated[str, typer.Argument(help="minor: the release carries a feature. patch: fixes only.")],
    notes: Annotated[Path | None, typer.Option(help="Release notes file; says which number moved and why.")] = None,
    dry_run: Annotated[bool, typer.Option()] = False,
    any_swift: Annotated[bool, typer.Option()] = False,
) -> None:
    if bump not in ("patch", "minor"):
        raise typer.Exit(fail(f"bump is patch or minor, not {bump}: x is a named release only David cuts"))
    if notes is not None and not notes.is_file():
        raise typer.Exit(fail(f"no release notes at {notes}"))
    body = notes.read_text(encoding="utf-8") if notes else f"{bump} release."
    level: Literal["patch", "minor"] = "minor" if bump == "minor" else "patch"
    new = next_version(version(), level)
    tag = f"v{new}"
    say(f"release plan: {version()} -> {new} ({bump}), tag {tag}")
    if dry_run:
        return
    if git("branch", "--show-current") != "main":
        raise typer.Exit(fail("releases are cut from main"))
    if git("status", "--porcelain"):
        raise typer.Exit(fail("working tree is dirty"))
    git("fetch", "-q", "origin", "main", "--tags")
    if git("rev-parse", "HEAD") != git("rev-parse", "origin/main"):
        raise typer.Exit(fail("HEAD differs from origin/main"))
    if git("tag", "--list", tag):
        raise typer.Exit(fail(f"{tag} already exists"))
    gate()
    pyproject = ROOT / "pyproject.toml"
    pyproject.write_text(bumped_pyproject(pyproject.read_text(encoding="utf-8"), new), encoding="utf-8")
    git("commit", "-q", "-am", f"release: {tag} ({bump})")
    reproducible(any_swift)
    assemble(compile_app(any_swift), APP, ADHOC)
    verify_app(APP)
    archive = DIST / f"Eavesdropper-{new}.zip"
    archive.unlink(missing_ok=True)
    run(["ditto", "-c", "-k", "--keepParent", "--norsrc", str(APP), str(archive)])
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    checksum = archive.with_suffix(".zip.sha256")
    checksum.write_text(f"{digest}  {archive.name}\n", encoding="utf-8")
    git("tag", "-a", tag, "-m", f"Eavesdropper {new}")
    git("push", "-q", "origin", "HEAD:main", tag)
    if git("ls-remote", "origin", "refs/heads/main").split()[0] != git("rev-parse", "HEAD"):
        raise typer.Exit(fail("push did not land on origin/main"))
    body += f"\n\nSHA-256 `{digest}`. Rebuild: check out `{tag}`, run `./build.sh build --adhoc`."
    run(
        ["gh", "release", "create", tag, str(archive), str(checksum), "--title", f"Eavesdropper {new}", "--notes", body]
    )
    say(f"released {tag}: {archive.name} {digest}")


if __name__ == "__main__":
    cli()
