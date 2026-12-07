import json
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Annotated

import typer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from scripts import swift
from scripts.build import version
from tests.support.app import FIXTURE, LANES, ROOT, App, wait_for
from tests.support.product import acceptance

KEYS: tuple[str, ...] = ("detect", "switches", "defaults", "film", "merge", "crash", "window", "title")
LOGIC = {
    "title": (
        "WhatsApp call during an unrelated meeting: no invite",
        "WhatsApp invite matched",
        "WhatsApp timestamp title",
    ),
    "switches": (
        "Meet lane off: Meet call ignored",
        "WhatsApp lane off: call ignored",
        "Zoom lane off: WhatsApp still recorded",
    ),
    "detect": ("WhatsApp call (mic and speakers)", "WhatsApp voice note being recorded is not a call"),
}
PREFERENCES = Path(FIXTURE["preferences"]).expanduser()

cli = typer.Typer(add_completion=False)


class Run:
    def __init__(self) -> None:
        self.lines = dict(zip(KEYS, acceptance("FR-1"), strict=True))
        self.results: list[dict[str, str]] = []

    def report(self, status: str, key: str, evidence: str, part: str = "") -> None:
        name = f"FR-1: {self.lines[key]}" + (f" [{part}]" if part else "")
        self.results.append({"status": status, "line": key, "part": part, "name": name, "evidence": evidence})
        print(f"{status} {name}  ({evidence})", flush=True)

    def passfail(self, ok: bool, key: str, evidence: str, part: str = "") -> None:
        self.report("PASS" if ok else "FAIL", key, evidence, part)

    def finish(self) -> None:
        passed = sum(result["status"] == "PASS" for result in self.results)
        failed = [result["name"] for result in self.results if result["status"] == "FAIL"]
        skipped = sum(result["status"] == "SKIP" for result in self.results)
        missing = [key for key in KEYS if key not in {r["line"] for r in self.results if r["status"] == "PASS"}]
        out = ROOT / FIXTURE["fr1_result"]
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps({"results": self.results, "lines_without_a_pass": missing}, indent=2) + "\n")
        if not failed and not skipped and not missing:
            print(f"FR-1 LIVE: PASS {passed}/{len(self.results)}")
            raise typer.Exit(0)
        print(
            f"FR-1 LIVE: FAIL {passed}/{len(self.results)} passed, {len(failed)} failed, {skipped} skipped;"
            f" lines without a pass: {', '.join(missing) or 'none'}"
        )
        raise typer.Exit(1)


def logic_checks() -> dict[str, bool]:
    try:
        out = swift.build(swift.CHECKS, "debug")
    except swift.BuildError:
        return {}
    lines = subprocess.run([str(out / "DetectorChecks")], capture_output=True, text=True, check=False).stdout
    return {line[5:]: line.startswith("PASS") for line in lines.splitlines() if line[5:].startswith("FR-1: ")}


def preference(key: str) -> bool | None:
    out = subprocess.run(["defaults", "read", str(PREFERENCES), key], capture_output=True, text=True, check=False)
    return None if out.returncode else out.stdout.strip() == "1"


def check_defaults(run: Run, app: App, probe: str) -> None:
    wrong: list[str] = []
    changed: list[str] = []
    for lane in LANES.values():
        record, video = preference(f"lane.{lane.id}.record"), preference(f"lane.{lane.id}.video")
        changed += [
            f"lane.{lane.id}.{name}" for name, value in (("record", record), ("video", video)) if value is not None
        ]
        want_record = lane.default_record if record is None else record
        want_video = lane.default_video if video is None else video
        if f"lane   {lane.app} record={str(want_record).lower()} video={str(want_video).lower()}" not in probe:
            wrong.append(lane.key)
    note = f" (changed by you: {', '.join(changed)})" if changed else ""
    run.passfail(not wrong, "defaults", f"--probe lanes match defaults{note}" + (f"; wrong: {wrong}" if wrong else ""))


