import functools
import hashlib
import json
import os
import shutil
import subprocess
import time
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal

from scripts.inputs import FLUIDAUDIO, ROOT, WHISPER, fluidaudio, tool, whisper

VENDOR = (FLUIDAUDIO / "Sources").relative_to(ROOT)
NOISE = "couldn't create cache file"
DEBUG_FLAGS = (
    "-Onone",
    "-DDEBUG",
    "-enable-batch-mode",
    "-incremental",
    "-enable-incremental-file-hashing",
    "-j",
    str(os.cpu_count() or 8),
)
PRUNE_AFTER_SECONDS = 14 * 24 * 3600
PRUNE_EVERY_SECONDS = 24 * 3600
Config = Literal["debug", "release"]
Kind = Literal["c", "c++", "native", "library", "executable"]


@dataclass(frozen=True)
class Module:
    name: str
    kind: Kind
    path: Path
    deps: tuple[str, ...] = ()
    defines: tuple[str, ...] = ()


MODULES = (
    Module("FastClusterWrapper", "c++", VENDOR / "FastClusterWrapper"),
    Module("MachTaskSelfWrapper", "c", VENDOR / "MachTaskSelfWrapper"),
    Module("EavesdropperCore", "library", Path("src/swift/EavesdropperCore")),
    Module(
        "FluidAudio",
        "library",
        VENDOR / "FluidAudio",
        ("FastClusterWrapper", "MachTaskSelfWrapper"),
        ("Diarizer",),
    ),
    Module("CWhisper", "native", WHISPER.relative_to(ROOT)),
    Module(
        "Eavesdropper", "executable", Path("src/swift/Eavesdropper"), ("EavesdropperCore", "FluidAudio", "CWhisper")
    ),
    Module("EavesdropperCalendar", "executable", Path("src/swift/EavesdropperCalendar"), ("EavesdropperCore",)),
    Module("DetectorChecks", "executable", Path("tests/swift/DetectorChecks"), ("EavesdropperCore",)),
)
BY_NAME = {module.name: module for module in MODULES}
APP = ("Eavesdropper", "EavesdropperCalendar")
CHECKS = ("DetectorChecks",)


def settings() -> dict[str, Any]:
    return tool("eavesdropper")


def out_dir(config: Config) -> Path:
    return ROOT / ".build" / config


def sources(module: Module, suffixes: tuple[str, ...]) -> list[str]:
    return sorted(str(path.relative_to(ROOT)) for path in (ROOT / module.path).rglob("*") if path.suffix in suffixes)


def closure(names: tuple[str, ...]) -> list[Module]:
    seen: dict[str, Module] = {}

    def visit(name: str) -> None:
        if name in seen:
            return
        module = BY_NAME[name]
        for dep in module.deps:
            visit(dep)
        seen[name] = module

    for name in names:
        visit(name)
    return list(seen.values())


def environment(out: Path, extra: dict[str, str]) -> dict[str, str]:
    return {
        **os.environ,
        **extra,
        "CLANG_MODULE_CACHE_PATH": str(out / "ModuleCache"),
        "xcrun_nocache": "1",
        "LC_ALL": "C",
        "TZ": "UTC",
        "ZERO_AR_DATE": "1",
    }


def file_map(module: Module, out: Path) -> Path:
    return out / "obj" / module.name / "output-file-map.json"


def write_output_file_map(module: Module, out: Path) -> None:
    target = file_map(module, out)
    folder = target.parent
    folder.mkdir(parents=True, exist_ok=True)
    entries: dict[str, dict[str, str]] = {"": {"swift-dependencies": str(folder / "module.swiftdeps")}}
    for source in sources(module, (".swift",)):
        stem = folder / source.replace("/", "_").removesuffix(".swift")
        entries[source] = {"object": f"{stem}.o", "swift-dependencies": f"{stem}.swiftdeps"}
    text = json.dumps(entries, indent=1, sort_keys=True)
    if not target.is_file() or target.read_text(encoding="utf-8") != text:
        target.write_text(text, encoding="utf-8")


