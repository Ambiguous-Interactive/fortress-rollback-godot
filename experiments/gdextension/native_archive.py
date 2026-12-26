"""Validate prebuilt native addon archives before packaging or installation."""
from pathlib import Path
import json
import os
import re
import shutil
import stat
import sys
import tempfile
import tomllib
import zipfile
import zlib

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
MAX_ARCHIVE_BYTES = 16 * 1024 * 1024
MAX_NAME_BYTES = 512
MAX_PATH_SEGMENTS = 16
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
IOS_FILES = (
    "Info.plist",
    "ios-arm64/libfortress_gdextension_experiment.dylib",
    "ios-arm64-simulator/libfortress_gdextension_experiment.dylib",
)
HOST_TAGS = frozenset({"linux.arm64", "linux.x86_64", "macos.arm64", "macos.x86_64", "windows.arm64", "windows.x86_64"})
WINDOWS_RESERVED = frozenset({"CON", "PRN", "AUX", "NUL", *(f"COM{index}" for index in range(1, 10)), *(f"LPT{index}" for index in range(1, 10))})
ELF_MACHINES = {"arm64": 183, "x86_64": 62}
PE_MACHINES = {"arm64": 0xAA64, "x86_64": 0x8664}
MACHO_CPU_TYPES = {0x0100000C: "arm64", 0x01000007: "x86_64"}
MACHO_THIN_MAGIC = b"\xcf\xfa\xed\xfe"
MACHO_FAT_FORMATS = {
    b"\xca\xfe\xba\xbe": ("big", 20, False),
    b"\xbe\xba\xfe\xca": ("little", 20, False),
    b"\xca\xfe\xba\xbf": ("big", 32, True),
    b"\xbf\xba\xfe\xca": ("little", 32, True),
}
MANIFEST_SECTION = re.compile(r"^\[([A-Za-z0-9_.-]+)\]$")
MANIFEST_ENTRY = re.compile(r'^([A-Za-z0-9_.-]+)[ \t\x0b\x0c]*=[ \t\x0b\x0c]*"([^"\\]*)"[ \t\x0b\x0c]*(?:;.*)?$')


def _manifest_sections(data: bytes) -> dict[str, dict[str, str]]:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError("native manifest is not UTF-8") from error
    sections: dict[str, dict[str, str]] = {}
    current: str | None = None
    for number, line in enumerate(re.split(r"\r\n|\r|\n", text), 1):
        stripped = line.strip(" \t\x0b\x0c")
        if not stripped or stripped.startswith(";"):
            continue
        if stripped.startswith("#"):
            raise ValueError(f"invalid native manifest line {number}")
        section = MANIFEST_SECTION.fullmatch(stripped)
        if section:
            name = section.group(1)
            if name not in ("configuration", "libraries") or name in sections:
                raise ValueError(f"invalid native manifest section at line {number}")
            sections[name] = {}
            current = name
            continue
        entry = MANIFEST_ENTRY.fullmatch(stripped)
        if current is None or entry is None:
            raise ValueError(f"invalid native manifest line {number}")
        key, value = entry.groups()
        if key in sections[current]:
            raise ValueError(f"invalid native manifest key at line {number}")
        sections[current][key] = value
    return sections


def _canonical_name(name: str, *, directory: bool = False) -> str:
    raw = name[:-1] if directory and name.endswith("/") else name
    if not raw or raw.startswith("/") or "\\" in raw:
        raise ValueError(f"unsafe native archive entry: {name}")
    if len(raw.encode("utf-8")) > MAX_NAME_BYTES:
        raise ValueError(f"native archive entry name exceeds the size limit: {name}")
    segments = raw.split("/")
    if len(segments) > MAX_PATH_SEGMENTS:
        raise ValueError(f"native archive entry is too deep: {name}")
    for segment in segments:
        if segment in ("", ".", "..") or any(character in '<>:"|?*' or ord(character) < 32 or ord(character) == 127 for character in segment):
            raise ValueError(f"unsafe native archive entry: {name}")
        if segment.endswith((".", " ")) or segment.split(".")[0].upper() in WINDOWS_RESERVED:
            raise ValueError(f"unsafe native archive entry: {name}")
    return "/".join(segments)


