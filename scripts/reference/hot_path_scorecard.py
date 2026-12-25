#!/usr/bin/env python3
"""Run the session hot-path benchmark and write a validated scorecard receipt."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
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


def parse_report(output: str) -> dict:
    start = output.find("{")
    if start < 0:
        raise ValueError("benchmark output contains no JSON report")
    report = json.loads(output[start:])
    if not isinstance(report, dict) or not REQUIRED_KEYS <= set(report):
        raise ValueError("benchmark report is missing required keys")
    if not isinstance(report["engine"], str) or not report["engine"]:
        raise ValueError("benchmark report is missing the engine string")
    for name in ("snapshot", "snapshot_read"):
        entry = report[name]
        if not isinstance(entry, dict) or not isinstance(entry.get("p50_us"), int):
            raise ValueError(f"benchmark report missing p50 for {name}")
    reports = report["reports"]
    if not isinstance(reports, list) or sorted(entry.get("players") for entry in reports) != [2, 4, 8]:
        raise ValueError("benchmark report must cover players 2, 4 and 8")
    for entry in reports:
        for workload in WORKLOADS:
            value = entry.get(workload)
            if not isinstance(value, dict) or not isinstance(value.get("p50_us"), int):
                raise ValueError(f"benchmark report missing p50 for {entry.get('players')}-player {workload}")
    return report


def summarize(report: dict, duration_ms: int) -> dict:
    return {
        "passed": True,
        "engine": report["engine"],
        "duration_ms": duration_ms,
        "snapshot_p50_us": report["snapshot"]["p50_us"],
        "snapshot_read_p50_us": report["snapshot_read"]["p50_us"],
        "workloads": {
            str(entry["players"]): {workload: entry[workload]["p50_us"] for workload in WORKLOADS}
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
        command = [str(engine), "--headless", "--path", str(root), "--script", str(BENCHMARK)]
        started = time.monotonic()
        process = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=240, check=False)
        output_text = (process.stdout or "") + (process.stderr or "")
        duration_ms = int((time.monotonic() - started) * 1000)
        if process.returncode != 0:
            raise ValueError(f"hot-path benchmark failed (exit {process.returncode}): {' | '.join(output_text.strip().splitlines()[-5:])}")
        report = parse_report(output_text)
        receipt = {"passed": True, "duration_ms": duration_ms, "report": report}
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
