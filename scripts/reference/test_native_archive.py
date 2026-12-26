"""Value: native addon archives reject development files, stale attribution and unsafe entries; seam=archive bytes."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import warnings
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "experiments/gdextension"))
import export
import native_archive
from export import ARCH, HOST
from native_archive import validate_archive
from package_addon import snapshot as runtime_snapshot


def elf_library(architecture, *, android=False, osabi=0, symbol=b"gdext_rust_init", symbol_type=2):
    program_count = 3 if android else 2
    program_offset = 64
    payload_offset = program_offset + program_count * 56
    note = b""
    if android:
        name = b"Android\x00"
        description = (0x15).to_bytes(4, "little")
        note = len(name).to_bytes(4, "little") + len(description).to_bytes(4, "little")
        note += (1).to_bytes(4, "little") + name + description
    dynamic_offset = payload_offset + len(note)
    dynamic_size = 16
    strings = b"\x00" + symbol + b"\x00"
    strings_offset = dynamic_offset + dynamic_size
    symbols_offset = strings_offset + len(strings)
    symbols_size = 48
    section_offset = symbols_offset + symbols_size
    section_count = 3
    total = section_offset + section_count * 64
    data = bytearray(total)
    data[:4] = b"\x7fELF"
    data[4] = 2
    data[5] = 1
    data[6] = 1
    data[7] = osabi
    data[16:18] = (3).to_bytes(2, "little")
    data[18:20] = native_archive.ELF_MACHINES[architecture].to_bytes(2, "little")
    data[32:40] = program_offset.to_bytes(8, "little")
    data[40:48] = section_offset.to_bytes(8, "little")
    data[54:56] = (56).to_bytes(2, "little")
    data[56:58] = program_count.to_bytes(2, "little")
    data[58:60] = (64).to_bytes(2, "little")
    data[60:62] = section_count.to_bytes(2, "little")

    def program(index, kind, flags, offset, file_size):
        base = program_offset + index * 56
        data[base:base + 4] = kind.to_bytes(4, "little")
        data[base + 4:base + 8] = flags.to_bytes(4, "little")
        data[base + 8:base + 16] = offset.to_bytes(8, "little")
        data[base + 24:base + 32] = offset.to_bytes(8, "little")
        data[base + 32:base + 40] = file_size.to_bytes(8, "little")
        data[base + 40:base + 48] = file_size.to_bytes(8, "little")
        data[base + 48:base + 56] = (0x1000).to_bytes(8, "little")

    def section(index, kind, offset, size, link=0, entry_size=0, align=1):
        base = section_offset + index * 64
        data[base + 4:base + 8] = kind.to_bytes(4, "little")
        data[base + 24:base + 32] = offset.to_bytes(8, "little")
        data[base + 32:base + 40] = size.to_bytes(8, "little")
        data[base + 40:base + 44] = link.to_bytes(4, "little")
        data[base + 48:base + 56] = align.to_bytes(8, "little")
        data[base + 56:base + 64] = entry_size.to_bytes(8, "little")

    program(0, 1, 5, 0, total)
    program(1, 2, 6, dynamic_offset, dynamic_size)
    if android:
        data[payload_offset:payload_offset + len(note)] = note
        program(2, 4, 4, payload_offset, len(note))
    data[strings_offset:strings_offset + len(strings)] = strings
    symbol_entry = symbols_offset + 24
    data[symbol_entry:symbol_entry + 4] = (1).to_bytes(4, "little")
    data[symbol_entry + 4] = 0x10 | symbol_type
    data[symbol_entry + 6:symbol_entry + 8] = (1).to_bytes(2, "little")
    data[symbol_entry + 8:symbol_entry + 16] = (1).to_bytes(8, "little")
    section(1, 3, strings_offset, len(strings))
    section(2, 11, symbols_offset, symbols_size, link=1, entry_size=24, align=8)
    return bytes(data)


def elf_note_bomb(architecture):
    note_headers = 40
    notes = b"\x00" * 12 * 40
    program_count = 2 + note_headers
    program_offset = 64
    notes_offset = program_offset + program_count * 56
    dynamic_offset = notes_offset + len(notes)
    total = dynamic_offset + 16
    data = bytearray(total)
    data[:4] = b"\x7fELF"
    data[4] = 2
    data[5] = 1
    data[6] = 1
    data[16:18] = (3).to_bytes(2, "little")
    data[18:20] = native_archive.ELF_MACHINES[architecture].to_bytes(2, "little")
    data[32:40] = program_offset.to_bytes(8, "little")
    data[54:56] = (56).to_bytes(2, "little")
    data[56:58] = program_count.to_bytes(2, "little")

    def program(index, kind, offset, file_size):
        base = program_offset + index * 56
        data[base:base + 4] = kind.to_bytes(4, "little")
        data[base + 8:base + 16] = offset.to_bytes(8, "little")
        data[base + 32:base + 40] = file_size.to_bytes(8, "little")

    program(0, 1, 0, total)
    program(1, 2, dynamic_offset, 16)
    for index in range(note_headers):
        program(2 + index, 4, notes_offset, len(notes))
    return bytes(data)


def pe_library(architecture, *, symbol=b"gdext_rust_init"):
    data = bytearray(512 + 0x200)
    data[:2] = b"MZ"
    data[0x3C:0x40] = (0x40).to_bytes(4, "little")
    data[0x40:0x44] = b"PE\0\0"
    data[0x44:0x46] = native_archive.PE_MACHINES[architecture].to_bytes(2, "little")
    data[0x46:0x48] = (1).to_bytes(2, "little")
    data[0x54:0x56] = (240).to_bytes(2, "little")
    data[0x56:0x58] = (0x2022).to_bytes(2, "little")
    data[0x58:0x5A] = (0x20B).to_bytes(2, "little")
    data[0x58 + 112:0x58 + 116] = (0x1000).to_bytes(4, "little")
    data[0x58 + 116:0x58 + 120] = (0x200).to_bytes(4, "little")
    section = 0x40 + 24 + 240
    data[section:section + 5] = b".text"
    data[section + 8:section + 12] = (0x200).to_bytes(4, "little")
    data[section + 12:section + 16] = (0x1000).to_bytes(4, "little")
    data[section + 16:section + 20] = (0x200).to_bytes(4, "little")
    data[section + 20:section + 24] = (512).to_bytes(4, "little")
    data[section + 36:section + 40] = (0x60000020).to_bytes(4, "little")
    raw = 512
    data[raw + 12:raw + 16] = (0x10C0).to_bytes(4, "little")
    data[raw + 16:raw + 20] = (1).to_bytes(4, "little")
    data[raw + 20:raw + 24] = (1).to_bytes(4, "little")
    data[raw + 24:raw + 28] = (1).to_bytes(4, "little")
    data[raw + 28:raw + 32] = (0x1040).to_bytes(4, "little")
    data[raw + 32:raw + 36] = (0x1060).to_bytes(4, "little")
    data[raw + 36:raw + 40] = (0x1080).to_bytes(4, "little")
    data[raw + 0x40:raw + 0x44] = (0x1100).to_bytes(4, "little")
    data[raw + 0x60:raw + 0x64] = (0x1090).to_bytes(4, "little")
    data[raw + 0x90:raw + 0x90 + len(symbol) + 1] = symbol + b"\x00"
    data[raw + 0xC0:raw + 0xCD] = b"fortress.dll\x00"
    data[raw + 0x100] = 0xC3
    return bytes(data)


def macho_export_trie(symbol, address=0x1000):
    edge = symbol + b"\x00"
    prefix = b"\x00\x01" + edge
    offset = len(prefix) + 1
    encoded = wasm_u32(offset)
    while len(prefix) + len(encoded) != offset:
        offset = len(prefix) + len(encoded)
        encoded = wasm_u32(offset)
    terminal = wasm_u32(0) + wasm_u32(address)
    return prefix + encoded + wasm_u32(len(terminal)) + terminal + b"\x00"


def macho_section_header(data, offset, name, address, size, file_offset, alignment=2, flags=0x80000400):
    data[offset:offset + 16] = name.ljust(16, b"\0")
    data[offset + 16:offset + 32] = b"__TEXT".ljust(16, b"\0")
    data[offset + 32:offset + 40] = address.to_bytes(8, "little")
    data[offset + 40:offset + 48] = size.to_bytes(8, "little")
    data[offset + 48:offset + 52] = file_offset.to_bytes(4, "little")
    data[offset + 52:offset + 56] = alignment.to_bytes(4, "little")
    data[offset + 64:offset + 68] = flags.to_bytes(4, "little")


def macho_thin(architecture, platform=1, symbol=b"_gdext_rust_init", version_min=None, conflict=None, trie=None,
               image_base=0, empty_code_section=False, code_section=True, code_file_offset=0x1000, data_section=False):
    trie = macho_export_trie(symbol) if trie is None else trie
    sections = int(code_section) + int(empty_code_section) + int(data_section)
    commands = []
    if version_min is None:
        commands.append((0x32, 24, platform.to_bytes(4, "little") + b"\x00" * 12))
    else:
        commands.append((version_min, 16, (0x000A0000).to_bytes(4, "little") + (0x00120500).to_bytes(4, "little")))
    if conflict is not None:
        commands.append((conflict, 16, (0x000A0000).to_bytes(4, "little") + (0x00120500).to_bytes(4, "little")))
    commands.append((0x19, 72 + 80 * sections, None))
    commands.append((0x80000022, 48, None))
    command_bytes = sum(size for _, size, _ in commands)
    header_end = 32 + command_bytes
    code_offset = 0x1000
    code_size = 0x100
    data_offset = 0x1200
    data_size = 0x100
    total = header_end + len(trie)
    if code_section:
        total = max(total, code_file_offset + code_size)
    if data_section:
        total = max(total, data_offset + data_size)
    data = bytearray(total)
    data[:4] = native_archive.MACHO_THIN_MAGIC
    cpu = {name: value for value, name in native_archive.MACHO_CPU_TYPES.items()}[architecture]
    data[4:8] = cpu.to_bytes(4, "little")
    data[8:12] = native_archive.MACHO_CPU_SUBTYPES[cpu].to_bytes(4, "little")
    data[12:16] = (6).to_bytes(4, "little")
    data[16:20] = len(commands).to_bytes(4, "little")
    data[20:24] = command_bytes.to_bytes(4, "little")
    offset = 32
    for command, size, payload in commands:
        data[offset:offset + 4] = command.to_bytes(4, "little")
        data[offset + 4:offset + 8] = size.to_bytes(4, "little")
        if payload is not None:
            data[offset + 8:offset + 8 + len(payload)] = payload
        if command == 0x19:
            segment = offset
            data[segment + 8:segment + 16] = b"__TEXT\0\0"
            data[segment + 24:segment + 32] = image_base.to_bytes(8, "little")
            data[segment + 32:segment + 40] = (0x4000).to_bytes(8, "little")
            data[segment + 48:segment + 56] = total.to_bytes(8, "little")
            data[segment + 56:segment + 60] = (5).to_bytes(4, "little")
            data[segment + 60:segment + 64] = (5).to_bytes(4, "little")
            data[segment + 64:segment + 68] = sections.to_bytes(4, "little")
            section_index = 0
            if code_section:
                macho_section_header(data, segment + 72 + 80 * section_index, b"__text",
                                     image_base + code_offset, code_size, code_file_offset)
                section_index += 1
            if empty_code_section:
                macho_section_header(data, segment + 72 + 80 * section_index, b"__empty",
                                     image_base + 0x2000, 0, 0, alignment=0)
                section_index += 1
            if data_section:
                macho_section_header(data, segment + 72 + 80 * section_index, b"__const",
                                     image_base + data_offset, data_size, data_offset, flags=0)
        elif command == 0x80000022:
            data[offset + 40:offset + 44] = header_end.to_bytes(4, "little")
            data[offset + 44:offset + 48] = len(trie).to_bytes(4, "little")
        offset += size
    data[header_end:header_end + len(trie)] = trie
    if code_section and code_file_offset >= header_end + len(trie):
        data[code_file_offset:code_file_offset + code_size] = b"\xc0\x03\x5f\xd6" * (code_size // 4)
    return bytes(data)


def macho_symtab_only(architecture, symbol=b"_gdext_rust_init", *, section=1, value=0x1000, **fixture):
    data = bytearray(macho_thin(architecture, symbol=symbol, version_min=0x25, **fixture))
    sections = (int(fixture.get("code_section", True)) + int(fixture.get("empty_code_section", False))
                + int(fixture.get("data_section", False)))
    symtab = 32 + 16 + 72 + 80 * sections
    data[symtab:symtab + 4] = (0x2).to_bytes(4, "little")
    data[symtab + 4:symtab + 8] = (48).to_bytes(4, "little")
    symbol_offset = len(data)
    data.extend(b"\x00" * 16)
    string_offset = len(data)
    strings = b"\x00" + symbol + b"\x00"
    data.extend(strings)
    data[symtab + 8:symtab + 12] = symbol_offset.to_bytes(4, "little")
    data[symtab + 12:symtab + 16] = (1).to_bytes(4, "little")
    data[symtab + 16:symtab + 20] = string_offset.to_bytes(4, "little")
    data[symtab + 20:symtab + 24] = len(strings).to_bytes(4, "little")
    data[symbol_offset:symbol_offset + 4] = (1).to_bytes(4, "little")
    data[symbol_offset + 4] = 0x0F
    data[symbol_offset + 5] = section
    data[symbol_offset + 8:symbol_offset + 16] = value.to_bytes(8, "little")
    return bytes(data)


def macho_fat(architectures, platform=1, symbol=b"_gdext_rust_init", version_min=None, conflict=None, image_base=0):
    if version_min is None or isinstance(version_min, int):
        version_min = (version_min,) * len(architectures)
    slices = [
        (architecture, macho_thin(architecture, platform, symbol, version_min=legacy, conflict=conflict, image_base=image_base))
        for architecture, legacy in zip(architectures, version_min)
    ]
    entries = bytearray()
    payload = bytearray()
    offset = 8 + 20 * len(slices)
    for architecture, data in slices:
        cpu = {name: value for value, name in native_archive.MACHO_CPU_TYPES.items()}[architecture]
        entries += cpu.to_bytes(4, "big") + native_archive.MACHO_CPU_SUBTYPES[cpu].to_bytes(4, "big")
        entries += offset.to_bytes(4, "big") + len(data).to_bytes(4, "big") + b"\x00" * 4
        payload += data
        offset += len(data)
    return b"\xca\xfe\xba\xbe" + len(slices).to_bytes(4, "big") + bytes(entries + payload)


def wasm_u32(value):
    encoded = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            encoded.append(byte | 0x80)
        else:
            encoded.append(byte)
            return bytes(encoded)


def wasm_section(section_id, payload):
    return bytes([section_id]) + wasm_u32(len(payload)) + payload


def wasm_library(*, shared=False, memory=True, export=True, trailing=b"", malformed=None, entry_index=0, code=True,
                 imported_function=False, extra_export_index=None, duplicate_name=False):
    type_payload = b"\x01\x60\x00\x00" if malformed != "type" else b"\x01\x00"
    sections = [wasm_section(1, type_payload)]
    if memory:
        imports = b"\x03env\x06memory\x02" + wasm_u32(2 if shared else 0) + b"\x01"
        if imported_function:
            imports = b"\x03env\x01f\x00\x00" + imports
        sections.append(wasm_section(2, wasm_u32(2 if imported_function else 1) + imports))
    sections.append(wasm_section(3, b"\x01\x00"))
    table_payload = b"\x01\x70\x00\x01" if malformed != "table" else b"\x01\x70\x00"
    sections.append(wasm_section(4, table_payload))
    global_payload = b"\x01\x7f\x00\x41\x00\x0b" if malformed != "global" else b"\x01\x7f\x00\x41\x00"
    sections.append(wasm_section(6, global_payload))
    if export:
        entries = [(b"gdext_rust_init", entry_index)]
        if extra_export_index is not None:
            entries.append((b"other_export", extra_export_index))
        if duplicate_name:
            entries.append((b"gdext_rust_init", entry_index))
        payload = wasm_u32(len(entries))
        for name, index in entries:
            payload += wasm_u32(len(name)) + name + b"\x00" + wasm_u32(index)
        sections.append(wasm_section(7, payload))
    element_payload = b"\x01\x00\x41\x00\x0b\x01\x00" if malformed != "element" else b"\x01\x08"
    sections.append(wasm_section(9, element_payload))
    sections.append(wasm_section(12, b"\x01"))
    if code:
        sections.append(wasm_section(10, b"\x01\x02\x00\x0b"))
    data_payload = b"\x01\x00\x41\x00\x0b\x01\x00" if malformed != "data" else b"\x01\x00\x41\x00\x0b"
    sections.append(wasm_section(11, data_payload))
    return b"\x00asm" + (1).to_bytes(4, "little") + b"".join(sections) + trailing


def library_bytes(tag):
    if tag.startswith("android."):
        return elf_library(tag.rsplit(".", 1)[1], android=True)
    if tag.startswith("linux."):
        return elf_library(tag.rsplit(".", 1)[1])
    if tag.startswith("windows."):
        return pe_library(tag.rsplit(".", 1)[1])
    if tag == "macos":
        return macho_fat(("arm64", "x86_64"))
    if tag in ("macos.arm64", "macos.x86_64"):
        return macho_thin(tag.rsplit(".", 1)[1])
    if tag == "web.wasm32":
        return wasm_library()
    raise ValueError(tag)


def ios_plist(libraries=None, package_type="XFWK", format_version="1.0"):
    if libraries is None:
        libraries = [
            {
                "LibraryIdentifier": "ios-arm64",
                "LibraryPath": native_archive.IOS_DYLIB,
                "SupportedArchitectures": ["arm64"],
                "SupportedPlatform": "ios",
            },
            {
                "LibraryIdentifier": "ios-arm64-simulator",
                "LibraryPath": native_archive.IOS_DYLIB,
                "SupportedArchitectures": ["arm64"],
                "SupportedPlatform": "ios",
                "SupportedPlatformVariant": "simulator",
            },
        ]
    return plistlib.dumps({
        "AvailableLibraries": libraries,
        "CFBundlePackageType": package_type,
        "XCFrameworkFormatVersion": format_version,
    }, fmt=plistlib.FMT_XML)


def ios_library_bytes(relative, *, symbol=b"_gdext_rust_init", version_min=None):
    if relative == "Info.plist":
        return ios_plist()
    if relative.startswith("ios-arm64-simulator/"):
        return macho_thin("arm64", platform=native_archive.MACHO_PLATFORMS["ios-simulator"], symbol=symbol, version_min=version_min)
    return macho_thin("arm64", platform=native_archive.MACHO_PLATFORMS["ios"], symbol=symbol, version_min=version_min)


def native_members(root=ROOT, target="web", architecture=ARCH, host=HOST):
    runtime = runtime_snapshot(root)
    license_bytes = (root / "docs/reference/licenses/fortress-LICENSE-MIT").read_bytes()
    notice = (root / "experiments/gdextension/project/addons/fortress_native/NOTICE.txt").read_bytes()
    members = dict(runtime)
    libraries = {}

    def add_library(tag, relative, data=None) -> None:
        libraries[tag] = f"res://addons/fortress_native/{relative}"
        members[f"addons/fortress_native/{relative}"] = library_bytes(tag) if data is None else data

    host_relative = {
        "linux": "libfortress_gdextension_experiment.so",
        "macos": "libfortress_gdextension_experiment.dylib",
        "windows": "fortress_gdextension_experiment.dll",
    }[host]
    if target == "linux":
        add_library(f"linux.{architecture}", "libfortress_gdextension_experiment.so")
    elif target == "web":
        add_library(f"{host}.{architecture}", host_relative)
        add_library("web.wasm32", "fortress_gdextension_experiment.wasm")
    elif target == "macos":
        add_library("macos", "libfortress_gdextension_experiment.dylib")
    elif target == "windows":
        add_library(f"windows.{architecture}", "fortress_gdextension_experiment.dll")
    elif target == "android":
        add_library(f"{host}.{architecture}", host_relative)
        add_library("android.arm64", "android.arm64/libfortress_gdextension_experiment.so")
        add_library("android.x86_64", "android.x86_64/libfortress_gdextension_experiment.so")
    elif target == "ios":
        add_library(f"macos.{architecture}", "libfortress_gdextension_experiment.dylib")
        libraries["ios"] = "res://addons/fortress_native/fortress_gdextension_experiment.xcframework"
        for relative in ("Info.plist", "ios-arm64/libfortress_gdextension_experiment.dylib", "ios-arm64-simulator/libfortress_gdextension_experiment.dylib"):
            members[f"addons/fortress_native/fortress_gdextension_experiment.xcframework/{relative}"] = ios_library_bytes(relative)
    else:
        raise ValueError(target)
    manifest = (
        '[configuration]\nentry_symbol = "gdext_rust_init"\ncompatibility_minimum = "4.3"\n\n'
        '[libraries]\n' + "".join(f'{tag} = "{resource}"\n' for tag, resource in sorted(libraries.items()))
    )
    members.update({
        "addons/fortress_native/fortress.gdextension": manifest.encode("utf-8"),
        "addons/fortress_native/NOTICE.txt": notice,
        "addons/fortress_native/Fortress-LICENSE-MIT.txt": license_bytes,
    })
    return members


def write_archive(path, members):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in members.items():
            archive.writestr(name, data)


class NativeArchiveTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.archive = self.root / "addon.zip"

    def validate(self, members, target="web", architecture=ARCH, host=None):
        if host is None:
            host = "windows" if target == "windows" else HOST
        write_archive(self.archive, members)
        return validate_archive(self.archive, root=ROOT, target=target, architecture=architecture, host=host)

    def test_valid_target_archives_pass(self):
        for target in ("linux", "web", "macos", "windows", "android", "ios"):
            with self.subTest(target=target):
                files = self.validate(native_members(ROOT, target), target)
                self.assertIn("addons/fortress_native/fortress.gdextension", files)
                self.assertIn("addons/fortress_rollback/core/native_driver.gd", files)

    def test_valid_archives_pass_for_both_architectures(self):
        for architecture in ("arm64", "x86_64"):
            for target in ("linux", "web", "windows", "android", "ios"):
                with self.subTest(architecture=architecture, target=target):
                    self.validate(native_members(ROOT, target, architecture), target, architecture)

    def test_library_binary_format_and_architecture_are_validated(self):
        linux = "addons/fortress_native/libfortress_gdextension_experiment.so"
        windows = "addons/fortress_native/fortress_gdextension_experiment.dll"
        wasm = "addons/fortress_native/fortress_gdextension_experiment.wasm"
        macos = "addons/fortress_native/libfortress_gdextension_experiment.dylib"
        ios_root = "addons/fortress_native/fortress_gdextension_experiment.xcframework"
        ios_simulator = f"{ios_root}/ios-arm64-simulator/libfortress_gdextension_experiment.dylib"
        android_arm64 = "addons/fortress_native/android.arm64/libfortress_gdextension_experiment.so"
        cases = (
            ("linux-arm64", native_members(ROOT, "linux", "x86_64"), "linux", "x86_64",
             linux, library_bytes("linux.arm64"), "architecture differs"),
            ("linux-junk", native_members(ROOT, "linux", "x86_64"), "linux", "x86_64",
             linux, b"not-elf", "format differs"),
            ("linux-android", native_members(ROOT, "linux", "arm64"), "linux", "arm64",
             linux, elf_library("arm64", android=True), "platform differs"),
            ("linux-freebsd", native_members(ROOT, "linux", "arm64"), "linux", "arm64",
             linux, elf_library("arm64", osabi=9), "platform differs"),
            ("linux-missing-entry", native_members(ROOT, "linux", "arm64"), "linux", "arm64",
             linux, elf_library("arm64", symbol=b"other"), "entry symbol"),
            ("linux-object-entry", native_members(ROOT, "linux", "arm64"), "linux", "arm64",
             linux, elf_library("arm64", symbol_type=1), "entry symbol"),
            ("android-linux", native_members(ROOT, "android", "arm64"), "android", "arm64",
             android_arm64, elf_library("arm64"), "platform differs"),
            ("windows-arm64", native_members(ROOT, "windows", "arm64"), "windows", "arm64",
             windows, library_bytes("windows.x86_64"), "architecture differs"),
            ("windows-junk", native_members(ROOT, "windows", "x86_64"), "windows", "x86_64",
             windows, b"not-pe", "format differs"),
            ("windows-missing-entry", native_members(ROOT, "windows", "x86_64"), "windows", "x86_64",
             windows, pe_library("x86_64", symbol=b"other"), "entry symbol"),
            ("wasm-version", native_members(ROOT), "web", ARCH,
             wasm, b"\x00asm\x02\x00\x00\x00", "format differs"),
            ("wasm-junk", native_members(ROOT), "web", ARCH,
             wasm, b"not-wasm", "format differs"),
            ("macos-thin", native_members(ROOT, "macos"), "macos", ARCH,
             macos, macho_thin("arm64"), "architecture differs"),
            ("macos-platform", native_members(ROOT, "macos"), "macos", ARCH,
             macos, macho_fat(("arm64", "x86_64"), platform=7), "platform differs"),
            ("macos-junk", native_members(ROOT, "macos"), "macos", ARCH,
             macos, b"not-macho", "format differs"),
            ("macos-missing-entry", native_members(ROOT, "macos"), "macos", ARCH,
             macos, macho_fat(("arm64", "x86_64"), symbol=b"other"), "entry symbol"),
            ("ios-simulator-arch", native_members(ROOT, "ios"), "ios", ARCH,
             ios_simulator, macho_thin("x86_64", platform=7), "architecture differs"),
            ("ios-device-as-simulator", native_members(ROOT, "ios"), "ios", ARCH,
             ios_simulator, macho_thin("arm64", platform=2), "platform differs"),
            ("ios-simulator-as-device", native_members(ROOT, "ios"), "ios", ARCH,
             f"{ios_root}/ios-arm64/libfortress_gdextension_experiment.dylib", macho_thin("arm64", platform=7), "platform differs"),
            ("ios-missing-entry", native_members(ROOT, "ios"), "ios", ARCH,
             ios_simulator, macho_thin("arm64", platform=7, symbol=b"other"), "entry symbol"),
            ("android-arm64", native_members(ROOT, "android"), "android", ARCH,
             android_arm64, library_bytes("android.x86_64"), "architecture differs"),
        )
        for name, members, target, architecture, path, data, message in cases:
            with self.subTest(case=name):
                members[path] = data
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members, target, architecture)

    def test_legacy_macho_platform_commands(self):
        macos_path = "addons/fortress_native/libfortress_gdextension_experiment.dylib"
        ios_device = "addons/fortress_native/fortress_gdextension_experiment.xcframework/ios-arm64/libfortress_gdextension_experiment.dylib"
        members = native_members(ROOT, "macos")
        members[macos_path] = macho_fat(("arm64", "x86_64"), version_min=(None, 0x24))
        self.validate(members, "macos")
        members[macos_path] = macho_fat(("arm64", "x86_64"), image_base=0x100000000)
        self.validate(members, "macos")
        members = native_members(ROOT, "ios")
        members[ios_device] = macho_thin("arm64", version_min=0x25)
        self.validate(members, "ios")
        cases = (
            ("macos-ios-version", "macos", macos_path, macho_fat(("arm64", "x86_64"), version_min=0x25), "platform differs"),
            ("ios-macos-version", "ios", ios_device, macho_thin("arm64", version_min=0x24), "platform differs"),
            ("conflicting-platform-commands", "macos", macos_path, macho_fat(("arm64", "x86_64"), conflict=0x25), "format differs"),
            ("duplicate-legacy-platform", "macos", macos_path, macho_fat(("arm64", "x86_64"), version_min=0x24, conflict=0x24), "format differs"),
            ("export-zero-address", "ios", ios_device,
             macho_thin("arm64", version_min=0x25, trie=macho_export_trie(b"_gdext_rust_init", address=0)),
             "entry symbol"),
            ("export-unmapped-address", "ios", ios_device,
             macho_thin("arm64", version_min=0x25, trie=macho_export_trie(b"_gdext_rust_init", address=0x4000)),
             "entry symbol"),
            ("export-zero-filled-address", "ios", ios_device,
             macho_thin("arm64", version_min=0x25, trie=macho_export_trie(b"_gdext_rust_init", address=0x1100)),
             "entry symbol"),
            ("macho-code-section-mapping", "ios", ios_device,
             macho_thin("arm64", version_min=0x25, code_file_offset=0), "format differs"),
            ("macho-empty-code-section-only", "ios", ios_device,
             macho_thin("arm64", version_min=0x25, code_section=False, empty_code_section=True), "format differs"),
            ("symtab-zero-section", "ios", ios_device, macho_symtab_only("arm64", section=0), "entry symbol"),
            ("symtab-missing-section", "ios", ios_device, macho_symtab_only("arm64", section=2), "entry symbol"),
            ("symtab-nonexecutable-section", "ios", ios_device,
             macho_symtab_only("arm64", section=2, data_section=True), "entry symbol"),
            ("symtab-zero-value", "ios", ios_device, macho_symtab_only("arm64", value=0), "entry symbol"),
            ("symtab-unmapped-value", "ios", ios_device, macho_symtab_only("arm64", value=0x4000), "entry symbol"),
        )
        for name, target, path, data, message in cases:
            with self.subTest(case=name):
                members = native_members(ROOT, target)
                members[path] = data
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members, target)
        members = native_members(ROOT, "ios")
        members[ios_device] = macho_symtab_only("arm64")
        self.validate(members, "ios")
        members[ios_device] = macho_symtab_only("arm64", section=1, data_section=True)
        self.validate(members, "ios")
        members[ios_device] = macho_thin("arm64", version_min=0x25, empty_code_section=True)
        self.validate(members, "ios")
        members = native_members(ROOT, "macos")
        fat = bytearray(macho_fat(("arm64", "x86_64")))
        fat[16:20] = (8).to_bytes(4, "big")
        members[macos_path] = bytes(fat)
        with self.assertRaisesRegex(ValueError, "format differs"):
            self.validate(members, "macos")
        fat = bytearray(macho_fat(("arm64", "x86_64")))
        first = int.from_bytes(fat[16:20], "big")
        fat[36:40] = first.to_bytes(4, "big")
        members[macos_path] = bytes(fat)
        with self.assertRaisesRegex(ValueError, "differs"):
            self.validate(members, "macos")
        truncated = bytearray(macho_thin("arm64", version_min=0x24))
        truncated[36:40] = (8).to_bytes(4, "little")
        members = native_members(ROOT, "macos")
        members[macos_path] = bytes(truncated)
        with self.assertRaisesRegex(ValueError, "format differs"):
            self.validate(members, "macos")

    def test_library_structure_and_wasm_contract(self):
        linux_path = "addons/fortress_native/libfortress_gdextension_experiment.so"
        pe_path = "addons/fortress_native/fortress_gdextension_experiment.dll"
        macho_path = "addons/fortress_native/libfortress_gdextension_experiment.dylib"
        wasm_path = "addons/fortress_native/fortress_gdextension_experiment.wasm"
        elf_header_only = bytearray(elf_library(ARCH))
        elf_header_only[56:58] = b"\x00\x00"
        elf_truncated = elf_library(ARCH)[:80]
        pe_no_dll = bytearray(pe_library(ARCH))
        pe_no_dll[0x56:0x58] = (0x0022).to_bytes(2, "little")
        pe_no_sections = bytearray(pe_library(ARCH))
        pe_no_sections[0x46:0x48] = b"\x00\x00"
        pe_bad_section = bytearray(pe_library(ARCH))
        pe_bad_section[0x40 + 24 + 240 + 20:0x40 + 24 + 240 + 24] = (513).to_bytes(4, "little")
        macho_no_segment = bytearray(macho_thin(ARCH))
        macho_no_segment[16:20] = (1).to_bytes(4, "little")
        macho_no_segment[20:24] = (24).to_bytes(4, "little")
        cases = (
            ("elf-header-only", "linux", linux_path, bytes(elf_header_only), "format differs"),
            ("elf-truncated", "linux", linux_path, elf_truncated, "format differs"),
            ("pe-no-dll", "windows", pe_path, bytes(pe_no_dll), "format differs"),
            ("pe-no-sections", "windows", pe_path, bytes(pe_no_sections), "format differs"),
            ("pe-section-bounds", "windows", pe_path, bytes(pe_bad_section), "format differs"),
            ("macho-no-segment", "macos", macho_path, bytes(macho_no_segment), "format differs"),
            ("wasm-shared", "web", wasm_path, wasm_library(shared=True), "threaded"),
            ("wasm-no-memory", "web", wasm_path, wasm_library(memory=False), "format differs"),
            ("wasm-no-entry", "web", wasm_path, wasm_library(export=False), "format differs"),
            ("wasm-trailing", "web", wasm_path, wasm_library(trailing=b"\x01"), "format differs"),
            ("wasm-truncated", "web", wasm_path, wasm_library()[:-2], "format differs"),
            ("wasm-bad-type", "web", wasm_path, wasm_library(malformed="type"), "format differs"),
            ("wasm-bad-table", "web", wasm_path, wasm_library(malformed="table"), "format differs"),
            ("wasm-bad-global", "web", wasm_path, wasm_library(malformed="global"), "format differs"),
            ("wasm-bad-element", "web", wasm_path, wasm_library(malformed="element"), "format differs"),
            ("wasm-bad-data", "web", wasm_path, wasm_library(malformed="data"), "format differs"),
            ("wasm-imported-entry", "web", wasm_path, wasm_library(imported_function=True), "format differs"),
            ("wasm-other-export-index", "web", wasm_path, wasm_library(extra_export_index=99), "format differs"),
            ("wasm-duplicate-export", "web", wasm_path, wasm_library(duplicate_name=True), "format differs"),
            ("wasm-bad-export-index", "web", wasm_path, wasm_library(entry_index=1), "format differs"),
            ("wasm-missing-code", "web", wasm_path, wasm_library(code=False), "format differs"),
            ("elf-note-budget", "linux", linux_path, elf_note_bomb(ARCH), "format differs"),
        )
        for name, target, path, data, message in cases:
            with self.subTest(case=name):
                members = native_members(ROOT, target)
                members[path] = data
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members, target)
        members = native_members(ROOT, "web")
        members[wasm_path] = wasm_library(imported_function=True, entry_index=1, extra_export_index=0)
        self.validate(members, "web")

    def test_host_os_mismatch_fails(self):
        members = native_members(ROOT, "web", "x86_64", host="macos")
        with self.assertRaisesRegex(ValueError, "web library set differs"):
            self.validate(members, "web", "x86_64", host="linux")
        members = native_members(ROOT, "android", "x86_64", host="macos")
        with self.assertRaisesRegex(ValueError, "android library set differs"):
            self.validate(members, "android", "x86_64", host="linux")
        windows = native_members(ROOT, "windows", "x86_64")
        with self.assertRaisesRegex(ValueError, "windows library set differs"):
            self.validate(windows, "windows", "x86_64", host="linux")
        manifest = windows["addons/fortress_native/fortress.gdextension"].decode("utf-8")
        cross = dict(windows)
        cross["addons/fortress_native/fortress.gdextension"] = manifest.replace(
            "[libraries]\n",
            '[libraries]\nlinux.x86_64 = "res://addons/fortress_native/libfortress_gdextension_experiment.so"\n',
        ).encode("utf-8")
        cross["addons/fortress_native/libfortress_gdextension_experiment.so"] = elf_library("x86_64")
        self.validate(cross, "windows", "x86_64", host="linux")
        wrong_host = dict(windows)
        wrong_host["addons/fortress_native/fortress.gdextension"] = manifest.replace(
            "[libraries]\n",
            '[libraries]\nmacos.x86_64 = "res://addons/fortress_native/libfortress_gdextension_experiment.dylib"\n',
        ).encode("utf-8")
        wrong_host["addons/fortress_native/libfortress_gdextension_experiment.dylib"] = macho_thin("x86_64")
        with self.assertRaisesRegex(ValueError, "windows library set differs"):
            self.validate(wrong_host, "windows", "x86_64", host="linux")

    def test_xcframework_plist_metadata_is_validated(self):
        plist_path = "addons/fortress_native/fortress_gdextension_experiment.xcframework/Info.plist"

        def entries():
            return [
                {
                    "LibraryIdentifier": "ios-arm64",
                    "LibraryPath": native_archive.IOS_DYLIB,
                    "SupportedArchitectures": ["arm64"],
                    "SupportedPlatform": "ios",
                },
                {
                    "LibraryIdentifier": "ios-arm64-simulator",
                    "LibraryPath": native_archive.IOS_DYLIB,
                    "SupportedArchitectures": ["arm64"],
                    "SupportedPlatform": "ios",
                    "SupportedPlatformVariant": "simulator",
                },
            ]

        libraries = entries()
        libraries[0]["SupportedPlatform"] = "macos"
        wrong_variant = entries()
        del wrong_variant[1]["SupportedPlatformVariant"]
        wrong_architecture = entries()
        wrong_architecture[0]["SupportedArchitectures"] = ["x86_64"]
        wrong_path = entries()
        wrong_path[1]["LibraryPath"] = "other.dylib"
        cases = (
            ("unreadable", b"not a plist", "Info.plist is not readable"),
            ("truncated-xml", b'<?xml version="1.0"?><plist version="1.0"><dict><key>AvailableLibraries</key>', "Info.plist is not readable"),
            ("package", ios_plist(package_type="OTHER"), "Info.plist format differs"),
            ("version", ios_plist(format_version="2.0"), "Info.plist format differs"),
            ("platform", ios_plist(libraries), "Info.plist platform differs"),
            ("variant", ios_plist(wrong_variant), "Info.plist platform differs"),
            ("architecture", ios_plist(wrong_architecture), "Info.plist architecture differs"),
            ("path", ios_plist(wrong_path), "Info.plist metadata differs"),
            ("missing", ios_plist(entries()[:1]), "Info.plist metadata differs"),
        )
        for name, data, message in cases:
            with self.subTest(case=name):
                members = native_members(ROOT, "ios")
                members[plist_path] = data
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members, "ios")

    def test_normal_directory_entries_pass(self):
        members = native_members(ROOT)
        for directory in ("addons/", "addons/fortress_rollback/", "addons/fortress_rollback/core/", "addons/fortress_native/"):
            members[directory] = b""
        files = self.validate(members)
        self.assertIn("addons/fortress_native/NOTICE.txt", files)

    def test_target_mismatch_fails(self):
        with self.assertRaisesRegex(ValueError, "web library set differs"):
            self.validate(native_members(ROOT, "linux"), "web")

    def test_runtime_drift_fails(self):
        for defect in ("missing", "changed", "extra"):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                script = "addons/fortress_rollback/core/native_driver.gd"
                if defect == "missing":
                    del members[script]
                elif defect == "changed":
                    members[script] = b"changed"
                else:
                    members["addons/fortress_rollback/dev.gd"] = b"development only"
                with self.assertRaisesRegex(ValueError, "native archive runtime differs"):
                    self.validate(members)

    def test_native_development_files_and_directories_fail(self):
        for defect in ("source", "test", "tool", "directory", "runtime-directory"):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                if defect == "source":
                    members["addons/fortress_native/src/extension.rs"] = b"fn main() {}"
                elif defect == "test":
                    members["addons/fortress_native/tests/test_peer.py"] = b"pass"
                elif defect == "tool":
                    members["addons/fortress_native/Cargo.toml"] = b"[package]"
                elif defect == "directory":
                    members["addons/fortress_native/src/"] = b""
                else:
                    members["addons/fortress_rollback/dev-only/"] = b""
                with self.assertRaisesRegex(ValueError, "unsupported native (addon file|archive directory)"):
                    self.validate(members)

    def test_required_native_files_and_attribution_fail(self):
        for defect, message in (
            ("missing-notice", "missing required file: NOTICE.txt"),
            ("empty-notice", "empty required file: NOTICE.txt"),
            ("missing-license", "missing required file: Fortress-LICENSE-MIT.txt"),
            ("missing-manifest", "missing required file: fortress.gdextension"),
            ("stale-revision", "does not name the pinned Fortress revision"),
            ("missing-godot-rust", "lacks godot-rust attribution"),
            ("stale-godot-version", "lacks godot-rust attribution"),
            ("garbage-notice", "differs from canonical notice"),
            ("extra-old-revision", "differs from canonical notice"),
            ("wrong-license", "differs from canonical notice"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                notice = members["addons/fortress_native/NOTICE.txt"]
                if defect == "missing-notice":
                    del members["addons/fortress_native/NOTICE.txt"]
                elif defect == "empty-notice":
                    members["addons/fortress_native/NOTICE.txt"] = b" \n"
                elif defect == "missing-license":
                    del members["addons/fortress_native/Fortress-LICENSE-MIT.txt"]
                elif defect == "missing-manifest":
                    del members["addons/fortress_native/fortress.gdextension"]
                elif defect == "stale-revision":
                    members["addons/fortress_native/NOTICE.txt"] = notice.replace(
                        b"25e8020d1a5fd40c4f16b37f97b5ec5329a8566d", b"0" * 40)
                elif defect == "missing-godot-rust":
                    members["addons/fortress_native/NOTICE.txt"] = notice.replace(b"godot-rust", b"other-binding")
                elif defect == "stale-godot-version":
                    members["addons/fortress_native/NOTICE.txt"] = notice.replace(b"godot-rust 0.5.5", b"godot-rust 0.0.1")
                elif defect == "garbage-notice":
                    members["addons/fortress_native/NOTICE.txt"] = (
                        b"https://github.com/wallstop/fortress-rollback/tree/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d "
                        b"godot-rust 0.5.5 Mozilla Public License 2.0\n"
                    )
                elif defect == "extra-old-revision":
                    members["addons/fortress_native/NOTICE.txt"] = notice + (
                        b"\nhttps://github.com/wallstop/fortress-rollback/tree/d124c89080004d96971a629bb0427056ee1805e3\n"
                    )
                else:
                    members["addons/fortress_native/Fortress-LICENSE-MIT.txt"] = b"invented notice\n"
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members)

    def test_manifest_and_library_checks_fail(self):
        for defect, message in (
            ("missing-library", "missing library"),
            ("empty-library", "empty library"),
            ("entry-symbol", "entry_symbol differs"),
            ("compatibility", "compatibility_minimum differs"),
            ("outside-addon", "library path differs"),
            ("traversal", "unsafe native archive entry"),
            ("no-libraries", "has no libraries"),
            ("extra-tag", "library tag differs"),
            ("wrong-library", "library path differs"),
            ("missing-host", "web library set differs"),
            ("unrelated-tag", "web library set differs"),
            ("unquoted-entry", "invalid native manifest line"),
            ("hash-comment", "invalid native manifest line"),
            ("nbsp-entry", "invalid native manifest line"),
            ("trailing-nbsp", "invalid native manifest line"),
            ("compatibility-maximum", "unsupported native manifest configuration key"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                manifest = members["addons/fortress_native/fortress.gdextension"].decode("utf-8")
                library = "addons/fortress_native/fortress_gdextension_experiment.wasm"
                host = "addons/fortress_native/libfortress_gdextension_experiment.so"
                if defect == "missing-library":
                    del members[library]
                elif defect == "empty-library":
                    members[library] = b""
                elif defect == "entry-symbol":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'entry_symbol = "gdext_rust_init"', 'entry_symbol = "other"').encode("utf-8")
                elif defect == "compatibility":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'compatibility_minimum = "4.3"', 'compatibility_minimum = "4.2"').encode("utf-8")
                elif defect == "outside-addon":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "res://addons/fortress_native/", "res://addons/other/").encode("utf-8")
                elif defect == "traversal":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "res://addons/fortress_native/", "res://addons/fortress_native/../").encode("utf-8")
                elif defect == "extra-tag":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "[libraries]\n", '[libraries]\ndev = "res://addons/fortress_native/src"\n').encode("utf-8")
                    members["addons/fortress_native/src/extension.rs"] = b"fn main() {}"
                elif defect == "wrong-library":
                    members["addons/fortress_native/fortress_gdextension_experiment.so"] = members.pop(library)
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "fortress_gdextension_experiment.wasm", "fortress_gdextension_experiment.so").encode("utf-8")
                elif defect == "missing-host":
                    del members[host]
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        f'linux.{ARCH} = "res://addons/fortress_native/libfortress_gdextension_experiment.so"\n', "").encode("utf-8")
                elif defect == "unrelated-tag":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "[libraries]\n", '[libraries]\nios = "res://addons/fortress_native/fortress_gdextension_experiment.xcframework"\n').encode("utf-8")
                    for relative in ("Info.plist", "ios-arm64/libfortress_gdextension_experiment.dylib", "ios-arm64-simulator/libfortress_gdextension_experiment.dylib"):
                        members[f"addons/fortress_native/fortress_gdextension_experiment.xcframework/{relative}"] = ios_library_bytes(relative)
                elif defect == "unquoted-entry":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'entry_symbol = "gdext_rust_init"', "entry_symbol = gdext_rust_init").encode("utf-8")
                elif defect == "hash-comment":
                    members["addons/fortress_native/fortress.gdextension"] = ("# comment\n" + manifest).encode("utf-8")
                elif defect == "nbsp-entry":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'entry_symbol = "gdext_rust_init"', 'entry_symbol\u00a0= "gdext_rust_init"').encode("utf-8")
                elif defect == "trailing-nbsp":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'entry_symbol = "gdext_rust_init"', 'entry_symbol = "gdext_rust_init"\u00a0').encode("utf-8")
                elif defect == "compatibility-maximum":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'compatibility_minimum = "4.3"', 'compatibility_minimum = "4.3"\ncompatibility_maximum = "4.2"').encode("utf-8")
                else:
                    members["addons/fortress_native/fortress.gdextension"] = (
                        '[configuration]\nentry_symbol = "gdext_rust_init"\ncompatibility_minimum = "4.3"\n'
                    ).encode("utf-8")
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members)

    def test_manifest_comments_and_whitespace_pass(self):
        members = native_members(ROOT)
        manifest = members["addons/fortress_native/fortress.gdextension"].decode("utf-8")
        variants = (
            "; leading comment\n" + manifest.replace(
                'entry_symbol = "gdext_rust_init"', 'entry_symbol   =   "gdext_rust_init"  ; inline comment'),
            manifest.replace("\n", "\r\n"),
            manifest.replace("\n", "\r"),
            manifest.replace('entry_symbol = "gdext_rust_init"', '\tentry_symbol\t=\t"gdext_rust_init"\t'),
            manifest.replace('entry_symbol = "gdext_rust_init"', '\x0bentry_symbol\x0c=\x0b"gdext_rust_init"\x0c'),
        )
        for variant in variants:
            with self.subTest(variant=variant[:20]):
                members["addons/fortress_native/fortress.gdextension"] = variant.encode("utf-8")
                files = self.validate(members)
                self.assertIn("addons/fortress_native/fortress.gdextension", files)

    def test_windows_library_sets(self):
        for architecture in ("arm64", "x86_64"):
            with self.subTest(architecture=architecture):
                members = native_members(ROOT, "windows", architecture)
                self.validate(members, "windows", architecture)
                manifest = members["addons/fortress_native/fortress.gdextension"].decode("utf-8")
                other = "windows.x86_64" if architecture == "arm64" else "windows.arm64"
                both = manifest.replace(
                    "[libraries]\n",
                    f'[libraries]\n{other} = "res://addons/fortress_native/fortress_gdextension_experiment.dll"\n',
                )
                members["addons/fortress_native/fortress.gdextension"] = both.encode("utf-8")
                with self.assertRaisesRegex(ValueError, "windows library set differs"):
                    self.validate(members, "windows", architecture)
                cross = native_members(ROOT, "windows", "x86_64")
                cross_manifest = cross["addons/fortress_native/fortress.gdextension"].decode("utf-8")
                host_tag = f"linux.{architecture}"
                cross["addons/fortress_native/fortress.gdextension"] = cross_manifest.replace(
                    "[libraries]\n",
                    f'[libraries]\n{host_tag} = "res://addons/fortress_native/libfortress_gdextension_experiment.so"\n',
                ).encode("utf-8")
                cross["addons/fortress_native/libfortress_gdextension_experiment.so"] = library_bytes(host_tag)
                self.validate(cross, "windows", architecture, host="linux")

    def test_linux_architecture_mismatch_fails(self):
        members = native_members(ROOT, "linux", "arm64")
        with self.assertRaisesRegex(ValueError, "linux library set differs"):
            self.validate(members, "linux", "x86_64")

    def test_web_architecture_mismatch_fails(self):
        members = native_members(ROOT, "web", "arm64")
        with self.assertRaisesRegex(ValueError, "web library set differs"):
            self.validate(members, "web", "x86_64")

    def test_target_requires_architecture(self):
        write_archive(self.archive, native_members(ROOT, "linux"))
        with self.assertRaisesRegex(ValueError, "target validation requires an architecture"):
            validate_archive(self.archive, root=ROOT, target="linux")

    def test_unsupported_zip_flags_fail(self):
        for flag in (0x8, 0x20, 0x40):
            with self.subTest(flag=flag):
                write_archive(self.archive, native_members(ROOT))
                data = bytearray(self.archive.read_bytes())
                local = data.index(b"PK\x03\x04")
                data[local + 6:local + 8] = flag.to_bytes(2, "little")
                central = data.index(b"PK\x01\x02")
                data[central + 8:central + 10] = flag.to_bytes(2, "little")
                self.archive.write_bytes(bytes(data))
                with self.assertRaisesRegex(ValueError, "unsupported ZIP flags"):
                    validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_local_header_metadata_differs_fails(self):
        for defect, message in (
            ("flags", "local header flags differ"),
            ("crc", "local header CRC differs"),
            ("compressed-size", "local header compressed size differs"),
            ("uncompressed-size", "local header uncompressed size differs"),
        ):
            with self.subTest(defect=defect):
                write_archive(self.archive, native_members(ROOT))
                data = bytearray(self.archive.read_bytes())
                local = data.index(b"PK\x03\x04")
                if defect == "flags":
                    data[local + 6] ^= 0x01
                elif defect == "crc":
                    data[local + 14] ^= 0xFF
                elif defect == "compressed-size":
                    data[local + 18] ^= 0x01
                else:
                    data[local + 22] ^= 0x01
                self.archive.write_bytes(bytes(data))
                with self.assertRaisesRegex(ValueError, message):
                    validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_extract_rejects_symlinked_destination_paths(self):
        files = self.validate(native_members(ROOT, "linux"), "linux")
        for case, symlink_parent, removal in (
            ("top", "addons", None),
            ("nested", "addons/fortress_native", "addons/fortress_native"),
        ):
            with self.subTest(case=case):
                project = self.root / f"project-{case}"
                outside = self.root / f"outside-{case}"
                project.mkdir()
                outside.mkdir()
                link = project / symlink_parent
                link.parent.mkdir(parents=True, exist_ok=True)
                link.symlink_to(outside, target_is_directory=True)
                removals = (project / removal,) if removal else ()
                with self.assertRaisesRegex(ValueError, "follows a symlink"):
                    native_archive.extract_files(project, files, remove=removals)
                self.assertEqual(list(outside.iterdir()), [])

    def test_extract_rejects_symlinked_or_invalid_project_root(self):
        files = self.validate(native_members(ROOT, "linux"), "linux")
        outside = self.root / "real-project"
        outside.mkdir()
        project = self.root / "linked-project"
        project.symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "project must be an existing non-symlink directory"):
            native_archive.extract_files(project, files)
        self.assertEqual(list(outside.iterdir()), [])
        missing = self.root / "missing-project"
        with self.assertRaisesRegex(ValueError, "project must be an existing non-symlink directory"):
            native_archive.extract_files(missing, files)
        regular_file = self.root / "file-project"
        regular_file.write_text("not a directory", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "project must be an existing non-symlink directory"):
            native_archive.extract_files(regular_file, files)

    def test_extract_rejects_junction_paths(self):
        files = self.validate(native_members(ROOT, "linux"), "linux")
        project = self.root / "junction-project"
        outside = self.root / "junction-outside"
        project.mkdir()
        outside.mkdir()
        addons = project / "addons"
        addons.mkdir()
        target = addons / "fortress_native"
        target.mkdir()
        with mock.patch.object(os.path, "isjunction", side_effect=lambda value: Path(value) == target):
            with self.assertRaisesRegex(ValueError, "follows a symlink or junction"):
                native_archive.extract_files(project, files, remove=(target,))
        self.assertEqual(list(outside.iterdir()), [])
        with mock.patch.object(os.path, "isjunction", side_effect=lambda value: Path(value) == project):
            with self.assertRaisesRegex(ValueError, "project must be an existing non-symlink directory"):
                native_archive.extract_files(project, files)

    def test_extract_rechecks_symlinks_after_staging(self):
        files = self.validate(native_members(ROOT, "linux"), "linux")
        project = self.root / "racing-project"
        outside = self.root / "racing-outside"
        project.mkdir()
        outside.mkdir()
        (project / "addons").mkdir()
        original = tempfile.TemporaryDirectory

        def racing_temporary(*args, **kwargs):
            (project / "addons").rmdir()
            (project / "addons").symlink_to(outside, target_is_directory=True)
            return original(*args, **kwargs)

        for secure in (True, False):
            with self.subTest(secure=secure):
                addons = project / "addons"
                if addons.is_symlink():
                    addons.unlink()
                elif addons.exists():
                    shutil.rmtree(addons)
                addons.mkdir()
                message = "follows a symlink" if secure else "requires no-follow directory handles"
                with mock.patch.object(native_archive, "_SECURE_DIRECTORY_FDS", secure), \
                        mock.patch.object(tempfile, "TemporaryDirectory", side_effect=racing_temporary):
                    with self.assertRaisesRegex(ValueError, message):
                        native_archive.extract_files(project, files)
                self.assertEqual(list(outside.iterdir()), [])

    def test_unicode_path_extra_field_fails(self):
        raw = b"../../evil_library"
        decoded = b"addons/fortress_native/libfortress_gdextension_experiment.so"
        extra = struct.pack("<HHB", 0x7075, 1 + 4 + len(decoded), 1) + struct.pack("<I", zlib.crc32(raw)) + decoded
        members = native_members(ROOT, "linux")
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
            for name, data in members.items():
                archive.writestr(name, data)
            info = zipfile.ZipInfo(raw.decode("ascii"))
            info.extra = extra
            archive.writestr(info, b"MALICIOUS_LIBRARY_PAYLOAD")
        with self.assertRaisesRegex(ValueError, "name differs from raw name"):
            validate_archive(self.archive, root=ROOT, target="linux", architecture=ARCH)

    def test_directory_payload_and_corruption_fail(self):
        members = native_members(ROOT)
        members["addons/"] = b"payload"
        with self.assertRaisesRegex(ValueError, "directory has data"):
            self.validate(members)
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
            info = zipfile.ZipInfo("addons/")
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, b"")
        data = bytearray(self.archive.read_bytes())
        offset = data.index(b"PK\x03\x04")
        name_length = int.from_bytes(data[offset + 26:offset + 28], "little")
        extra_length = int.from_bytes(data[offset + 28:offset + 30], "little")
        data[offset + 30 + name_length + extra_length + 1] ^= 0xFF
        self.archive.write_bytes(bytes(data))
        with self.assertRaisesRegex(ValueError, "not readable|not a valid ZIP"):
            validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_hostile_zip_metadata_fails_as_value_error(self):
        with zipfile.ZipFile(self.archive, "w") as archive:
            info = zipfile.ZipInfo("addons/fortress_native/NOTICE.txt")
            info.extract_version = 237
            archive.writestr(info, b"x")
        with self.assertRaisesRegex(ValueError, "not readable"):
            validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_local_unicode_path_extra_field_fails(self):
        members = native_members(ROOT, "linux")
        raw_name = b"addons/fortress_native/libfortress_gdextension_experiment.so"
        decoded = b"../../evil.so"
        extra_len = 4 + 1 + 4 + len(decoded)
        dummy = struct.pack("<HH", 0x9999, extra_len - 4) + b"\x00" * (extra_len - 4)
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
            for name, data in members.items():
                if name.encode("ascii") == raw_name:
                    info = zipfile.ZipInfo(name)
                    info.extra = dummy
                    archive.writestr(info, data)
                else:
                    archive.writestr(name, data)
        data = bytearray(self.archive.read_bytes())
        position = 0
        while True:
            position = data.index(b"PK\x03\x04", position)
            name_length = int.from_bytes(data[position + 26:position + 28], "little")
            extra_length = int.from_bytes(data[position + 28:position + 30], "little")
            name = bytes(data[position + 30:position + 30 + name_length])
            if name == raw_name:
                extra_start = position + 30 + name_length
                local_extra = struct.pack("<HHB", 0x7075, 1 + 4 + len(decoded), 1) + struct.pack("<I", zlib.crc32(raw_name)) + decoded
                self.assertEqual(len(local_extra), extra_length)
                data[extra_start:extra_start + extra_length] = local_extra
                break
            position += 30 + name_length + extra_length
        self.archive.write_bytes(bytes(data))
        with self.assertRaisesRegex(ValueError, "forbidden extra field"):
            validate_archive(self.archive, root=ROOT, target="linux", architecture=ARCH)

    def test_unsupported_compression_fails(self):
        for compression in (zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA):
            with self.subTest(compression=compression):
                with zipfile.ZipFile(self.archive, "w", compression) as archive:
                    archive.writestr("addons/fortress_native/NOTICE.txt", b"hello world" * 10)
                with self.assertRaisesRegex(ValueError, "unsupported compression"):
                    validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_directory_declared_size_lie_fails(self):
        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
            info = zipfile.ZipInfo("addons/")
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, b"x" * 1000)
        data = bytearray(self.archive.read_bytes())
        local = data.index(b"PK\x03\x04")
        data[local + 14:local + 18] = b"\x00\x00\x00\x00"
        data[local + 22:local + 26] = b"\x00\x00\x00\x00"
        central = data.index(b"PK\x01\x02")
        data[central + 16:central + 20] = b"\x00\x00\x00\x00"
        data[central + 24:central + 28] = b"\x00\x00\x00\x00"
        self.archive.write_bytes(bytes(data))
        with self.assertRaisesRegex(ValueError, "directory has data"):
            validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_unsafe_duplicate_and_symlink_entries_fail(self):
        for defect, message in (
            ("duplicate", "duplicate entries"),
            ("file-directory-conflict", "duplicate entries"),
            ("traversal", "unsafe native archive entry"),
            ("absolute", "unsafe native archive entry"),
            ("backslash", "unsafe native archive entry"),
            ("dot-notice", "unsafe native archive entry"),
            ("dot-manifest", "unsafe native archive entry"),
            ("dot-runtime", "unsafe native archive entry"),
            ("empty-segment", "unsafe native archive entry"),
            ("windows-reserved", "unsafe native archive entry"),
            ("windows-trailing-dot", "unsafe native archive entry"),
            ("windows-colon", "unsafe native archive entry"),
            ("unsupported-root", "unsupported native archive entry"),
            ("symlink", "symlink"),
            ("nonregular", "nonregular entry"),
            ("nonregular-directory", "nonregular entry"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                if defect == "duplicate":
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore", UserWarning)
                        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                            for name, data in members.items():
                                archive.writestr(name, data)
                            archive.writestr("addons/fortress_native/NOTICE.txt", b"duplicate")
                elif defect == "file-directory-conflict":
                    members["addons/fortress_native/NOTICE.txt/"] = b""
                    write_archive(self.archive, members)
                elif defect == "traversal":
                    members["../evil"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "absolute":
                    members["/evil"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "backslash":
                    members["addons\\fortress_native\\evil"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "dot-notice":
                    members["addons/fortress_native/./NOTICE.txt"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "dot-manifest":
                    members["addons/fortress_native/./fortress.gdextension"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "dot-runtime":
                    members["addons/fortress_rollback/./core/config.gd"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "empty-segment":
                    members["addons/fortress_native//NOTICE.txt"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "windows-reserved":
                    members["addons/fortress_native/CON"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "windows-trailing-dot":
                    members["addons/fortress_native/foo."] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "windows-colon":
                    members["addons/fortress_native/foo:bar"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "unsupported-root":
                    members["scripts/evil.py"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "symlink":
                    with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                        for name, data in members.items():
                            archive.writestr(name, data)
                        info = zipfile.ZipInfo("addons/fortress_native/link")
                        info.external_attr = (stat.S_IFLNK | 0o777) << 16
                        archive.writestr(info, b"target")
                elif defect == "nonregular":
                    with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                        for name, data in members.items():
                            archive.writestr(name, data)
                        info = zipfile.ZipInfo("addons/fortress_native/pipe")
                        info.external_attr = (stat.S_IFIFO | 0o644) << 16
                        archive.writestr(info, b"")
                else:
                    with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                        for name, data in members.items():
                            archive.writestr(name, data)
                        info = zipfile.ZipInfo("addons/fortress_rollback/core/")
                        info.external_attr = (stat.S_IFIFO | 0o755) << 16
                        archive.writestr(info, b"")
                with self.assertRaisesRegex(ValueError, message):
                    validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_ios_xcframework_layout_is_exact(self):
        for defect, message in (
            ("empty", "empty library"),
            ("missing", "missing library"),
            ("extra", "unsupported native addon file"),
            ("nested", "unsupported native addon file"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT, "ios")
                root = "addons/fortress_native/fortress_gdextension_experiment.xcframework"
                if defect == "empty":
                    members[f"{root}/ios-arm64/libfortress_gdextension_experiment.dylib"] = b""
                elif defect == "missing":
                    del members[f"{root}/ios-arm64-simulator/libfortress_gdextension_experiment.dylib"]
                elif defect == "extra":
                    members[f"{root}/src/tests/fixture.a"] = b"fixture"
                else:
                    members[f"{root}/foo.a/bar.a"] = b"fixture"
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members, "ios")

    def test_corrupt_compressed_member_fails_as_value_error(self):
        write_archive(self.archive, native_members(ROOT))
        data = bytearray(self.archive.read_bytes())
        offset = data.index(b"PK\x03\x04")
        name_length = int.from_bytes(data[offset + 26:offset + 28], "little")
        extra_length = int.from_bytes(data[offset + 28:offset + 30], "little")
        data[offset + 30 + name_length + extra_length] ^= 0xFF
        self.archive.write_bytes(bytes(data))
        with self.assertRaisesRegex(ValueError, "not readable|not a valid ZIP"):
            validate_archive(self.archive, root=ROOT, target="web", architecture=ARCH)

    def test_archive_size_limits_fail(self):
        members = native_members(ROOT)
        with mock.patch.object(native_archive, "MAX_ENTRIES", 2):
            with self.assertRaisesRegex(ValueError, "too many entries"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_MEMBER_BYTES", 4):
            with self.assertRaisesRegex(ValueError, "member exceeds the size limit"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_UNCOMPRESSED_BYTES", 100):
            with self.assertRaisesRegex(ValueError, "exceeds the uncompressed size limit"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_ARCHIVE_BYTES", 10):
            with self.assertRaisesRegex(ValueError, "archive size limit"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_NAME_BYTES", 10):
            with self.assertRaisesRegex(ValueError, "name exceeds the size limit"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_PATH_SEGMENTS", 2):
            with self.assertRaisesRegex(ValueError, "too deep"):
                self.validate(members)


GODOT = os.environ.get("GODOT") or shutil.which("godot")


@unittest.skipUnless(GODOT, "Godot executable unavailable")
class GodotManifestTests(unittest.TestCase):
    def test_accepted_manifest_variants_parse_in_godot(self):
        members = native_members(ROOT)
        manifest = members["addons/fortress_native/fortress.gdextension"].decode("utf-8")
        variants = (
            manifest,
            "; comment\n" + manifest.replace('entry_symbol = "gdext_rust_init"', 'entry_symbol = "gdext_rust_init" ; inline'),
            manifest.replace("\n", "\r\n"),
            manifest.replace("\n", "\r"),
            manifest.replace('entry_symbol = "gdext_rust_init"', '\x0bentry_symbol\x0c=\x0b"gdext_rust_init"\x0c'),
        )
        probe = """extends SceneTree
