#!/usr/bin/env python3
"""Run the documented addon-plus-example onboarding flow in a clean project."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
FORGE_SCRIPTS = ROOT / "scripts"
for _path in (Path(__file__).resolve().parent, FORGE_SCRIPTS):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

from clean_project import stage_project as stage_clean_project  # noqa: E402
from engine_path import resolve_engine  # noqa: E402

MARKER_PREFIX = "FORTRESS_ONBOARDING_OK"
ENGINE_ERROR = re.compile(r"^\s*(?:SCRIPT ERROR:|ERROR:|Parse Error:|Failed to load script)\s*(.*)$", re.MULTILINE)
SMOKE_SCRIPT = """extends SceneTree

const Loop = preload("res://examples/integration/loop.gd")
const Game = preload("res://examples/integration/game.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const SCENES: Array[String] = [
	"res://examples/offline/offline.tscn",
	"res://examples/integration/integration.tscn",
	"res://examples/peer/peer.tscn",
	"res://examples/spectator/spectator.tscn",
	"res://examples/online/online.tscn",
	"res://examples/online/replay.tscn",
	"res://examples/online/diagnostic.tscn",
]
const FRAMES: int = 30
const SCENE_TICKS: int = 180


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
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
		root.add_child(node)
		if not _started(path, node):
			print("FORTRESS_ONBOARDING_FAIL startup " + path)
			quit(1)
			return
		var advanced: bool = false
		for _tick: int in SCENE_TICKS:
			await physics_frame
			if _advanced(path, node):
				advanced = true
				break
		if not advanced:
			print("FORTRESS_ONBOARDING_FAIL gameplay " + path)
			quit(1)
			return
		root.remove_child(node)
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


func _started(path: String, node: Node) -> bool:
	if path == "res://examples/offline/offline.tscn":
		return node.get("_driver") != null and node.get_node_or_null("OfflineControls/Pause") != null
	if path == "res://examples/integration/integration.tscn":
		var demo: RefCounted = node.get("_demo") as RefCounted
		if demo == null or demo.get("loop") == null:
			return false
		return int(node.get("_code")) == Types.Code.OK and node.get_node_or_null("MatchControls") != null
	if path == "res://examples/peer/peer.tscn":
		var match_state: RefCounted = node.get("_match") as RefCounted
		if match_state == null:
			return false
		var sessions: Variant = match_state.get("sessions")
		return sessions is Array and sessions.size() == 2 and int(match_state.get("failure")) == 0 and node.get_node_or_null("PeerControls") != null
	if path == "res://examples/spectator/spectator.tscn":
		var demo: RefCounted = node.get("demo") as RefCounted
		if demo == null or demo.get("host") == null or demo.get("viewer") == null:
			return false
		return int(node.get("_code")) == Types.Code.OK and node.get_node_or_null("SpectatorControls") != null
	if path == "res://examples/online/online.tscn":
		var controller: RefCounted = node.get("controller") as RefCounted
		if controller == null or node.get("_status") == null:
			return false
		return str(controller.get("state")) == "offline" and node.get("create_button") != null and node.get("join_button") != null
	if path == "res://examples/online/replay.tscn":
		return node.get("viewer") != null and node.get("_open_button") != null and node.get("_status") != null
	if path == "res://examples/online/diagnostic.tscn":
		return node.get("viewer") != null and node.get("_play") != null and node.get("_status") != null
	return false


