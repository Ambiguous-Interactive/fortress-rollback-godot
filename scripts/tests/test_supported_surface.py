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
SCOPE_ROWS = (
    "Engine pins",
    "Hosted targets",
    "Browsers",
    "Rooms",
    "Driver",
    "Local sync test",
    "Transport and lifecycle",
    "Stock Rust interoperability",
)
LINK_RE = re.compile(r"\[[^\]]*\]\(\s*(?:<([^>]+)>|([^\s)]+))(?:\s+[^)]*)?\)")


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
        visible = "\n".join(journeys._non_fenced_lines(path.read_text(encoding="utf-8")))
        visible = re.sub(r"`[^`\n]*`", "", visible)
        for match in LINK_RE.finditer(visible):
            target = match.group(1) or match.group(2)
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
    if "### Current target qualification" not in contract.splitlines():
        return []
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


def claimed_webkit_version(root: Path) -> str:
    matrix = (root / "docs/native-browser-matrix.md").read_text(encoding="utf-8")
    match = re.search(r"Playwright WebKit ([0-9]+(?:\.[0-9]+)*)", matrix)
    return match.group(1) if match else ""


def qualified_cell(table: str, label: str) -> str:
    for line in table.splitlines():
        cells = [cell.strip() for cell in line.strip("|").split("|")]
        if cells[0] == label:
            return cells[1] if len(cells) > 1 else ""
    return ""


def contains_word(text: str, phrase: str) -> bool:
    return re.search(rf"(?<![A-Za-z0-9/]){re.escape(phrase)}(?![A-Za-z0-9/])", text) is not None


