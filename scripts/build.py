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

from scripts import inputs

ROOT = inputs.ROOT
DIST = ROOT / "dist"
APP = DIST / "Eavesdropper.app"
INSTALLED = Path("/Applications/Eavesdropper.app")
HELPER = Path("Contents/Helpers/Eavesdropper Calendar.app")
KEYCHAIN = Path.home() / "Library/Keychains/login.keychain-db"
ADHOC = "-"
RECORDER_PLIST = ROOT / "Config/Eavesdropper-Info.plist"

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


def make(*args: str) -> None:
    if subprocess.run(["make", "--no-print-directory", *args], cwd=ROOT, check=False).returncode != 0:
        raise typer.Exit(1)


def make_value(name: str) -> str:
    return run(["make", "-s", f"print-{name}"]).stdout.strip()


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


def signing_identity() -> str:
    identity = make_value("IDENTITY")
    ensure_identity(identity)
    return identity


def entitlements(path: Path) -> dict[str, Any]:
    xml = run(["codesign", "-d", "--entitlements", "-", "--xml", str(path)], check=False).stdout
    return plistlib.loads(xml.encode()) if xml.strip() else {}


def succeeds(*args: str | Path) -> bool:
    return run([str(arg) for arg in args], check=False).returncode == 0


def models_match(folder: Path) -> bool:
    pins: dict[str, str] = inputs.tool("eavesdropper")["models"]["files"]
    return all((folder / name).is_file() and inputs.sha256(folder / name) == pin for name, pin in pins.items())


def whisper_model_matches(folder: Path) -> bool:
    spec = inputs.tool("eavesdropper")["whisper"]["model"]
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
    identity = ADHOC if adhoc else signing_identity()
    make("build", f"IDENTITY={identity}", *(["ANY_SWIFT=1"] if any_swift else []))


@cli.command(help="Build every Swift target (debug) and run the logic checks.")
def checks() -> None:
    make("checks")


@cli.command(help="Check the built app's isolation: sandboxed recorder, no network, valid signatures.")
def verify() -> None:
    verify_app(APP)


@cli.command(help="Gate, build, verify, then replace /Applications/Eavesdropper.app and launch it.")
def install(any_swift: Annotated[bool, typer.Option()] = False) -> None:
    gate()
    build(adhoc=False, any_swift=any_swift)
    verify_app(APP)
    bundle_id = str(plistlib.loads(RECORDER_PLIST.read_bytes())["CFBundleIdentifier"])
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


@cli.command(help="Cut a release from main: bump, gate, build, verify, tag, publish.")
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
    build(adhoc=False, any_swift=any_swift)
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
    body += f"\n\nSHA-256 `{digest}`. Rebuild: check out `{tag}`, run `./build.sh build`."
    run(
        ["gh", "release", "create", tag, str(archive), str(checksum), "--title", f"Eavesdropper {new}", "--notes", body]
    )
    say(f"released {tag}: {archive.name} {digest}")


if __name__ == "__main__":
    cli()
