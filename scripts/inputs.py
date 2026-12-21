import fcntl
import hashlib
import shutil
import subprocess
import tarfile
import tomllib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
CACHE = Path.home() / "Library/Caches/Eavesdropper"
FLUIDAUDIO = ROOT / ".build/fluidaudio"
WHISPER = ROOT / ".build/whisper"


class InputError(Exception):
    pass


def tool(name: str) -> dict[str, Any]:
    return tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["tool"][name]


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def download(url: str, pinned: str) -> Path:
    CACHE.mkdir(parents=True, exist_ok=True)
    with (CACHE / f"{pinned}.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return download_locked(url, pinned)


def download_locked(url: str, pinned: str) -> Path:
    path = CACHE / pinned
    if path.is_file():
        if sha256(path) == pinned:
            return path
        path.unlink()
    partial = CACHE / f"{pinned}.part"
    curl = subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", str(partial), url], capture_output=True, text=True)
    if curl.returncode != 0:
        partial.unlink(missing_ok=True)
        raise InputError(f"{url}: {curl.stderr.strip()}")
    if (got := sha256(partial)) != pinned:
        partial.unlink()
        raise InputError(f"{url}: sha256 {got}, pinned {pinned}")
    return partial.rename(path)


def fetch(spec: dict[str, Any]) -> dict[str, Path]:
    url: str = spec["url"]
    files: dict[str, str] = spec["files"]
    with ThreadPoolExecutor(max_workers=8) as pool:
        paths = pool.map(download, [url + name for name in files], files.values())
        return dict(zip(files, paths, strict=True))


def models(dest: Path) -> None:
    for name, path in fetch(tool("eavesdropper")["models"]).items():
        (dest / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest / name)


def kokoro() -> dict[str, Path]:
    return fetch(tool("e2e")["kokoro"])


def fluidaudio() -> Path:
    FLUIDAUDIO.parent.mkdir(parents=True, exist_ok=True)
    with (FLUIDAUDIO.parent / "fluidaudio.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return unpack_fluidaudio()


def unpack_fluidaudio() -> Path:
    spec = tool("eavesdropper")["fluidaudio"]
    patch = ROOT / spec["patch"]
    key = hashlib.sha256(repr(sorted(spec.items())).encode() + patch.read_bytes()).hexdigest()
    stamp = FLUIDAUDIO / ".stamp"
    if stamp.is_file() and stamp.read_text() == key:
        return FLUIDAUDIO / "Sources"
    shutil.rmtree(FLUIDAUDIO, ignore_errors=True)
    keep, drop, move = tuple(spec["keep"]), tuple(spec["drop"]), dict(spec["move"])
    with tarfile.open(download(spec["url"], spec["sha256"])) as archive:
        for member in archive.getmembers():
            name = member.name.split("/", 1)[-1]
            dest = move.get(name) or (name if name.startswith(keep) and not name.startswith(drop) else None)
            source = archive.extractfile(member) if member.isfile() and dest else None
            if source is not None and dest is not None:
                (FLUIDAUDIO / dest).parent.mkdir(parents=True, exist_ok=True)
                (FLUIDAUDIO / dest).write_bytes(source.read())
    if patch.stat().st_size:
        result = subprocess.run(["patch", "-p1", "-s", "-d", str(FLUIDAUDIO), "-i", str(patch)], capture_output=True)
        if result.returncode != 0:
            raise InputError(f"{patch.name} does not apply: {result.stdout.decode()}{result.stderr.decode()}")
    stamp.write_text(key)
    return FLUIDAUDIO / "Sources"


def whisper_model(dest: Path) -> None:
    spec = tool("eavesdropper")["whisper"]["model"]
    dest.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(download(spec["url"], spec["sha256"]), dest / Path(spec["url"]).name)


def whisper() -> Path:
    WHISPER.parent.mkdir(parents=True, exist_ok=True)
    with (WHISPER.parent / "whisper.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return unpack_whisper()


def unpack_whisper() -> Path:
    spec = tool("eavesdropper")["whisper"]
    wanted = [*spec["headers"], *spec["sources"]]
    key = hashlib.sha256(repr(sorted((k, repr(v)) for k, v in spec.items())).encode()).hexdigest()
    stamp = WHISPER / ".stamp"
    if stamp.is_file() and stamp.read_text() == key:
        return WHISPER
    shutil.rmtree(WHISPER, ignore_errors=True)
    internal = {
        "ggml/src/ggml-impl.h",
        "ggml/src/ggml-common.h",
        "ggml/src/ggml-backend-impl.h",
        "ggml/src/ggml-quants.h",
        "ggml/src/ggml-threading.h",
        "src/whisper-arch.h",
    }
    with tarfile.open(download(spec["url"], spec["sha256"])) as archive:
        for member in archive.getmembers():
            name = member.name.split("/", 1)[-1]
            cpu_header = name.startswith("ggml/src/ggml-cpu/") and name.endswith((".h", ".hpp"))
            metal = name.startswith("ggml/src/ggml-metal/") and name.endswith((".h", ".metal"))
            keep = name in wanted or name in internal or cpu_header or metal
            source = archive.extractfile(member) if member.isfile() and keep else None
            if source is not None:
                (WHISPER / name).parent.mkdir(parents=True, exist_ok=True)
                (WHISPER / name).write_bytes(source.read())
    include = WHISPER / "include"
    include.mkdir(parents=True, exist_ok=True)
    for header in spec["headers"]:
        if WHISPER / header != include / Path(header).name:
            shutil.copyfile(WHISPER / header, include / Path(header).name)
    (include / "module.modulemap").write_text('module CWhisper {\n    header "whisper.h"\n    export *\n}\n')
    embed_metal()
    stamp.write_text(key)
    return WHISPER


def embed_metal() -> None:
    common = (WHISPER / "ggml/src/ggml-common.h").read_text()
    impl = (WHISPER / "ggml/src/ggml-metal/ggml-metal-impl.h").read_text()
    source = (WHISPER / "ggml/src/ggml-metal/ggml-metal.metal").read_text()
    merged = source.replace("__embed_ggml-common.h__\n", common + "\n", 1)
    merged = merged.replace('#include "ggml-metal-impl.h"\n', impl + "\n", 1)
    embedded = WHISPER / "ggml-metal-embed.metal"
    embedded.write_text(merged)
    assembly = (
        ".section __DATA,__ggml_metallib\n.globl _ggml_metallib_start\n_ggml_metallib_start:\n"
        f'.incbin "{embedded}"\n.globl _ggml_metallib_end\n_ggml_metallib_end:\n'
    )
    (WHISPER / "ggml-metal-embed.s").write_text(assembly)