def command(module: Module, config: Config, out: Path) -> list[str]:
    target = f"arm64-apple-macos{settings()['macos']}"
    if module.kind == "native":
        return ["libtool", "-static", "-o", str(out / f"lib{module.name}.a"), *objects(module, out)]
    if module.kind in ("c", "c++"):
        compiler = "clang++" if module.kind == "c++" else "clang"
        optimize = "-O2" if config == "release" else "-O0"
        return [
            compiler,
            "-target",
            target,
            optimize,
            "-c",
            "-fmodules",
            f"-fmodules-cache-path={out / 'ModuleCache'}",
            "-I",
            str(ROOT / module.path / "include"),
            *sources(module, (".c", ".cpp")),
            "-o",
            str(out / f"{module.name}.o"),
        ]
    swift_flags = (
        ["-O", "-wmo"] if config == "release" else [*DEBUG_FLAGS, "-output-file-map", str(file_map(module, out))]
    )
    deps = closure(module.deps)
    includes = [
        arg for dep in deps if dep.kind in ("c", "c++", "native") for arg in ("-I", str(ROOT / dep.path / "include"))
    ]
    base = [
        "swiftc",
        "-target",
        target,
        "-swift-version",
        "5",
        *swift_flags,
        "-DSWIFT_PACKAGE",
        "-module-name",
        module.name,
        "-module-cache-path",
        str(out / "ModuleCache"),
        "-I",
        str(out),
        *includes,
        *(f"-D{define}" for define in module.defines),
    ]
    files = sources(module, (".swift",))
    if module.kind == "library":
        return [
            *base,
            "-parse-as-library",
            "-emit-library",
            "-static",
            "-emit-module",
            "-emit-module-path",
            str(out / f"{module.name}.swiftmodule"),
            "-o",
            str(out / f"lib{module.name}.a"),
            *files,
        ]
    links: list[str] = []
    for dep in deps:
        if dep.kind in ("library", "native"):
            links += [f"-l{dep.name}"]
        else:
            links += [str(out / f"{dep.name}.o")]
    if any(dep.kind in ("c++", "native") for dep in deps):
        links.append("-lc++")
    if any(dep.kind == "native" for dep in deps):
        links += [
            "-framework",
            "Accelerate",
            "-framework",
            "Metal",
            "-framework",
            "Foundation",
            "-framework",
            "MetalKit",
        ]
    return [*base, "-L", str(out), *links, *files, "-o", str(out / module.name)]


class BuildError(Exception):
    pass


def object_name(source: str, out: Path) -> Path:
    return out / "obj" / "CWhisper" / (source.replace("/", "_") + ".o")


def objects(module: Module, out: Path) -> list[str]:
    return [str(object_name(source, out)) for source in tool("eavesdropper")["whisper"]["sources"]]


