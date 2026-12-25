#!/usr/bin/env python3
"""Validate the developer journey scorecard in docs/user-journeys.md."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
JOURNEYS = Path("docs/user-journeys.md")
REQUIRED_JOURNEYS = (
    "Offline sync-test",
    "Effects integration example",
    "In-process peer session",
    "Browser online room",
    "Record and play replay",
    "Spectator playback",
    "Diagnostics and desync artifacts",
    "Native backend",
)
STATUSES = ("ready", "partial", "planned")
COLUMNS = ("Journey", "Status", "Try it", "Acceptance evidence", "Gap owner")
PATH_IN_TEXT_RE = re.compile(
    r"(?<![A-Za-z0-9_./-])(?:res://)?[A-Za-z0-9_./-]+\.(?:gd|py|md|tscn|json|sh|cjs|yml|yaml|txt)(?![A-Za-z0-9_./-])"
)
MAKE_RE = re.compile(r"\bmake\s+([a-z][a-z0-9-]*)")
ISSUE_RE = re.compile(r"#\d+")
LINK_RE = re.compile(r"\[[^\]]*\]\(([^)\s]+)\)")
SKIP_LINK_PREFIXES = ("http://", "https://", "mailto:")
URL_RE = re.compile(r"(?:https?|mailto):[^\s`]+")
TARGET_RE = re.compile(r"^([A-Za-z0-9][A-Za-z0-9_.-]*):(?!=)", re.MULTILINE)
# Common English words after "make" in unbackticked prose are not command
# targets. Backticked commands are always validated against the Makefile.
MAKE_PROSE_WORDS = frozenset({
    "a", "an", "the", "this", "that", "these", "those", "it", "them",
    "sure", "sense", "progress", "change", "changes", "room", "space",
    "work", "use", "way", "ways", "both", "all", "one", "more", "less",
})
FENCE_RE = re.compile(r"^(`{3,}|~{3,})(.*)$")


def _normalize(cell: str) -> str:
    return cell.strip().strip("*` ")


def _cells(line: str) -> list[str]:
    return [cell.strip() for cell in line.strip().strip("|").split("|")]


def _make_targets(root: Path) -> set[str]:
    makefile = root / "Makefile"
    if not makefile.is_file():
        return set()
    return set(TARGET_RE.findall(makefile.read_text(encoding="utf-8")))


def _strip_urls(text: str) -> str:
    return URL_RE.sub("", text)


def _strip_links(text: str) -> str:
    return LINK_RE.sub("", text)


def _path_errors(root: Path, journey: str, text: str) -> list[str]:
    errors = []
    for path in PATH_IN_TEXT_RE.findall(_strip_links(_strip_urls(text))):
        relative = path.removeprefix("res://")
        if not (root / relative).is_file():
            errors.append(f"{journey}: missing file {path}")
    return errors


def _slug(heading: str) -> str:
    text = re.sub(r"[`*]", "", heading).strip().lower()
    text = re.sub(r"[^\w\s-]", "", text)
    return re.sub(r"\s+", "-", text)


def _md_anchors(path: Path) -> set[str]:
    anchors: set[str] = set()
    fence_char = ""
    fence_length = 0
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.lstrip()
        fence = FENCE_RE.match(stripped)
        if fence_char:
            if fence and fence.group(1)[0] == fence_char and len(fence.group(1)) >= fence_length and not fence.group(2).strip():
                fence_char = ""
                fence_length = 0
            continue
        if fence:
            fence_char = fence.group(1)[0]
            fence_length = len(fence.group(1))
            continue
        match = re.match(r"^#{1,6}\s+(.+?)\s*$", line)
        if not match:
            continue
        base = _slug(match.group(1))
        candidate = base
        suffix = 1
        while candidate in anchors:
            candidate = f"{base}-{suffix}"
            suffix += 1
        anchors.add(candidate)
    return anchors


def _make_errors(journey: str, text: str, targets: set[str]) -> list[str]:
    errors = []
    raw = re.sub(r"`[^`]*`", "", _strip_links(_strip_urls(text)))
    for target in MAKE_RE.findall(raw):
        if target in MAKE_PROSE_WORDS:
            continue
        if target not in targets:
            errors.append(f"{journey}: missing make target {target}")
    return errors


def _fenced_lines(text: str):
    fence_char = ""
    fence_length = 0
    for line in text.splitlines():
        fence = FENCE_RE.match(line.lstrip())
        if fence_char:
            if fence and fence.group(1)[0] == fence_char and len(fence.group(1)) >= fence_length and not fence.group(2).strip():
                fence_char = ""
                fence_length = 0
            else:
                yield line
        elif fence:
            fence_char = fence.group(1)[0]
            fence_length = len(fence.group(1))


def _non_fenced_lines(text: str):
    fence_char = ""
    fence_length = 0
    for line in text.splitlines():
        fence = FENCE_RE.match(line.lstrip())
        if fence_char:
            if fence and fence.group(1)[0] == fence_char and len(fence.group(1)) >= fence_length and not fence.group(2).strip():
                fence_char = ""
                fence_length = 0
            continue
        if fence:
            fence_char = fence.group(1)[0]
            fence_length = len(fence.group(1))
            continue
        yield line


def check(root: Path) -> list[str]:
    root = root.resolve()
    document = root / JOURNEYS
    if not document.is_file():
        return [f"scorecard missing: {JOURNEYS}"]
    text = document.read_text(encoding="utf-8")
    errors: list[str] = []
    if len([line for line in text.splitlines() if line.startswith("# ")]) != 1:
        errors.append("scorecard must have exactly one H1")
    lines = text.splitlines()
    header: list[str] | None = None
    separator_seen = False
    rows: list[dict[str, str]] = []
    table_done = False
    for number, line in enumerate(lines, 1):
        stripped = line.strip()
        if not stripped.startswith("|"):
            if header is not None and rows:
                table_done = True
            if table_done:
                continue
            continue
        if table_done:
            continue
        cells = _cells(stripped)
        if header is None:
            header = cells
            if tuple(header) != COLUMNS:
                errors.append(f"line {number}: expected columns {', '.join(COLUMNS)}")
                break
            continue
        if not separator_seen:
            if len(cells) == len(COLUMNS) and all(re.fullmatch(r":?-{3,}:?", cell.replace(" ", "")) for cell in cells):
                separator_seen = True
                continue
            errors.append(f"line {number}: journey table must have a separator row after the header")
            separator_seen = True
        if len(cells) != len(COLUMNS):
            errors.append(f"line {number}: expected {len(COLUMNS)} columns, got {len(cells)}")
            continue
        rows.append(dict(zip(COLUMNS, cells)))
    if header is None:
        return errors + ["scorecard has no journey table"]

    targets = _make_targets(root)
    seen: dict[str, int] = {}
    for row in rows:
        journey = _normalize(row["Journey"])
        seen[journey] = seen.get(journey, 0) + 1
        status = _normalize(row["Status"]).lower()
        row_text = " | ".join(row.values())
        if status not in STATUSES:
            errors.append(f"{journey}: invalid status {row['Status']!r}; expected one of {', '.join(STATUSES)}")
        if not row["Try it"].strip():
            errors.append(f"{journey}: missing entry point in 'Try it'")
        if not row["Acceptance evidence"].strip():
            errors.append(f"{journey}: missing acceptance evidence")
        errors.extend(_path_errors(root, journey, row_text))
        errors.extend(_make_errors(journey, row_text, targets))
        if status == "ready":
            evidence_paths = [path.removeprefix("res://") for path in PATH_IN_TEXT_RE.findall(_strip_links(_strip_urls(row["Acceptance evidence"])))]
            if not any(path.startswith(("tests/", "scripts/")) for path in evidence_paths):
                errors.append(f"{journey}: ready journey requires tests/ or scripts/ acceptance evidence")
        if status in ("partial", "planned") and not ISSUE_RE.search(row["Gap owner"]):
            errors.append(f"{journey}: {status} journey requires a gap issue in 'Gap owner'")
        if not row["Gap owner"].strip():
            errors.append(f"{journey}: missing gap owner (use an issue or '—')")

    required = set(REQUIRED_JOURNEYS)
    for journey in REQUIRED_JOURNEYS:
        if seen.get(journey, 0) == 0:
            errors.append(f"missing required journey: {journey}")
    for journey, count in seen.items():
        if count > 1:
            errors.append(f"duplicate journey: {journey}")
        if journey not in required:
            errors.append(f"unknown journey (add it to REQUIRED_JOURNEYS): {journey}")

    for match in LINK_RE.finditer(text):
        target = match.group(1)
        if target.startswith(SKIP_LINK_PREFIXES):
            continue
        relative, _, anchor = target.partition("#")
        resolved = (document.parent / relative).resolve() if relative else document
        if not resolved.exists():
            errors.append(f"broken link -> {target}")
            continue
        if anchor and resolved.suffix.lower() == ".md" and anchor not in _md_anchors(resolved):
            errors.append(f"broken anchor -> {target}")
    for line in _fenced_lines(text):
        for target in MAKE_RE.findall(_strip_urls(line)):
            if target not in targets:
                errors.append(f"fenced block: missing make target {target}")
    for token in re.findall(r"`([^`]+)`", "\n".join(_non_fenced_lines(text))):
        for target in MAKE_RE.findall(_strip_urls(token)):
            if target not in targets:
                errors.append(f"inline code: missing make target {target}")
    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", nargs="?", type=Path, default=ROOT)
    args = parser.parse_args(argv)
    errors = check(args.root)
    if errors:
        for error in errors:
            print(f"[user-journeys] ERROR: {error}", file=sys.stderr)
        print(f"[user-journeys] FAILED with {len(errors)} error(s)", file=sys.stderr)
        return 1
    print(f"[user-journeys] OK: {JOURNEYS} covers {len(REQUIRED_JOURNEYS)} required journeys")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
