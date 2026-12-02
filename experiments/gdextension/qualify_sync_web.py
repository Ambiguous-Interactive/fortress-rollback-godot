"""Qualify local native sync tests from an installed addon in exported Chromium."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

from export import ARCH, CACHE, HERE, ROOT, STEM
from verify_source import CONTRACTS

sys.path.insert(0, str(ROOT / "scripts/reference"))
from browser.webrtc_import import freeze_after_import
from devcontainer_browsers import chromium_zip_name
from fetch import MANIFEST, digest, fetch, parse_manifest, prepare_zip
from godot_smoke import prepare_editor, run
from native_online_probe import EXTENSION, TEMPLATE, install_addon
from receipt_arguments import OwnedReceiptParser
from run import begin_results
from signalfish_probe import inventory

REPORT = "native-sync-web.json"
MODULE = STEM + ".wasm"
MARKER = "NATIVE_SYNC_BROWSER "
LOGS = ("version.log", "import.log", "export.log", "browser.log")


def stage(project, archive, template):
    project.mkdir()
    install_addon(project, archive)
    (project / "scripts").mkdir()
    shutil.copyfile(ROOT / "scripts/native_sync_scenarios.gd", project / "scripts/native_sync_scenarios.gd")
    offline = project / "examples/offline"
    offline.mkdir(parents=True)
    shutil.copyfile(ROOT / "examples/offline/simulation.gd", offline / "simulation.gd")
    shutil.copyfile(HERE / "sync_scene.gd", project / "sync_scene.gd")
    (project / "project.godot").write_text(
        'config_version=5\n[application]\nrun/main_scene="res://main.tscn"\n'
        '[rendering]\nrenderer/rendering_method="gl_compatibility"\n', encoding="utf-8")
    (project / "main.tscn").write_text(
        '[gd_scene load_steps=2 format=3]\n[ext_resource type="Script" path="res://sync_scene.gd" id="1"]\n'
        '[node name="NativeSyncWitness" type="Node"]\nscript = ExtResource("1")\n', encoding="utf-8")
    (project / "export_presets.cfg").write_text(
        '[preset.0]\nname="Web"\nplatform="Web"\nrunnable=true\nexport_filter="all_resources"\n'
        'include_filter=""\nexclude_filter=""\n'
        '[preset.0.options]\nvariant/extensions_support=true\nvariant/thread_support=false\n'
        f'custom_template/release="{template.as_posix()}"\n', encoding="utf-8")


def validate(result, *, version, editor, browser, module, revision):
    profile = f"fortress-native-{revision[:8]}-v{CONTRACTS[revision][1]}-u32"
    if (result["passed"] is not True or result["engine"] != version + "-stable (official)"
            or not re.fullmatch(r"[0-9a-f]{40}", result["commit"])
            or not result["commit"].startswith(editor.rsplit(".", 1)[-1])
            or (result["chromium"], result["module_sha256"], result["profile"]) != (browser, module, profile)):
        raise ValueError("Web sync did not complete on the pinned runtime and installed module")
    runs = result["runs"]
    if [row["players"] for row in runs] != [2, 2, 8, 8] or runs[0] != runs[1] or runs[2] != runs[3]:
        raise ValueError("Web sync roster or fresh-session repeat evidence differs")
    loads = list(range(1, 46))
    saves = [0, 1] + [frame for frame in range(2, 47) for _ in range(2)] + [47]
    advances = [0, 1, 2] + [frame for start in loads for frame in range(start, start + 3)]
    for row in runs:
        state_bytes = 24 + 56 * row["players"]
        if ((row["frames"], row["confirmed"], row["max_depth"]) != (48, 47, 2)
                or (row["loads"], row["saves"], row["advances"]) != (loads, saves, advances)
                or row["resimulated"] != 2 * len(loads) or not re.fullmatch(r"[0-9a-f]{%d}" % (state_bytes * 2), row["final_state"])):
            raise ValueError("Web sync lacks the complete forward and two-frame restore evidence")
    expected = []
    for control, reason, failure, kind, step, expired in (
            ("cancel_busy", "active game work", 1, 1, 3, True),
            ("prng", "state checksum mismatch", 2, -1, 4, False),
            ("event", "state checksum mismatch", 2, -1, 4, False),
            ("load", "game callback failed", 1, 1, 3, False),
            ("cancel", "terminated", 1, 1, 3, True)):
        result_code = "terminated" if control.startswith("cancel") else reason
        expected.append({"control": control, "result": result_code, "reason": reason, "retry_code": "terminated", "failure_frame": failure,
                         "kind": kind, "step": step, "before": step, "after": step, "confirmed": step - 1,
                         "expired": expired, "loads": [1], "saves": [0, 1, 2, 2, 3] if step == 4 else [0, 1, 2],
                         "advances": [0, 1, 2, 1, 2, 3] if step == 4 else [0, 1, 2]})
    if result["controls"] != expected:
        raise ValueError("Web sync did not preserve the terminal control boundaries")


def qualify(args):
    output, addon = args.output.resolve(), args.addon.resolve(strict=True)
    manifest_bytes = MANIFEST.read_bytes()
    pins = parse_manifest(manifest_bytes)
    editor = prepare_editor(pins, args.version, args.offline)
    templates = f"Godot_v{args.version}-stable_export_templates.tpz"
    template_archive = fetch(pins["artifacts"][templates], templates, args.offline, CACHE)
    browser = chromium_zip_name(pins, ARCH)
    browser_archive = fetch(pins["artifacts"][browser], browser, args.offline, CACHE)
    env = os.environ.copy()
    env.setdefault("FORTRESS_PLAYWRIGHT_PACKAGE", str(CACHE / "browser/node_modules/@playwright/test"))
    resolve_core = "console.log(require('node:module').createRequire(require.resolve(process.argv[1])).resolve('playwright-core/package.json'))"
    core = Path(subprocess.check_output(["node", "-e", resolve_core, env["FORTRESS_PLAYWRIGHT_PACKAGE"]],
                                       text=True, env=env, timeout=10).strip())
    registry = core.with_name("browsers.json")
    files = {"pins": MANIFEST, "editor": editor, "templates": template_archive, "chromium": browser_archive,
             "registry": registry, "addon": addon, "scenario": ROOT / "scripts/native_sync_scenarios.gd",
             "game": ROOT / "examples/offline/simulation.gd", "scene": HERE / "sync_scene.gd",
             "browser_driver": HERE / "sync_browser.cjs", "launcher": Path(__file__)}
    inputs = inventory(files)
    if inputs["pins"] != hashlib.sha256(manifest_bytes).hexdigest() or inputs["registry"] != pins["browser"]["browser_registry_sha256"]:
        raise ValueError("Web sync pin manifest or Playwright registry differs from the verified inputs")
    addon_module = str(Path(EXTENSION).parent / MODULE)
    with zipfile.ZipFile(addon) as archive:
        module_sha = hashlib.sha256(archive.read(addon_module)).hexdigest()
    revision = pins["sources"]["fortress"]["revision"]
    with tempfile.TemporaryDirectory(prefix="native-sync-", dir=output) as temporary:
        root = Path(temporary)
        for kind in ("CONFIG", "CACHE", "DATA"):
            env["XDG_" + kind + "_HOME"] = str(root / kind.lower())
        chromium_exe = pins["browser"]["chromium_executables"][ARCH]
        prepare_zip(browser_archive, root / "chromium", executable_members=(chromium_exe,))
        chromium = root / "chromium" / chromium_exe
        env["FORTRESS_CHROMIUM_EXECUTABLE"] = str(chromium)
        files["chromium_executable"] = chromium
        inputs["chromium_executable"] = digest(chromium)
        template = root / TEMPLATE
        with zipfile.ZipFile(template_archive) as archive:
            template.write_bytes(archive.read("templates/" + TEMPLATE))
        files["template"] = template
        inputs["template"] = digest(template)
        project, export = root / "game", root / "web"
        export.mkdir()
        stage(project, addon, template)
        authored = {entry.name: entry for entry in project.iterdir() if entry.name != ".godot"}
        before = inventory(authored)
        version = run([str(editor), "--version"], env, output / "version.log").strip()
        if not version.startswith(args.version + ".stable."):
            raise ValueError(f"unexpected Godot editor: {version}")
        base = [str(editor), "--headless", "--path", str(project)]
        run(base + ["--import"], env, output / "import.log")
        staged = freeze_after_import(authored, before, uid_suffixes=(".gd.uid", ".gdextension.uid"))
        run(base + ["--export-release", "Web", str(export / "index.html")], env, output / "export.log")
        if digest(export / MODULE) != module_sha:
            raise ValueError("exported Web module differs from the archive")
        exported = inventory({"web": export})
        log = run(["node", str(HERE / "sync_browser.cjs"), str(export), MODULE], env, output / "browser.log", timeout=90)
        rows = [line.removeprefix(MARKER) for line in log.splitlines() if line.startswith(MARKER)]
        if len(rows) != 1:
            raise ValueError("Web sync browser completion evidence missing or duplicated")
        result = json.loads(rows[0])
        validate(result, version=args.version, editor=version, browser=pins["browser"]["chromium_version"], module=module_sha, revision=revision)
        if inventory(files) != inputs or inventory(authored) != staged or inventory({"web": export}) != exported:
            raise ValueError("Web sync inputs or export changed during qualification")
    return {"passed": True, "fortress_revision": revision, "inputs": inputs, "staged": staged, "export": exported,
            "browser": result, "logs": inventory({name: output / name for name in LOGS})}


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt=REPORT)
    parser.add_argument("version", choices=("4.3", "4.7.2"))
    parser.add_argument("--addon", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--offline", action="store_true", help="use verified cached tools")
    args = parser.parse_args()
    with parser.claim_output(args.output):
        begin_results(args.output, REPORT, LOGS)
        receipt = args.output / REPORT
        try:
            result = qualify(args)
        except Exception as error:
            receipt.write_text(json.dumps({"passed": False, "failure": str(error)}) + "\n", encoding="utf-8")
            raise
        partial = receipt.with_suffix(".tmp")
        partial.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        partial.replace(receipt)
    runs = result["browser"]["runs"]
    print(f"Godot {args.version} Chromium: 2 and 8 slots twice, {runs[0]['frames']} forward frames and "
          f"{len(runs[0]['loads'])} restores per run, {len(result['browser']['controls'])} terminal controls passed")


if __name__ == "__main__":
    main()
