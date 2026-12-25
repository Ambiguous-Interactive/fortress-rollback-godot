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
SELF_CHECK_FILES = {
    "project.godot",
    "scripts/reference/onboarding_smoke.py",
    "scripts/benchmark_session_hot_path.gd",
}


def is_user_document(path: str) -> bool:
    if path in USER_DOCUMENTS:
        return True
    return path.startswith("experiments/") and path.endswith(".md")


def classify(files: list[str]) -> dict[str, bool]:
    runtime = any(path.startswith(RUNTIME_PREFIXES) for path in files)
    user_visible = runtime or any(is_user_document(path) or path in SELF_CHECK_FILES for path in files)
    return {"runtime": runtime, "user_visible": user_visible, "verification_only": not user_visible}


def parse_log(text: str) -> list[dict]:
    commits = []
    for record in text.split(RECORD_SEPARATOR):
        lines = [line.rstrip("\r") for line in record.splitlines()]
        if not lines or not lines[0].strip():
            continue
        fields = lines[0].split(FIELD_SEPARATOR)
        if len(fields) != 3:
            raise ValueError(f"unexpected git log record header: {lines[0]!r}")
        sha, subject, date = fields
        files = [line.strip() for line in lines[1:] if line.strip()]
        commits.append({"sha": sha, "subject": subject, "date": date, "files": files})
    return commits


def summarize(commits: list[dict]) -> dict:
    annotated = []
    runtime_changes = 0
    user_visible_changes = 0
    verification_only_changes = 0
    for commit in commits:
        flags = classify(commit.get("files", []))
        item = {**commit, **flags}
        annotated.append(item)
        runtime_changes += int(flags["runtime"])
        user_visible_changes += int(flags["user_visible"])
        verification_only_changes += int(flags["verification_only"])
    healthy = user_visible_changes > 0
    return {
        "count": len(commits),
        "commits": annotated,
        "runtime_changes": runtime_changes,
        "user_visible_changes": user_visible_changes,
        "verification_only_changes": verification_only_changes,
        "health": "ok" if healthy else "replan",
        "reason": (
            "recent merges changed shipped behavior or a user-facing surface"
            if healthy
            else "no recent merge changed shipped behavior or a user-facing surface; pause feature and verification work and re-plan scope"
        ),
    }


def load_commits(root: Path, count: int) -> list[dict]:
    if count <= 0:
        raise ValueError("count must be positive")
    command = [
        "git", "-C", str(root), "log", f"-n{count}", "--diff-merges=first-parent",
        "--format=%x1e%H%x1f%s%x1f%ad", "--date=short", "--name-only",
    ]
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise ValueError(result.stderr.strip() or "git log failed")
    return parse_log(result.stdout)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--count", type=int, default=10, help="number of recent merged commits to inspect")
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--fail-on-replan", action="store_true", help="return 1 when no merge changed a user-facing surface")
    args = parser.parse_args(argv)
    report = summarize(load_commits(args.root.resolve(), args.count))
    print(json.dumps(report, indent=2, sort_keys=True))
    return 1 if args.fail_on_replan and report["health"] == "replan" else 0


if __name__ == "__main__":
    raise SystemExit(main())