def _validate_extra(extra: bytes, name: str) -> None:
    offset = 0
    while offset < len(extra):
        if offset + 4 > len(extra):
            raise ValueError(f"native archive extra field is malformed: {name}")
        header_id = int.from_bytes(extra[offset:offset + 2], "little")
        size = int.from_bytes(extra[offset + 2:offset + 4], "little")
        if offset + 4 + size > len(extra):
            raise ValueError(f"native archive extra field is malformed: {name}")
        if header_id in (0x0001, 0x7075):
            raise ValueError(f"native archive entry has forbidden extra field: {name}")
        offset += 4 + size


def _validate_elf_library(data: bytes, tag: str, architecture: str) -> None:
    if (
        len(data) < 64
        or data[:4] != b"\x7fELF"
        or data[4] != 2
        or data[5] != 1
        or data[6] != 1
        or int.from_bytes(data[16:18], "little") != 3
    ):
        raise ValueError(f"native archive library format differs: {tag}")
    if int.from_bytes(data[18:20], "little") != ELF_MACHINES[architecture]:
        raise ValueError(f"native archive library architecture differs: {tag}")


def _validate_pe_library(data: bytes, tag: str, architecture: str) -> None:
    if len(data) < 64 or data[:2] != b"MZ":
        raise ValueError(f"native archive library format differs: {tag}")
    offset = int.from_bytes(data[0x3C:0x40], "little")
    if offset < 0x40 or offset + 26 > len(data) or data[offset:offset + 4] != b"PE\0\0":
        raise ValueError(f"native archive library format differs: {tag}")
    if int.from_bytes(data[offset + 24:offset + 26], "little") != 0x20B:
        raise ValueError(f"native archive library format differs: {tag}")
    if int.from_bytes(data[offset + 4:offset + 6], "little") != PE_MACHINES[architecture]:
        raise ValueError(f"native archive library architecture differs: {tag}")


def _macho_thin_architecture(header: bytes, tag: str) -> str:
    if len(header) < 32 or header[:4] != MACHO_THIN_MAGIC or int.from_bytes(header[12:16], "little") != 6:
        raise ValueError(f"native archive library format differs: {tag}")
    architecture = MACHO_CPU_TYPES.get(int.from_bytes(header[4:8], "little"))
    if architecture is None:
        raise ValueError(f"native archive library format differs: {tag}")
    return architecture


def _macho_architectures(data: bytes, tag: str) -> set[str]:
    if data[:4] == MACHO_THIN_MAGIC:
        return {_macho_thin_architecture(data[:32], tag)}
    fat = MACHO_FAT_FORMATS.get(data[:4])
    if fat is None or len(data) < 8:
        raise ValueError(f"native archive library format differs: {tag}")
    order, entry_size, wide = fat
    count = int.from_bytes(data[4:8], order)
    if count == 0 or count > 8 or 8 + count * entry_size > len(data):
        raise ValueError(f"native archive library format differs: {tag}")
    architectures: set[str] = set()
    for index in range(count):
        start = 8 + index * entry_size
        architecture = MACHO_CPU_TYPES.get(int.from_bytes(data[start:start + 4], order))
        if architecture is None or architecture in architectures:
            raise ValueError(f"native archive library format differs: {tag}")
        if wide:
            offset = int.from_bytes(data[start + 8:start + 16], order)
            size = int.from_bytes(data[start + 16:start + 24], order)
        else:
            offset = int.from_bytes(data[start + 8:start + 12], order)
            size = int.from_bytes(data[start + 12:start + 16], order)
        if size < 32 or offset + size > len(data):
            raise ValueError(f"native archive library format differs: {tag}")
        if _macho_thin_architecture(data[offset:offset + 32], tag) != architecture:
            raise ValueError(f"native archive library architecture differs: {tag}")
        architectures.add(architecture)
    return architectures


def _validate_macho_library(data: bytes, tag: str, expected: set[str], *, exact: bool) -> None:
    architectures = _macho_architectures(data, tag)
    matched = architectures == expected if exact else expected.issubset(architectures)
    if not matched:
        raise ValueError(f"native archive library architecture differs: {tag}")


def _validate_library_content(tag: str, data: bytes) -> None:
    if tag in ("linux.arm64", "linux.x86_64", "android.arm64", "android.x86_64"):
        _validate_elf_library(data, tag, tag.rsplit(".", 1)[1])
    elif tag in ("windows.arm64", "windows.x86_64"):
        _validate_pe_library(data, tag, tag.rsplit(".", 1)[1])
    elif tag == "macos":
        _validate_macho_library(data, tag, {"arm64", "x86_64"}, exact=True)
    elif tag in ("macos.arm64", "macos.x86_64"):
        _validate_macho_library(data, tag, {tag.rsplit(".", 1)[1]}, exact=False)
    elif tag == "web.wasm32":
        if len(data) < 8 or data[:4] != b"\x00asm" or int.from_bytes(data[4:8], "little") != 1:
            raise ValueError(f"native archive library format differs: {tag}")
    else:
        raise ValueError(f"unsupported native library tag: {tag}")


