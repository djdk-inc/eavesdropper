import json
import subprocess
import sys
import tempfile
import time
import wave
from datetime import UTC, datetime
from pathlib import Path
from typing import Annotated, Any

import typer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from tests.support.app import FIXTURE, LANES, ROOT, THRESHOLDS, App, Checks, Lane, Report, wait_for, words

SCRIPT: str = FIXTURE["script"]
FACTS: list[str] = FIXTURE["facts"]
DRIVE_FILES: list[str] = FIXTURE["drive_files"]
TOLERANCE = THRESHOLDS["length_tolerance_seconds"]

cli = typer.Typer(add_completion=False)


def guest_speech(folder: Path) -> Path:
    wav = folder / "speech.wav"
    subprocess.run(["say", "-r", "170", "-o", str(wav), "--data-format=LEI16@48000", SCRIPT], check=True)
    with wave.open(str(wav)) as source:
        params, frames = source.getparams(), source.readframes(source.getnframes())
    with wave.open(str(wav), "wb") as plain:
        plain.setparams(params)
        plain.writeframes(frames)
    return wav


def speak(lane: Lane, checks: Checks, link: str | None) -> None:
    if lane.key != "whatsapp" or not link:
        subprocess.run(["say", "-r", "170", SCRIPT], check=False)
        return
    with tempfile.TemporaryDirectory() as folder:
        wav = guest_speech(Path(folder))
        print("  → a web guest is asking to join: Approve it in WhatsApp")
        guest = subprocess.run(
            ["bun", str(ROOT / "tests/support/whatsapp_guest.ts"), link, str(wav), "--seconds", "25"],
            capture_output=True,
            text=True,
            timeout=400,
            check=False,
        )
    joined = guest.returncode == 0 and "admitted" in guest.stdout
    evidence = "admitted" if joined else (guest.stdout + guest.stderr)[-300:]
    checks.check(joined, "a guest joined the call from the web and spoke (host approved it)", evidence)


def check_sides(report: Report, checks: Checks, what: str) -> None:
    for side in ("mic", "call", "audio"):
        seconds = report.number(f"{side}_s")
        ok = abs(seconds - report.length) < TOLERANCE
        checks.check(ok, f"{side} audio runs the whole {what}", f"{seconds:.1f} s of {report.length:.1f} s")
    mic_db = report.number("mic_db", -999)
    checks.check(mic_db > THRESHOLDS["min_mic_db"], "your mic was live (not silence)", f"mic {mic_db:.0f} dB RMS")


def check_video(report: Report, checks: Checks, filmed: bool) -> bool:
    has_video = report.text("video_file") == "video.mov"
    if filmed:
        ok, evidence = report.filmed(0, TOLERANCE)
        checks.check(ok, "filmed: video.mov with picture and both sides", evidence)
    else:
        checks.check(not has_video, "not filmed (Record Video off)", report.text("video_file") or "no video")
    return has_video


def check_drive(report: Report, checks: Checks, folder: str, video: bool) -> None:
    drive = str(report.meeting.get("drivePath") or "")
    missing = [
        name for name in [*DRIVE_FILES, *(["video.mov"] if video else [])] if name not in report.names("drive_files")
    ]
    ok = f"/My Drive/Eavesdropper/{folder}" in drive and not missing
    evidence = drive.split("/My Drive/")[-1] + (f"; missing {missing}" if missing else "")
    checks.check(ok, f"copied to My Drive/Eavesdropper/{folder.split('/')[0]}/", evidence)


def run_lane(app: App, lane: Lane, wait: int, link: str | None) -> tuple[Checks, dict[str, Any]]:
    checks = Checks(f"{lane.key}: ", [])
    print(f"lane {lane.key}", flush=True)
    if active := app.active_call():
        checks.check(False, "no call already in progress", active)
        return checks, {}
    before = set(app.meetings())
    restore: dict[str, str] = {}
    try:
        if lane.tested_at_defaults:
            restore = {setting: app.switch(lane.id, setting, "default") for setting in ("record", "video")}
            record, video = app.lane(lane.app)
            checks.check((record, video) == (True, False), "recorded by default, sound only", f"{record=} {video=}")
        filmed = app.lane(lane.app)[1]
        if lane.key == "listen":
            app.run("--control", "start")
        else:
            print(f"  → {lane.ask} now; waiting up to {wait} s for Eavesdropper to notice…", flush=True)
        started = wait_for(lambda: app.new_meetings(before, lane.app), 15 if lane.key == "listen" else wait)
        if not checks.check(bool(started), "the app noticed the call and started recording", str(started)):
            return checks, {}
        meeting = (started or [""])[-1]
        time.sleep(2)
        speak(lane, checks, link)
        time.sleep(2)
        if lane.key == "listen":
            app.run("--control", "stop")
        else:
            print("  → hang up / close the tab now; waiting for the app to finish…", flush=True)
        app.wait_finished(meeting, wait + 600)
        report = wait_for(lambda: (r := app.inspect(meeting)).meeting.get("drivePath") and r, 180, 3)
        report = report or app.inspect(meeting)
        error = report.meeting.get("error") or ""
        checks.check(report.text("status") == "done", "transcribed", f"status {report.text('status')} {error}".strip())
        check_sides(report, checks, "meeting")
        said = words(SCRIPT)
        heard = set(words(" ".join(str(line.get("text", "")) for line in report.transcript)))
        recall = sum(word in heard for word in said) / len(said)
        checks.check(recall >= THRESHOLDS["min_recall"], "transcript has what was said", f"{recall:.0%} of words")
        facts = [fact for fact in FACTS if fact in report.notes.lower()]
        enough = len(facts) >= THRESHOLDS["min_facts"]
        checks.check(enough, "summary written automatically, keeping the facts", f"{len(report.notes)} chars; {facts}")
        video = check_video(report, checks, filmed)
        check_drive(report, checks, f"{lane.drive}/{meeting}", video)
        scores = {"meeting": meeting, "seconds": round(report.length, 1), "recall": round(recall, 3)}
        return checks, {**scores, "facts": len(facts), "video": video}
    finally:
        for setting, value in restore.items():
            app.switch(lane.id, setting, value)


