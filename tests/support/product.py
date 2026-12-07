import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
FENCE = re.compile(r"^```.*?^```", flags=re.MULTILINE | re.DOTALL)
FR_BLOCK = re.compile(r"^#{2,4} (FR-\d+)\b(.*?)(?=^#{1,4} |\Z)", flags=re.MULTILINE | re.DOTALL)
STATUS = re.compile(r"\*\*Status:\*\*\s*([a-z ]+)", flags=re.IGNORECASE)


def requests(product: str | None = None) -> dict[str, str]:
    text = product if product is not None else (ROOT / "PRODUCT.md").read_text(encoding="utf-8")
    return dict(FR_BLOCK.findall(FENCE.sub("", text)))


def status(body: str) -> str:
    found = STATUS.search(body)
    return found.group(1).strip().lower() if found else ""


def acceptance(fr: str) -> list[str]:
    body = requests()[fr]
    section = body.split("**Acceptance:**", 1)[1].split("- **", 1)[0]
    return [line.strip()[2:] for line in section.splitlines() if line.strip().startswith("- ")]