func _initialize() -> void:
    var config := ConfigFile.new()
    var error := config.load(OS.get_cmdline_user_args()[0])
    var entry: Variant = config.get_value("configuration", "entry_symbol", "")
    var compatibility: Variant = config.get_value("configuration", "compatibility_minimum", "")
    print("MANIFEST_PROBE error=%d entry=%s compatibility=%s" % [error, entry, compatibility])
    quit(0 if error == OK and entry == "gdext_rust_init" and compatibility == "4.3" else 1)
"""
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            script = root / "probe.gd"
            script.write_text(probe, encoding="utf-8")
            for index, variant in enumerate(variants):
                (root / f"manifest-{index}.cfg").write_text(variant, encoding="utf-8", newline="")
                result = subprocess.run(
                    [GODOT, "--headless", "--path", str(root), "--script", str(script), "--", f"res://manifest-{index}.cfg"],
                    capture_output=True, text=True, timeout=60, check=False,
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("MANIFEST_PROBE error=0 entry=gdext_rust_init compatibility=4.3", result.stdout)


class NativePackageBuilderTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        shutil.copytree(ROOT / "addons/fortress_rollback", self.root / "addons/fortress_rollback")
        shutil.copyfile(ROOT / "LICENSE", self.root / "LICENSE")
        canonical = self.root / "docs/reference/licenses/fortress-LICENSE-MIT"
        canonical.parent.mkdir(parents=True)
        shutil.copyfile(ROOT / "docs/reference/licenses/fortress-LICENSE-MIT", canonical)
        shutil.copyfile(ROOT / "docs/reference/pins.json", self.root / "docs/reference/pins.json")
        shutil.copytree(ROOT / "experiments/gdextension/project", self.root / "experiments/gdextension/project")
        shutil.copyfile(ROOT / "experiments/gdextension/Cargo.toml", self.root / "experiments/gdextension/Cargo.toml")
        library = self.root / "cache/target/gdextension/release/libfortress_gdextension_experiment.so"
        library.parent.mkdir(parents=True)
        library.write_bytes(library_bytes("linux.arm64"))

    def project(self, name):
        project = self.root / name
        shutil.copytree(self.root / "experiments/gdextension/project", project)
        return project

    def test_archive_is_reproducible_and_rejects_extra_native_files(self):
        with mock.patch.object(export, "ROOT", self.root), mock.patch.object(export, "CACHE", self.root / "cache"), \
                mock.patch.object(export, "HOST", "linux"), mock.patch.object(export, "ARCH", "arm64"), \
                mock.patch.object(export, "LIB", "libfortress_gdextension_experiment.so"):
            first, second = self.root / "first.zip", self.root / "second.zip"
            export.install_package(self.project("first"), first, "linux")
            project = self.project("second")
            for path in project.rglob("*"):
                if path.is_file():
                    os.utime(path, (123456789, 123456789))
                    path.chmod(0o755)
            export.install_package(project, second, "linux")
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with zipfile.ZipFile(first) as archive:
                self.assertTrue(all(info.date_time == (1980, 1, 1, 0, 0, 0) for info in archive.infolist()))
                self.assertIn("addons/fortress_native/fortress.gdextension", archive.namelist())
            rejected = self.root / "rejected.zip"
            project = self.project("rejected")
            (project / "addons/fortress_native/src").mkdir()
            (project / "addons/fortress_native/src/extension.rs").write_text("fn main() {}\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "unsupported native addon file"):
                export.install_package(project, rejected, "linux")
            self.assertFalse(rejected.exists())


    def test_install_package_rejects_symlinked_project_addons(self):
        with mock.patch.object(export, "ROOT", self.root), mock.patch.object(export, "CACHE", self.root / "cache"), \
                mock.patch.object(export, "HOST", "linux"), mock.patch.object(export, "ARCH", "arm64"), \
                mock.patch.object(export, "LIB", "libfortress_gdextension_experiment.so"):
            project = self.project("linked")
            outside = self.root / "outside"
            outside.mkdir()
            shutil.rmtree(project / "addons")
            os.symlink(outside, project / "addons", target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "symlink or junction"):
                export.install_package(project, self.root / "linked.zip", "linux")
            with mock.patch.object(export.subprocess, "run") as run:
                with self.assertRaisesRegex(ValueError, "symlink or junction"):
                    export.install_package(project, self.root / "linked.zip", "macos")
                run.assert_not_called()
            self.assertEqual(list(outside.iterdir()), [])
            self.assertFalse((self.root / "linked.zip").exists())
            real = self.project("real")
            root_link = self.root / "root-link"
            os.symlink(real, root_link, target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "non-symlink directory|symlink or junction"):
                export.install_package(root_link, self.root / "root-link.zip", "linux")
            linked_project = self.root / "linked-parent" / "nested-real"
            (self.root / "nested-real").mkdir()
            os.symlink(self.root, self.root / "linked-parent", target_is_directory=True)
            with self.assertRaisesRegex(ValueError, "symlink or junction"):
                export.install_package(linked_project, self.root / "parent-link.zip", "linux")
            inner = self.root / "inner"
            inner.mkdir()
            os.symlink(inner, self.root / "dot-link", target_is_directory=True)
            linked_dotdot = self.root / "dot-link" / ".." / "nested-real"
            with self.assertRaisesRegex(ValueError, "symlink or junction"):
                export.install_package(linked_dotdot, self.root / "parent-link.zip", "linux")
            self.assertFalse((self.root / "parent-link.zip").exists())
            for target in ("android", "ios"):
                mobile_project = self.project(f"mobile-{target}")
                os.symlink(outside / "victim.so",
                           mobile_project / "addons/fortress_native/libfortress_gdextension_experiment.so")
                with mock.patch.object(export.mobile, "libraries") as libraries:
                    with self.assertRaisesRegex(ValueError, "symlink or junction"):
                        export.install_package(mobile_project, self.root / f"{target}.zip", target)
                    libraries.assert_not_called()
                self.assertFalse((self.root / f"{target}.zip").exists())
            self.assertEqual(list(outside.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
