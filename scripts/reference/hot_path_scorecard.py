#!/usr/bin/env python3
"""Run the session hot-path benchmark and write a validated scorecard receipt."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
for _path in (Path(__file__).resolve().parent, ROOT / "scripts"):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

from engine_path import resolve_engine  # noqa: E402

BENCHMARK = Path("scripts/benchmark_session_hot_path.gd")
REQUIRED_KEYS = {"engine", "state_bytes", "frames", "samples", "window", "snapshot", "snapshot_read", "reports"}
WORKLOADS = ("steady", "rollback", "codec", "driver", "driver_local")
ENGINE_ERROR = re.compile(r"^\s*(?:SCRIPT ERROR:|ERROR:|Parse Error:|Failed to load script)\s*(.*)$", re.MULTILINE)


def _positive_int(value: object) -> bool:
    return type(value) is int and value > 0


def _nonnegative_int(value: object) -> bool:
    return type(value) is int and value >= 0


def _metric(entry: object, name: str) -> dict:
    if not isinstance(entry, dict):
        raise ValueError(f"benchmark report missing metric for {name}")
    for field in ("p50_us", "p95_us", "p99_us"):
        if not _positive_int(entry.get(field)):
            raise ValueError(f"benchmark report missing valid {field} for {name}")
    if not entry["p50_us"] <= entry["p95_us"] <= entry["p99_us"]:
        raise ValueError(f"benchmark report has unordered percentiles for {name}")
    if not _nonnegative_int(entry.get("checksum")):
        raise ValueError(f"benchmark report missing valid checksum for {name}")
    return entry


def parse_report(output: str) -> dict:
    start = output.find("{")
    if start < 0:
        raise ValueError("benchmark output contains no JSON report")
    try:
        report, _ = json.JSONDecoder().raw_decode(output[start:])
    except json.JSONDecodeError as exc:
        raise ValueError(f"benchmark output is not valid JSON: {exc}") from exc
    if not isinstance(report, dict) or not REQUIRED_KEYS <= set(report):
        raise ValueError("benchmark report is missing required keys")
    if not isinstance(report["engine"], str) or not report["engine"]:
        raise ValueError("benchmark report is missing the engine string")
    for key in ("state_bytes", "frames", "samples", "window"):
        if not _positive_int(report.get(key)):
            raise ValueError(f"benchmark report missing valid {key}")
    for name in ("snapshot", "snapshot_read"):
        _metric(report.get(name), name)
    reports = report["reports"]
    if not isinstance(reports, list) or any(not isinstance(entry, dict) for entry in reports):
        raise ValueError("benchmark report reports must be a list of objects")
    players = [entry.get("players") for entry in reports]
    if any(type(value) is not int for value in players) or sorted(players) != [2, 4, 8]:
        raise ValueError("benchmark report must cover players 2, 4 and 8")
    for entry in reports:
        for workload in WORKLOADS:
            _metric(entry.get(workload), f"{entry['players']}-player {workload}")
    return report


def _metric_summary(entry: dict) -> dict:
    return {field: entry[field] for field in ("p50_us", "p95_us", "p99_us", "checksum")}


def summarize(report: dict, duration_ms: int) -> dict:
    return {
        "passed": True,
        "engine": report["engine"],
        "duration_ms": duration_ms,
        "snapshot": _metric_summary(report["snapshot"]),
        "snapshot_read": _metric_summary(report["snapshot_read"]),
        "workloads": {
            str(entry["players"]): {workload: _metric_summary(entry[workload]) for workload in WORKLOADS}
            for entry in report["reports"]
        },
    }


def _write_receipt(output: Path | None, payload: dict) -> None:
    if output is None:
        return
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def run(root: Path, godot: Path | str, output: Path | None = None) -> dict:
    root = root.resolve()
    _write_receipt(output, {"passed": False, "failure": "in_progress"})
    try:
        engine = resolve_engine(godot)
        command = [str(engine), "--headless", "--path", str(root), "--script", f"res://{BENCHMARK.as_posix()}"]
        started = time.monotonic()
        process = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=240, check=False)
        stdout = process.stdout or ""
        stderr = process.stderr or ""
        duration_ms = int((time.monotonic() - started) * 1000)
        if process.returncode != 0:
            tail = " | ".join((stdout + "\n" + stderr).strip().splitlines()[-5:])
            raise ValueError(f"hot-path benchmark failed (exit {process.returncode}): {tail}")
        engine_error = ENGINE_ERROR.search(stdout) or ENGINE_ERROR.search(stderr)
        if engine_error:
            raise ValueError(f"hot-path benchmark engine error: {engine_error.group(1).strip()}")
        report = parse_report(stdout)
        receipt = {"passed": True, "duration_ms": duration_ms, "report": report}
        if stderr.strip():
            receipt["engine_stderr"] = stderr.strip()
        _write_receipt(output, receipt)
        return summarize(report, duration_ms)
    except Exception as exc:
        _write_receipt(output, {"passed": False, "failure": str(exc)})
        raise


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, help="engine name on PATH or a path to it")
    parser.add_argument("--output", type=Path, help="optional receipt JSON path")
    args = parser.parse_args(argv)
    try:
        summary = run(ROOT, args.godot, args.output)
    except (OSError, ValueError, subprocess.SubprocessError, json.JSONDecodeError) as exc:
        print(f"[hot-path-scorecard] FAILED: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(summary, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
