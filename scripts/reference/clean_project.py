#!/usr/bin/env python3
"""Create a clean project with the runtime addon, local examples and Web export preset."""

from __future__ import annotations

import argparse
import bz2
import gzip
import hashlib
import io
import json
import lzma
import os
from pathlib import Path
import shutil
import stat
import sys
import tarfile
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
for _path in (Path(__file__).resolve().parent, ROOT / "scripts"):
    if str(_path) not in sys.path:
        sys.path.insert(0, str(_path))

from package_addon import snapshot  # noqa: E402
from web_export_preset import WEB_EXPORT_PRESET  # noqa: E402

EXAMPLES = ("offline", "integration", "peer", "spectator", "online")
DEFAULT_MAIN_SCENE = "res://examples/offline/offline.tscn"
PROJECT = """config_version=5

[application]
config/name="Fortress Rollback Example Project"
config/features=PackedStringArray("4.3", "GL Compatibility")
run/main_scene="{main_scene}"

[physics]
physics_ticks_per_second=60
common/physics_interpolation=false

[rendering]
renderer/rendering_method="gl_compatibility"
renderer/rendering_method.mobile="gl_compatibility"
"""


def _is_link(path: Path) -> bool:
    isjunction = getattr(os.path, "isjunction", None)
    return path.is_symlink() or bool(isjunction is not None and isjunction(path))


def _check_destination(project: Path) -> Path:
    requested = Path(os.path.abspath(project))
    if _is_link(requested):
        raise ValueError(f"project path must not be a symlink or junction: {project}")
    destination = requested.resolve()
    if destination.exists():
        if not destination.is_dir():
            raise ValueError("destination must be an empty directory")
        if any(destination.iterdir()):
            raise ValueError("destination must be an empty directory")
    return destination


def _expanded_limit(expected: dict[str, bytes]) -> int:
    return sum(512 + ((len(data) + 511) // 512) * 512 for data in expected.values()) + 64 * 1024


def _expanded_archive(archive: Path, data: bytes, limit: int) -> bytes:
    if data.startswith(b"\x1f\x8b"):
        stream = gzip.GzipFile(fileobj=io.BytesIO(data), mode="rb")
    elif data.startswith(b"BZh"):
        stream = bz2.BZ2File(io.BytesIO(data), mode="rb")
    elif data.startswith(b"\xfd7zXZ\x00"):
        stream = lzma.LZMAFile(io.BytesIO(data), mode="rb")
    else:
        if len(data) > limit:
            raise ValueError(f"addon archive expands beyond the {limit}-byte limit: {archive}")
        return data
    chunks: list[bytes] = []
    remaining = limit + 1
    with stream:
        while remaining > 0:
            chunk = stream.read(min(65536, remaining))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
    if remaining == 0:
        raise ValueError(f"addon archive expands beyond the {limit}-byte limit: {archive}")
    return b"".join(chunks)


def _archive_files(archive: Path, expected: dict[str, bytes]) -> tuple[dict[str, bytes], str]:
    compressed_limit = 64 * 1024 * 1024
    try:
        with archive.open("rb") as stream:
            data = stream.read(compressed_limit + 1)
    except OSError as error:
        raise ValueError(f"addon archive is not readable: {archive}") from error
    if len(data) > compressed_limit:
        raise ValueError(f"addon archive exceeds the {compressed_limit}-byte limit: {archive}")
    digest = hashlib.sha256(data).hexdigest()
    try:
        expanded = _expanded_archive(archive, data, _expanded_limit(expected))
        expected_names = list(expected)
        with tarfile.open(fileobj=io.BytesIO(expanded)) as package:
            index = 0
            for member in package:
                if index >= len(expected_names) or member.name != expected_names[index]:
                    raise ValueError("addon archive differs from the checkout runtime files")
                if not member.isfile():
                    raise ValueError(f"addon archive contains a nonregular entry: {member.name}")
                extracted = package.extractfile(member)
                wanted = expected[member.name]
                member_data = extracted.read(len(wanted) + 1) if extracted is not None else None
                if member_data != wanted:
                    raise ValueError(f"addon archive differs from the checkout runtime files: {member.name}")
                index += 1
            if index != len(expected_names):
                raise ValueError("addon archive differs from the checkout runtime files")
            return expected, digest
    except ValueError:
        raise
    except (OSError, tarfile.TarError, EOFError, zlib.error, lzma.LZMAError, UnicodeError) as error:
        raise ValueError(f"addon archive is not readable: {archive}") from error


def _example_files(example: Path) -> dict[str, bytes]:
    if _is_link(example) or not example.is_dir():
        raise ValueError(f"example directory missing: {example}")
    files: dict[str, bytes] = {}
    for path in sorted(example.rglob("*")):
        relative = path.relative_to(example).as_posix()
        if _is_link(path):
            raise ValueError(f"example contains a symlink or junction: {relative}")
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            continue
        if not stat.S_ISREG(mode):
            raise ValueError(f"example contains a nonregular entry: {relative}")
        files[relative] = path.read_bytes()
    return files


def stage_project(
    project: Path,
    *,
    source: Path = ROOT,
    archive: Path | None = None,
    main_scene: str = DEFAULT_MAIN_SCENE,
) -> dict[str, int | str]:
    """Write only runtime addon bytes, the local examples and a minimal Web-exportable project."""
    source = Path(source).resolve()
    destination = _check_destination(project)
    runtime = snapshot(source)
    archive_sha256 = None
    if archive is not None:
        runtime, archive_sha256 = _archive_files(Path(archive), runtime)
    examples_root = source / "examples"
    if _is_link(examples_root) or not examples_root.is_dir():
        raise ValueError(f"examples directory missing or symlinked: {examples_root}")
    examples = {name: _example_files(examples_root / name) for name in EXAMPLES}
    if not isinstance(main_scene, str) or not main_scene.startswith("res://examples/") or not main_scene.endswith(".tscn"):
        raise ValueError(f"main scene must be a staged example scene: {main_scene}")
    example, _, relative = main_scene.removeprefix("res://examples/").partition("/")
    if example not in examples or relative not in examples[example]:
        raise ValueError(f"main scene must be a staged example scene: {main_scene}")
    example_files = sum(len(files) for files in examples.values())
    destination.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=f".{destination.name}.", dir=destination.parent))
    try:
        os.chmod(staging, 0o755)
        for name in sorted(runtime):
            path = staging / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(runtime[name])
        for name, files in examples.items():
            for relative_path, data in files.items():
                path = staging / "examples" / name / relative_path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
        (staging / "project.godot").write_text(PROJECT.format(main_scene=main_scene), encoding="utf-8")
        (staging / "export_presets.cfg").write_text(WEB_EXPORT_PRESET, encoding="utf-8")
        if destination.exists():
            destination.rmdir()
        staging.rename(destination)
    except Exception:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    report: dict[str, int | str] = {
        "runtime_files": len(runtime),
        "example_files": example_files,
        "files": len(runtime) + example_files + 2,
    }
    if archive_sha256 is not None:
        report["archive_sha256"] = archive_sha256
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True, type=Path, help="empty destination directory")
    parser.add_argument("--addon-archive", type=Path, help="candidate addon archive built from this checkout")
    parser.add_argument("--main-scene", default=DEFAULT_MAIN_SCENE, help="staged example scene the project opens")
    args = parser.parse_args(argv)
    try:
        report = stage_project(args.project, archive=args.addon_archive, main_scene=args.main_scene)
    except (OSError, ValueError) as error:
        print(f"Clean project setup failed: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