def judge_real_call(app: App, wanted: str) -> tuple[str, Checks, dict[str, Any]]:
    checks = Checks("", [])
    report = app.inspect(wanted)
    if not report.meeting:
        checks.check(False, "meeting found", f"no meeting {wanted}")
        return wanted, checks, {}
    print(f"meeting {report.meeting['id']}", flush=True)
    error = report.meeting.get("error") or ""
    checks.check(report.text("status") == "done", "transcribed", f"status {report.text('status')} {error}".strip())
    check_sides(report, checks, "call")
    call_db = report.number("call_db", -999)
    checks.check(call_db > THRESHOLDS["min_call_db"], "the other side was heard", f"{call_db:.0f} dB RMS")
    yours = sum(line.get("speaker") == "You" for line in report.transcript)
    theirs = len(report.transcript) - yours
    checks.check(yours > 0, "your voice is in the transcript", f"{yours} lines")
    checks.check(theirs > 0, "their voice is in the transcript", f"{theirs} lines")
    enough = len(report.notes) > THRESHOLDS["min_notes_characters"]
    checks.check(enough, "notes written automatically", f"{len(report.notes)} chars")
    app_name = str(report.meeting.get("app"))
    video = check_video(report, checks, app.lane(app_name)[1])
    lane = next((lane for lane in LANES.values() if lane.app == app_name), None)
    check_drive(report, checks, lane.drive if lane else "", video)
    scores = {"meeting": report.meeting["id"], "seconds": round(report.length, 1), "your_lines": yours}
    return f"{lane.key if lane else app_name} (real call)", checks, {**scores, "their_lines": theirs, "video": video}


def record_score(version: str, lane: str, checks: Checks, scores: dict[str, Any]) -> None:
    row = {
        "at": datetime.now(UTC).isoformat(timespec="seconds"),
        "version": version,
        "lane": lane,
        "pass": checks.passed,
        "checks": checks.count,
        "of": len(checks.results),
        **scores,
    }
    with (ROOT / FIXTURE["scores"]).open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(row) + "\n")


@cli.command(help="Drive the installed app through real calls, one lane at a time, and score each run.")
def main(
    lane: Annotated[list[str] | None, typer.Option(help=f"Lane to test: {', '.join(LANES)}.")] = None,
    check: Annotated[str | None, typer.Option(help="Judge a real call that already happened (id or newest).")] = None,
    app: Annotated[Path, typer.Option()] = Path(FIXTURE["app"]),
    wait: Annotated[int, typer.Option(help="Seconds to wait for a call to start.")] = 180,
    whatsapp_link: Annotated[
        str | None, typer.Option(help="A call link joined in WhatsApp: a web guest speaks.")
    ] = None,
) -> None:
    driver = App(app)
    version = driver.version()
    print(version, flush=True)
    if check:
        label, checks, scores = judge_real_call(driver, check)
        record_score(version, label, checks, scores)
        print(f"E2E: {'PASS' if checks.passed else 'FAIL'} {label}")
        raise typer.Exit(0 if checks.passed else 1)
    lanes = lane or []
    unknown = [name for name in lanes if name not in LANES]
    if not lanes or unknown:
        raise typer.BadParameter(f"give --lane ({', '.join(LANES)}) or --check; unknown: {unknown}")
    failed: list[str] = []
    for name in lanes:
        checks, scores = run_lane(driver, LANES[name], wait, whatsapp_link)
        record_score(version, name, checks, scores)
        if not checks.passed:
            failed.append(name)
    summary = f" (failed: {', '.join(failed)})" if failed else ""
    print(f"E2E: {'FAIL' if failed else 'PASS'} {len(lanes) - len(failed)}/{len(lanes)} lanes{summary}")
    raise typer.Exit(1 if failed else 0)


if __name__ == "__main__":
    cli()
