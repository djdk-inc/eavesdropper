import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
CONFIG = ROOT / "config"


def test_the_recorder_is_sandboxed_with_no_network() -> None:
    entitlements = plistlib.loads((CONFIG / "Eavesdropper.entitlements").read_bytes())
    assert entitlements.get("com.apple.security.app-sandbox") is True
    assert [key for key in entitlements if key.startswith("com.apple.security.network.")] == []


def test_only_the_calendar_helper_touches_the_network() -> None:
    recorder = ROOT / "src/swift/Eavesdropper"
    networked = [path.name for path in recorder.glob("*.swift") if "URLSession" in path.read_text(encoding="utf-8")]
    assert networked == ["main.swift"]
    assert "network-selftest" in (recorder / "main.swift").read_text(encoding="utf-8")


def test_every_permission_has_a_usage_description() -> None:
    keys = plistlib.loads((CONFIG / "Eavesdropper.plist").read_bytes())
    for key in ("NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription", "NSAppleEventsUsageDescription"):
        assert str(keys.get(key, "")).startswith("Eavesdropper ")
    assert keys["LSUIElement"] is True
