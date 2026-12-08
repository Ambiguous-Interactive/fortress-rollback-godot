#!/usr/bin/env python3
"""Compile every GDScript file under each pinned Godot editor.

The formatter's --verify-structure check accepts some rewrites that Godot rejects, and the unit suites load only some
scripts. This check loads every script in a disposable copy of the project, and each reference probe in a project
staged the way the probes stage their own.
"""

import argparse
import collections
import os
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# The current pin imports each project first; its class cache serves both engines.
ENGINES = ("4.7.2", "4.3")
# The reference probes run in projects of their own. Each copies its scripts to the project root beside the pinned
# SignalFish SDK, so these scripts compile only in such a project. PROBE_ALIASES lists scripts a probe stages under
# another name.
PROBE_DIRECTORY = "scripts/reference"
PROBE_SCRIPTS = (
    "scripts/reference/browser/webrtc_drop.gd",
    "scripts/reference/browser/webrtc_generation.gd",
    "scripts/reference/browser/webrtc_performance.gd",
    "scripts/reference/browser/webrtc_recording.gd",
    "scripts/reference/browser/webrtc_setup.gd",
    "scripts/reference/signalfish_live_probe.gd",
    "scripts/reference/signalfish_probe.gd",
    "scripts/reference/signalfish_probe_lifetime.gd",
    "scripts/reference/signalfish_probe_new_peer.gd",
    "scripts/reference/signalfish_probe_relay.gd",
    "scripts/reference/signalfish_probe_relay_controls.gd",
    "scripts/reference/signalfish_spectator_live.gd",
    "scripts/reference/signalfish_webrtc_probe.gd",
    "scripts/reference/signalfish_webrtc_probe_clock_test.gd",
    "scripts/reference/spectator_browser_host.gd",
    "scripts/reference/spectator_browser_player.gd",
    "scripts/reference/spectator_browser_remote.gd",
    "scripts/reference/spectator_browser_replacement.gd",
    "scripts/reference/spectator_browser_scene.gd",
    "scripts/reference/spectator_browser_viewer.gd",
)
# signalfish_webrtc_probe.py stages these two under the names its clock test preloads.
PROBE_ALIASES = {"host.gd": "scripts/reference/signalfish_webrtc_probe.gd", "clock_fixture.gd": "tests/unit/test_input_endpoint.gd"}
EXTENSION = "needs the experimental GDExtension build"
# Each known failure must keep failing on a dependency. A syntax error stops Godot before it resolves dependencies,
# so a known failure that reports none has a syntax error of its own.
KNOWN_FAILURES = {"experiments/gdextension/bench.gd": EXTENSION, "experiments/gdextension/project/driver.gd": EXTENSION}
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


def project_files(root: Path) -> list[str]:
    """Tracked and new files that git does not ignore, as the formatter selects them."""
    output = subprocess.check_output(["git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"], timeout=60)
    return sorted(name for name in set(output.decode("utf-8").split("\0")) if name and (root / name).is_file())


def gdscript_files(root: Path) -> list[str]:
    return [name for name in project_files(root) if name.endswith(".gd")]


def copy_project(root: Path, destination: Path) -> None:
    """Copy the project without its ignored files, so Godot imports and writes .uid files only in the copy."""
    for name in project_files(root):
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / name, target, follow_symlinks=False)


def probe_layout(files: list[str]) -> dict[str, str]:
    """Each script's source path by its name at a probe project's root: every probe script, plus PROBE_ALIASES."""
    layout = {}
    for name in [name for name in files if name.startswith(PROBE_DIRECTORY + "/")] + list(PROBE_ALIASES):
        staged, source = (name, PROBE_ALIASES[name]) if name in PROBE_ALIASES else (Path(name).name, name)
        if staged in layout:
            raise RuntimeError(f"{layout[staged]} and {source} would both be res://{staged} in a probe project")
        layout[staged] = source
    return layout


