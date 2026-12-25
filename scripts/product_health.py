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
    if not isinstance(files, (list, tuple)) or any(not isinstance(path, str) or not path for path in files):
        raise ValueError("commit files must be a list of nonempty paths")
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
        if len(fields) != 3 or any(not field.strip() for field in fields):
            raise ValueError(f"unexpected git log record header: {lines[0]!r}")
        sha, subject, date = (field.strip() for field in fields)
        files = [line.strip() for line in lines[1:] if line.strip()]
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
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--fail-on-replan", action="store_true", help="return 1 when no merge changed a user-facing surface")
    args = parser.parse_args(argv)
    try:
        report = summarize(load_commits(args.root.resolve(), args.count))
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"[product-health] FAILED: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2, sort_keys=True))
    return 1 if args.fail_on_replan and report["health"] == "replan" else 0


if __name__ == "__main__":
    raise SystemExit(main())
