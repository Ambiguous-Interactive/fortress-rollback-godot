"""Validate prebuilt native addon archives before packaging or installation."""
from pathlib import Path
import json
import stat
import sys
import tomllib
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
MAX_ENTRIES = 512
MAX_MEMBER_BYTES = 32 * 1024 * 1024
MAX_UNCOMPRESSED_BYTES = 64 * 1024 * 1024
LIBRARIES = {
    "linux.arm64": "libfortress_gdextension_experiment.so",
    "linux.x86_64": "libfortress_gdextension_experiment.so",
    "macos": "libfortress_gdextension_experiment.dylib",
    "macos.arm64": "libfortress_gdextension_experiment.dylib",
    "macos.x86_64": "libfortress_gdextension_experiment.dylib",
    "windows.arm64": "fortress_gdextension_experiment.dll",
    "windows.x86_64": "fortress_gdextension_experiment.dll",
    "web.wasm32": "fortress_gdextension_experiment.wasm",
    "android.arm64": "android.arm64/libfortress_gdextension_experiment.so",
    "android.x86_64": "android.x86_64/libfortress_gdextension_experiment.so",
    "ios": "fortress_gdextension_experiment.xcframework",
}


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


def _canonical_name(name: str, *, directory: bool = False) -> str:
    raw = name[:-1] if directory and name.endswith("/") else name
    if not raw or raw.startswith("/") or "\\" in raw:
        raise ValueError(f"unsafe native archive entry: {name}")
    segments = raw.split("/")
    if any(segment in ("", ".", "..") for segment in segments):
        raise ValueError(f"unsafe native archive entry: {name}")
    return "/".join(segments)


def _read_member(archive: zipfile.ZipFile, info: zipfile.ZipInfo, limit: int) -> bytes:
    chunks = []
    total = 0
    with archive.open(info) as stream:
        while True:
            chunk = stream.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if total > limit:
                raise ValueError(f"native archive member exceeds the size limit: {info.filename}")
            chunks.append(chunk)
    return b"".join(chunks)


def _read_archive(archive_path: Path) -> tuple[dict[str, bytes], set[str]]:
    try:
        with zipfile.ZipFile(archive_path) as archive:
            infos = archive.infolist()
            if len(infos) > MAX_ENTRIES:
                raise ValueError("native archive has too many entries")
            if sum(info.file_size for info in infos) > MAX_UNCOMPRESSED_BYTES:
                raise ValueError("native archive exceeds the uncompressed size limit")
            files: dict[str, bytes] = {}
            directories: set[str] = set()
            seen: set[str] = set()
            total = 0
            for info in infos:
                name = info.filename
                mode = info.external_attr >> 16
                if stat.S_ISLNK(mode):
                    raise ValueError(f"native archive contains a symlink: {name}")
                is_directory = info.is_dir() or name.endswith("/") or stat.S_ISDIR(mode)
                canonical = _canonical_name(name, directory=is_directory)
                if canonical in seen:
                    raise ValueError("native archive contains duplicate entries")
                seen.add(canonical)
                if is_directory:
                    directories.add(canonical)
                    continue
                file_type = stat.S_IFMT(mode)
                if file_type not in (0, stat.S_IFREG):
                    raise ValueError(f"native archive contains a nonregular entry: {name}")
                if info.file_size > MAX_MEMBER_BYTES:
                    raise ValueError(f"native archive member exceeds the size limit: {name}")
                data = _read_member(archive, info, MAX_MEMBER_BYTES)
                total += len(data)
                if total > MAX_UNCOMPRESSED_BYTES:
                    raise ValueError("native archive exceeds the uncompressed size limit")
                files[canonical] = data
            return files, directories
    except zipfile.BadZipFile as error:
        raise ValueError(f"native archive is not a valid ZIP file: {archive_path}") from error


def extract_files(project: Path, files: dict[str, bytes]) -> None:
    """Write validated archive bytes into a project without reopening the archive."""
    project = Path(project)
    for name, data in files.items():
        destination = project / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)