def stage_probe_project(root: Path, project: Path, files: list[str]) -> dict[str, str]:
    """Stage the probes' layout: the add-on, the pinned SignalFish SDK and every probe script at the project root.

    Returns probe_layout(files).
    """
    from reference.fetch import fetch, load_manifest

    staged = probe_layout(files)
    pin = load_manifest()["sources"]["sdk"]
    archive = fetch(pin["archive"], "sdk.tar.gz", False)
    with tempfile.TemporaryDirectory(prefix="gdscript-compile-sdk-") as unpacked, tarfile.open(archive) as package:
        if any(member.name.split("/")[0] != pin["root"] for member in package.getmembers()):
            raise RuntimeError("the SignalFish SDK archive has an unexpected root")
        package.extractall(unpacked, filter="data")
        shutil.copytree(Path(unpacked) / pin["root"] / "addons/signal_fish", project / "addons/signal_fish")
    shutil.copytree(root / "addons/fortress_rollback", project / "addons/fortress_rollback")
    for name, source in staged.items():
        shutil.copyfile(root / source, project / name)
    (project / "project.godot").write_text('config_version=5\n[rendering]\nrenderer/rendering_method="gl_compatibility"\n', encoding="utf-8")
    return staged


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


def first_errors(errors: dict[str, list[str]], name: str) -> str:
    return "; ".join(errors.get(name, [])[:3]) or "no error reported"


def problems(failed: set[str], errors: dict[str, list[str]], files: list[str], version: str) -> list[str]:
    """Differences between the main project's failures and the lists above."""
    found = []
    for name in sorted(failed - KNOWN_FAILURES.keys() - UNPARSEABLE.keys()):
        found.append(f"{name} no longer compiles: {first_errors(errors, name)}")
    for name in sorted(KNOWN_FAILURES.keys() & set(files)):
        if name not in failed:
            found.append(f"{name} now compiles; remove it from KNOWN_FAILURES")
        elif not any(DEPENDENCY.search(error) for error in errors.get(name, [])):
            found.append(f"{name} fails without a dependency error, so its own syntax is broken: {first_errors(errors, name)}")
    for name in sorted(UNPARSEABLE.keys() & set(files)):
        if name not in failed:
            found.append(f"{name} now compiles, but {UNPARSEABLE[name]}")
    return [f"Godot {version}: {problem}" for problem in found]


def probe_problems(failed: set[str], errors: dict[str, list[str]], staged: dict[str, str], version: str) -> list[str]:
    return [f"Godot {version}: {staged[name]} does not compile in a probe project: {first_errors(errors, name)}" for name in sorted(failed)]


def stale_entries(files: list[str]) -> list[str]:
    listed = {*KNOWN_FAILURES, *UNPARSEABLE, *PROBE_SCRIPTS, *PROBE_ALIASES.values()}
    listed.update(name for skipped in SKIPPED.values() for name in skipped)
    return [f"{name} is not in the project; remove it from this script's lists" for name in sorted(listed - set(files))]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--engine", action="append", choices=ENGINES, help="check only this pinned version; repeatable")
    arguments = parser.parse_args(argv)
    versions = [version for version in ENGINES if version in (arguments.engine or ENGINES)]
    files = gdscript_files(ROOT)
    main_files = [name for name in files if name not in PROBE_SCRIPTS]
    found = stale_entries(files)
    try:
        editors = {version: pinned_editor(version) for version in versions}
        with tempfile.TemporaryDirectory(prefix="gdscript-compile-") as scratch:
            main_project, probe_project = Path(scratch) / "main", Path(scratch) / "probe"
            copy_project(ROOT, main_project)
            staged = stage_probe_project(ROOT, probe_project, files)
            for project in (main_project, probe_project):
                # The import builds the class cache that lets scripts use each other's class_name.
                subprocess.run([str(editors[versions[0]]), "--headless", "--path", str(project), "--import"],
                               capture_output=True, timeout=900, check=False)
            probes = sorted(Path(name).name for name in PROBE_SCRIPTS)
            for version in versions:
                skipped = sorted(SKIPPED.get(version, {}))
                failed, errors = sweep(editors[version], main_project, main_files, skipped)
                version_problems = problems(failed, errors, main_files, version)
                probe_failed, probe_errors = sweep(editors[version], probe_project, probes, [])
                version_problems += probe_problems(probe_failed, probe_errors, staged, version)
                found += version_problems
                print(f"Godot {version}: loaded {len(main_files) - len(skipped)} scripts in the project and {len(probes)} in a probe "
                      f"project; {len(failed) + len(probe_failed)} failed; {len(version_problems)} unexpected", flush=True)
    except RuntimeError as error:
        found.append(str(error))
    for problem in found:
        print(problem, file=sys.stderr)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