def check_whatsapp(run: Run, app: App) -> None:
    before = set(app.meetings())
    input("Place a WhatsApp video call in the WhatsApp app now (Enter, then call; talk ~20 s, hang up)… ")
    found = wait_for(lambda: app.new_meetings(before, " WhatsApp"), 180)
    folder = found[-1] if found else None
    run.passfail(bool(folder), "detect", folder or "no WhatsApp meeting within 3 min", "live call")
    if folder and app.wait_finished(folder, 600):
        ok, evidence = app.inspect(folder).filmed(5, 1.5)
        run.passfail(ok, "film", evidence, "WhatsApp windows")
        run.passfail(ok, "merge", evidence, "WhatsApp")
    before = set(app.meetings())
    input("Now record a ~10 s voice note in a WhatsApp chat (send or discard it), then press Enter… ")
    time.sleep(5)
    stray = app.new_meetings(before, " WhatsApp")
    run.passfail(not stray, "detect", f"recorded {stray}" if stray else "no meeting made", "voice note ignored")


def check_meet(run: Run, app: App) -> None:
    was = {setting: app.switch("meet", setting, "on") for setting in ("record", "video")}
    try:
        before = set(app.meetings())
        input("Open a Meet room in Chrome (pre-join is enough), stay ~20 s, then leave. Enter, then join… ")
        found = wait_for(lambda: app.new_meetings(before, " Google Meet"), 180)
        if found and app.wait_finished(found[-1], 600):
            ok, evidence = app.inspect(found[-1]).filmed(5, 1.5)
            run.passfail(ok, "switches", f"Meet with Record Calls and Video on: {evidence}", "live switch")
        else:
            run.report("FAIL", "switches", "no Meet meeting finished within the wait", "live switch")
    finally:
        for setting, value in was.items():
            app.switch("meet", setting, value)


@cli.command(help="Check each FR-1 acceptance line in PRODUCT.md on the installed app.")
def main(
    whatsapp: Annotated[bool, typer.Option(help="Place a WhatsApp call and record a voice note when asked.")] = False,
    meet: Annotated[bool, typer.Option(help="Join a Meet call with Record Video on when asked.")] = False,
    window_ok: Annotated[bool, typer.Option(help="You looked: lanes grouped, Play Video and Show Files.")] = False,
    app: Annotated[Path, typer.Option()] = Path(FIXTURE["app"]),
) -> None:
    run = Run()
    driver = App(app)
    logic = logic_checks()
    for key, names in LOGIC.items():
        ok = all(logic.get(f"FR-1: {name}") for name in names)
        run.passfail(ok, key, f"DetectorChecks: {'; '.join(names)}", "logic")
    shown = driver.version()
    if version() not in shown:
        run.report("FAIL", "film", f"installed app is '{shown}', not {version()}: run ./build.sh install", "app")
        run.finish()
    probe = driver.probe()
    check_defaults(run, driver, probe)
    if "call   none" not in probe:
        run.report("FAIL", "film", "a call is active; not recording over it")
        run.finish()
    driver.call("--listen-for", "15", "--video")
    ok, evidence = driver.inspect().filmed(10, 1.5)
    run.passfail(ok, "film", f"--listen-for 15 --video: {evidence}", "Start Listening, whole screen")
    run.passfail(ok, "merge", evidence, "Start Listening")
    crash = subprocess.Popen(
        [str(driver.binary), "--listen-for", "40", "--video"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    time.sleep(25)
    crash.send_signal(signal.SIGKILL)
    crash.wait()
    driver.call("--recover")
    ok, evidence = driver.inspect().filmed(10, 10.5)
    run.passfail(ok, "crash", f"killed -9 at 25 s, then --recover: {evidence}")
    if whatsapp:
        check_whatsapp(run, driver)
    else:
        run.report("SKIP", "detect", "run with --whatsapp at the Mac", "live call")
    if meet:
        check_meet(run, driver)
    else:
        run.report("SKIP", "switches", "run with --meet at the Mac", "live switch")
    if window_ok:
        run.report("PASS", "window", "confirmed by you at the Mac (--window-ok)")
    else:
        run.report(
            "SKIP", "window", "look: Show Transcripts groups by lane; a filmed meeting has Play Video and Show Files"
        )
    run.finish()


if __name__ == "__main__":
    cli()