def validate_archive(archive_path: Path, *, root: Path = ROOT, target: str | None = None) -> dict[str, bytes]:
    """Return the archive's files after validating runtime, attribution and native libraries."""
    archive_path = Path(archive_path)
    root = Path(root)
    files, directories = _read_archive(archive_path)
    for name in files:
        if not name.startswith((RUNTIME_ROOT, NATIVE_ROOT)):
            raise ValueError(f"unsupported native archive entry: {name}")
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
    referenced_files: set[str] = set()
    referenced_directories: set[str] = set()
    for tag, resource in sorted(libraries.items()):
        expected = LIBRARIES.get(tag)
        if expected is None:
            raise ValueError(f"native manifest library tag differs: {tag}")
        if not resource.startswith("res://" + NATIVE_ROOT):
            raise ValueError(f"native manifest library path differs: {tag}")
        relative = resource.removeprefix("res://" + NATIVE_ROOT)
        _canonical_name(relative)
        if relative != expected or relative in NATIVE_FILES:
            raise ValueError(f"native manifest library path differs: {tag}")
        if tag == "ios":
            if relative in native:
                raise ValueError(f"native archive library is not a directory: {relative}")
            matches = [name for name in native if name.startswith(relative + "/")]
            if not matches:
                raise ValueError(f"native archive missing library: {relative}")
            if not any(name.endswith((".dylib", ".a")) for name in matches):
                raise ValueError(f"native archive missing library: {relative}")
            for name in matches:
                suffix = name[len(relative) + 1:]
                if suffix == "Info.plist" or suffix.endswith((".dylib", ".a")):
                    continue
                raise ValueError(f"unsupported native addon file: {name}")
            referenced_directories.add(relative)
        else:
            if relative not in native:
                raise ValueError(f"native archive missing library: {relative}")
            if not native[relative]:
                raise ValueError(f"native archive has empty library: {relative}")
            referenced_files.add(relative)
    if target is not None and not any(tag == target or tag.startswith(target + ".") for tag in libraries):
        raise ValueError(f"native archive has no {target} library")
    for relative in sorted(native):
        if relative in NATIVE_FILES or relative in referenced_files:
            continue
        if any(relative.startswith(library + "/") for library in referenced_directories):
            continue
        raise ValueError(f"unsupported native addon file: {relative}")
    allowed_directories: set[str] = set()
    for name in files:
        parts = name.split("/")
        for index in range(1, len(parts)):
            allowed_directories.add("/".join(parts[:index]))
    for directory in sorted(directories):
        if directory not in allowed_directories:
            raise ValueError(f"unsupported native archive directory: {directory}")

    pins = json.loads((root / "docs/reference/pins.json").read_text(encoding="utf-8"))
    revision = pins["sources"]["fortress"]["revision"]
    cargo = tomllib.loads((root / "experiments/gdextension/Cargo.toml").read_text(encoding="utf-8"))
    godot_version = cargo["dependencies"]["godot"]["version"].lstrip("=")
    try:
        notice = native["NOTICE.txt"].decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError("native archive NOTICE.txt is not UTF-8") from error
    if f"fortress-rollback/tree/{revision}" not in notice:
        raise ValueError("native archive NOTICE.txt does not name the pinned Fortress revision")
    if f"godot-rust {godot_version}" not in notice or "Mozilla Public License 2.0" not in notice:
        raise ValueError("native archive NOTICE.txt lacks godot-rust attribution")
    expected_notice = (root / "experiments/gdextension/project/addons/fortress_native/NOTICE.txt").read_bytes()
    if native["NOTICE.txt"] != expected_notice:
        raise ValueError("native archive NOTICE.txt differs from canonical notice")
    expected_license = (root / "docs/reference/licenses/fortress-LICENSE-MIT").read_bytes()
    if native["Fortress-LICENSE-MIT.txt"] != expected_license:
        raise ValueError("native archive Fortress license differs from canonical notice")
    return files