def _local_header(stream, info: zipfile.ZipInfo) -> int:
    stream.seek(info.header_offset)
    header = stream.read(30)
    if len(header) != 30 or header[:4] != b"PK\x03\x04":
        raise ValueError(f"native archive local header is invalid: {info.filename}")
    if int.from_bytes(header[6:8], "little") != info.flag_bits:
        raise ValueError(f"native archive local header flags differ: {info.filename}")
    if int.from_bytes(header[8:10], "little") != info.compress_type:
        raise ValueError(f"native archive local header compression differs: {info.filename}")
    if not info.flag_bits & 0x8:
        if int.from_bytes(header[14:18], "little") != info.CRC:
            raise ValueError(f"native archive local header CRC differs: {info.filename}")
        if int.from_bytes(header[18:22], "little") != info.compress_size:
            raise ValueError(f"native archive local header compressed size differs: {info.filename}")
        if int.from_bytes(header[22:26], "little") != info.file_size:
            raise ValueError(f"native archive local header uncompressed size differs: {info.filename}")
    name_length = int.from_bytes(header[26:28], "little")
    extra_length = int.from_bytes(header[28:30], "little")
    name_bytes = stream.read(name_length)
    encoding = "utf-8" if info.flag_bits & 0x800 else "cp437"
    if name_bytes != info.orig_filename.encode(encoding):
        raise ValueError(f"native archive local header name differs: {info.filename}")
    extra = stream.read(extra_length)
    if len(extra) != extra_length:
        raise ValueError(f"native archive local header is truncated: {info.filename}")
    _validate_extra(extra, info.filename)
    return info.header_offset + 30 + name_length + extra_length


def _read_entry_data(stream, info: zipfile.ZipInfo, data_offset: int) -> bytes:
    if info.flag_bits & 0x61:
        raise ValueError(f"native archive entry has unsupported ZIP flags: {info.filename}")
    if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        raise ValueError(f"native archive uses unsupported compression: {info.filename}")
    if info.compress_size > MAX_ARCHIVE_BYTES:
        raise ValueError(f"native archive member exceeds the size limit: {info.filename}")
    stream.seek(data_offset)
    compressed = stream.read(info.compress_size)
    if len(compressed) != info.compress_size:
        raise ValueError(f"native archive member is truncated: {info.filename}")
    if info.compress_type == zipfile.ZIP_STORED:
        data = compressed
    else:
        try:
            decompressor = zlib.decompressobj(-15)
            data = decompressor.decompress(compressed, MAX_MEMBER_BYTES + 1)
        except zlib.error as error:
            raise ValueError(f"native archive member is not readable: {info.filename}") from error
        if len(data) > MAX_MEMBER_BYTES:
            raise ValueError(f"native archive member exceeds the size limit: {info.filename}")
        if not decompressor.eof or decompressor.unused_data or decompressor.unconsumed_tail:
            raise ValueError(f"native archive member is not readable: {info.filename}")
    if len(data) != info.file_size or zlib.crc32(data) != info.CRC:
        raise ValueError(f"native archive member differs from its declared size or checksum: {info.filename}")
    return data


def _directory_is_empty(stream, info: zipfile.ZipInfo, data_offset: int) -> bool:
    if info.file_size != 0 or info.CRC != 0 or info.compress_size > 64:
        return False
    if info.flag_bits & 0x61:
        raise ValueError(f"native archive entry has unsupported ZIP flags: {info.filename}")
    if info.compress_type == zipfile.ZIP_STORED:
        return info.compress_size == 0
    if info.compress_type != zipfile.ZIP_DEFLATED:
        raise ValueError(f"native archive uses unsupported compression: {info.filename}")
    stream.seek(data_offset)
    compressed = stream.read(info.compress_size)
    if len(compressed) != info.compress_size:
        raise ValueError(f"native archive directory is truncated: {info.filename}")
    try:
        decompressor = zlib.decompressobj(-15)
        output = decompressor.decompress(compressed, 1)
    except zlib.error as error:
        raise ValueError(f"native archive directory is not readable: {info.filename}") from error
    return not output and decompressor.eof and not decompressor.unused_data and not decompressor.unconsumed_tail


