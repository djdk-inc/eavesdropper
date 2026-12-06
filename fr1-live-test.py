#!/usr/bin/env python3
"""FR-1 live checks on the installed app: one named check per acceptance line in PRODUCT.md.

  ./fr1-live-test.py [--whatsapp] [--meet] [--window-ok] [--app PATH]

Prints one line per check, `PASS|FAIL|SKIP FR-1: <line>  (<evidence>)`, then a last line
`FR-1 LIVE: PASS n/n` (every check ran and passed) or `FR-1 LIVE: FAIL ...`, and writes every
result to fr1-live-result.json. A SKIP never counts as a pass.

With no flags nobody needs to be at the Mac: logic checks, the app's version, lane defaults, a filmed
Start Listening merged into video.mov, and a forced quit mid-recording that recovery still merges.
--whatsapp asks you to place a WhatsApp video call on this Mac and record a voice note; --meet turns
Meet's Record Video on for one Meet call (pre-join counts) and restores it after.
"""
import argparse
import json
import os
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
# Meetings are read through the app (--meetings, --inspect), never from its container: macOS guards that as
# Eavesdropper's data and would ask whoever runs this script (Terminal, Claude) for access. The app's own
# command-line modes re-launch themselves on Eavesdropper's permissions, so every prompt names Eavesdropper.
PREFS = os.path.expanduser("~/Library/Containers/com.djdk.eavesdropper/Data/Library/Preferences/com.djdk.eavesdropper")

LINES = {
    "detect": "A WhatsApp call in the Mac app (mic and speakers in use at once) is detected and recorded like a Zoom or Meet call; a voice note, which uses only one of them, is not.",
    "switches": "Each lane (Zoom, Google Meet, WhatsApp, Start Listening) has its own switches in the menu bar menu: Record Calls and Record Video. Turning a lane's Record Calls off stops its calls being recorded.",
    "defaults": "Defaults: Zoom and Meet are off (not recorded until their Record Calls is switched on; interviews happen there and recording one by default could pass for cheating), and record sound only once on; WhatsApp records sound and video (video on); Start Listening records sound only.",
    "film": "With video on, the call app's windows (the browser's for Meet or browser Zoom; the whole screen for Start Listening, minus Eavesdropper) are filmed with ScreenCaptureKit while the call lasts.",
    "merge": "After the call the meeting folder holds `video.mov`: the picture with both sides of the sound (your mic and the call), lined up; plus `mic.m4a` and `call.m4a` as before.",
    "crash": "A crash or forced quit mid-call keeps the video up to the last 10 s fragment, and the next launch still merges it.",
    "window": "The Transcripts window lists meetings grouped by lane, and a meeting with video has Play Video and Show Files buttons.",
    "title": "A WhatsApp call takes its title from a calendar invite only when the invite mentions WhatsApp; otherwise \"WhatsApp call – <time>\".",
}
DEFAULTS = {"zoom": (False, False), "meet": (False, False), "whatsapp": (True, True), "manual": (True, False)}
NAMES = {"zoom": "Zoom", "meet": "Google Meet", "whatsapp": "WhatsApp", "manual": "Manual recording"}

results = []


def report(status, key, evidence, part=""):
    name = f"FR-1: {LINES[key]}" + (f" [{part}]" if part else "")
    results.append({"status": status, "line": key, "part": part, "name": name, "evidence": evidence})
    print(f"{status} {name}  ({evidence})")


def run(*cmd, timeout=600):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def pref(key):
    out = run("defaults", "read", PREFS, key)
    return None if out.returncode else out.stdout.strip() == "1"


def inspect(binary, which="newest"):
    out = run(binary, "--inspect", which)
    try:
        return json.loads(out.stdout.strip().splitlines()[-1])
    except (IndexError, json.JSONDecodeError):
        return {}


