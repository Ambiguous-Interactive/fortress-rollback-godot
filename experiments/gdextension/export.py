"""Install a binary addon in a fresh project and run an actual release export."""
import argparse
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

import mobile
from native_archive import LIBRARIES, _check_symlink_components, _is_link, extract_files, validate_archive

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from package_addon import snapshot as runtime_snapshot

CACHE = ROOT / ".cache/reference"
SCRATCH = ROOT / ".cache/native-experiment"
HOST = {"Darwin": "macos", "Windows": "windows", "Linux": "linux"}[platform.system()]
ARCH = {"aarch64": "arm64", "arm64": "arm64", "amd64": "x86_64", "x86_64": "x86_64"}[platform.machine().lower()]
MACOS_CROSS_TARGET = {"arm64": "x86_64-apple-darwin", "x86_64": "aarch64-apple-darwin"}[ARCH]
STEM = "fortress_gdextension_experiment"
LIB = {"macos": f"lib{STEM}.dylib", "windows": f"{STEM}.dll", "linux": f"lib{STEM}.so"}[HOST]


def editor_archive(version):
    suffix = {"windows": "win64.exe.zip", "macos": "macos.universal.zip", "linux": f"linux.{ARCH}.zip"}[HOST]
    return f"Godot_v{version}-stable_{suffix}"


def prepared_editor(version):
    archive = editor_archive(version)
    executable = {"macos": "Godot.app/Contents/MacOS/Godot",
                  "windows": archive.removesuffix(".exe.zip") + "_console.exe",
                  "linux": archive.removesuffix(".zip")}[HOST]
    return SCRATCH / "editors" / version / executable