def _read_archive(archive_path: Path) -> tuple[dict[str, bytes], set[str]]:
    with archive_path.open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        if size > MAX_ARCHIVE_BYTES:
            raise ValueError("native archive exceeds the archive size limit")
        try:
            with zipfile.ZipFile(stream) as archive:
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
                    if name != info.orig_filename:
                        raise ValueError(f"native archive entry name differs from raw name: {name}")
                    _validate_extra(info.extra, name)
                    data_offset = _local_header(stream, info)
                    mode = info.external_attr >> 16
                    if stat.S_ISLNK(mode):
                        raise ValueError(f"native archive contains a symlink: {name}")
                    is_directory = info.is_dir() or name.endswith("/") or stat.S_ISDIR(mode)
                    file_type = stat.S_IFMT(mode)
                    if is_directory:
                        if file_type not in (0, stat.S_IFDIR):
                            raise ValueError(f"native archive contains a nonregular entry: {name}")
                    elif file_type not in (0, stat.S_IFREG):
                        raise ValueError(f"native archive contains a nonregular entry: {name}")
                    canonical = _canonical_name(info.orig_filename, directory=is_directory)
                    if canonical in seen:
                        raise ValueError("native archive contains duplicate entries")
                    seen.add(canonical)
                    if is_directory:
                        if not _directory_is_empty(stream, info, data_offset):
                            raise ValueError(f"native archive directory has data: {name}")
                        directories.add(canonical)
                        continue
                    if info.file_size > MAX_MEMBER_BYTES:
                        raise ValueError(f"native archive member exceeds the size limit: {name}")
                    data = _read_entry_data(stream, info, data_offset)
                    total += len(data)
                    if total > MAX_UNCOMPRESSED_BYTES:
                        raise ValueError("native archive exceeds the uncompressed size limit")
                    files[canonical] = data
                return files, directories
        except (zipfile.BadZipFile, NotImplementedError, UnicodeDecodeError, RuntimeError, EOFError, zlib.error, OSError) as error:
            raise ValueError(f"native archive is not readable: {archive_path}") from error


def _check_symlink_components(project: Path, relative: Path) -> None:
    if not relative.parts or any(part in ("", ".", "..") for part in relative.parts):
        raise ValueError(f"unsafe native archive extraction path: {relative}")
    current = project
    for part in relative.parts:
        current = current / part
        if current.is_symlink():
            raise ValueError(f"native archive extraction path follows a symlink: {relative}")


def _project_relative(project: Path, path: Path) -> Path:
    project_abs = Path(os.path.abspath(project))
    path_abs = Path(os.path.abspath(path))
    try:
        return path_abs.relative_to(project_abs)
    except ValueError as error:
        raise ValueError(f"native archive extraction path is outside the project: {path}") from error


def extract_files(project: Path, files: dict[str, bytes], *, remove: tuple[Path, ...] = ()) -> None:
    """Stage validated bytes, then replace destinations without reopening the archive."""
    project = Path(project)
    if project.is_symlink() or not project.is_dir():
        raise ValueError(f"native archive project must be an existing non-symlink directory: {project}")
    relative_removals = [_project_relative(project, Path(item)) for item in remove]
    for name in files:
        _check_symlink_components(project, Path(name))
    for relative in relative_removals:
        _check_symlink_components(project, relative)
    with tempfile.TemporaryDirectory(prefix=".fortress-extract-", dir=project) as temporary:
        stage = Path(temporary)
        for name, data in files.items():
            destination = stage / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)
        for relative in relative_removals:
            target = project / relative
            if target.is_symlink():
                target.unlink()
            elif target.is_dir():
                shutil.rmtree(target)
            elif target.exists():
                target.unlink()
        for name in files:
            destination = project / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            os.replace(stage / name, destination)


