"""Validate prebuilt native addon archives before packaging or installation."""
from pathlib import Path, PurePosixPath
import json
import stat
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts"
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))
from package_addon import snapshot as runtime_snapshot  # noqa: E402

RUNTIME_ROOT = "addons/fortress_rollback/"
NATIVE_ROOT = "addons/fortress_native/"
NATIVE_FILES = frozenset({"fortress.gdextension", "NOTICE.txt", "Fortress-LICENSE-MIT.txt"})
ENTRY_SYMBOL = "gdext_rust_init"
COMPATIBILITY_MINIMUM = "4.3"


def _manifest_sections(data: bytes) -> dict[str, dict[str, str]]:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError("native manifest is not UTF-8") from error
    sections: dict[str, dict[str, str]] = {}
    current: str | None = None
    for number, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith((";", "#")):
            continue
        if stripped.startswith("[") and stripped.endswith("]"):
            current = stripped[1:-1].strip()
            if not current or current in sections:
                raise ValueError(f"invalid native manifest section at line {number}")
            sections[current] = {}
            continue
        if current is None or "=" not in stripped:
            raise ValueError(f"invalid native manifest line {number}")
        key, value = (part.strip() for part in stripped.split("=", 1))
        if not key or key in sections[current]:
            raise ValueError(f"invalid native manifest key at line {number}")
        if len(value) >= 2 and value[0] == value[-1] == '"':
            value = value[1:-1]
        sections[current][key] = value
    return sections


def _safe_name(name: str) -> PurePosixPath:
    if not name or name.startswith("/") or "\\" in name:
        raise ValueError(f"unsafe native archive entry: {name}")
    path = PurePosixPath(name)
    if path.is_absolute() or any(part in ("", ".", "..") for part in path.parts):
        raise ValueError(f"unsafe native archive entry: {name}")
    return path


def _read_archive(archive_path: Path) -> tuple[dict[str, bytes], set[str]]:
    try:
        with zipfile.ZipFile(archive_path) as archive:
            infos = archive.infolist()
            names = [info.filename for info in infos]
            if len(set(names)) != len(names):
                raise ValueError("native archive contains duplicate entries")
            files: dict[str, bytes] = {}
            directories: set[str] = set()
            for info in infos:
                name = info.filename
                _safe_name(name.rstrip("/"))
                mode = info.external_attr >> 16
                if stat.S_ISLNK(mode):
                    raise ValueError(f"native archive contains a symlink: {name}")
                if info.is_dir() or name.endswith("/"):
                    if not name.startswith((RUNTIME_ROOT, NATIVE_ROOT)):
                        raise ValueError(f"unsupported native archive entry: {name}")
                    directories.add(name.rstrip("/"))
                    continue
                file_type = stat.S_IFMT(mode)
                if file_type not in (0, stat.S_IFREG):
                    raise ValueError(f"native archive contains a nonregular entry: {name}")
                if not name.startswith((RUNTIME_ROOT, NATIVE_ROOT)):
                    raise ValueError(f"unsupported native archive entry: {name}")
                files[name] = archive.read(info)
            return files, directories
    except zipfile.BadZipFile as error:
        raise ValueError(f"native archive is not a valid ZIP file: {archive_path}") from error


def validate_archive(archive_path: Path, *, root: Path = ROOT, target: str | None = None) -> dict[str, bytes]:
    """Return the archive's files after validating runtime, attribution and native libraries."""
    archive_path = Path(archive_path)
    root = Path(root)
    files, directories = _read_archive(archive_path)
    runtime = runtime_snapshot(root)
    installed_runtime = {name: data for name, data in files.items() if name.startswith(RUNTIME_ROOT)}
    if installed_runtime != runtime:
        missing = sorted(runtime.keys() - installed_runtime.keys())
        extra = sorted(installed_runtime.keys() - runtime.keys())
        changed = sorted(name for name in runtime.keys() & installed_runtime.keys() if runtime[name] != installed_runtime[name])
        detail = ", ".join(part for part in (
            f"missing {missing[:3]}" if missing else "",
            f"extra {extra[:3]}" if extra else "",
            f"changed {changed[:3]}" if changed else "",
        ) if part)
        raise ValueError(f"native archive runtime differs: {detail}")
    runtime_directories = sorted(name for name in directories if name.startswith(RUNTIME_ROOT))
    if runtime_directories:
        raise ValueError(f"native archive runtime differs: unexpected directory {runtime_directories[0]}")

    native = {name[len(NATIVE_ROOT):]: data for name, data in files.items() if name.startswith(NATIVE_ROOT)}
    for required in sorted(NATIVE_FILES):
        if required not in native:
            raise ValueError(f"native archive missing required file: {required}")
        if not native[required].strip():
            raise ValueError(f"native archive has empty required file: {required}")
    sections = _manifest_sections(native["fortress.gdextension"])
    configuration = sections.get("configuration", {})
    if configuration.get("entry_symbol") != ENTRY_SYMBOL:
        raise ValueError("native manifest entry_symbol differs")
    if configuration.get("compatibility_minimum") != COMPATIBILITY_MINIMUM:
        raise ValueError("native manifest compatibility_minimum differs")
    libraries = sections.get("libraries", {})
    if not libraries:
        raise ValueError("native manifest has no libraries")
    referenced: list[str] = []
    for tag, resource in sorted(libraries.items()):
        if not tag or not resource.startswith("res://" + NATIVE_ROOT):
            raise ValueError(f"native manifest library path differs: {tag}")
        relative = resource.removeprefix("res://" + NATIVE_ROOT)
        _safe_name(relative)
        if relative in NATIVE_FILES:
            raise ValueError(f"native manifest library path differs: {tag}")
        matches = [name for name in native if name == relative or name.startswith(relative + "/")]
        if not matches:
            raise ValueError(f"native archive missing library: {relative}")
        if all(not native[name] for name in matches):
            raise ValueError(f"native archive has empty library: {relative}")
        referenced.append(relative)
    if target is not None and not any(tag == target or tag.startswith(target + ".") for tag in libraries):
        raise ValueError(f"native archive has no {target} library")
    if target == "web" and not any(
            name.endswith(".wasm") and any(name == library or name.startswith(library + "/") for library in referenced)
            for name in native):
        raise ValueError("native archive has no Web side module")
    for relative in sorted(native):
        if relative in NATIVE_FILES:
            continue
        if any(relative == library or relative.startswith(library + "/") for library in referenced):
            continue
        raise ValueError(f"unsupported native addon file: {relative}")
    for directory in sorted(directories):
        if not directory.startswith(NATIVE_ROOT):
            continue
        relative = directory[len(NATIVE_ROOT):]
        if any(relative == library or relative.startswith(library + "/") or library.startswith(relative + "/") for library in referenced):
            continue
        raise ValueError(f"unsupported native addon directory: {relative}")

    pins = json.loads((root / "docs/reference/pins.json").read_text(encoding="utf-8"))
    revision = pins["sources"]["fortress"]["revision"]
    try:
        notice = native["NOTICE.txt"].decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError("native archive NOTICE.txt is not UTF-8") from error
    if f"fortress-rollback/tree/{revision}" not in notice:
        raise ValueError("native archive NOTICE.txt does not name the pinned Fortress revision")
    if "godot-rust" not in notice or "Mozilla Public License 2.0" not in notice:
        raise ValueError("native archive NOTICE.txt lacks godot-rust attribution")
    expected_license = (root / "docs/reference/licenses/fortress-LICENSE-MIT").read_bytes()
    if native["Fortress-LICENSE-MIT.txt"] != expected_license:
        raise ValueError("native archive Fortress license differs from canonical notice")
    return files