def video_ok(info, min_seconds, tolerance=1.5):
    sound = max(info.get("mic_s", 0), info.get("call_s", 0))
    ok = (info.get("video_file") == "video.mov" and info.get("video_tracks") == 1 and info.get("audio_tracks") == 2
          and info.get("video_s", 0) >= min_seconds and abs(info.get("video_s", 0) - sound) < tolerance)
    return ok, f"{info.get('video_file')} {info.get('video_s', 0):.1f}s video, {info.get('video_tracks')} picture + {info.get('audio_tracks')} sound tracks, sides {sound:.1f}s"


def folders(binary):
    out = run(binary, "--meetings")
    if out.returncode:
        sys.exit(f"--meetings failed: {out.stderr[-400:]}")
    return {line.split("\t")[0] for line in out.stdout.splitlines() if line}


def wait_for_call(binary, suffix, before, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        new = sorted(d for d in folders(binary) - before if d.endswith(suffix))
        if new:
            return new[-1]
        time.sleep(1)
    return None


def wait_done(binary, folder, seconds=600):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if inspect(binary, folder).get("status") in ("done", "failed"):
            return True
        time.sleep(2)
    return False


def logic_checks():
    build = subprocess.run(["swift", "build", "--build-system", "native", "--scratch-path", ".build", "--product", "DetectorChecks",
                            "--disable-sandbox"], cwd=HERE, capture_output=True, text=True)
    if build.returncode:
        report("FAIL", "title", "DetectorChecks did not build", "logic")
        return {}
    out = run(os.path.join(HERE, ".build/debug/DetectorChecks")).stdout.splitlines()
    return {line[5:]: line.startswith("PASS") for line in out if line[5:].startswith("FR-1: ")}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--app", default="/Applications/Eavesdropper.app")
    p.add_argument("--whatsapp", action="store_true", help="place a WhatsApp call and record a voice note when asked")
    p.add_argument("--meet", action="store_true", help="join a Meet call with Record Video on when asked")
    p.add_argument("--window-ok", action="store_true", help="you looked: Transcripts groups by lane, a filmed meeting has Play Video and Show Files")
    a = p.parse_args()
    sys.stdout.reconfigure(line_buffering=True)
    binary = os.path.join(a.app, "Contents/MacOS/Eavesdropper")
    version = open(os.path.join(HERE, "VERSION")).read().strip()

    logic = logic_checks()
    for key, names in {"title": ["WhatsApp call during an unrelated meeting: no invite", "WhatsApp invite matched", "WhatsApp timestamp title"],
                       "switches": ["Meet lane off: Meet call ignored", "WhatsApp lane off: call ignored", "Zoom lane off: WhatsApp still recorded"],
                       "detect": ["WhatsApp call (mic and speakers)", "WhatsApp voice note being recorded is not a call"]}.items():
        passed = all(logic.get(f"FR-1: {n}") for n in names)
        report("PASS" if passed else "FAIL", key, f"DetectorChecks: {'; '.join(names)}", "logic")

    shown = run(binary, "--version").stdout.strip()
    if version not in shown:
        report("FAIL", "film", f"installed app is '{shown}', not {version}: run ./build.sh install", "app")
        return finish()
    probe = run(binary, "--probe").stdout
    wrong = []
    for lane, (record, video) in DEFAULTS.items():
        record = pref(f"lane.{lane}.record") if pref(f"lane.{lane}.record") is not None else record
        video = pref(f"lane.{lane}.video") if pref(f"lane.{lane}.video") is not None else video
        if f"lane   {NAMES[lane]} record={str(record).lower()} video={str(video).lower()}" not in probe:
            wrong.append(lane)
    changed = [k for k in (f"lane.{l}.{s}" for l in DEFAULTS for s in ("record", "video")) if pref(k) is not None]
    report("PASS" if not wrong else "FAIL", "defaults", f"--probe lanes match defaults{' (changed by you: ' + ', '.join(changed) + ')' if changed else ''}"
           + (f"; wrong: {', '.join(wrong)}" if wrong else ""))
    if "call   none" not in probe:
        report("FAIL", "film", "a call is active; not recording over it")
        return finish()

    listen = run(binary, "--listen-for", "15", "--video")
    ok, evidence = video_ok(inspect(binary), 10)
    report("PASS" if ok else "FAIL", "film", f"--listen-for 15 --video: {evidence}", "Start Listening, whole screen")
    report("PASS" if ok else "FAIL", "merge", evidence, "Start Listening")
    if listen.returncode:
        print(listen.stdout[-400:], listen.stderr[-400:])

    crash = subprocess.Popen([binary, "--listen-for", "40", "--video"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(25)
    crash.send_signal(signal.SIGKILL)
    crash.wait()
    run(binary, "--recover")
    ok, evidence = video_ok(inspect(binary), 10, tolerance=10.5)
    report("PASS" if ok else "FAIL", "crash", f"killed -9 at 25 s, then --recover: {evidence}")

    if a.whatsapp:
        before = folders(binary)
        input("Place a WhatsApp video call in the WhatsApp app on this Mac now (press Enter, then call; talk ~20 s, then hang up)… ")
        folder = wait_for_call(binary, " WhatsApp", before, 180)
        report("PASS" if folder else "FAIL", "detect", folder or "no WhatsApp meeting within 3 min", "live call")
        if folder and wait_done(binary, folder):
            ok, evidence = video_ok(inspect(binary, folder), 5)
            report("PASS" if ok else "FAIL", "film", evidence, "WhatsApp windows")
            report("PASS" if ok else "FAIL", "merge", evidence, "WhatsApp")
        before = folders(binary)
        input("Now record a ~10 s voice note in a WhatsApp chat (send or discard it), then press Enter… ")
        time.sleep(5)
        stray = [d for d in folders(binary) - before if d.endswith(" WhatsApp")]
        report("PASS" if not stray else "FAIL", "detect", "no meeting made" if not stray else f"recorded {stray}", "voice note ignored")
    else:
        report("SKIP", "detect", "run with --whatsapp at the Mac", "live call")

    if a.meet:
        was = {s: run(binary, "--lane", "meet", s, "on").stdout.split(" was ")[1].split(",")[0] for s in ("record", "video")}
        try:
            before = folders(binary)
            input("Open a Meet room in Chrome (pre-join is enough), stay ~20 s, then leave. Press Enter, then join… ")
            folder = wait_for_call(binary, " Google Meet", before, 180)
            if folder and wait_done(binary, folder):
                ok, evidence = video_ok(inspect(binary, folder), 5)
                report("PASS" if ok else "FAIL", "switches", f"Meet with Record Calls and Record Video switched on: {evidence}", "live switch")
            else:
                report("FAIL", "switches", "no Meet meeting finished within the wait", "live switch")
        finally:
            for setting, value in was.items():
                run(binary, "--lane", "meet", setting, value)
    else:
        report("SKIP", "switches", "run with --meet at the Mac", "live switch")

    if a.window_ok:
        report("PASS", "window", "confirmed by you at the Mac (--window-ok)")
    else:
        report("SKIP", "window", "look: menu bar spy → Show Transcripts: sections per lane; a filmed meeting shows Play Video and Show Files; then pass --window-ok")
    return finish()


def finish():
    passed = sum(r["status"] == "PASS" for r in results)
    failed = [r["name"] for r in results if r["status"] == "FAIL"]
    skipped = sum(r["status"] == "SKIP" for r in results)
    covered = {r["line"] for r in results if r["status"] == "PASS"}
    missing = [k for k in LINES if k not in covered]
    with open(os.path.join(HERE, "fr1-live-result.json"), "w") as f:
        json.dump({"results": results, "lines_without_a_pass": missing}, f, indent=2)
    if not failed and not skipped and not missing:
        print(f"FR-1 LIVE: PASS {passed}/{len(results)}")
        sys.exit(0)
    print(f"FR-1 LIVE: FAIL {passed}/{len(results)} passed, {len(failed)} failed, {skipped} skipped; lines without a pass: {', '.join(missing) or 'none'}")
    sys.exit(1)


if __name__ == "__main__":
    main()
