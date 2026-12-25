#!/usr/bin/env python3
"""Run the documented addon-plus-example onboarding flow in a clean project."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
FORGE_SCRIPTS = ROOT / "scripts"
for _path in (Path(__file__).resolve().parent, FORGE_SCRIPTS):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

from engine_path import resolve_engine  # noqa: E402
from package_addon import snapshot  # noqa: E402

MARKER_PREFIX = "FORTRESS_ONBOARDING_OK"
EXAMPLE_NAMES = ("offline", "integration", "peer")
ENGINE_ERROR = re.compile(r"^\s*(?:SCRIPT ERROR:|ERROR:|Parse Error:|Failed to load script)\s*(.*)$", re.MULTILINE)
PROJECT = """config_version=5

[application]
config/name="Fortress Onboarding Smoke"
config/features=PackedStringArray("4.3", "GL Compatibility")

[physics]
physics_ticks_per_second=60
common/physics_interpolation=false

[rendering]
renderer/rendering_method="gl_compatibility"
renderer/rendering_method.mobile="gl_compatibility"
"""
SMOKE_SCRIPT = """extends SceneTree

const Loop = preload("res://examples/integration/loop.gd")
const Game = preload("res://examples/integration/game.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const SCENES: Array[String] = [
	"res://examples/offline/offline.tscn",
	"res://examples/integration/integration.tscn",
	"res://examples/peer/peer.tscn",
]
const FRAMES: int = 30


func _initialize() -> void:
	for path: String in SCENES:
		var scene: PackedScene = load(path) as PackedScene
		if scene == null:
			print("FORTRESS_ONBOARDING_FAIL scene " + path)
			quit(1)
			return
		var node: Node = scene.instantiate()
		if node == null:
			print("FORTRESS_ONBOARDING_FAIL instantiate " + path)
			quit(1)
			return
		node.free()
	var loop: RefCounted = Loop.new(0)
	if loop.start() != Types.Code.OK:
		print("FORTRESS_ONBOARDING_FAIL start")
		quit(1)
		return
	for frame: int in FRAMES:
		var remote: PackedByteArray = PackedByteArray([Game.RIGHT if frame % 5 < 3 else 0])
		if loop.session.receive_input(1, frame, remote).code != Types.Code.OK:
			print("FORTRESS_ONBOARDING_FAIL receive")
			quit(1)
			return
		var buttons: int = Game.RIGHT if frame % 3 < 2 else 0
		var code: int = loop.tick((frame + 1) * 16667, buttons)
		if code != Types.Code.OK and code != Types.Code.PREDICTION_STALL:
			print("FORTRESS_ONBOARDING_FAIL tick %d" % code)
			quit(1)
			return
	if loop.game.frame != FRAMES or loop.session.status().reason != Types.Code.OK:
		print("FORTRESS_ONBOARDING_FAIL result frame=%d" % loop.game.frame)
		quit(1)
		return
	print("FORTRESS_ONBOARDING_OK engine=%s frames=%d" % [Engine.get_version_info()["string"], FRAMES])
	quit(0)
"""


def stage_project(root: Path, project: Path) -> dict[str, int]:
    """Write only runtime addon files, the three offline examples and a minimal project."""
    runtime = snapshot(root)
    for name, data in runtime.items():
        destination = project / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)
    example_files = 0
    for example in EXAMPLE_NAMES:
        source = root / "examples" / example
        if not source.is_dir():
            raise ValueError(f"example directory missing: {source}")
        shutil.copytree(source, project / "examples" / example)
        example_files += sum(1 for path in (project / "examples" / example).rglob("*") if path.is_file())
    (project / "project.godot").write_text(PROJECT, encoding="utf-8")
    (project / "onboarding_smoke.gd").write_text(SMOKE_SCRIPT, encoding="utf-8")
    return {"runtime_files": len(runtime), "example_files": example_files, "files": len(runtime) + example_files + 2}


def _write_receipt(output: Path | None, payload: dict) -> None:
    if output is None:
        return
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def _fail(output: Path | None, message: str) -> None:
    _write_receipt(output, {"passed": False, "failure": message})
    raise ValueError(message)


def run(root: Path, godot: Path | str, output: Path | None = None) -> dict:
    """Stage and run the clean-project onboarding flow, raising on any failure."""
    root = root.resolve()
    _write_receipt(output, {"passed": False, "failure": "in_progress"})
    started = time.monotonic()
    scratch_root = root / ".cache" / "scratch"
    scratch_root.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(prefix="onboarding-smoke-", dir=scratch_root) as temporary:
            project = Path(temporary) / "project"
            project.mkdir()
            staged = stage_project(root, project)
            engine = resolve_engine(godot)
            commands = [
                [str(engine), "--headless", "--path", str(project), "--editor", "--import"],
                [str(engine), "--headless", "--path", str(project), "--script", "res://onboarding_smoke.gd"],
            ]
            outputs = []
            for command in commands:
                timeout = 120 if "--import" in command else 60
                process = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=timeout, check=False)
                combined = (process.stdout or "") + (process.stderr or "")
                outputs.append(combined)
                if process.returncode != 0:
                    _fail(output, f"clean-project command failed (exit {process.returncode}): {' '.join(command)}")
                if ENGINE_ERROR.search(combined):
                    _fail(output, f"clean-project engine error: {ENGINE_ERROR.search(combined).group(1).strip()}")
            smoke_output = outputs[-1]
            match = re.search(r"^FORTRESS_ONBOARDING_OK engine=(.+?) frames=(\d+)$", smoke_output, re.MULTILINE)
            if match is None:
                tail = " | ".join(line.strip() for line in smoke_output.strip().splitlines()[-5:])
                _fail(output, f"clean-project smoke marker FORTRESS_ONBOARDING_OK missing: {tail}")
            if int(match.group(2)) != 30:
                _fail(output, f"clean-project smoke frame count mismatch: {match.group(2)}")
            duration_ms = int((time.monotonic() - started) * 1000)
            report = {
                "passed": True,
                "engine": match.group(1),
                "commands": len(commands),
                "files": staged["files"],
                "runtime_files": staged["runtime_files"],
                "example_files": staged["example_files"],
                "duration_ms": duration_ms,
                "marker": MARKER_PREFIX,
            }
            _write_receipt(output, report)
            return report
    except Exception as exc:
        _write_receipt(output, {"passed": False, "failure": str(exc)})
        raise


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, help="engine name on PATH or a path to it")
    parser.add_argument("--output", type=Path, help="optional receipt JSON path")
    args = parser.parse_args(argv)
    try:
        report = run(ROOT, args.godot, args.output)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"[onboarding-smoke] FAILED: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