def _write_archive(archive_path, files) -> None:
    archive_path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=f".{archive_path.name}.", dir=archive_path.parent)
    try:
        with os.fdopen(descriptor, "wb") as output, zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
            for name in sorted(files):
                info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o100644 << 16
                info.create_system = 3
                archive.writestr(info, files[name])
        os.replace(temporary, archive_path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def install_package(project, archive_path, target):
    project = Path(project)
    if _is_link(project) or not project.is_dir():
        raise ValueError("native package project must be a non-symlink directory")
    addon = project / "addons/fortress_native"
    manifest = addon / "fortress.template"
    native = CACHE / "target/gdextension"
    libraries = {f"{HOST}.{ARCH}": native / "release" / LIB}
    expected_tags = {f"{HOST}.{ARCH}"}
    if target == "macos":
        libraries = {}
        expected_tags = {"macos"}
    if target == "windows" and HOST != "windows":
        libraries["windows.x86_64"] = native / f"x86_64-pc-windows-gnu/release/{STEM}.dll"
        expected_tags.add("windows.x86_64")
    if target == "web":
        libraries["web.wasm32"] = native / "wasm32-unknown-emscripten/release" / f"{STEM}.wasm"
        expected_tags.add("web.wasm32")
    if target in ("ios", "android"):
        expected_tags.update({"ios"} if target == "ios" else {"android.arm64", "android.x86_64"})
    destinations = [addon / "Fortress-LICENSE-MIT.txt", manifest, addon / "fortress.gdextension"]
    for tag in expected_tags:
        relative = LIBRARIES[tag]
        name = Path(relative).name
        destinations.append(addon / tag / name if target == "android" and tag.startswith("android.") else addon / name)
    for destination in destinations:
        _check_symlink_components(project, destination.relative_to(project))
    with tempfile.TemporaryDirectory(prefix=".fortress-package-", dir=project.parent) as temporary:
        staging = Path(temporary)
        if target == "macos":
            fat = staging / LIB
            subprocess.run(["lipo", "-create", native / "release" / LIB,
                            native / f"{MACOS_CROSS_TARGET}/release/{LIB}", "-output", fat], check=True, timeout=30)
            libraries = {"macos": fat}
        if target in ("ios", "android"):
            libraries.update(mobile.libraries(target, native, staging, STEM))
        shutil.copy(ROOT / "docs/reference/licenses/fortress-LICENSE-MIT", addon / "Fortress-LICENSE-MIT.txt")
        entries = []
        for tag, source in libraries.items():
            folder = addon / tag if target == "android" and tag.startswith("android.") else addon
            folder.mkdir(exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, folder / source.name)
            else:
                shutil.copy(source, folder)
            resource = (folder / source.name).relative_to(project).as_posix()
            entries.append(f'{tag} = "res://{resource}"')
        (addon / "fortress.gdextension").write_text(manifest.read_text() + "\n".join(entries) + "\n", newline="\n")
    manifest.unlink()
    files = dict(runtime_snapshot(ROOT))
    for file in sorted(addon.rglob("*")):
        if file.is_file():
            files[file.relative_to(project).as_posix()] = file.read_bytes()
    _write_archive(archive_path, files)
    try:
        validated = validate_archive(archive_path, root=ROOT, target=target, architecture=ARCH, host=HOST)
    except Exception:
        archive_path.unlink(missing_ok=True)
        raise
    extract_files(project, validated, remove=(addon,))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", choices=("4.3", "4.7.2"))
    parser.add_argument("target", choices=sorted({HOST, "windows", "web", "android", "ios"}))
    parser.add_argument("--editor", type=Path)
    args = parser.parse_args()
    version = args.version
    scratch = SCRATCH
    scratch.mkdir(exist_ok=True)
    output = scratch / version / args.target
    output.mkdir(parents=True, exist_ok=True)
    for previous in ("qualification.json", "benchmark.json", "prediction-stall.json"):
        (output / previous).unlink(missing_ok=True)
    arch = "x86_64" if args.target == "windows" and HOST != "windows" else ARCH
    names = {"linux": ("Linux", f"linux_release.{ARCH}", "witness"),
             "macos": ("macOS", "macos.zip", "witness.app"),
             "windows": ("Windows Desktop", f"windows_release_{arch}.exe", "witness.exe"),
             "android": ("Android", "android_release.apk", "witness.apk"),
             "ios": ("iOS", "ios.zip", "witness.xcodeproj"),
             "web": ("Web", "web_dlink_nothreads_release.zip", "index.html")}
    name, template, artifact = names[args.target]
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        parent = Path(tmp)
        staged = parent / "export"
        staged.mkdir()
        project = parent / "game"
        shutil.copytree(HERE / "project", project)
        shutil.copy(ROOT / "tests/oracle/reference_game.gd", project)
        install_package(project, staged / "addon.zip", args.target)
        custom = parent / template
        with zipfile.ZipFile(CACHE / f"downloads/Godot_v{version}-stable_export_templates.tpz") as templates:
            custom.write_bytes(templates.read("templates/" + template))
        options = [f'custom_template/{mode}="{custom.as_posix()}"' for mode in ("debug", "release")]
        export_arch = "universal" if args.target == "macos" else arch
        options.append(f'binary_format/architecture="{export_arch}"')
        if args.target == "windows":
            options.append("application/modify_resources=false")
        if args.target == "web":
            options += ["variant/extensions_support=true", "variant/thread_support=false"]
        if args.target in ("ios", "android"):
            options.extend(mobile.options(args.target, parent))
        if args.target == "macos":
            options += ['application/bundle_identifier="org.fortress.witness"', 'codesign/codesign=1']
        (project / "export_presets.cfg").write_text(
            f'[preset.0]\nname="{name}"\nplatform="{name}"\nrunnable=true\nexport_filter="all_resources"\n'
            'include_filter=""\nexclude_filter=""\n[preset.0.options]\n' + '\n'.join(options) + '\n')
        editor = args.editor or prepared_editor(version)
        base = [editor, "--headless", "--path", project]
        actual = subprocess.check_output([editor, "--version"], text=True).strip()
        if not actual.startswith(version + ".stable."):
            raise ValueError(f"unexpected editor {actual}")
        # Early registration avoids first-scan script compilation and shutdown bugs on headless editors.
        (project / ".godot").mkdir()
        (project / ".godot/extension_list.cfg").write_text("res://addons/fortress_native/fortress.gdextension\n")
        probe = project / "package_probe.gd"
        probe.write_text('extends SceneTree\nfunc _initialize():\n\tquit(0 if ClassDB.class_exists("FortressNativeSession") else 23)\n')
        binary = project / "addons/fortress_native" / LIB
        missing = parent / LIB
        binary.rename(missing)
        probe_command = base + ["--script", "res://package_probe.gd"]
        red = subprocess.run(probe_command, capture_output=True, text=True, timeout=60)
        red_output = red.stdout + red.stderr
        missing_diagnostic = LIB in red_output or (
            "ERR_FILE_NOT_FOUND" in red_output and "res://addons/fortress_native/fortress.gdextension" in red_output
        )
        if red.returncode != 23 or not missing_diagnostic:
            raise RuntimeError("missing-library control failed: " + red.stdout + red.stderr)
        missing.rename(binary)
        green = subprocess.run(probe_command + ["--verbose"], capture_output=True, text=True, timeout=60)
        if green.returncode:
            raise RuntimeError("installed library did not register:\n" + green.stdout + green.stderr)
        probe.unlink()
        for command in (["--import"], ["--export-release", name, staged / artifact]):
            proc = subprocess.run(base + command, capture_output=True, text=True, timeout=180)
            errors = [line for line in (proc.stdout + proc.stderr).splitlines() if "ERROR:" in line]
            if HOST == "windows":
                # Godot 4.3 reports optional PDB copy failures when loading an editor DLL.
                errors = [line for line in errors if not (
                    line.startswith("ERROR: File '") and line.endswith(f"/{STEM}.pdb' does not exist.")
                )]
            if proc.returncode or errors:
                raise RuntimeError(proc.stdout + proc.stderr)
        if args.target == "ios":
            engine = Path(os.environ["FORTRESS_IOS_SIMULATOR_LIB"])
            destination = staged / "witness.xcframework/ios-arm64_x86_64-simulator/libgodot.a"
            if not destination.is_file():
                raise RuntimeError(f"Godot export did not write its simulator engine library at {destination}")
            shutil.copyfile(engine, destination)
            subprocess.run(["xcodebuild", "-project", staged / artifact, "-scheme", "witness",
                            "-configuration", "Release", "-sdk", "iphonesimulator", "-destination", "generic/platform=iOS Simulator",
                            "-derivedDataPath", staged / "build", "CODE_SIGNING_ALLOWED=NO", "build"], check=True, timeout=900)
        if not (staged / artifact).exists():
            raise RuntimeError("export command completed without producing the requested artifact")
        for item in staged.iterdir():
            destination = output / item.name
            if destination.is_dir():
                shutil.rmtree(destination)
            item.replace(destination)
        print(f"{actual} exported {output / artifact}, missing-library control exited 23")


if __name__ == "__main__":
    main()