def surface_errors(root: Path) -> list[str]:
    errors = link_errors(root, PUBLIC_DOCS)
    supported = (root / "docs/supported.md").read_text(encoding="utf-8")
    if "## Optional native backend candidate" not in supported.splitlines():
        return errors + ["supported page omits the native candidate section"]
    native = markdown_section(supported, "## Optional native backend candidate")
    if "### Qualified candidate scope" not in native.splitlines():
        return errors + ["native section omits the qualified candidate scope"]
    qualified = markdown_table(native, "### Qualified candidate scope")
    engines = qualified_cell(qualified, "Engine pins")
    targets = qualified_cell(qualified, "Hosted targets")
    browsers = qualified_cell(qualified, "Browsers")
    for label in SCOPE_ROWS:
        if not qualified_cell(qualified, label):
            errors.append(f"qualified scope omits row {label}")
    pins = json.loads((root / "docs/reference/pins.json").read_text(encoding="utf-8"))
    declared_engines = set(re.findall(r"\bGodot ([0-9]+(?:\.[0-9]+)+)\b", engines))
    pinned_engines = {pins["godot"]["minimum"], pins["godot"]["current_stable"]}
    if declared_engines != pinned_engines:
        errors.append(f"qualified scope engine pins {sorted(declared_engines)} differ from pinned {sorted(pinned_engines)}")
    browser_pins = pins["browser"]
    webkit_version = claimed_webkit_version(root)
    if not webkit_version:
        errors.append("browser matrix omits the Playwright WebKit version")
    expected_browsers = (
        f"Chromium {browser_pins['chromium_version']}",
        f"Firefox {browser_pins['firefox_version']}",
        f"Playwright WebKit {webkit_version}",
        f"Playwright {browser_pins['version']}",
    )
    for expected in expected_browsers:
        if not contains_word(browsers, expected):
            errors.append(f"qualified scope omits pinned browser {expected}")
    target_list = claimed_targets(root)
    if not target_list:
        errors.append("target qualification table has no targets")
    for target in target_list:
        if not contains_word(targets, target):
            errors.append(f"qualified scope omits target {target}")
    profile_list = claimed_profiles(root)
    if not profile_list:
        errors.append("browser matrix has no same-candidate profiles")
    for profile in profile_list:
        if not contains_word(browsers, profile):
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
        (self.root / "README.md").write_text(
            'See [supported](docs/supported.md "title").\n\n```md\n[fake](missing.md)\n```\n`[fake](missing.md)`\n',
            encoding="utf-8",
        )
        (self.root / "docs/reference/pins.json").write_text(
            json.dumps(
                {
                    "godot": {"minimum": "4.3", "current_stable": "4.7.2"},
                    "browser": {"version": "1.64.1", "chromium_version": "156.0.8078.4", "firefox_version": "157.0"},
                }
            ),
            encoding="utf-8",
        )
        (self.root / "docs/native-launch-contract.md").write_text(
            "### Current target qualification\n\n| Target | Host |\n| --- | --- |\n| Linux | host |\n\n## Next\n", encoding="utf-8"
        )
        profiles = ("Chromium", "Firefox", "WebKit", "Chromium/Firefox", "Chromium/WebKit", "Firefox/WebKit")
        headings = "\n".join(f"### Same-candidate {profile} profile\n" for profile in profiles)
        (self.root / "docs/native-browser-matrix.md").write_text(
            headings + "\nPlaywright WebKit 27.2.\n\n## Remaining acceptance\n", encoding="utf-8"
        )
        (self.root / "docs/supported.md").write_text(
            "## Optional native backend candidate\n\n"
            "### Qualified candidate scope\n\n"
            "| Item | Qualified candidate |\n| --- | --- |\n"
            "| Engine pins | Godot 4.3 and Godot 4.7.2 |\n"
            "| Hosted targets | Linux x86_64 |\n"
            "| Browsers | Chromium 156.0.8078.4, Firefox 157.0, Playwright WebKit 27.2 (Playwright 1.64.1), "
            "Chromium/Firefox, Chromium/WebKit and Firefox/WebKit |\n"
            "| Rooms | demo |\n"
            "| Driver | demo |\n"
            "| Local sync test | demo |\n"
            "| Transport and lifecycle | demo |\n"
            "| Stock Rust interoperability | demo |\n\n"
            "[targets](native-launch-contract.md#current-target-qualification) and "
            "[matrix](native-browser-matrix.md#remaining-acceptance).\n\n"
            "## Explicit exclusions\n",
            encoding="utf-8",
        )

    def write_supported(self, old: str, new: str) -> None:
        path = self.root / "docs/supported.md"
        text = path.read_text(encoding="utf-8")
        self.assertIn(old, text)
        path.write_text(text.replace(old, new), encoding="utf-8")

    def test_public_support_declaration_matches_qualified_evidence(self) -> None:
        self.assertEqual(surface_errors(ROOT), [])

    def test_missing_target_fails(self) -> None:
        self.write_minimal()
        self.write_supported("Linux x86_64", "another target")
        errors = surface_errors(self.root)
        self.assertTrue(any("omits target Linux" in error for error in errors), errors)

    def test_broken_anchor_fails(self) -> None:
        self.write_minimal()
        readme = (self.root / "README.md").read_text(encoding="utf-8")
        (self.root / "README.md").write_text(readme.replace("supported.md", "supported.md#missing"), encoding="utf-8")
        errors = surface_errors(self.root)
        self.assertTrue(any("broken anchor" in error for error in errors), errors)

    def test_missing_standalone_browser_profile_fails_despite_mixed_profile(self) -> None:
        self.write_minimal()
        self.write_supported("Chromium 156.0.8078.4, ", "")
        errors = surface_errors(self.root)
        self.assertTrue(any("omits browser profile Chromium" in error for error in errors), errors)

    def test_longer_engine_version_does_not_satisfy_pin(self) -> None:
        self.write_minimal()
        self.write_supported("Godot 4.3 and Godot 4.7.2", "Godot 4.3.1 and Godot 4.7.2")
        errors = surface_errors(self.root)
        self.assertTrue(any("engine pins" in error for error in errors), errors)

    def test_fake_browser_version_fails(self) -> None:
        self.write_minimal()
        self.write_supported("Firefox 157.0", "Firefox 999.0")
        errors = surface_errors(self.root)
        self.assertTrue(any("omits pinned browser Firefox 157.0" in error for error in errors), errors)

    def test_missing_scope_row_fails(self) -> None:
        self.write_minimal()
        self.write_supported("| Driver | demo |\n", "")
        errors = surface_errors(self.root)
        self.assertTrue(any("omits row Driver" in error for error in errors), errors)

    def test_empty_evidence_tables_fail(self) -> None:
        self.write_minimal()
        contract = self.root / "docs/native-launch-contract.md"
        contract.write_text(contract.read_text(encoding="utf-8").replace("| Linux | host |\n", ""), encoding="utf-8")
        matrix = self.root / "docs/native-browser-matrix.md"
        matrix.write_text(matrix.read_text(encoding="utf-8").replace("### Same-candidate ", "### Historical "), encoding="utf-8")
        errors = surface_errors(self.root)
        self.assertTrue(any("target qualification table has no targets" in error for error in errors), errors)
        self.assertTrue(any("browser matrix has no same-candidate profiles" in error for error in errors), errors)


if __name__ == "__main__":
    unittest.main()