def run_native(cmd: list[str], env: dict[str, str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, check=False)


def native_commands(config: Config, out: Path) -> list[list[str]]:
    target = f"arm64-apple-macos{settings()['macos']}"
    spec = tool("eavesdropper")["whisper"]
    root = ROOT / WHISPER.relative_to(ROOT)
    common = [
        "-target",
        target,
        "-O3",
        "-DNDEBUG",
        "-mcpu=apple-m1",
        "-w",
        "-DGGML_USE_CPU",
        "-DGGML_USE_METAL",
        "-DGGML_METAL_EMBED_LIBRARY=1",
        "-DGGML_USE_ACCELERATE",
        "-DGGML_USE_CPU_REPACK",
        "-DACCELERATE_NEW_LAPACK",
        "-DACCELERATE_LAPACK_ILP64",
        "-DGGML_SCHED_MAX_COPIES=4",
        f'-DGGML_VERSION="{spec["ggml_version"]}"',
        '-DGGML_COMMIT="pinned"',
        f'-DWHISPER_VERSION="{spec["version"]}"',
        "-D_DARWIN_C_SOURCE",
        "-D_XOPEN_SOURCE=600",
        "-I",
        str(root / "ggml/src"),
        "-I",
        str(root / "ggml/src/ggml-cpu"),
        "-I",
        str(root / "include"),
        "-I",
        str(root / "src"),
    ]
    commands: list[list[str]] = []
    for source in spec["sources"]:
        language = {
            ".c": ["clang", "-std=gnu11"],
            ".m": ["clang", "-std=gnu11", "-fno-objc-arc", "-x", "objective-c"],
            ".s": ["clang", "-x", "assembler"],
        }.get(Path(source).suffix, ["clang++", "-std=gnu++17"])
        commands.append([*language, *common, "-c", str(root / source), "-o", str(object_name(source, out))])
    return commands


def product(module: Module, out: Path) -> Path:
    if module.kind in ("c", "c++"):
        return out / f"{module.name}.o"
    return out / (f"lib{module.name}.a" if module.kind in ("library", "native") else module.name)


@functools.cache
def toolchain() -> str:
    env = {**os.environ, "xcrun_nocache": "1"}
    probes = (["swiftc", "--version"], ["clang", "--version"], ["xcrun", "--show-sdk-path"])
    shown = [subprocess.run(probe, capture_output=True, text=True, check=False, env=env) for probe in probes]
    text = "".join(result.stdout + result.stderr for result in shown).splitlines()
    return "\n".join(line for line in text if NOISE not in line) + os.environ.get("DEVELOPER_DIR", "")


def fingerprint(module: Module, args: list[str], extra: dict[str, str], deps: list[str]) -> str:
    digest = hashlib.sha256(repr((toolchain(), args, sorted(extra.items()), deps)).encode())
    for path in sorted(p for p in (ROOT / module.path).rglob("*") if p.is_file()):
        digest.update(str(path.relative_to(ROOT)).encode() + path.read_bytes())
    return digest.hexdigest()


def outputs(module: Module, out: Path) -> list[Path]:
    if module.kind != "library":
        return [product(module, out)]
    suffixes = ("swiftmodule", "swiftdoc", "swiftsourceinfo", "abi.json")
    return [product(module, out), *(out / f"{module.name}.{suffix}" for suffix in suffixes)]


def save(module: Module, out: Path, entry: Path) -> None:
    if entry.exists():
        return
    staging = entry.with_name(f".{entry.name}.partial")
    shutil.rmtree(staging, ignore_errors=True)
    staging.mkdir(parents=True)
    for path in outputs(module, out):
        if path.exists():
            shutil.copy2(path, staging / path.name)
    staging.rename(entry)


def restore(module: Module, out: Path, entry: Path) -> bool:
    if not entry.is_dir():
        return False
    for path in entry.iterdir():
        staging = out / f".{path.name}.partial"
        shutil.copy2(path, staging)
        staging.replace(out / path.name)
    os.utime(entry)
    return product(module, out).exists()


def prune(store: Path) -> None:
    marker = store / ".pruned"
    now = time.time()
    if marker.exists() and now - marker.stat().st_mtime < PRUNE_EVERY_SECONDS:
        return
    store.mkdir(parents=True, exist_ok=True)
    marker.touch()
    for entry in store.iterdir():
        if entry != marker and now - entry.stat().st_mtime > PRUNE_AFTER_SECONDS:
            shutil.rmtree(entry, ignore_errors=True)


def module_cache_warm() -> bool:
    folder = out_dir("debug") / "ModuleCache"
    return folder.is_dir() and any(folder.iterdir())


def compile_module(module: Module, config: Config, out: Path, extra: dict[str, str], deps: list[str]) -> str:
    if module.kind == "native":
        whisper()
    args = command(module, config, out)
    flags = [word for cmd in native_commands(config, out) for word in cmd] if module.kind == "native" else []
    key = fingerprint(module, [*args, *flags], extra, deps)
    stamp = out / f"{module.name}.key"
    if product(module, out).exists() and stamp.is_file() and stamp.read_text() == key:
        return key
    stamp.unlink(missing_ok=True)
    entry = out / "store" / key
    if config == "debug" and restore(module, out, entry):
        stamp.write_text(key)
        return key
    if config == "debug" and module.kind in ("library", "executable"):
        write_output_file_map(module, out)
    env = environment(out, extra)
    if module.kind == "native":
        object_name(module.name, out).parent.mkdir(parents=True, exist_ok=True)
        with ThreadPoolExecutor(max_workers=os.cpu_count() or 8) as pool:
            compiled = list(pool.map(functools.partial(run_native, env=env), native_commands(config, out)))
        failed = [item for item in compiled if item.returncode != 0]
        if failed:
            raise BuildError(f"{module.name}:\n{failed[0].stderr}")
    result = subprocess.run(args, cwd=ROOT, env=env, capture_output=True, text=True, check=False)
    log = "\n".join(line for line in (result.stdout + result.stderr).splitlines() if NOISE not in line)
    if result.returncode != 0:
        raise BuildError(f"{module.name}:\n{log}")
    stamp.write_text(key)
    if config == "debug":
        save(module, out, entry)
    return key


def build(names: tuple[str, ...], config: Config, extra: dict[str, str] | None = None) -> Path:
    out = out_dir(config)
    (out / "ModuleCache").mkdir(parents=True, exist_ok=True)
    if config == "debug":
        prune(out / "store")
    modules = closure(names)
    names_in = {module.name for module in modules}
    if "FluidAudio" in names_in:
        fluidaudio()
    if "CWhisper" in names_in:
        whisper()
    with ThreadPoolExecutor(max_workers=len(modules)) as pool:
        futures: dict[str, Future[str]] = {}
        for module in modules:
            waits = [futures[dep] for dep in module.deps]
            futures[module.name] = pool.submit(after, waits, module, config, out, extra or {})
        for future in futures.values():
            future.result()
    return out


def after(waits: list[Future[str]], module: Module, config: Config, out: Path, extra: dict[str, str]) -> str:
    return compile_module(module, config, out, extra, [wait.result() for wait in waits])


def toolchain_matches() -> tuple[bool, str]:
    shown = subprocess.run(["swift", "--version"], capture_output=True, text=True, check=False)
    want = settings()["swift"]
    return want in shown.stdout + shown.stderr, want