def _validate_target_libraries(target: str, tags: set[str], architecture: str | None) -> None:
    if target == "linux":
        if len(tags) != 1 or not next(iter(tags)).startswith("linux."):
            raise ValueError("native archive linux library set differs")
        if architecture is not None and next(iter(tags)) != f"linux.{architecture}":
            raise ValueError("native archive linux library set differs")
    elif target == "web":
        host = tags & HOST_TAGS
        if "web.wasm32" not in tags or len(host) != 1 or len(tags) != 2:
            raise ValueError("native archive web library set differs")
        if architecture is not None and not next(iter(host)).endswith("." + architecture):
            raise ValueError("native archive web library set differs")
    elif target == "macos":
        if tags != {"macos"}:
            raise ValueError("native archive macos library set differs")
    elif target == "windows":
        windows = tags & {"windows.x86_64", "windows.arm64"}
        host = tags & (HOST_TAGS - {"windows.x86_64", "windows.arm64"})
        if len(windows) != 1 or len(host) > 1 or len(tags) != 1 + len(host):
            raise ValueError("native archive windows library set differs")
        if architecture is not None:
            if host:
                if not next(iter(host)).endswith("." + architecture) or next(iter(windows)) != "windows.x86_64":
                    raise ValueError("native archive windows library set differs")
            elif next(iter(windows)) != f"windows.{architecture}":
                raise ValueError("native archive windows library set differs")
    elif target == "android":
        host = tags & HOST_TAGS
        if not {"android.arm64", "android.x86_64"}.issubset(tags) or len(host) != 1 or len(tags) != 3:
            raise ValueError("native archive android library set differs")
        if architecture is not None and not next(iter(host)).endswith("." + architecture):
            raise ValueError("native archive android library set differs")
    elif target == "ios":
        host = tags & {"macos.arm64", "macos.x86_64"}
        if "ios" not in tags or len(host) != 1 or len(tags) != 2:
            raise ValueError("native archive ios library set differs")
        if architecture is not None and next(iter(host)) != f"macos.{architecture}":
            raise ValueError("native archive ios library set differs")
    else:
        raise ValueError(f"unsupported native target: {target}")


def _check_prefix_conflicts(files: dict[str, bytes], directories: set[str]) -> None:
    for name in (*files, *directories):
        prefix = ""
        for segment in name.split("/")[:-1]:
            prefix = f"{prefix}/{segment}" if prefix else segment
            if prefix in files:
                raise ValueError(f"native archive path conflict: {prefix}")


def validate_archive(archive_path: Path, *, root: Path = ROOT, target: str | None = None, architecture: str | None = None) -> dict[str, bytes]:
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
    unsupported = sorted(set(configuration) - {"entry_symbol", "compatibility_minimum"})
    if unsupported:
        raise ValueError(f"unsupported native manifest configuration key: {unsupported[0]}")
    if configuration.get("entry_symbol") != ENTRY_SYMBOL:
        raise ValueError("native manifest entry_symbol differs")
    if configuration.get("compatibility_minimum") != COMPATIBILITY_MINIMUM:
        raise ValueError("native manifest compatibility_minimum differs")
    libraries = sections.get("libraries", {})
    if not libraries:
        raise ValueError("native manifest has no libraries")
    referenced_files: set[str] = set()
    referenced_directories: set[str] = set()
    library_contents: list[tuple[str, bytes]] = []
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
            expected_files = [f"{relative}/{item}" for item in IOS_FILES]
            for expected_file in expected_files:
                if expected_file not in native:
                    raise ValueError(f"native archive missing library: {expected_file}")
                if not native[expected_file]:
                    raise ValueError(f"native archive has empty library: {expected_file}")
                if expected_file.endswith(".dylib"):
                    library_contents.append((tag, native[expected_file]))
            for name in native:
                if name.startswith(relative + "/") and name not in expected_files:
                    raise ValueError(f"unsupported native addon file: {name}")
            referenced_directories.add(relative)
        else:
            if relative not in native:
                raise ValueError(f"native archive missing library: {relative}")
            if not native[relative]:
                raise ValueError(f"native archive has empty library: {relative}")
            library_contents.append((tag, native[relative]))
            referenced_files.add(relative)
    if target is not None:
        if architecture is None:
            raise ValueError("native archive target validation requires an architecture")
        _validate_target_libraries(target, set(libraries), architecture)
    for tag, data in library_contents:
        if tag == "ios":
            _validate_macho_library(data, tag, {"arm64"}, exact=True)
        else:
            _validate_library_content(tag, data)
    for relative in sorted(native):
        if relative in NATIVE_FILES or relative in referenced_files:
            continue
        if any(relative.startswith(library + "/") for library in referenced_directories):
            continue
        raise ValueError(f"unsupported native addon file: {relative}")
    _check_prefix_conflicts(files, directories)
    for directory in sorted(directories):
        prefix = directory + "/"
        if not any(name.startswith(prefix) for name in files):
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
