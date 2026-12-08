#!/usr/bin/env python3
"""Compile every tracked GDScript file under each pinned Godot editor.

The formatter's --verify-structure check accepts some rewrites that Godot cannot parse, and the unit suites load only
some scripts. This check loads every tracked script and compares the failures with KNOWN_FAILURES.
"""

import argparse
import collections
import os
import platform
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# The current pin imports the project first; its class cache serves both engines.
ENGINES = ("4.7.2", "4.3")
SDK = "preloads the SignalFish SDK, which only a probe's own project installs"
PROBE = "preloads files that exist only in a probe's own project"
EXTENSION = "needs the experimental GDExtension build"
# Each known failure must keep failing on a dependency. A syntax error stops Godot before it resolves dependencies,
# so a known failure that reports none has a syntax error of its own.
KNOWN_FAILURES = {
    "experiments/gdextension/bench.gd": EXTENSION,
    "experiments/gdextension/project/driver.gd": EXTENSION,
    "scripts/reference/browser/webrtc_drop.gd": PROBE,
    "scripts/reference/browser/webrtc_generation.gd": SDK,
    "scripts/reference/browser/webrtc_performance.gd": PROBE,
    "scripts/reference/browser/webrtc_recording.gd": PROBE,
    "scripts/reference/browser/webrtc_setup.gd": SDK,
    "scripts/reference/signalfish_live_probe.gd": SDK,
    "scripts/reference/signalfish_probe.gd": SDK,
    "scripts/reference/signalfish_probe_lifetime.gd": SDK,
    "scripts/reference/signalfish_probe_new_peer.gd": SDK,
    "scripts/reference/signalfish_probe_relay.gd": SDK,
    "scripts/reference/signalfish_probe_relay_controls.gd": SDK,
    "scripts/reference/signalfish_spectator_live.gd": SDK,
    "scripts/reference/signalfish_webrtc_probe.gd": SDK,
    "scripts/reference/signalfish_webrtc_probe_clock_test.gd": SDK,
    "scripts/reference/spectator_browser_host.gd": PROBE,
    "scripts/reference/spectator_browser_player.gd": SDK,
    "scripts/reference/spectator_browser_remote.gd": PROBE,
    "scripts/reference/spectator_browser_replacement.gd": PROBE,
    "scripts/reference/spectator_browser_scene.gd": PROBE,
    "scripts/reference/spectator_browser_viewer.gd": SDK,
}
# These must fail on their own syntax.
UNPARSEABLE = {"tests/runner-controls/parse_error.gd": "the runner's parse-error fixture must stay unparseable"}
SKIPPED = {"4.3": {"scripts/reference/browser/webrtc_physical.gd": "Godot 4.3 crashes when the main project loads it"}}
DEPENDENCY = re.compile(r'Preload file ".*" does not exist|Could not (?:preload|resolve) (?:resource )?script|'
                        r"Could not resolve super class path|not declared in the current scope")
ERROR = re.compile(r"SCRIPT ERROR: ([^\n]*)\n\s*at: GDScript::reload \(res://([^:\n]+):\d+\)")
LOADER = """extends SceneTree

func _init() -> void:
\tvar skipped: PackedStringArray = OS.get_environment("COMPILE_SKIP").split(",", false)
\tvar failed: PackedStringArray = []
\tfor path: String in FileAccess.get_file_as_string(OS.get_environment("COMPILE_LIST")).split("\\n", false):
\t\tif skipped.has(path):
\t\t\tcontinue
\t\tvar script: Resource = ResourceLoader.load("res://" + path, "", ResourceLoader.CACHE_MODE_IGNORE)
\t\tif script == null or not (script is GDScript) or (script as GDScript).reload() != OK:
\t\t\tfailed.append(path)
\tfor path: String in failed:
\t\tprint("COMPILE-FAILED " + path)
\tprint("COMPILE-DONE %d" % failed.size())
\tquit(0)
"""


def pinned_editor(version: str) -> Path:
    """Fetch, verify and extract a pinned editor once; later calls reuse the verified copy."""
    from reference.fetch import CACHE, fetch, load_manifest, prepare_zip

    arch = {"aarch64": "arm64", "x86_64": "x86_64"}[platform.machine()]
    name = f"Godot_v{version}-stable_linux.{arch}.zip"
    directory = CACHE / "editors" / version
    directory.mkdir(parents=True, exist_ok=True)
    binary = directory / name.removesuffix(".zip")
    prepare_zip(fetch(load_manifest()["artifacts"][name], name, False), directory, executable_members=(binary.name,))
    binary.chmod(0o755)
    return binary


