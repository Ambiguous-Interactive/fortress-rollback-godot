"""Controls for the public supported-surface declaration."""

from __future__ import annotations

import json
from pathlib import Path
import re
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import check_user_journeys as journeys  # noqa: E402

PUBLIC_DOCS = ("README.md", "docs/supported.md")


def markdown_table(text: str, heading: str) -> str:
    lines = text.splitlines()
    if heading not in lines:
        raise ValueError(f"missing heading: {heading}")
    start = lines.index(heading) + 1
    rows = []
    for line in lines[start:]:
        if line.startswith("#"):
            break
        if line.startswith("| "):
            rows.append(line)
        elif rows:
            break
    return "\n".join(rows)


def markdown_section(text: str, heading: str) -> str:
    lines = text.splitlines()
    if heading not in lines:
        raise ValueError(f"missing heading: {heading}")
    start = lines.index(heading)
    end = next((index for index in range(start + 1, len(lines)) if lines[index].startswith("## ")), len(lines))
    return "\n".join(lines[start:end])


def link_errors(root: Path, documents: tuple[str, ...]) -> list[str]:
    errors = []
    for relative in documents:
        path = root / relative
        if not path.is_file():
            errors.append(f"{relative}: missing document")
            continue
        text = path.read_text(encoding="utf-8")
        for match in journeys.LINK_RE.finditer(text):
            target = match.group(1)
            if target.startswith(journeys.SKIP_LINK_PREFIXES):
                continue
            file_part, _, anchor = target.partition("#")
            destination = path if not file_part else (path.parent / file_part).resolve()
            if not destination.exists():
                errors.append(f"{relative}: broken link {target}")
            elif anchor and destination.suffix == ".md" and anchor not in journeys._md_anchors(destination):
                errors.append(f"{relative}: broken anchor {target}")
    return errors


def claimed_targets(root: Path) -> list[str]:
    contract = (root / "docs/native-launch-contract.md").read_text(encoding="utf-8")
    table = markdown_table(contract, "### Current target qualification")
    targets = []
    for line in table.splitlines():
        label = line.strip("|").split("|", 1)[0].strip()
        if label == "Target" or set(label) <= {"-", ":", " "}:
            continue
        targets.append(label)
    return targets


def claimed_profiles(root: Path) -> list[str]:
    matrix = (root / "docs/native-browser-matrix.md").read_text(encoding="utf-8")
    return re.findall(r"^### Same-candidate (.+?) profile$", matrix, re.MULTILINE)


def surface_errors(root: Path) -> list[str]:
    errors = link_errors(root, PUBLIC_DOCS)
    supported = (root / "docs/supported.md").read_text(encoding="utf-8")
    if "## Optional native backend candidate" not in supported.splitlines():
        return errors + ["supported page omits the native candidate section"]
    native = markdown_section(supported, "## Optional native backend candidate")
    if "### Qualified candidate scope" not in native.splitlines():
        return errors + ["native section omits the qualified candidate scope"]
    qualified = markdown_table(native, "### Qualified candidate scope")
    compact_qualified = re.sub(r"\s+", "", qualified)
    pins = json.loads((root / "docs/reference/pins.json").read_text(encoding="utf-8"))
    for version in (pins["godot"]["minimum"], pins["godot"]["current_stable"]):
        if f"Godot{version}" not in compact_qualified:
            errors.append(f"qualified scope omits pinned Godot {version}")
    for target in claimed_targets(root):
        if re.sub(r"\s+", "", target) not in compact_qualified:
            errors.append(f"qualified scope omits target {target}")
    for profile in claimed_profiles(root):
        if re.sub(r"\s+", "", profile) not in compact_qualified:
            errors.append(f"qualified scope omits browser profile {profile}")
    for evidence in ("native-launch-contract.md#current-target-qualification", "native-browser-matrix.md#remaining-acceptance"):
        if evidence not in native:
            errors.append(f"native section omits evidence link {evidence}")
    return errors


class SupportedSurfaceTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def write_minimal(self) -> None:
        (self.root / "docs/reference").mkdir(parents=True)
        (self.root / "README.md").write_text("See [supported](docs/supported.md).\n", encoding="utf-8")
        (self.root / "docs/reference/pins.json").write_text(
            json.dumps({"godot": {"minimum": "4.3", "current_stable": "4.7.2"}}), encoding="utf-8"
        )
        (self.root / "docs/native-launch-contract.md").write_text(
            "### Current target qualification\n\n| Target | Host |\n| --- | --- |\n| Linux | host |\n\n## Next\n", encoding="utf-8"
        )
        (self.root / "docs/native-browser-matrix.md").write_text(
            "### Same-candidate Chromium profile\n\n## Remaining acceptance\n", encoding="utf-8"
        )
        (self.root / "docs/supported.md").write_text(
            "## Optional native backend candidate\n\n"
            "### Qualified candidate scope\n\n"
            "| Item | Qualified candidate |\n| --- | --- |\n"
            "| Engine pins | Godot 4.3 and Godot 4.7.2 |\n"
            "| Hosted targets | Linux x86_64 |\n"
            "| Browsers | Chromium 156.0.8078.4 |\n\n"
            "[targets](native-launch-contract.md#current-target-qualification) and "
            "[matrix](native-browser-matrix.md#remaining-acceptance).\n\n"
            "## Explicit exclusions\n",
            encoding="utf-8",
        )

    def test_public_support_declaration_matches_qualified_evidence(self) -> None:
        self.assertEqual(surface_errors(ROOT), [])

    def test_missing_target_fails(self) -> None:
        self.write_minimal()
        supported = (self.root / "docs/supported.md").read_text(encoding="utf-8")
        (self.root / "docs/supported.md").write_text(supported.replace("Linux x86_64", "another target"), encoding="utf-8")
        errors = surface_errors(self.root)
        self.assertTrue(any("omits target Linux" in error for error in errors), errors)

    def test_broken_anchor_fails(self) -> None:
        self.write_minimal()
        readme = (self.root / "README.md").read_text(encoding="utf-8")
        (self.root / "README.md").write_text(readme.replace("supported.md", "supported.md#missing"), encoding="utf-8")
        errors = surface_errors(self.root)
        self.assertTrue(any("broken anchor" in error for error in errors), errors)

    def test_missing_browser_profile_fails(self) -> None:
        self.write_minimal()
        supported = (self.root / "docs/supported.md").read_text(encoding="utf-8")
        (self.root / "docs/supported.md").write_text(supported.replace("Chromium 156.0.8078.4", "another browser"), encoding="utf-8")
        errors = surface_errors(self.root)
        self.assertTrue(any("omits browser profile Chromium" in error for error in errors), errors)


if __name__ == "__main__":
    unittest.main()
