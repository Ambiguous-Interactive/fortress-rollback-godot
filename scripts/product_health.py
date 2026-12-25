#!/usr/bin/env python3
"""Report whether recent merges changed shipped behavior or a user-facing surface."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
RECORD_SEPARATOR = "\x1e"
FIELD_SEPARATOR = "\x1f"
RUNTIME_PREFIXES = ("addons/", "examples/", "experiments/gdextension/")
USER_DOCUMENTS = frozenset({
    "README.md",
    "docs/diagnostic-reproduction.md",
    "docs/diagnostic-viewer.md",
    "docs/integration.md",
    "docs/native-backend-migration.md",
    "docs/native-launch-contract.md",
    "docs/offline-example.md",
    "docs/online-example.md",
    "docs/package.md",
    "docs/peer-example.md",
    "docs/peer-expert.md",
    "docs/peer-session.md",
    "docs/session.md",
    "docs/signalfish-fallback.md",
    "docs/signalfish-membership.md",
    "docs/signalfish-relay.md",
    "docs/signalfish-webrtc.md",
    "docs/spectators.md",
    "docs/supported.md",
    "docs/user-journeys.md",
})
SELF_CHECK_FILES = {"project.godot"}


def is_user_document(path: str) -> bool:
    if path in USER_DOCUMENTS:
        return True
    return path.startswith("experiments/") and path.endswith(".md")


def classify(files: list[str]) -> dict[str, bool]:
    if not isinstance(files, (list, tuple)) or any(not isinstance(path, str) or not path for path in files):
        raise ValueError("commit files must be a list of nonempty paths")
    runtime = any(path.startswith(RUNTIME_PREFIXES) for path in files)
    user_visible = runtime or any(is_user_document(path) or path in SELF_CHECK_FILES for path in files)
    return {"runtime": runtime, "user_visible": user_visible, "verification_only": not user_visible}


def _decode_git_path(value: str) -> str:
    if len(value) < 2 or value[0] != '"' or value[-1] != '"':
        return value
    body = value[1:-1]
    output = bytearray()
    index = 0
    escapes = {"a": 7, "b": 8, "t": 9, "n": 10, "v": 11, "f": 12, "r": 13, '"': 34, "\\": 92}
    while index < len(body):
        char = body[index]
        if char != "\\":
            output.extend(char.encode("utf-8"))
            index += 1
            continue
        index += 1
        if index >= len(body):
            raise ValueError("invalid quoted git path")
        escape = body[index]
        index += 1
        if escape in escapes:
            output.append(escapes[escape])
        elif escape in "01234567":
            digits = escape
            while index < len(body) and len(digits) < 3 and body[index] in "01234567":
                digits += body[index]
                index += 1
            output.append(int(digits, 8) & 255)
        else:
            raise ValueError(f"invalid quoted git path escape: {escape!r}")
    try:
        return output.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError("quoted git path is not valid UTF-8") from exc


def parse_log(text: str) -> list[dict]:
    commits = []
    for record in text.split(RECORD_SEPARATOR):
        lines = [line.rstrip("\r") for line in record.splitlines()]
        if not lines or not lines[0].strip():
            continue
        fields = lines[0].split(FIELD_SEPARATOR)
        if len(fields) != 3 or any(not field.strip() for field in fields):
            raise ValueError(f"unexpected git log record header: {lines[0]!r}")
        sha, subject, date = (field.strip() for field in fields)
        files = [_decode_git_path(line.strip()) for line in lines[1:] if line.strip()]
        commits.append({"sha": sha, "subject": subject, "date": date, "files": files})
    return commits


def summarize(commits: list[dict]) -> dict:
    annotated = []
    runtime_changes = 0
    user_visible_changes = 0
    verification_only_changes = 0
    for commit in commits:
        if not isinstance(commit, dict):
            raise ValueError("commit record must be an object")
        flags = classify(commit.get("files", []))
        item = {**commit, **flags}
        annotated.append(item)
        runtime_changes += int(flags["runtime"])
        user_visible_changes += int(flags["user_visible"])
        verification_only_changes += int(flags["verification_only"])
    newest_five = annotated[:5]
    newest_five_visible = sum(int(commit["user_visible"]) for commit in newest_five)
    healthy = user_visible_changes > 0 and newest_five_visible > 0
    if user_visible_changes == 0:
        reason = "no recent merge changed shipped behavior or a user-facing surface; pause feature and verification work and re-plan scope"
    elif newest_five_visible == 0:
        reason = "the newest five merges changed no shipped behavior or a user-facing surface; pause feature and verification work and re-plan scope"
    else:
        reason = "recent merges changed shipped behavior or a user-facing surface"
    return {
        "count": len(commits),
        "commits": annotated,
        "runtime_changes": runtime_changes,
        "user_visible_changes": user_visible_changes,
        "newest_five_user_visible_changes": newest_five_visible,
        "verification_only_changes": verification_only_changes,
        "health": "ok" if healthy else "replan",
        "reason": reason,
    }


def load_commits(root: Path, count: int, revision: str = "origin/main") -> list[dict]:
    if count <= 0:
        raise ValueError("count must be positive")
    if not isinstance(revision, str) or not revision.strip() or revision.startswith("-"):
        raise ValueError("revision must be a nonempty branch or commit name")
    command = [
        "git", "-C", str(root), "-c", "core.quotePath=false", "log", f"-n{count}",
        "--first-parent", "--diff-merges=first-parent", "--no-renames",
        "--format=%x1e%H%x1f%s%x1f%ad", "--date=short", "--name-only", revision, "--",
    ]
    result = subprocess.run(command, capture_output=True, check=False)
    stderr = result.stderr if isinstance(result.stderr, str) else (result.stderr or b"").decode("utf-8", errors="replace")
    if result.returncode != 0:
        raise ValueError(stderr.strip() or "git log failed")
    stdout = result.stdout
    if isinstance(stdout, bytes):
        try:
            stdout = stdout.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise ValueError("git log output is not valid UTF-8") from exc
    return parse_log(stdout)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--count", type=int, default=10, help="number of recent merged commits to inspect")
    parser.add_argument("--ref", default="origin/main", help="merged-history ref to inspect (default: origin/main)")
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--fail-on-replan", action="store_true", help="return 1 when no merge changed a user-facing surface")
    args = parser.parse_args(argv)
    try:
        report = summarize(load_commits(args.root.resolve(), args.count, args.ref))
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"[product-health] FAILED: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2, sort_keys=True))
    return 1 if args.fail_on_replan and report["health"] == "replan" else 0


if __name__ == "__main__":
    raise SystemExit(main())
