#!/usr/bin/env python3
"""End-to-end test of the installed app, one lane at a time, on real calls.

  ./e2e.py --lane listen|zoom|meet|whatsapp [--lane ...] [--app PATH] [--wait SECONDS]
  ./e2e.py --check <meeting id prefix | newest>

--check judges a real call that already happened (a 1:1 WhatsApp call with family, say): both sides recorded
the whole call and were heard, both voices are in the transcript, notes, video (if the lane films) and the Drive
copy are there. It prints lengths, loudness and line counts only, never what was said.

For each lane the running app must do everything by itself: notice the call, record both sides (and film it
when the lane's Record Video is on), transcribe, summarize, mix the full audio, write notes.md, and copy the
meeting to My Drive/Eavesdropper/<lane>/. The script only makes the call happen and listens:

  listen    fully automatic: Start Listening through --control, like the menu item.
  zoom      start any Zoom call in the Zoom app (a meeting of your own is enough).
  meet      open a Meet room in Chrome (meet.google.com/new; the pre-join screen is enough).

Zoom and Meet are off by default, so for them the script first checks the live call is NOT recorded, then
switches the lane's Record Calls on (as the menu does, via --lane), checks it is, and puts the switch back.
  whatsapp  place a WhatsApp call in the WhatsApp app. With --whatsapp-link (a call link you joined in the app),
            the far side is automatic: a throwaway Chrome joins the link from the web and speaks the script
            (test/whatsapp_guest.mjs), since WhatsApp's echo cancellation removes the Mac's own playback.

Once the app has the call, the Mac says a short script out loud (the mic hears it); then hang up or close the
tab. Every check reads the app's own report (--meetings, --inspect), never its container or the Drive folder,
so the only permissions involved are Eavesdropper's. Prints one PASS/FAIL line per check and appends the
scores to evals/e2e.jsonl. Exits 0 only if every lane passed.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import wave
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
LANES = {  # lane -> (CallApp raw value, Drive folder, what to do, lane id for --lane)
    "listen": ("Manual recording", "Start Listening", None, "manual"),
    "zoom": ("Zoom", "Zoom", "Start a Zoom call in the Zoom app", "zoom"),
    "meet": (
        "Google Meet",
        "Meet",
        "Open a Meet room in Chrome (meet.google.com/new; pre-join is enough)",
        "meet",
    ),
    "whatsapp": (
        "WhatsApp",
        "WhatsApp",
        "Place a WhatsApp call in the WhatsApp app",
        "whatsapp",
    ),
}
OFF_BY_DEFAULT = {
    "zoom",
    "meet",
}  # interviews happen there: never recorded until switched on
SCRIPT = (
    "Hello everyone, this is the Eavesdropper end to end test. "
    "We decided to launch the garden project on March third. "
    "Priya will send the budget spreadsheet to Marcus by Friday. "
    "The open question is whether the warehouse lease renews in April."
)
FACTS = ["march", "budget", "priya", "marcus", "warehouse"]  # what good notes keep
GUEST = {}
DRIVE_FILES = ["notes.md", "audio.m4a", "mic.m4a", "call.m4a", "meeting.json"]


def words(text):
    return re.findall(r"[a-z0-9']+", text.lower())


class App:
    def __init__(self, path):
        self.binary = os.path.join(path, "Contents/MacOS/Eavesdropper")

    def run(self, *args, timeout=600):
        return subprocess.run(
            [self.binary, *args], capture_output=True, text=True, timeout=timeout
        ).stdout

    def meetings(self):
        return dict(
            line.split("\t", 1)
            for line in self.run("--meetings").splitlines()
            if "\t" in line
        )

    def inspect(self, meeting_id):
        out = self.run("--inspect", meeting_id).strip().splitlines()
        return json.loads(out[-1]) if out else {}

    def lane(self, app_name):
        """(record, video) as the app sees them now."""
        m = re.search(
            rf"lane   {re.escape(app_name)} record=(\w+) video=(\w+)",
            self.run("--probe"),
        )
        return (m.group(1) == "true", m.group(2) == "true") if m else (False, False)

    def switch(self, lane_id, setting, value):
        """Flips a lane switch as the menu does; returns what it was (on, off or default)."""
        return (
            self.run("--lane", lane_id, setting, value).split(" was ")[1].split(",")[0]
        )

    def call_present(self, lane):
        """The call app is in a call, whether or not its lane records it (from --probe's raw lines)."""
        probe = self.run("--probe")
        if lane == "zoom":
            return re.search(
                r"^audio .* us\.zoom\S* input=true|^audio .* us\.zoom\S* .*output=true",
                probe,
                re.M,
            )
        if lane == "meet":
            return "tab    chrome meet.google.com/" in probe and re.search(
                r"^audio .* com\.google\.Chrome\S* input=true", probe, re.M
            )
        return None

    def active_call(self):
        m = re.search(r"^call   (.+)$", self.run("--probe"), re.M)
        return None if not m or m.group(1) == "none" else m.group(1)


def wait_for(predicate, seconds, every=1):
    deadline = time.time() + seconds
    while time.time() < deadline:
        found = predicate()
        if found:
            return found
        time.sleep(every)
    return None


def test_lane(app, lane, wait):
    app_name, drive_lane, ask, lane_id = LANES[lane]
    checks = []
    restore = {}
    try:
        return _test_lane(
            app, lane, wait, app_name, drive_lane, ask, lane_id, checks, restore
        )
    finally:
        for (
            setting,
            value,
        ) in restore.items():  # put the user's switches back, whatever happened
            app.switch(lane_id, setting, value)


def _test_lane(app, lane, wait, app_name, drive_lane, ask, lane_id, checks, restore):
    def check(ok, name, evidence):
        checks.append({"ok": bool(ok), "name": name, "evidence": evidence})
        print(f"  {'PASS' if ok else 'FAIL'} {lane}: {name}  ({evidence})")

    print(f"lane {lane}")
    if app.active_call():
        check(False, "no call already in progress", app.active_call())
        return checks
    before = set(app.meetings())

    def new():
        return sorted(i for i in set(app.meetings()) - before if i.endswith(app_name))

    if lane in OFF_BY_DEFAULT:
        # Off by default: a real call is ignored until the lane is switched on.
        restore["record"] = app.switch(lane_id, "record", "default")
        print(
            f"  → {ask} now (keep it going until told to hang up); waiting up to {wait} s for it…"
        )
        present = wait_for(lambda: app.call_present(lane), wait)
        check(
            present,
            "the call is up",
            "seen in --probe" if present else "no call within the wait",
        )
        if not present:
            return checks
        time.sleep(10)
        check(
            not new() and app.lane(app_name)[0] is False,
            "off by default: the call is not recorded",
            f"10 s into the call, no {app_name} meeting"
            if not new()
            else f"recorded {new()}",
        )
        app.switch(lane_id, "record", "on")
        print(
            f"  → switched {app_name} Record Calls on (put back to '{restore['record']}' after)"
        )
    video = app.lane(app_name)[1]
    if lane == "listen":
        app.run("--control", "start")
    elif lane not in OFF_BY_DEFAULT:
        print(f"  → {ask} now; waiting up to {wait} s for Eavesdropper to notice…")
    started = wait_for(new, wait if lane != "listen" else 15)
    check(
        started,
        "the app noticed the call and started recording",
        started[-1] if started else "no new meeting",
    )
    if not started:
        return checks
    meeting_id = started[-1]
    time.sleep(2)
    if lane == "whatsapp" and GUEST.get("link"):
        with tempfile.TemporaryDirectory() as tmp:
            wav = os.path.join(tmp, "speech.wav")
            subprocess.run(
                ["say", "-r", "170", "-o", wav, "--data-format=LEI16@48000", SCRIPT],
                check=True,
            )
            with wave.open(
                wav
            ) as r:  # rewrite without say's JUNK chunk: a plain RIFF/fmt/data file for Chrome
                params, frames = r.getparams(), r.readframes(r.getnframes())
            with wave.open(wav, "wb") as w:
                w.setparams(params)
                w.writeframes(frames)
            print("  → a web guest is asking to join: Approve it in WhatsApp")
            guest = subprocess.run(
                [
                    "node",
                    os.path.join(HERE, "test/whatsapp_guest.mjs"),
                    GUEST["link"],
                    wav,
                    "--seconds",
                    "25",
                ],
                capture_output=True,
                text=True,
                timeout=400,
            )
            joined = guest.returncode == 0 and "admitted" in guest.stdout
            check(
                joined,
                "a guest joined the call from the web and spoke (host approved it)",
                "admitted" if joined else (guest.stdout + guest.stderr)[-300:],
            )
    else:
        subprocess.run(["say", "-r", "170", SCRIPT])
    time.sleep(2)
    if lane == "listen":
        app.run("--control", "stop")
    else:
        print("  → hang up / close the tab now; waiting for the app to finish…")
        if lane == "whatsapp" and GUEST.get("link"):
            print("  (the guest has left; end the call in WhatsApp)")
    done = wait_for(
        lambda: app.meetings().get(meeting_id) in ("done", "failed"),
        wait + 600,
        every=3,
    )
    # The meeting is "done" once transcribed; notes, mixed audio and the Drive copy follow right after.
    report = wait_for(
        lambda: (lambda r: r if r.get("meeting", {}).get("drivePath") else None)(
            app.inspect(meeting_id)
        ),
        180,
        every=3,
    ) or app.inspect(meeting_id)
    m = report.get("meeting", {})
    check(
        done and report.get("status") == "done",
        "transcribed",
        f"status {report.get('status')} {m.get('error') or ''}".strip(),
    )
    length = (
        (
            datetime.fromisoformat(m["endedAt"].replace("Z", "+00:00"))
            - datetime.fromisoformat(m["startedAt"].replace("Z", "+00:00"))
        ).total_seconds()
        if m.get("endedAt")
        else 0
    )
    for side in ("mic", "call", "audio"):
        seconds = report.get(f"{side}_s", 0)
        check(
            abs(seconds - length) < 2.5,
            f"{side} audio runs the whole meeting",
            f"{seconds:.1f} s of {length:.1f} s",
        )
    mic_db = report.get("mic_db", float("-inf"))
    check(mic_db > -75, "your mic was live (not silence)", f"mic {mic_db:.0f} dB RMS")
    said = words(SCRIPT)
    heard = set(words(" ".join(t["text"] for t in m.get("transcript", []))))
    recall = sum(w in heard for w in said) / len(said)
    check(
        recall >= 0.7,
        "transcript has what was said",
        f"{recall:.0%} of the script's words",
    )
    notes = (m.get("summary") or {}).get("text", "").lower()
    facts = [f for f in FACTS if f in notes]
    check(
        len(facts) >= 3,
        "summary written automatically, keeping the facts",
        f"{len(notes)} chars; facts {facts}",
    )
    has_video = report.get("video_file") == "video.mov"
    if video:
        ok = (
            has_video
            and report.get("video_tracks") == 1
            and report.get("audio_tracks") == 2
            and abs(report.get("video_s", 0) - length) < 2.5
        )
        check(
            ok,
            "filmed: video.mov with picture and both sides",
            f"{report.get('video_file')} {report.get('video_s', 0):.1f} s, {report.get('video_tracks')} picture + {report.get('audio_tracks')} sound",
        )
    else:
        check(
            not has_video,
            "not filmed (Record Video off)",
            report.get("video_file") or "no video",
        )
    drive = m.get("drivePath") or ""
    expected = DRIVE_FILES + (["video.mov"] if video else [])
    missing = [f for f in expected if f not in report.get("drive_files", [])]
    check(
        f"/My Drive/Eavesdropper/{drive_lane}/{meeting_id}" in drive and not missing,
        f"copied to My Drive/Eavesdropper/{drive_lane}/",
        drive.split("/My Drive/")[-1] + (f"; missing {missing}" if missing else ""),
    )
    return checks, {
        "meeting": meeting_id,
        "seconds": round(length, 1),
        "recall": round(recall, 3),
        "facts": len(facts),
        "video": has_video,
    }


def check_real(app, wanted):
    """Checks a finished real call; returns (lane label, checks, scores). Prints no transcript text."""
    checks = []

    def check(ok, name, evidence):
        checks.append({"ok": bool(ok), "name": name, "evidence": evidence})
        print(f"  {'PASS' if ok else 'FAIL'} {name}  ({evidence})")

    report = app.inspect(wanted)
    m = report.get("meeting", {})
    if not m:
        check(False, "meeting found", f"no meeting {wanted}")
        return wanted, checks, {}
    print(f"meeting {m['id']}")
    check(
        report.get("status") == "done",
        "transcribed",
        f"status {report.get('status')} {m.get('error') or ''}".strip(),
    )
    start, end = (
        datetime.fromisoformat(m[k].replace("Z", "+00:00")) if m.get(k) else None
        for k in ("startedAt", "endedAt")
    )
    length = (end - start).total_seconds() if start and end else 0
    for side in ("mic", "call", "audio"):
        seconds = report.get(f"{side}_s", 0)
        check(
            abs(seconds - length) < 2.5,
            f"{side} audio runs the whole call",
            f"{seconds:.1f} s of {length:.1f} s",
        )
    check(
        report.get("mic_db", -999) > -75,
        "your mic was live",
        f"{report.get('mic_db', -999):.0f} dB RMS",
    )
    check(
        report.get("call_db", -999) > -60,
        "the other side was heard",
        f"{report.get('call_db', -999):.0f} dB RMS",
    )
    lines = m.get("transcript", [])
    yours = sum(t.get("speaker") == "You" for t in lines)
    theirs = len(lines) - yours
    check(yours > 0, "your voice is in the transcript", f"{yours} lines")
    check(theirs > 0, "their voice is in the transcript", f"{theirs} lines")
    notes = (m.get("summary") or {}).get("text", "")
    check(len(notes) > 40, "notes written automatically", f"{len(notes)} chars")
    video = app.lane(m["app"])[1]
    has_video = report.get("video_file") == "video.mov"
    if video:
        ok = (
            has_video
            and report.get("video_tracks") == 1
            and report.get("audio_tracks") == 2
            and abs(report.get("video_s", 0) - length) < 2.5
        )
        check(
            ok,
            "filmed: video.mov with picture and both sides",
            f"{report.get('video_file')} {report.get('video_s', 0):.1f} s",
        )
    drive = m.get("drivePath") or ""
    expected = DRIVE_FILES + (["video.mov"] if has_video else [])
    missing = [f for f in expected if f not in report.get("drive_files", [])]
    check(
        "/My Drive/Eavesdropper/" in drive and not missing,
        "copied to My Drive/Eavesdropper/",
        drive.split("/My Drive/")[-1] + (f"; missing {missing}" if missing else ""),
    )
    lane = next((k for k, v in LANES.items() if v[0] == m["app"]), m["app"])
    return (
        f"{lane} (real call)",
        checks,
        {
            "meeting": m["id"],
            "seconds": round(length, 1),
            "your_lines": yours,
            "their_lines": theirs,
            "video": has_video,
        },
    )


def record_eval(version, lane, checks, scores):
    os.makedirs(os.path.join(HERE, "evals"), exist_ok=True)
    with open(os.path.join(HERE, "evals/e2e.jsonl"), "a") as f:
        f.write(
            json.dumps(
                {
                    "at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                    "version": version,
                    "lane": lane,
                    "pass": all(c["ok"] for c in checks),
                    "checks": sum(c["ok"] for c in checks),
                    "of": len(checks),
                    **scores,
                }
            )
            + "\n"
        )


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--lane", action="append", choices=list(LANES))
    p.add_argument(
        "--check",
        metavar="MEETING",
        help="judge a real call that already happened (id prefix or newest)",
    )
    p.add_argument("--app", default="/Applications/Eavesdropper.app")
    p.add_argument(
        "--wait", type=int, default=180, help="seconds to wait for a call to start"
    )
    p.add_argument(
        "--whatsapp-link",
        help="a WhatsApp call link joined in the app: a web guest joins and speaks",
    )
    a = p.parse_args()
    GUEST["link"] = a.whatsapp_link
    sys.stdout.reconfigure(line_buffering=True)
    app = App(a.app)
    version = app.run("--version").strip()
    print(version)
    if a.check:
        lane, checks, scores = check_real(app, a.check)
        record_eval(version, lane, checks, scores)
        ok = bool(checks) and all(c["ok"] for c in checks)
        print(f"E2E: {'PASS' if ok else 'FAIL'} {lane}")
        sys.exit(0 if ok else 1)
    if not a.lane:
        p.error("give --lane or --check")
    failed = []
    for lane in a.lane:
        result = test_lane(app, lane, a.wait)
        checks, scores = result if isinstance(result, tuple) else (result, {})
        failed += [] if all(c["ok"] for c in checks) else [lane]
        record_eval(version, lane, checks, scores)
    print(
        f"E2E: {'PASS' if not failed else 'FAIL'} {len(a.lane) - len(failed)}/{len(a.lane)} lanes"
        + (f" (failed: {', '.join(failed)})" if failed else "")
    )
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
