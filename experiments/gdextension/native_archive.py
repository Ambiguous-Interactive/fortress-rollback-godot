"""Validate prebuilt native addon archives before packaging or installation."""
from pathlib import Path
import errno
import json
import os
import plistlib
import re
import shutil
import stat
import sys
import tempfile
import tomllib
import zipfile
import zlib
from xml.parsers.expat import ExpatError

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
MACHO_CPU_SUBTYPES = {0x0100000C: 0, 0x01000007: 3}
MACHO_THIN_MAGIC = b"\xcf\xfa\xed\xfe"
MACHO_FAT_FORMATS = {
    b"\xca\xfe\xba\xbe": ("big", 20, False),
    b"\xbe\xba\xfe\xca": ("little", 20, False),
    b"\xca\xfe\xba\xbf": ("big", 32, True),
    b"\xbf\xba\xfe\xca": ("little", 32, True),
}
MACHO_PLATFORMS = {"macos": 1, "ios": 2, "ios-simulator": 7}
MACHO_VERSION_MIN_PLATFORMS = {0x24: 1, 0x25: 2, 0x2F: 3, 0x30: 4}
IOS_DYLIB = "libfortress_gdextension_experiment.dylib"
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


def _validate_elf_entry_symbol(data: bytes, tag: str) -> None:
    section_offset = int.from_bytes(data[40:48], "little")
    section_size = int.from_bytes(data[58:60], "little")
    section_count = int.from_bytes(data[60:62], "little")
    if section_count == 0 or section_size != 64 or section_offset < 64 or section_offset + section_count * section_size > len(data):
        raise ValueError(f"native archive library format differs: {tag}")
    dynsym = None
    for index in range(section_count):
        header = section_offset + index * section_size
        kind = int.from_bytes(data[header + 4:header + 8], "little")
        offset = int.from_bytes(data[header + 24:header + 32], "little")
        size = int.from_bytes(data[header + 32:header + 40], "little")
        link = int.from_bytes(data[header + 40:header + 44], "little")
        entry_size = int.from_bytes(data[header + 56:header + 64], "little")
        if kind != 8 and offset + size > len(data):
            raise ValueError(f"native archive library format differs: {tag}")
        if kind == 11:
            if dynsym is not None or link >= section_count:
                raise ValueError(f"native archive library format differs: {tag}")
            dynsym = (offset, size, link, entry_size)
    if dynsym is None:
        raise ValueError(f"native archive library entry symbol differs: {tag}")
    symbol_offset, symbol_size, link, entry_size = dynsym
    if entry_size != 24 or symbol_size % 24 != 0:
        raise ValueError(f"native archive library format differs: {tag}")
    string_header = section_offset + link * section_size
    string_type = int.from_bytes(data[string_header + 4:string_header + 8], "little")
    string_offset = int.from_bytes(data[string_header + 24:string_header + 32], "little")
    string_size = int.from_bytes(data[string_header + 32:string_header + 40], "little")
    if string_type != 3 or string_offset + string_size > len(data):
        raise ValueError(f"native archive library format differs: {tag}")
    wanted = b"gdext_rust_init\x00"
    found = False
    for index in range(1, symbol_size // 24):
        symbol = symbol_offset + index * 24
        name_offset = int.from_bytes(data[symbol:symbol + 4], "little")
        if name_offset + len(wanted) > string_size:
            continue
        if data[string_offset + name_offset:string_offset + name_offset + len(wanted)] != wanted:
            continue
        info = data[symbol + 4]
        other = data[symbol + 5]
        section_index = int.from_bytes(data[symbol + 6:symbol + 8], "little")
        value = int.from_bytes(data[symbol + 8:symbol + 16], "little")
        if (
            (info >> 4) in (1, 2)
            and info & 0x0F == 2
            and (other & 0x3) in (0, 3)
            and section_index != 0
            and value != 0
        ):
            found = True
            break
    if not found:
        raise ValueError(f"native archive library entry symbol differs: {tag}")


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
    if data[7] not in (0, 3):
        raise ValueError(f"native archive library platform differs: {tag}")
    if int.from_bytes(data[18:20], "little") != ELF_MACHINES[architecture]:
        raise ValueError(f"native archive library architecture differs: {tag}")
    program_offset = int.from_bytes(data[32:40], "little")
    program_size = int.from_bytes(data[54:56], "little")
    program_count = int.from_bytes(data[56:58], "little")
    if program_count == 0 or program_size != 56 or program_offset < 64 or program_offset + program_count * program_size > len(data):
        raise ValueError(f"native archive library format differs: {tag}")
    loadable = 0
    dynamic = 0
    android_note = False
    note_steps = 0
    note_step_limit = len(data) // 12
    for index in range(program_count):
        header = program_offset + index * program_size
        kind = int.from_bytes(data[header:header + 4], "little")
        offset = int.from_bytes(data[header + 8:header + 16], "little")
        file_size = int.from_bytes(data[header + 32:header + 40], "little")
        if offset + file_size > len(data):
            raise ValueError(f"native archive library format differs: {tag}")
        if kind == 1 and file_size > 0:
            loadable += 1
        elif kind == 2 and file_size > 0:
            dynamic += 1
        elif kind == 4:
            position = offset
            end = offset + file_size
            while position < end:
                note_steps += 1
                if note_steps > note_step_limit:
                    raise ValueError(f"native archive library format differs: {tag}")
                if position + 12 > end:
                    raise ValueError(f"native archive library format differs: {tag}")
                name_size = int.from_bytes(data[position:position + 4], "little")
                desc_size = int.from_bytes(data[position + 4:position + 8], "little")
                note_type = int.from_bytes(data[position + 8:position + 12], "little")
                name_start = position + 12
                name_end = name_start + name_size
                desc_start = (name_end + 3) & ~3
                desc_end = desc_start + desc_size
                if name_end > end or desc_end > end:
                    raise ValueError(f"native archive library format differs: {tag}")
                if data[name_start:name_end].rstrip(b"\x00") == b"Android" and note_type == 1:
                    android_note = True
                position = (desc_end + 3) & ~3
                if position > end:
                    if desc_end != end:
                        raise ValueError(f"native archive library format differs: {tag}")
                    position = end
    if loadable == 0 or dynamic == 0:
        raise ValueError(f"native archive library format differs: {tag}")
    if tag.startswith("android.") != android_note:
        raise ValueError(f"native archive library platform differs: {tag}")
    _validate_elf_entry_symbol(data, tag)


def _pe_rva_range(sections: list[tuple[int, int, int, int]], data: bytes, rva: int, size: int, tag: str) -> int:
    for virtual, _, raw_pointer, raw_size in sections:
        if virtual <= rva and rva + size <= virtual + raw_size:
            offset = raw_pointer + (rva - virtual)
            if offset + size <= len(data):
                return offset
    raise ValueError(f"native archive library format differs: {tag}")


def _pe_rva_string(sections: list[tuple[int, int, int, int]], data: bytes, rva: int, tag: str) -> bytes:
    for virtual, _, raw_pointer, raw_size in sections:
        if virtual <= rva < virtual + raw_size:
            offset = raw_pointer + (rva - virtual)
            end = min(raw_pointer + raw_size, len(data))
            terminator = data.find(b"\x00", offset, end)
            if terminator >= 0:
                return data[offset:terminator]
    raise ValueError(f"native archive library format differs: {tag}")


def _validate_pe_library(data: bytes, tag: str, architecture: str) -> None:
    if len(data) < 64 or data[:2] != b"MZ":
        raise ValueError(f"native archive library format differs: {tag}")
    offset = int.from_bytes(data[0x3C:0x40], "little")
    if offset < 0x40 or offset + 26 > len(data) or data[offset:offset + 4] != b"PE\0\0":
        raise ValueError(f"native archive library format differs: {tag}")
    sections = int.from_bytes(data[offset + 6:offset + 8], "little")
    optional_size = int.from_bytes(data[offset + 20:offset + 22], "little")
    characteristics = int.from_bytes(data[offset + 22:offset + 24], "little")
    if sections == 0 or sections > 96 or optional_size < 240 or not characteristics & 0x2000:
        raise ValueError(f"native archive library format differs: {tag}")
    if int.from_bytes(data[offset + 24:offset + 26], "little") != 0x20B:
        raise ValueError(f"native archive library format differs: {tag}")
    if int.from_bytes(data[offset + 4:offset + 6], "little") != PE_MACHINES[architecture]:
        raise ValueError(f"native archive library architecture differs: {tag}")
    section_table = offset + 24 + optional_size
    if section_table + sections * 40 > len(data):
        raise ValueError(f"native archive library format differs: {tag}")
    raw_sections = 0
    section_ranges: list[tuple[int, int, int, int]] = []
    for index in range(sections):
        section = section_table + index * 40
        virtual_size = int.from_bytes(data[section + 8:section + 12], "little")
        virtual_address = int.from_bytes(data[section + 12:section + 16], "little")
        raw_size = int.from_bytes(data[section + 16:section + 20], "little")
        raw_pointer = int.from_bytes(data[section + 20:section + 24], "little")
        if raw_size:
            if raw_pointer == 0 or raw_pointer + raw_size > len(data):
                raise ValueError(f"native archive library format differs: {tag}")
            raw_sections += 1
        section_ranges.append((virtual_address, virtual_size, raw_pointer, raw_size))
    if raw_sections == 0:
        raise ValueError(f"native archive library format differs: {tag}")
    optional = offset + 24
    export_rva = int.from_bytes(data[optional + 112:optional + 116], "little")
    export_size = int.from_bytes(data[optional + 116:optional + 120], "little")
    if export_rva == 0 or export_size < 40:
        raise ValueError(f"native archive library entry symbol differs: {tag}")
    export_offset = _pe_rva_range(section_ranges, data, export_rva, 40, tag)
    function_count = int.from_bytes(data[export_offset + 20:export_offset + 24], "little")
    name_count = int.from_bytes(data[export_offset + 24:export_offset + 28], "little")
    function_rva = int.from_bytes(data[export_offset + 28:export_offset + 32], "little")
    name_rva = int.from_bytes(data[export_offset + 32:export_offset + 36], "little")
    ordinal_rva = int.from_bytes(data[export_offset + 36:export_offset + 40], "little")
    if function_count == 0 or name_count == 0:
        raise ValueError(f"native archive library entry symbol differs: {tag}")
    functions_offset = _pe_rva_range(section_ranges, data, function_rva, function_count * 4, tag)
    names_offset = _pe_rva_range(section_ranges, data, name_rva, name_count * 4, tag)
    ordinals_offset = _pe_rva_range(section_ranges, data, ordinal_rva, name_count * 2, tag)
    found = False
    for index in range(name_count):
        item_rva = int.from_bytes(data[names_offset + index * 4:names_offset + index * 4 + 4], "little")
        name = _pe_rva_string(section_ranges, data, item_rva, tag)
        if name != b"gdext_rust_init":
            continue
        ordinal = int.from_bytes(data[ordinals_offset + index * 2:ordinals_offset + index * 2 + 2], "little")
        if ordinal >= function_count:
            raise ValueError(f"native archive library format differs: {tag}")
        entry_rva = int.from_bytes(data[functions_offset + ordinal * 4:functions_offset + ordinal * 4 + 4], "little")
        if entry_rva == 0:
            raise ValueError(f"native archive library entry symbol differs: {tag}")
        found = True
        break
    if not found:
        raise ValueError(f"native archive library entry symbol differs: {tag}")


def _macho_uleb(data: bytes, offset: int, end: int, tag: str) -> tuple[int, int]:
    value = 0
    shift = 0
    for _ in range(10):
        if offset >= end:
            raise ValueError(f"native archive library format differs: {tag}")
        byte = data[offset]
        offset += 1
        value |= (byte & 0x7F) << shift
        if not byte & 0x80:
            if value > 0xFFFFFFFFFFFFFFFF:
                raise ValueError(f"native archive library format differs: {tag}")
            return value, offset
        shift += 7
    raise ValueError(f"native archive library format differs: {tag}")


def _macho_export_contains(
    trie: bytes,
    target: bytes,
    tag: str,
    executable_ranges: list[tuple[int, int]],
    image_base: int,
) -> bool:
    end = len(trie)
    if end < 2:
        raise ValueError(f"native archive library format differs: {tag}")
    stack: list[tuple[int, bytes | None]] = [(0, b"")]
    visited: set[int] = set()
    found = False
    while stack:
        offset, prefix = stack.pop()
        if offset >= end or offset in visited:
            raise ValueError(f"native archive library format differs: {tag}")
        visited.add(offset)
        terminal_size, position = _macho_uleb(trie, offset, end, tag)
        terminal_end = position + terminal_size
        if terminal_end > end:
            raise ValueError(f"native archive library format differs: {tag}")
        if terminal_size:
            flags, payload = _macho_uleb(trie, position, terminal_end, tag)
            if flags & 0x08:
                _, payload = _macho_uleb(trie, payload, terminal_end, tag)
                terminator = trie.find(b"\x00", payload, terminal_end)
                if terminator < 0:
                    raise ValueError(f"native archive library format differs: {tag}")
                payload = terminator + 1
                address = 0
            else:
                address, payload = _macho_uleb(trie, payload, terminal_end, tag)
                if flags & 0x10:
                    _, payload = _macho_uleb(trie, payload, terminal_end, tag)
            if payload != terminal_end:
                raise ValueError(f"native archive library format differs: {tag}")
            if (
                prefix == target and flags & 0x1B == 0 and address != 0
                and address <= 0xFFFFFFFFFFFFFFFF - image_base
                and any(start <= image_base + address < stop for start, stop in executable_ranges)
            ):
                found = True
        if terminal_end >= end:
            raise ValueError(f"native archive library format differs: {tag}")
        child_count = trie[terminal_end]
        position = terminal_end + 1
        for _ in range(child_count):
            terminator = trie.find(b"\x00", position, end)
            if terminator <= position:
                raise ValueError(f"native archive library format differs: {tag}")
            edge = trie[position:terminator]
            position = terminator + 1
            child_offset, position = _macho_uleb(trie, position, end, tag)
            if child_offset >= end:
                raise ValueError(f"native archive library format differs: {tag}")
            child_prefix = None if prefix is None else prefix + edge
            if child_prefix is not None and not target.startswith(child_prefix):
                child_prefix = None
            stack.append((child_offset, child_prefix))
    return found


def _macho_symtab_contains(
    data: bytes,
    start: int,
    end: int,
    symbol_offset: int,
    symbol_count: int,
    string_offset: int,
    string_size: int,
    target: bytes,
    tag: str,
    executable_sections: dict[int, tuple[int, int]],
) -> bool:
    slice_size = end - start
    if symbol_offset + symbol_count * 16 > slice_size or string_offset + string_size > slice_size:
        raise ValueError(f"native archive library format differs: {tag}")
    symbols_start = start + symbol_offset
    strings_start = start + string_offset
    wanted = target + b"\x00"
    for index in range(symbol_count):
        symbol = symbols_start + index * 16
        name_index = int.from_bytes(data[symbol:symbol + 4], "little")
        if name_index + len(wanted) > string_size:
            continue
        if data[strings_start + name_index:strings_start + name_index + len(wanted)] != wanted:
            continue
        kind = data[symbol + 4]
        section = data[symbol + 5]
        value = int.from_bytes(data[symbol + 8:symbol + 16], "little")
        found = executable_sections.get(section)
        if (
            (kind & 0x0E) == 0x0E and kind & 0x01 and not kind & 0x10 and not kind & 0xE0
            and value != 0 and found is not None and found[0] <= value < found[1]
        ):
            return True
    return False


def _macho_thin_metadata(data: bytes, start: int, end: int, tag: str) -> tuple[str, int]:
    if (
        end - start < 32
        or data[start:start + 4] != MACHO_THIN_MAGIC
        or int.from_bytes(data[start + 12:start + 16], "little") != 6
    ):
        raise ValueError(f"native archive library format differs: {tag}")
    cpu = int.from_bytes(data[start + 4:start + 8], "little")
    architecture = MACHO_CPU_TYPES.get(cpu)
    if architecture is None or int.from_bytes(data[start + 8:start + 12], "little") & 0x00FFFFFF != MACHO_CPU_SUBTYPES[cpu]:
        raise ValueError(f"native archive library format differs: {tag}")
    command_count = int.from_bytes(data[start + 16:start + 20], "little")
    command_bytes = int.from_bytes(data[start + 20:start + 24], "little")
    commands_end = start + 32 + command_bytes
    if commands_end > end:
        raise ValueError(f"native archive library format differs: {tag}")
    offset = start + 32
    platforms: list[int] = []
    executable_ranges: list[tuple[int, int]] = []
    executable_sections: dict[int, tuple[int, int]] = {}
    image_base: int | None = None
    section_count = 0
    loadable_segments = 0
    exports: list[tuple[int, int]] = []
    symtab: tuple[int, int, int, int] | None = None
    for _ in range(command_count):
        if offset + 8 > commands_end:
            raise ValueError(f"native archive library format differs: {tag}")
        command = int.from_bytes(data[offset:offset + 4], "little")
        size = int.from_bytes(data[offset + 4:offset + 8], "little")
        if size < 8 or offset + size > commands_end:
            raise ValueError(f"native archive library format differs: {tag}")
        if command == 0x32:
            if size < 24:
                raise ValueError(f"native archive library format differs: {tag}")
            platforms.append(int.from_bytes(data[offset + 8:offset + 12], "little"))
        elif command in MACHO_VERSION_MIN_PLATFORMS:
            if size < 16:
                raise ValueError(f"native archive library format differs: {tag}")
            platforms.append(MACHO_VERSION_MIN_PLATFORMS[command])
        elif command == 0x19:
            if size < 72:
                raise ValueError(f"native archive library format differs: {tag}")
            sections = int.from_bytes(data[offset + 64:offset + 68], "little")
            if size < 72 + sections * 80:
                raise ValueError(f"native archive library format differs: {tag}")
            vmaddr = int.from_bytes(data[offset + 24:offset + 32], "little")
            vmsize = int.from_bytes(data[offset + 32:offset + 40], "little")
            file_offset = int.from_bytes(data[offset + 40:offset + 48], "little")
            file_size = int.from_bytes(data[offset + 48:offset + 56], "little")
            init_prot = int.from_bytes(data[offset + 60:offset + 64], "little")
            if file_offset + file_size > end - start or vmsize < file_size:
                raise ValueError(f"native archive library format differs: {tag}")
            if file_size > 0:
                loadable_segments += 1
            executable = bool(init_prot & 4 and vmsize > 0)
            if executable:
                if vmaddr > 0xFFFFFFFFFFFFFFFF - vmsize:
                    raise ValueError(f"native archive library format differs: {tag}")
                if image_base is None:
                    image_base = vmaddr
            sections_start = offset + 72
            for index in range(sections):
                section = sections_start + index * 80
                flags = int.from_bytes(data[section + 64:section + 68], "little")
                section_type = flags & 0xFF
                if executable and flags & 0x80000400 and section_type not in (1, 0xC, 0x12):
                    section_addr = int.from_bytes(data[section + 32:section + 40], "little")
                    section_size = int.from_bytes(data[section + 40:section + 48], "little")
                    if section_size == 0:
                        continue
                    section_offset = int.from_bytes(data[section + 48:section + 52], "little")
                    if (section_offset < file_offset
                            or section_offset + section_size > file_offset + file_size
                            or section_addr != vmaddr + section_offset - file_offset
                            or section_addr + section_size > vmaddr + vmsize):
                        raise ValueError(f"native archive library format differs: {tag}")
                    section_range = (section_addr, section_addr + section_size)
                    executable_ranges.append(section_range)
                    executable_sections[section_count + index + 1] = section_range
            section_count += sections
        elif command in (0x22, 0x80000022):
            if size < 48:
                raise ValueError(f"native archive library format differs: {tag}")
            export = (
                int.from_bytes(data[offset + 40:offset + 44], "little"),
                int.from_bytes(data[offset + 44:offset + 48], "little"),
            )
            if export[1]:
                if exports and export not in exports:
                    raise ValueError(f"native archive library format differs: {tag}")
                if not exports:
                    exports.append(export)
        elif command == 0x80000033:
            if size < 16:
                raise ValueError(f"native archive library format differs: {tag}")
            export = (
                int.from_bytes(data[offset + 8:offset + 12], "little"),
                int.from_bytes(data[offset + 12:offset + 16], "little"),
            )
            if export[1]:
                if exports and export not in exports:
                    raise ValueError(f"native archive library format differs: {tag}")
                if not exports:
                    exports.append(export)
        elif command == 0x2:
            if size < 24 or symtab is not None:
                raise ValueError(f"native archive library format differs: {tag}")
            symtab = (
                int.from_bytes(data[offset + 8:offset + 12], "little"),
                int.from_bytes(data[offset + 12:offset + 16], "little"),
                int.from_bytes(data[offset + 16:offset + 20], "little"),
                int.from_bytes(data[offset + 20:offset + 24], "little"),
            )
        offset += size
    if offset != commands_end or len(platforms) != 1 or loadable_segments == 0 or not executable_ranges:
        raise ValueError(f"native archive library format differs: {tag}")
    target = b"_gdext_rust_init"
    if exports:
        export_offset, export_size = exports[0]
        if export_offset + export_size > end - start:
            raise ValueError(f"native archive library format differs: {tag}")
        trie = data[start + export_offset:start + export_offset + export_size]
        if not _macho_export_contains(trie, target, tag, executable_ranges, image_base or 0):
            raise ValueError(f"native archive library entry symbol differs: {tag}")
    elif symtab is not None:
        if not _macho_symtab_contains(data, start, end, *symtab, target, tag, executable_sections):
            raise ValueError(f"native archive library entry symbol differs: {tag}")
    else:
        raise ValueError(f"native archive library entry symbol differs: {tag}")
    return architecture, platforms[0]


def _macho_architectures(data: bytes, tag: str, expected_platform: int) -> set[str]:
    if data[:4] == MACHO_THIN_MAGIC:
        architecture, platform = _macho_thin_metadata(data, 0, len(data), tag)
        if platform != expected_platform:
            raise ValueError(f"native archive library platform differs: {tag}")
        return {architecture}
    fat = MACHO_FAT_FORMATS.get(data[:4])
    if fat is None or len(data) < 8:
        raise ValueError(f"native archive library format differs: {tag}")
    order, entry_size, wide = fat
    count = int.from_bytes(data[4:8], order)
    if count == 0 or count > 8 or 8 + count * entry_size > len(data):
        raise ValueError(f"native archive library format differs: {tag}")
    architectures: set[str] = set()
    ranges: list[tuple[int, int]] = []
    for index in range(count):
        start = 8 + index * entry_size
        cpu = int.from_bytes(data[start:start + 4], order)
        architecture = MACHO_CPU_TYPES.get(cpu)
        if architecture is None or architecture in architectures or int.from_bytes(data[start + 4:start + 8], order) & 0x00FFFFFF != MACHO_CPU_SUBTYPES[cpu]:
            raise ValueError(f"native archive library format differs: {tag}")
        if wide:
            offset = int.from_bytes(data[start + 8:start + 16], order)
            size = int.from_bytes(data[start + 16:start + 24], order)
        else:
            offset = int.from_bytes(data[start + 8:start + 12], order)
            size = int.from_bytes(data[start + 12:start + 16], order)
        if size < 32 or offset < 8 + count * entry_size or offset + size > len(data):
            raise ValueError(f"native archive library format differs: {tag}")
        slice_architecture, platform = _macho_thin_metadata(data, offset, offset + size, tag)
        if slice_architecture != architecture:
            raise ValueError(f"native archive library architecture differs: {tag}")
        if platform != expected_platform:
            raise ValueError(f"native archive library platform differs: {tag}")
        architectures.add(architecture)
        ranges.append((offset, offset + size))
    ordered = sorted(ranges)
    if any(previous[1] > following[0] for previous, following in zip(ordered, ordered[1:])):
        raise ValueError(f"native archive library format differs: {tag}")
    return architectures


def _validate_macho_library(data: bytes, tag: str, expected: set[str], *, exact: bool, platform: int) -> None:
    architectures = _macho_architectures(data, tag, platform)
    matched = architectures == expected if exact else expected.issubset(architectures)
    if not matched:
        raise ValueError(f"native archive library architecture differs: {tag}")


def _validate_library_content(tag: str, data: bytes) -> None:
    if tag in ("linux.arm64", "linux.x86_64", "android.arm64", "android.x86_64"):
        _validate_elf_library(data, tag, tag.rsplit(".", 1)[1])
    elif tag in ("windows.arm64", "windows.x86_64"):
        _validate_pe_library(data, tag, tag.rsplit(".", 1)[1])
    elif tag == "macos":
        _validate_macho_library(data, tag, {"arm64", "x86_64"}, exact=True, platform=MACHO_PLATFORMS["macos"])
    elif tag in ("macos.arm64", "macos.x86_64"):
        _validate_macho_library(data, tag, {tag.rsplit(".", 1)[1]}, exact=False, platform=MACHO_PLATFORMS["macos"])
    elif tag == "web.wasm32":
        _validate_wasm_library(data, tag)
    else:
        raise ValueError(f"unsupported native library tag: {tag}")


def _wasm_u32(data: bytes, offset: int, end: int, tag: str) -> tuple[int, int]:
    value = 0
    shift = 0
    for _ in range(5):
        if offset >= end:
            raise ValueError(f"native archive library format differs: {tag}")
        byte = data[offset]
        offset += 1
        value |= (byte & 0x7F) << shift
        if not byte & 0x80:
            if value > 0xFFFFFFFF:
                raise ValueError(f"native archive library format differs: {tag}")
            return value, offset
        shift += 7
    raise ValueError(f"native archive library format differs: {tag}")


WASM_VALUE_TYPES = frozenset({0x6F, 0x70, 0x7B, 0x7C, 0x7D, 0x7E, 0x7F})


def _wasm_limits(data: bytes, offset: int, end: int, tag: str, *, memory: bool) -> int:
    flags, offset = _wasm_u32(data, offset, end, tag)
    if memory and flags & 0x2:
        raise ValueError(f"native archive library is threaded: {tag}")
    if flags & ~(0x3 if memory else 0x1):
        raise ValueError(f"native archive library format differs: {tag}")
    _, offset = _wasm_u32(data, offset, end, tag)
    if flags & 0x1:
        _, offset = _wasm_u32(data, offset, end, tag)
    return offset


def _wasm_sleb(data: bytes, offset: int, end: int, tag: str, bits: int) -> int:
    max_bytes = (bits + 6) // 7
    for _ in range(max_bytes):
        if offset >= end:
            raise ValueError(f"native archive library format differs: {tag}")
        byte = data[offset]
        offset += 1
        if not byte & 0x80:
            return offset
    raise ValueError(f"native archive library format differs: {tag}")


def _wasm_valtype(data: bytes, offset: int, end: int, tag: str) -> int:
    if offset >= end or data[offset] not in WASM_VALUE_TYPES:
        raise ValueError(f"native archive library format differs: {tag}")
    return offset + 1


def _wasm_reftype(data: bytes, offset: int, end: int, tag: str) -> int:
    if offset >= end or data[offset] not in (0x6F, 0x70):
        raise ValueError(f"native archive library format differs: {tag}")
    return offset + 1


def _wasm_const_expr(data: bytes, offset: int, end: int, tag: str) -> int:
    while True:
        if offset >= end:
            raise ValueError(f"native archive library format differs: {tag}")
        opcode = data[offset]
        offset += 1
        if opcode == 0x0B:
            return offset
        if opcode == 0x41:
            offset = _wasm_sleb(data, offset, end, tag, 32)
        elif opcode == 0x42:
            offset = _wasm_sleb(data, offset, end, tag, 64)
        elif opcode == 0x43:
            if offset + 4 > end:
                raise ValueError(f"native archive library format differs: {tag}")
            offset += 4
        elif opcode == 0x44:
            if offset + 8 > end:
                raise ValueError(f"native archive library format differs: {tag}")
            offset += 8
        elif opcode in (0x23, 0xD2):
            _, offset = _wasm_u32(data, offset, end, tag)
        elif opcode == 0xD0:
            offset = _wasm_sleb(data, offset, end, tag, 33)
        elif opcode in (0x6A, 0x6B, 0x6C, 0x7C, 0x7D, 0x7E):
            pass
        elif opcode == 0xFD:
            subopcode, offset = _wasm_u32(data, offset, end, tag)
            if subopcode != 0x0C or offset + 16 > end:
                raise ValueError(f"native archive library format differs: {tag}")
            offset += 16
        else:
            raise ValueError(f"native archive library format differs: {tag}")


def _wasm_func_indexes(data: bytes, offset: int, end: int, tag: str) -> int:
    count, offset = _wasm_u32(data, offset, end, tag)
    for _ in range(count):
        _, offset = _wasm_u32(data, offset, end, tag)
    return offset


def _wasm_expr_vector(data: bytes, offset: int, end: int, tag: str) -> int:
    count, offset = _wasm_u32(data, offset, end, tag)
    for _ in range(count):
        offset = _wasm_const_expr(data, offset, end, tag)
    return offset


def _validate_wasm_library(data: bytes, tag: str) -> None:
    if len(data) < 8 or data[:4] != b"\x00asm" or int.from_bytes(data[4:8], "little") != 1:
        raise ValueError(f"native archive library format differs: {tag}")
    order = {1: 1, 2: 2, 3: 3, 4: 4, 5: 5, 6: 6, 7: 7, 8: 8, 9: 9, 12: 10, 10: 11, 11: 12}
    offset = 8
    last_order = 0
    seen: set[int] = set()
    memories = 0
    imported_functions = 0
    imported_tables = 0
    imported_memories = 0
    imported_globals = 0
    imported_tags = 0
    defined_functions: int | None = None
    defined_tables = 0
    defined_memories = 0
    defined_globals = 0
    code_entries: int | None = None
    exported_names: set[bytes] = set()
    has_entry = False
    while offset < len(data):
        section_id = data[offset]
        offset += 1
        if section_id not in order and section_id != 0:
            raise ValueError(f"native archive library format differs: {tag}")
        size, offset = _wasm_u32(data, offset, len(data), tag)
        end = offset + size
        if end > len(data):
            raise ValueError(f"native archive library format differs: {tag}")
        if section_id != 0:
            if section_id in seen or order[section_id] <= last_order:
                raise ValueError(f"native archive library format differs: {tag}")
            seen.add(section_id)
            last_order = order[section_id]
        if section_id == 0:
            name_size, position = _wasm_u32(data, offset, end, tag)
            if position + name_size > end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 1:
            count, position = _wasm_u32(data, offset, end, tag)
            for _ in range(count):
                if position >= end or data[position] != 0x60:
                    raise ValueError(f"native archive library format differs: {tag}")
                position += 1
                params, position = _wasm_u32(data, position, end, tag)
                for _ in range(params):
                    position = _wasm_valtype(data, position, end, tag)
                results, position = _wasm_u32(data, position, end, tag)
                for _ in range(results):
                    position = _wasm_valtype(data, position, end, tag)
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 2:
            count, position = _wasm_u32(data, offset, end, tag)
            for _ in range(count):
                length, position = _wasm_u32(data, position, end, tag)
                position += length
                if position > end:
                    raise ValueError(f"native archive library format differs: {tag}")
                length, position = _wasm_u32(data, position, end, tag)
                position += length
                if position > end or position >= end:
                    raise ValueError(f"native archive library format differs: {tag}")
                kind = data[position]
                position += 1
                if kind == 0:
                    _, position = _wasm_u32(data, position, end, tag)
                    imported_functions += 1
                elif kind == 1:
                    position = _wasm_limits(data, _wasm_reftype(data, position, end, tag), end, tag, memory=False)
                    imported_tables += 1
                elif kind == 2:
                    position = _wasm_limits(data, position, end, tag, memory=True)
                    imported_memories += 1
                    memories += 1
                elif kind == 3:
                    position = _wasm_valtype(data, position, end, tag)
                    if position >= end or data[position] not in (0, 1):
                        raise ValueError(f"native archive library format differs: {tag}")
                    position += 1
                    imported_globals += 1
                elif kind == 4:
                    if position >= end:
                        raise ValueError(f"native archive library format differs: {tag}")
                    _, position = _wasm_u32(data, position + 1, end, tag)
                    imported_tags += 1
                else:
                    raise ValueError(f"native archive library format differs: {tag}")
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 3:
            count, position = _wasm_u32(data, offset, end, tag)
            defined_functions = count
            for _ in range(count):
                _, position = _wasm_u32(data, position, end, tag)
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 4:
            count, position = _wasm_u32(data, offset, end, tag)
            defined_tables = count
            for _ in range(count):
                position = _wasm_limits(data, _wasm_reftype(data, position, end, tag), end, tag, memory=False)
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 5:
            count, position = _wasm_u32(data, offset, end, tag)
            defined_memories = count
            for _ in range(count):
                position = _wasm_limits(data, position, end, tag, memory=True)
                memories += 1
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 6:
            count, position = _wasm_u32(data, offset, end, tag)
            defined_globals = count
            for _ in range(count):
                position = _wasm_valtype(data, position, end, tag)
                if position >= end or data[position] not in (0, 1):
                    raise ValueError(f"native archive library format differs: {tag}")
                position = _wasm_const_expr(data, position + 1, end, tag)
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 7:
            count, position = _wasm_u32(data, offset, end, tag)
            for _ in range(count):
                length, position = _wasm_u32(data, position, end, tag)
                if position + length > end:
                    raise ValueError(f"native archive library format differs: {tag}")
                name = data[position:position + length]
                position += length
                if name in exported_names:
                    raise ValueError(f"native archive library format differs: {tag}")
                exported_names.add(name)
                if position >= end:
                    raise ValueError(f"native archive library format differs: {tag}")
                kind = data[position]
                position += 1
                if kind > 4:
                    raise ValueError(f"native archive library format differs: {tag}")
                index_value, position = _wasm_u32(data, position, end, tag)
                if kind == 0 and defined_functions is None:
                    raise ValueError(f"native archive library format differs: {tag}")
                imported, defined = {
                    0: (imported_functions, defined_functions or 0),
                    1: (imported_tables, defined_tables),
                    2: (imported_memories, defined_memories),
                    3: (imported_globals, defined_globals),
                    4: (imported_tags, 0),
                }[kind]
                if not 0 <= index_value < imported + defined:
                    raise ValueError(f"native archive library format differs: {tag}")
                if name == b"gdext_rust_init" and kind == 0 and index_value >= imported:
                    has_entry = True
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id in (8, 12):
            _, position = _wasm_u32(data, offset, end, tag)
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 9:
            count, position = _wasm_u32(data, offset, end, tag)
            for _ in range(count):
                flags, position = _wasm_u32(data, position, end, tag)
                if flags == 0:
                    position = _wasm_func_indexes(data, _wasm_const_expr(data, position, end, tag), end, tag)
                elif flags == 1:
                    if position >= end or data[position] != 0:
                        raise ValueError(f"native archive library format differs: {tag}")
                    position = _wasm_func_indexes(data, position + 1, end, tag)
                elif flags == 2:
                    _, position = _wasm_u32(data, position, end, tag)
                    position = _wasm_const_expr(data, position, end, tag)
                    if position >= end or data[position] != 0:
                        raise ValueError(f"native archive library format differs: {tag}")
                    position = _wasm_func_indexes(data, position + 1, end, tag)
                elif flags == 3:
                    if position >= end or data[position] != 0:
                        raise ValueError(f"native archive library format differs: {tag}")
                    position = _wasm_func_indexes(data, position + 1, end, tag)
                elif flags == 4:
                    position = _wasm_expr_vector(data, _wasm_const_expr(data, position, end, tag), end, tag)
                elif flags == 5:
                    position = _wasm_expr_vector(data, _wasm_reftype(data, position, end, tag), end, tag)
                elif flags == 6:
                    _, position = _wasm_u32(data, position, end, tag)
                    position = _wasm_const_expr(data, position, end, tag)
                    position = _wasm_expr_vector(data, _wasm_reftype(data, position, end, tag), end, tag)
                elif flags == 7:
                    position = _wasm_expr_vector(data, _wasm_reftype(data, position, end, tag), end, tag)
                else:
                    raise ValueError(f"native archive library format differs: {tag}")
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 10:
            count, position = _wasm_u32(data, offset, end, tag)
            code_entries = count
            for _ in range(count):
                body_size, position = _wasm_u32(data, position, end, tag)
                body_end = position + body_size
                if body_end > end:
                    raise ValueError(f"native archive library format differs: {tag}")
                local_count, body_position = _wasm_u32(data, position, body_end, tag)
                for _ in range(local_count):
                    _, body_position = _wasm_u32(data, body_position, body_end, tag)
                    body_position = _wasm_valtype(data, body_position, body_end, tag)
                if body_position >= body_end or data[body_end - 1] != 0x0B:
                    raise ValueError(f"native archive library format differs: {tag}")
                position = body_end
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        elif section_id == 11:
            count, position = _wasm_u32(data, offset, end, tag)
            for _ in range(count):
                flags, position = _wasm_u32(data, position, end, tag)
                if flags == 0:
                    position = _wasm_const_expr(data, position, end, tag)
                elif flags == 2:
                    _, position = _wasm_u32(data, position, end, tag)
                    position = _wasm_const_expr(data, position, end, tag)
                elif flags != 1:
                    raise ValueError(f"native archive library format differs: {tag}")
                length, position = _wasm_u32(data, position, end, tag)
                position += length
                if position > end:
                    raise ValueError(f"native archive library format differs: {tag}")
            if position != end:
                raise ValueError(f"native archive library format differs: {tag}")
        offset = end
    if (defined_functions or 0) != (code_entries or 0) or not seen or memories == 0 or not has_entry:
        raise ValueError(f"native archive library format differs: {tag}")


def _validate_xcframework_plist(data: bytes, tag: str) -> None:
    try:
        plist = plistlib.loads(data)
    except (plistlib.InvalidFileException, ValueError, TypeError, OverflowError, ExpatError) as error:
        raise ValueError(f"native archive xcframework Info.plist is not readable: {tag}") from error
    if (
        not isinstance(plist, dict)
        or plist.get("CFBundlePackageType") != "XFWK"
        or plist.get("XCFrameworkFormatVersion") != "1.0"
    ):
        raise ValueError(f"native archive xcframework Info.plist format differs: {tag}")
    libraries = plist.get("AvailableLibraries")
    if not isinstance(libraries, list):
        raise ValueError(f"native archive xcframework Info.plist metadata differs: {tag}")
    entries: dict[str, dict] = {}
    for entry in libraries:
        if not isinstance(entry, dict):
            raise ValueError(f"native archive xcframework Info.plist metadata differs: {tag}")
        identifier = entry.get("LibraryIdentifier")
        if not isinstance(identifier, str) or identifier in entries:
            raise ValueError(f"native archive xcframework Info.plist metadata differs: {tag}")
        entries[identifier] = entry
    expected = {"ios-arm64": False, "ios-arm64-simulator": True}
    if set(entries) != set(expected):
        raise ValueError(f"native archive xcframework Info.plist metadata differs: {tag}")
    for identifier, simulator in expected.items():
        entry = entries[identifier]
        if entry.get("SupportedPlatform") != "ios":
            raise ValueError(f"native archive xcframework Info.plist platform differs: {tag}")
        variant = entry.get("SupportedPlatformVariant")
        if simulator:
            if variant != "simulator":
                raise ValueError(f"native archive xcframework Info.plist platform differs: {tag}")
        elif variant not in (None, ""):
            raise ValueError(f"native archive xcframework Info.plist platform differs: {tag}")
        if entry.get("SupportedArchitectures") != ["arm64"]:
            raise ValueError(f"native archive xcframework Info.plist architecture differs: {tag}")
        if entry.get("LibraryPath") != IOS_DYLIB:
            raise ValueError(f"native archive xcframework Info.plist metadata differs: {tag}")


def _local_header(stream, info: zipfile.ZipInfo) -> int:
    stream.seek(info.header_offset)
    header = stream.read(30)
    if len(header) != 30 or header[:4] != b"PK\x03\x04":
        raise ValueError(f"native archive local header is invalid: {info.filename}")
    if int.from_bytes(header[6:8], "little") != info.flag_bits:
        raise ValueError(f"native archive local header flags differ: {info.filename}")
    if int.from_bytes(header[8:10], "little") != info.compress_type:
        raise ValueError(f"native archive local header compression differs: {info.filename}")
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
    if info.flag_bits & 0x69:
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
    if info.flag_bits & 0x69:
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


_SECURE_DIRECTORY_FDS = os.name == "posix" and hasattr(os, "O_NOFOLLOW")


def _is_link(path: Path) -> bool:
    if path.is_symlink():
        return True
    isjunction = getattr(os.path, "isjunction", None)
    return bool(isjunction is not None and isjunction(path))


def _check_project_links(project: Path) -> None:
    path = Path(project)
    if not path.is_absolute():
        path = Path(os.getcwd()) / path
    anchor = Path(path.anchor)
    current = anchor
    for part in path.parts[1:]:
        if part in ("", "."):
            continue
        if part == "..":
            current = current.parent if current != anchor else current
            continue
        current = current / part
        if _is_link(current):
            raise ValueError(f"native archive project must be an existing non-symlink directory (symlink or junction in path): {project}")


def _check_symlink_components(project: Path, relative: Path) -> None:
    if not relative.parts or any(part in ("", ".", "..") for part in relative.parts):
        raise ValueError(f"unsafe native archive extraction path: {relative}")
    _check_project_links(project)
    current = project
    for part in relative.parts:
        current = current / part
        if _is_link(current):
            raise ValueError(f"native archive extraction path follows a symlink or junction: {relative}")


def _project_relative(project: Path, path: Path) -> Path:
    project_abs = Path(os.path.abspath(project))
    path_abs = Path(os.path.abspath(path))
    try:
        return path_abs.relative_to(project_abs)
    except ValueError as error:
        raise ValueError(f"native archive extraction path is outside the project: {path}") from error


def _open_directory_chain(root_fd: int, parts: tuple[str, ...], *, create: bool) -> int:
    current = os.dup(root_fd)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    try:
        for part in parts:
            try:
                next_fd = os.open(part, flags, dir_fd=current)
            except FileNotFoundError:
                if not create:
                    raise
                try:
                    os.mkdir(part, 0o755, dir_fd=current)
                except FileExistsError:
                    pass
                try:
                    next_fd = os.open(part, flags, dir_fd=current)
                except OSError as error:
                    if error.errno in (errno.ELOOP, errno.ENOTDIR):
                        raise ValueError(f"native archive extraction path follows a symlink or junction: {part}") from error
                    raise
            except OSError as error:
                if error.errno in (errno.ELOOP, errno.ENOTDIR):
                    raise ValueError(f"native archive extraction path follows a symlink or junction: {part}") from error
                raise
            os.close(current)
            current = next_fd
        return current
    except Exception:
        os.close(current)
        raise


def _extract_with_directory_fds(project: Path, files: dict[str, bytes], removals: list[Path], stage: Path) -> None:
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    project_fd = os.open(project, flags)
    try:
        stage_fd = os.open(stage, flags)
        try:
            for index, relative in enumerate(removals):
                try:
                    parent_fd = _open_directory_chain(project_fd, relative.parts[:-1], create=False)
                except FileNotFoundError:
                    continue
                try:
                    try:
                        os.lstat(relative.parts[-1], dir_fd=parent_fd)
                    except FileNotFoundError:
                        continue
                    os.rename(relative.parts[-1], f".fortress-removed-{index}", src_dir_fd=parent_fd, dst_dir_fd=stage_fd)
                finally:
                    os.close(parent_fd)
            for name in files:
                relative = Path(name)
                parent_fd = _open_directory_chain(project_fd, relative.parts[:-1], create=True)
                try:
                    os.replace(stage / name, relative.parts[-1], dst_dir_fd=parent_fd)
                finally:
                    os.close(parent_fd)
        finally:
            os.close(stage_fd)
    except OSError as error:
        if error.errno in (errno.ELOOP, errno.ENOTDIR):
            raise ValueError(f"native archive extraction path follows a symlink or junction: {project}") from error
        raise
    finally:
        os.close(project_fd)


def _extract_with_windows_handles(project: Path, files: dict[str, bytes], removals: list[Path], stage: Path) -> None:
    import ctypes
    from ctypes import wintypes

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    create_file = kernel32.CreateFileW
    create_file.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.LPVOID,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    create_file.restype = wintypes.HANDLE
    get_attributes = kernel32.GetFileAttributesW
    get_attributes.argtypes = [wintypes.LPCWSTR]
    get_attributes.restype = wintypes.DWORD
    close_handle = kernel32.CloseHandle
    close_handle.argtypes = [wintypes.HANDLE]
    close_handle.restype = wintypes.BOOL
    invalid_handle = ctypes.c_void_p(-1).value

    locked: dict[Path, int] = {}

    def close_all() -> None:
        for handle in reversed(list(locked.values())):
            close_handle(handle)
        locked.clear()

    def lock_directory(path: Path, *, create: bool, allow_missing: bool) -> int | None:
        if path in locked:
            return locked[path]
        if create:
            try:
                os.mkdir(path)
            except FileExistsError:
                pass
        # Deny delete/rename sharing while holding a no-follow reparse-point handle.
        handle = create_file(str(path), 0x80, 0x3, None, 3, 0x02200000, None)
        if handle in (None, 0, invalid_handle, -1):
            error = ctypes.get_last_error()
            if allow_missing and error in (2, 3):
                return None
            raise ValueError(f"native archive extraction path could not be locked safely: {path}")
        attributes = get_attributes(str(path))
        if attributes == 0xFFFFFFFF or not attributes & 0x10 or attributes & 0x400:
            close_handle(handle)
            raise ValueError(f"native archive extraction path follows a symlink or junction: {path}")
        locked[path] = int(handle)
        return int(handle)

    def lock_chain(parts: tuple[str, ...], *, create: bool, allow_missing: bool) -> bool:
        current = project
        for part in parts:
            current = current / part
            if lock_directory(current, create=create, allow_missing=allow_missing) is None:
                return False
        return True

    try:
        lock_directory(project, create=False, allow_missing=False)
        lock_directory(stage, create=False, allow_missing=False)
        for index, relative in enumerate(removals):
            if not lock_chain(relative.parts[:-1], create=False, allow_missing=True):
                continue
            target = project / relative
            try:
                os.lstat(target)
            except FileNotFoundError:
                continue
            quarantine = stage / f".fortress-removed-{index}"
            os.replace(target, quarantine)
            if quarantine.is_symlink():
                if quarantine.is_dir():
                    quarantine.rmdir()
                else:
                    quarantine.unlink()
            elif _is_link(quarantine):
                if quarantine.is_dir():
                    quarantine.rmdir()
                else:
                    quarantine.unlink()
            elif quarantine.is_dir():
                shutil.rmtree(quarantine)
            elif quarantine.exists():
                quarantine.unlink()
        for name in files:
            relative = Path(name)
            _check_symlink_components(project, relative)
            if not lock_chain(relative.parts[:-1], create=True, allow_missing=False):
                raise ValueError(f"native archive extraction path could not be locked safely: {relative}")
            os.replace(stage / name, project / name)
    finally:
        close_all()


def extract_files(
    project: Path,
    files: dict[str, bytes],
    *,
    remove: tuple[Path, ...] = (),
    modes: dict[str, int] | None = None,
) -> None:
    """Stage validated bytes, then replace destinations without reopening the archive."""
    project = Path(project)
    _check_project_links(project)
    if _is_link(project) or not project.is_dir():
        raise ValueError(f"native archive project must be an existing non-symlink directory: {project}")
    relative_removals = [_project_relative(project, Path(item)) for item in remove]
    for name in files:
        _check_symlink_components(project, Path(name))
    for relative in relative_removals:
        _check_symlink_components(project, relative)
    if not _SECURE_DIRECTORY_FDS and os.name != "nt":
        raise ValueError("native archive extraction requires no-follow directory handles on this platform")
    with tempfile.TemporaryDirectory(prefix=".fortress-extract-", dir=project) as temporary:
        stage = Path(temporary)
        for name, data in files.items():
            destination = stage / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)
            if modes is not None and name in modes:
                destination.chmod(modes[name])
        if _SECURE_DIRECTORY_FDS:
            _extract_with_directory_fds(project, files, relative_removals, stage)
        else:
            _extract_with_windows_handles(project, files, relative_removals, stage)


