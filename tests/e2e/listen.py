import json
import random
import statistics
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path
from typing import Annotated, Any

import typer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from tests.support import speech
from tests.support.app import FIXTURE, ROOT, THRESHOLDS, App, Report, words

DIALOGUES: list[list[tuple[int, str]]] = json.loads((ROOT / "tests/fixtures/dialogues.json").read_text("utf-8"))

cli = typer.Typer(add_completion=False)


def generate(rng: random.Random, folder: Path) -> tuple[Path, list[str], int]:
    dialogue = rng.choice(DIALOGUES)
    roles = sorted({role for role, _ in dialogue})
    voices = dict(zip(roles, rng.sample(speech.voices(), len(roles)), strict=True))
    speeds = {role: rng.uniform(0.95, 1.1) for role in roles}
    turns: list[dict[str, Any]] = [
        {"voice": voices[role], "text": text, "speed": speeds[role], "pause": rng.uniform(0.2, 1.0)}
        for role, text in dialogue
    ]
    path = folder / "meeting.wav"
    speech.render(turns, path)
    print(f"  dialogue: {dialogue[0][1][:50]}… voices: {', '.join(voices[role] for role in roles)}", flush=True)
    return path, [text for _, text in dialogue], len(roles)


def record(app: App, audio: Path, gap: float) -> str:
    if app.active_call():
        raise SystemExit(f"a call is active; not recording over it: {app.active_call()}")
    before = set(app.meetings())
    app.run("--control", "start")
    time.sleep(2)
    new = app.new_meetings(before, "Manual recording")
    if len(new) != 1:
        raise SystemExit(f"Start Listening made no recording (new: {new})")
    time.sleep(3)
    subprocess.run(["afplay", str(audio)], check=True)
    time.sleep(gap)
    subprocess.run(["afplay", str(audio)], check=True)
    time.sleep(2)
    app.run("--control", "stop")
    if not app.wait_finished(new[0], 180):
        raise SystemExit(f"{new[0]}: still not transcribed after 3 minutes")
    return new[0]


def echo_offsets(lines: list[dict[str, Any]], call: list[dict[str, Any]]) -> list[float]:
    window = THRESHOLDS["listen_echo_window_seconds"]
    offsets: list[float] = []
    for you in (line for line in lines if line["speaker"] == "You"):
        near = [
            float(line["start"]) - float(you["start"])
            for line in call
            if words(line["text"]) == words(you["text"]) and abs(float(line["start"]) - float(you["start"])) < window
        ]
        if near:
            offsets.append(-min(near, key=abs))
    return offsets


def problems_in(report: Report, spoken: list[str] | None, voices: int | None) -> list[str]:
    problems: list[str] = []
    if report.text("status") != "done":
        problems.append(f"status {report.text('status')}: {report.meeting.get('error')}")
    for side in ("mic", "call"):
        seconds = report.number(f"{side}_s")
        print(f"  {side}: {seconds:.1f} s of {report.length:.1f} s")
        if abs(seconds - report.length) > THRESHOLDS["listen_max_drift_seconds"]:
            problems.append(f"{side} audio is {seconds:.1f} s, meeting ran {report.length:.1f} s")
    lines = report.transcript
    call = [line for line in lines if line["speaker"] != "You"]
    speakers = sorted({str(line["speaker"]) for line in call})
    print(f"  speakers: {len(speakers)} labeled for {voices or '?'} voices, {len(lines)} lines")
    if not speakers or speakers == ["Others"]:
        problems.append("no call-side speaker labels")
    if spoken:
        said = Counter({word: 2 * count for word, count in Counter(w for text in spoken for w in words(text)).items()})
        heard = Counter(word for line in call for word in words(line["text"]))
        recall = sum((said & heard).values()) / sum(said.values())
        print(f"  words heard: {recall:.0%}")
        if recall < THRESHOLDS["listen_min_recall"]:
            problems.append(f"call side heard only {recall:.0%} of the spoken words")
    offsets = echo_offsets(lines, call)
    if offsets:
        worst = max(offsets, key=abs)
        median = statistics.median(offsets)
        print(f"  echo offset: median {median:.2f} s, worst {worst:.2f} s ({len(offsets)} pairs)")
        if abs(worst) > THRESHOLDS["listen_max_drift_seconds"]:
            problems.append(f"sides drift apart: an echo lands {worst:.1f} s off")
    return problems


@cli.command(help="Start Listening on generated meetings played through the speakers, and score each round.")
def main(
    rounds: Annotated[int, typer.Option()] = 1,
    gap: Annotated[float, typer.Option(help="Seconds of silence between the two playbacks.")] = 30,
    audio: Annotated[Path | None, typer.Option(help="Play this file instead of a generated meeting.")] = None,
    app: Annotated[Path, typer.Option()] = Path(FIXTURE["app"]),
    seed: Annotated[int | None, typer.Option(help="Repeat a run's dialogue and voices.")] = None,
) -> None:
    chosen = seed if seed is not None else random.randrange(10**6)
    rng = random.Random(chosen)
    if not audio and not speech.ready():
        raise SystemExit("test voices aren't set up: see Test speech in AGENTS.md (or pass --audio FILE)")
    driver = App(app)
    print(f"{driver.version()} | seed {chosen}", flush=True)
    failed = 0
    for number in range(1, rounds + 1):
        print(f"round {number}", flush=True)
        with tempfile.TemporaryDirectory() as tmp:
            played, spoken, voices = (audio, None, None) if audio else generate(rng, Path(tmp))
            meeting = record(driver, played, gap)
        problems = problems_in(driver.inspect(meeting), spoken, voices)
        print(f"  {'FAIL' if problems else 'PASS'} {meeting}")
        for problem in problems:
            print(f"    - {problem}")
        failed += bool(problems)
    print(f"{rounds - failed}/{rounds} rounds passed")
    raise typer.Exit(1 if failed else 0)


if __name__ == "__main__":
    cli()