def tracked(root: Path) -> list[str]:
    output = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z", "--", "*.gd"], timeout=60)
    return sorted(name for name in output.decode("utf-8").split("\0") if name)


def sweep(editor: Path, root: Path, files: list[str], skipped: list[str]) -> tuple[set[str], dict[str, list[str]]]:
    """Load each script in one headless process; return the failed paths and each path's own errors."""
    with tempfile.TemporaryDirectory(prefix="gdscript-compile-") as scratch:
        loader, listing = Path(scratch) / "loader.gd", Path(scratch) / "files.txt"
        loader.write_text(LOADER, encoding="utf-8")
        listing.write_text("\n".join(files), encoding="utf-8")
        environment = {**os.environ, "COMPILE_LIST": str(listing), "COMPILE_SKIP": ",".join(skipped)}
        result = subprocess.run([str(editor), "--headless", "--path", str(root), "-s", str(loader)], env=environment,
                                capture_output=True, text=True, errors="replace", timeout=900, check=False)
    output = result.stdout + "\n" + result.stderr
    done = re.search(r"^COMPILE-DONE (\d+)$", output, re.MULTILINE)
    failed = set(re.findall(r"^COMPILE-FAILED (\S+)$", output, re.MULTILINE))
    if not done or int(done[1]) != len(failed):
        tail = "\n".join(output.strip().splitlines()[-20:])
        raise RuntimeError(f"{editor.name} stopped before loading every script (exit {result.returncode}):\n{tail}")
    errors = collections.defaultdict(list)
    for match in ERROR.finditer(output):
        errors[match[2]].append(match[1])
    return failed, errors


def problems(failed: set[str], errors: dict[str, list[str]], files: list[str], version: str) -> list[str]:
    found = []
    for name in sorted(failed - KNOWN_FAILURES.keys() - UNPARSEABLE.keys()):
        found.append(f"{name} no longer compiles: {'; '.join(errors.get(name, [])[:3]) or 'no error reported'}")
    for name in sorted(KNOWN_FAILURES.keys() & set(files)):
        if name in SKIPPED.get(version, {}):
            continue
        if name not in failed:
            found.append(f"{name} now compiles; remove it from KNOWN_FAILURES")
        elif not any(DEPENDENCY.search(error) for error in errors.get(name, [])):
            found.append(f"{name} fails without a dependency error, so its own syntax is broken: "
                         f"{'; '.join(errors.get(name, [])[:3]) or 'no error reported'}")
    for name in sorted(UNPARSEABLE.keys() & set(files)):
        if name not in failed:
            found.append(f"{name} now compiles, but {UNPARSEABLE[name]}")
    listed = KNOWN_FAILURES.keys() | UNPARSEABLE.keys() | SKIPPED.get(version, {}).keys()
    for name in sorted(listed - set(files)):
        found.append(f"{name} is not tracked; remove it from this script's lists")
    return [f"Godot {version}: {problem}" for problem in found]


def untracked_uids(root: Path) -> set[str]:
    output = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z", "--others", "--exclude-standard", "--", "*.uid"],
                                     timeout=60)
    return {name for name in output.decode("utf-8").split("\0") if name}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--engine", action="append", choices=ENGINES, help="check only this pinned version; repeatable")
    arguments = parser.parse_args(argv)
    versions = [version for version in ENGINES if version in (arguments.engine or ENGINES)]
    files = tracked(ROOT)
    uids_before = untracked_uids(ROOT)
    found = []
    try:
        editors = {version: pinned_editor(version) for version in versions}
        # The import builds the class cache that lets scripts use each other's class_name.
        subprocess.run([str(editors[versions[0]]), "--headless", "--path", str(ROOT), "--import"],
                       capture_output=True, timeout=900, check=False)
        for version in versions:
            skipped = sorted(SKIPPED.get(version, {}))
            failed, errors = sweep(editors[version], ROOT, files, skipped)
            version_problems = problems(failed, errors, files, version)
            found += version_problems
            print(f"Godot {version}: loaded {len(files) - len(skipped)} scripts; {len(failed)} failed; {len(version_problems)} unexpected", flush=True)
    except RuntimeError as error:
        found.append(str(error))
    finally:
        # The import writes a .uid beside each script that lacks one; remove only the files it added.
        for name in untracked_uids(ROOT) - uids_before:
            (ROOT / name).unlink(missing_ok=True)
    for problem in found:
        print(problem, file=sys.stderr)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
