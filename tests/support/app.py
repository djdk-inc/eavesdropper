import json
import re
import subprocess
import time
import tomllib
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Any, cast

ROOT = Path(__file__).resolve().parent.parent.parent
FIXTURE: dict[str, Any] = tomllib.loads((ROOT / "tests/fixtures/e2e.toml").read_text(encoding="utf-8"))
THRESHOLDS: dict[str, float] = FIXTURE["thresholds"]


@dataclass(frozen=True)
class Lane:
    key: str
    app: str
    drive: str
    id: str
    ask: str
    tested_at_defaults: bool
    default_record: bool
    default_video: bool


LANES: dict[str, Lane] = {key: Lane(key=key, **spec) for key, spec in FIXTURE["lanes"].items()}


def words(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def moment(stamp: str) -> datetime:
    return datetime.fromisoformat(stamp.replace("Z", "+00:00"))


def wait_for[T](find: Callable[[], T | None], seconds: float, every: float = 1.0) -> T | None:
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        found = find()
        if found:
            return found
        time.sleep(every)
    return None


@dataclass(frozen=True)
class Report:
    raw: dict[str, Any]

    def number(self, key: str, default: float = 0.0) -> float:
        value = self.raw.get(key, default)
        return float(value) if isinstance(value, int | float) else default

    def text(self, key: str) -> str:
        return str(self.raw.get(key) or "")

    def names(self, key: str) -> list[str]:
        value = self.raw.get(key)
        return [str(item) for item in cast(list[Any], value)] if isinstance(value, list) else []

    @property
    def meeting(self) -> dict[str, Any]:
        value = self.raw.get("meeting")
        return cast(dict[str, Any], value) if isinstance(value, dict) else {}

    @property
    def length(self) -> float:
        started, ended = self.meeting.get("startedAt"), self.meeting.get("endedAt")
        return (moment(ended) - moment(started)).total_seconds() if started and ended else 0.0

    @property
    def transcript(self) -> list[dict[str, Any]]:
        value = self.meeting.get("transcript")
        return cast(list[dict[str, Any]], value) if isinstance(value, list) else []

    @property
    def notes(self) -> str:
        summary = self.meeting.get("summary")
        return str(cast(dict[str, Any], summary).get("text", "")) if isinstance(summary, dict) else ""

    def filmed(self, min_seconds: float, tolerance: float) -> tuple[bool, str]:
        sound = max(self.number("mic_s"), self.number("call_s"))
        video = self.number("video_s")
        ok = (
            self.text("video_file") == "video.mov"
            and self.number("video_tracks") == 1
            and self.number("audio_tracks") == 2
            and video >= min_seconds
            and abs(video - sound) < tolerance
        )
        evidence = (
            f"{self.text('video_file') or 'no video'} {video:.1f} s, {self.number('video_tracks'):.0f} picture"
            f" + {self.number('audio_tracks'):.0f} sound tracks, sides {sound:.1f} s"
        )
        return ok, evidence


class App:
    def __init__(self, bundle: Path) -> None:
        self.binary = bundle / "Contents/MacOS/Eavesdropper"

    def call(self, *args: str, timeout: float = 600) -> subprocess.CompletedProcess[str]:
        return subprocess.run([str(self.binary), *args], capture_output=True, text=True, timeout=timeout, check=False)

    def run(self, *args: str, timeout: float = 600) -> str:
        return self.call(*args, timeout=timeout).stdout

    def version(self) -> str:
        return self.run("--version").strip()

    def meetings(self) -> dict[str, str]:
        rows = (line.split("\t", 1) for line in self.run("--meetings").splitlines() if "\t" in line)
        return {meeting: status for meeting, status in rows}

    def new_meetings(self, before: set[str], app: str) -> list[str]:
        return sorted(meeting for meeting in set(self.meetings()) - before if meeting.endswith(app))

    def inspect(self, meeting: str = "newest") -> Report:
        lines = self.run("--inspect", meeting).strip().splitlines()
        try:
            return Report(json.loads(lines[-1]) if lines else {})
        except json.JSONDecodeError:
            return Report({})

    def probe(self) -> str:
        return self.run("--probe")

    def lane(self, app: str) -> tuple[bool, bool]:
        found = re.search(rf"lane   {re.escape(app)} record=(\w+) video=(\w+)", self.probe())
        return (found.group(1) == "true", found.group(2) == "true") if found else (False, False)

    def switch(self, lane_id: str, setting: str, value: str) -> str:
        return self.run("--lane", lane_id, setting, value).split(" was ")[1].split(",")[0]

    def active_call(self) -> str | None:
        found = re.search(r"^call   (.+)$", self.probe(), re.MULTILINE)
        return None if not found or found.group(1) == "none" else found.group(1)

    def wait_finished(self, meeting: str, seconds: float) -> bool:
        return bool(wait_for(lambda: self.meetings().get(meeting) in ("done", "failed"), seconds, every=2))


@dataclass
class Checks:
    label: str
    results: list[dict[str, Any]]

    def check(self, ok: bool, name: str, evidence: str) -> bool:
        self.results.append({"ok": ok, "name": name, "evidence": evidence})
        print(f"  {'PASS' if ok else 'FAIL'} {self.label}{name}  ({evidence})", flush=True)
        return ok

    @property
    def passed(self) -> bool:
        return bool(self.results) and all(result["ok"] for result in self.results)

    @property
    def count(self) -> int:
        return sum(bool(result["ok"]) for result in self.results)