func _advanced(path: String, node: Node) -> bool:
	if path == "res://examples/offline/offline.tscn":
		var simulation: RefCounted = node.get("_simulation") as RefCounted
		return simulation != null and int(simulation.get("frame")) > 0
	if path == "res://examples/integration/integration.tscn":
		var demo: RefCounted = node.get("_demo") as RefCounted
		if demo == null:
			return false
		var loop: RefCounted = demo.get("loop") as RefCounted
		if loop == null:
			return false
		var game: RefCounted = loop.get("game") as RefCounted
		return game != null and int(game.get("frame")) > 0
	if path == "res://examples/peer/peer.tscn":
		var match_state: RefCounted = node.get("_match") as RefCounted
		if match_state == null:
			return false
		var games: Variant = match_state.get("games")
		return games is Array and games.size() == 2 and int(games[0].get("frame")) > 0 and int(games[1].get("frame")) > 0
	if path == "res://examples/spectator/spectator.tscn":
		var demo: RefCounted = node.get("demo") as RefCounted
		if demo == null:
			return false
		var host: RefCounted = demo.get("host") as RefCounted
		var game: RefCounted = demo.get("game") as RefCounted
		if host == null or game == null:
			return false
		var loop: RefCounted = host.get("loop") as RefCounted
		if loop == null:
			return false
		var host_game: RefCounted = loop.get("game") as RefCounted
		return host_game != null and int(host_game.get("frame")) > 0 and int(game.get("frame")) > 0
	if path == "res://examples/online/online.tscn":
		var controller: RefCounted = node.get("controller") as RefCounted
		var online_status: Label = node.get("_status") as Label
		if controller == null or online_status == null:
			return false
		var online_message: String = str(controller.get("message"))
		return (
			str(controller.get("state")) == "offline" and online_message.contains("SignalFish SDK")
			and online_status.text.contains("Offline") and online_status.text.contains(online_message)
		)
	if path == "res://examples/online/replay.tscn":
		var replay_viewer: RefCounted = node.get("viewer") as RefCounted
		var replay_status: Label = node.get("_status") as Label
		if replay_viewer == null or replay_status == null:
			return false
		var replay_message: String = str(replay_viewer.get("message"))
		return replay_message.contains("Open an online or spectator") and replay_status.text.contains(replay_message)
	if path == "res://examples/online/diagnostic.tscn":
		var diagnostic_viewer: RefCounted = node.get("viewer") as RefCounted
		var diagnostic_status: Label = node.get("_status") as Label
		if diagnostic_viewer == null or diagnostic_status == null:
			return false
		var diagnostic_message: String = str(diagnostic_viewer.get("message"))
		return diagnostic_message.contains("Open a canonical diagnostic") and diagnostic_status.text.contains(diagnostic_message)
	return false
"""


def stage_project(root: Path, project: Path, archive: Path | None = None) -> dict[str, int | str]:
    """Write runtime addon files, the local examples, a minimal project and the smoke script."""
    staged = stage_clean_project(project, source=root, archive=archive)
    (project / "onboarding_smoke.gd").write_text(SMOKE_SCRIPT, encoding="utf-8")
    staged["files"] += 1
    return staged


def _write_receipt(output: Path | None, payload: dict) -> None:
    if output is None:
        return
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def _fail(output: Path | None, message: str) -> None:
    _write_receipt(output, {"passed": False, "failure": message})
    raise ValueError(message)


def run(root: Path, godot: Path | str, output: Path | None = None, *, archive: Path | None = None) -> dict:
    """Stage and run the clean-project onboarding flow, raising on any failure."""
    root = root.resolve()
    _write_receipt(output, {"passed": False, "failure": "in_progress"})
    started = time.monotonic()
    scratch_root = root / ".cache" / "scratch"
    scratch_root.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(prefix="onboarding-smoke-", dir=scratch_root) as temporary:
            project = Path(temporary) / "project"
            staged = stage_project(root, project, archive)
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
                    tail = " | ".join(combined.strip().splitlines()[-5:])
                    _fail(output, f"clean-project command failed (exit {process.returncode}): {tail}")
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
            if "archive_sha256" in staged:
                report["archive_sha256"] = staged["archive_sha256"]
            _write_receipt(output, report)
            return report
    except Exception as exc:
        _write_receipt(output, {"passed": False, "failure": str(exc)})
        raise


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, help="engine name on PATH or a path to it")
    parser.add_argument("--output", type=Path, help="optional receipt JSON path")
    parser.add_argument("--archive", type=Path, help="candidate addon archive built from this checkout")
    args = parser.parse_args(argv)
    try:
        report = run(ROOT, args.godot, args.output, archive=args.archive)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"[onboarding-smoke] FAILED: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