def _validate_target_libraries(target: str, tags: set[str], architecture: str | None, host_os: str | None) -> None:
    if target == "linux":
        if len(tags) != 1 or not next(iter(tags)).startswith("linux."):
            raise ValueError("native archive linux library set differs")
        if architecture is not None and next(iter(tags)) != f"linux.{architecture}":
            raise ValueError("native archive linux library set differs")
    elif target == "web":
        host_tags = tags & HOST_TAGS
        if "web.wasm32" not in tags or len(host_tags) != 1 or len(tags) != 2:
            raise ValueError("native archive web library set differs")
        host_tag = next(iter(host_tags))
        if architecture is not None and not host_tag.endswith("." + architecture):
            raise ValueError("native archive web library set differs")
        if host_os is not None and host_tag != f"{host_os}.{architecture}":
            raise ValueError("native archive web library set differs")
    elif target == "macos":
        if tags != {"macos"}:
            raise ValueError("native archive macos library set differs")
    elif target == "windows":
        windows = tags & {"windows.x86_64", "windows.arm64"}
        host_tags = tags & (HOST_TAGS - {"windows.x86_64", "windows.arm64"})
        if len(windows) != 1 or len(host_tags) > 1 or len(tags) != 1 + len(host_tags):
            raise ValueError("native archive windows library set differs")
        if host_tags:
            host_tag = next(iter(host_tags))
            if architecture is not None and (
                not host_tag.endswith("." + architecture) or next(iter(windows)) != "windows.x86_64"
            ):
                raise ValueError("native archive windows library set differs")
            if host_os is not None and host_tag != f"{host_os}.{architecture}":
                raise ValueError("native archive windows library set differs")
        else:
            if architecture is not None and next(iter(windows)) != f"windows.{architecture}":
                raise ValueError("native archive windows library set differs")
            if host_os is not None and host_os != "windows":
                raise ValueError("native archive windows library set differs")
    elif target == "android":
        host_tags = tags & HOST_TAGS
        if not {"android.arm64", "android.x86_64"}.issubset(tags) or len(host_tags) != 1 or len(tags) != 3:
            raise ValueError("native archive android library set differs")
        host_tag = next(iter(host_tags))
        if architecture is not None and not host_tag.endswith("." + architecture):
            raise ValueError("native archive android library set differs")
        if host_os is not None and host_tag != f"{host_os}.{architecture}":
            raise ValueError("native archive android library set differs")
    elif target == "ios":
        host_tags = tags & {"macos.arm64", "macos.x86_64"}
        if "ios" not in tags or len(host_tags) != 1 or len(tags) != 2:
            raise ValueError("native archive ios library set differs")
        if architecture is not None and next(iter(host_tags)) != f"macos.{architecture}":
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


def validate_archive(
    archive_path: Path,
    *,
    root: Path = ROOT,
    target: str | None = None,
    architecture: str | None = None,
    host: str | None = None,
) -> dict[str, bytes]:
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
    ios_libraries: list[tuple[bytes, int]] = []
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
            _validate_xcframework_plist(native[f"{relative}/Info.plist"], tag)
            for expected_file in expected_files:
                if expected_file.endswith(".dylib"):
                    suffix = expected_file.removeprefix(relative + "/")
                    platform = MACHO_PLATFORMS["ios-simulator"] if suffix.startswith("ios-arm64-simulator/") else MACHO_PLATFORMS["ios"]
                    ios_libraries.append((native[expected_file], platform))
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
        _validate_target_libraries(target, set(libraries), architecture, host)
    for tag, data in library_contents:
        _validate_library_content(tag, data)
    for data, platform in ios_libraries:
        _validate_macho_library(data, "ios", {"arm64"}, exact=True, platform=platform)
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
