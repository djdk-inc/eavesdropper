import wave
from pathlib import Path
from typing import Any

from tests.support.app import FIXTURE, ROOT

RATE = 24000


def voices() -> list[str]:
    return [*FIXTURE["kokoro_voices"]["us"], *FIXTURE["kokoro_voices"]["uk"]]


def ready() -> bool:
    return (ROOT / FIXTURE["kokoro"]).is_dir()


def render(turns: list[dict[str, Any]], out: Path) -> None:
    import numpy as np
    from kokoro_onnx import Kokoro

    models = ROOT / FIXTURE["kokoro"]
    kokoro = Kokoro(str(models / "kokoro-v1.0.int8.onnx"), str(models / "voices-v1.0.bin"))
    uk = set(FIXTURE["kokoro_voices"]["uk"])
    parts: list[Any] = []
    rate = RATE
    for turn in turns:
        lang = "en-gb" if turn["voice"] in uk else "en-us"
        samples, rate = kokoro.create(turn["text"], voice=turn["voice"], speed=turn["speed"], lang=lang)
        parts += [samples, np.zeros(int(rate * turn["pause"]), dtype=samples.dtype)]
    pcm = (np.clip(np.concatenate(parts), -1.0, 1.0) * 32767).astype(np.int16)
    with wave.open(str(out), "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(rate)
        file.writeframes(pcm.tobytes())
