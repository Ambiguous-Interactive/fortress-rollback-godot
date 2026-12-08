#!/usr/bin/env python3
"""Format and lint the repository's GDScript with the pinned GDQuest gdscript-formatter.

The formatter and its linter read the line width and indentation from .editorconfig, so this
script passes only the files and the disabled rules.
"""

import argparse
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = "0.28.0"
TARGETS = {"aarch64": "linux-aarch64", "x86_64": "linux-x86_64"}
# Session helpers read their host's private state through the host argument by design.
DISABLED_RULES = ("private-access",)
# One pass can leave continuation lines that the next pass reindents; two passes settle today's tree.
FORMAT_PASSES = 3
# The formatter wraps a long `await f() or g()` as `await (f() or g())`: its parser binds `await` more loosely than Godot
# does, so the parentheses make Godot await the whole condition. The scan rejects every `await (`, including a ternary
# that needs the group, as `await (a if c else b)` does: store such a value in a typed local and await the local.
AWAITED_GROUP = re.compile(r'''#[^\n]*|[&^r]?(?:"""[\s\S]*?"""|\'\'\'[\s\S]*?\'\'\'|"(?:\\[\s\S]|[^"\\\n])*"|'(?:\\[\s\S]|[^'\\\n])*')|\bawait\s*\(''')
EXCLUDED = {
    "tests/runner-controls/parse_error.gd": "the runner's parse-error fixture must stay unparseable",
    "scripts/reference/signalfish_spectator_live.gd": "--verify-structure rejects the formatter's output for this file",
}


def artifact_name(system: str | None = None, machine: str | None = None) -> str:
    system, machine = system or platform.system(), machine or platform.machine()
    if system != "Linux" or machine not in TARGETS:
        raise SystemExit(f"gdscript-formatter: no pinned build for {system} {machine}; pinned: Linux {', '.join(sorted(TARGETS))}")
    return f"gdscript-formatter-{VERSION}-{TARGETS[machine]}.zip"


def binary(offline: bool = False) -> Path:
    """Fetch, verify and extract the pinned build once; later calls reuse the verified copy.

    With offline set, a build that was never downloaded raises FileNotFoundError instead of being fetched.
    """
    from reference.fetch import CACHE, fetch, load_manifest, prepare_zip

    name = artifact_name()
    directory = CACHE / "tools" / f"gdscript-formatter-{VERSION}"
    member = name.removesuffix(".zip")
    prepare_zip(fetch(load_manifest()["artifacts"][name], name, offline), directory, executable_members=(member,))
    path = directory / member
    path.chmod(0o755)
    return path


def git_paths(root: Path, *arguments: str, pathspec: str = "*.gd") -> list[str]:
    output = subprocess.check_output(["git", "-C", str(root), *arguments, "--", pathspec], timeout=60)
    return [name for name in output.decode("utf-8").split("\0") if name]


def selected(root: Path, staged: bool = False, requested: list[str] | None = None) -> list[str]:
    """Requested, staged, or all tracked and new GDScript files, minus the excluded ones.

    Staged names come from the index and may be absent from the working tree; the others must exist.
    """
    if staged:
        names = git_paths(root, "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMRT")
        # A staged .editorconfig change can reformat any file, so it checks every staged GDScript file.
        if git_paths(root, "diff", "--cached", "--name-only", "-z", pathspec=".editorconfig"):
            names = git_paths(root, "ls-files", "-z", "--cached")
    elif requested:
        names = [Path(os.path.relpath(Path(name).resolve(), root)).as_posix() for name in requested]
    else:
        names = git_paths(root, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    return sorted(name for name in set(names) if name not in EXCLUDED and (staged or (root / name).is_file()))


def format_command(tool: Path, files: list[str]) -> list[str]:
    return [str(tool), "--verify-structure", "--", *files]


def format_until_stable(tool: Path, files: list[str], cwd: Path) -> int:
    """Repeat formatting until --check accepts every file, so one run leaves nothing for the check to flag."""
    for _ in range(FORMAT_PASSES):
        status = subprocess.run(format_command(tool, files), cwd=cwd, check=False).returncode
        if status or not subprocess.run(check_commands(tool, files)[0], cwd=cwd, capture_output=True, check=False).returncode:
            return status
    print(f"gdscript: formatting did not settle after {FORMAT_PASSES} passes; `--check` still flags a file", file=sys.stderr)
    return 1


def check_commands(tool: Path, files: list[str]) -> list[list[str]]:
    return [[str(tool), "--check", "--", *files], [str(tool), "lint", "--disable", ",".join(DISABLED_RULES), "--", *files]]


def awaited_groups(text: str) -> list[int]:
    """Lines where `await` takes a parenthesized group, outside strings and comments."""
    return [text.count("\n", 0, match.start()) + 1 for match in AWAITED_GROUP.finditer(text) if match.group().startswith("await")]


def failed_checks(tool: Path | None, files: list[str], cwd: Path) -> int:
    """Run the formatter's checks when a build is available, and always the `await (` scan, which needs none."""
    failed = sum(1 for command in check_commands(tool, files) if subprocess.run(command, cwd=cwd, check=False).returncode) if tool else 0
    if failed:
        print("gdscript: run `make format-gd` for formatting; fix lint findings or add `# gdlint-ignore <rule>` to the line", file=sys.stderr)
    grouped = [f"{name}:{line}" for name in files for line in awaited_groups((cwd / name).read_text(encoding="utf-8"))]
    for place in grouped:
        print(f"gdscript: {place}: `await (` awaits the whole group; assign the awaited value to a local first", file=sys.stderr)
    return failed + (1 if grouped else 0)


def failed_staged_checks(tool: Path | None, root: Path, files: list[str]) -> int:
    """Check the staged content, not the working tree, by writing the index's copies to a snapshot."""
    with tempfile.TemporaryDirectory(prefix="gdscript-staged-") as snapshot:
        names = [*files, *git_paths(root, "ls-files", "-z", "--cached", pathspec=".editorconfig")]
        subprocess.run(["git", "-C", str(root), "checkout-index", "-z", "--stdin", f"--prefix={snapshot}/"],
                       input="\0".join(names).encode("utf-8"), check=True, timeout=60)
        return failed_checks(tool, files, Path(snapshot))


def stale_exclusions(tool: Path, root: Path) -> list[str]:
    """Excluded files that are gone or that the formatter now handles; each should leave EXCLUDED."""
    stale = []
    for name in sorted(EXCLUDED):
        probe = [str(tool), "--stdout", "--verify-structure", "--", name]
        if not (root / name).is_file() or not subprocess.run(probe, cwd=root, capture_output=True, check=False).returncode:
            stale.append(name)
    return stale


def install(tool: Path, directory: Path) -> Path:
    """Point directory/gdscript-formatter at the pinned build, replacing any earlier link atomically."""
    directory.mkdir(parents=True, exist_ok=True)
    link = directory / "gdscript-formatter"
    temporary = directory / f".gdscript-formatter-{os.getpid()}"
    temporary.unlink(missing_ok=True)
    temporary.symlink_to(tool)
    os.replace(temporary, link)
    return link


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--version", action="version", version=VERSION)
    commands = parser.add_subparsers(dest="command", required=True)
    rewrite = commands.add_parser("format", help="rewrite files in place; refuse rewrites that change code structure")
    rewrite.add_argument("files", nargs="*", help="limit to these files; default: every tracked or new GDScript file")
    check = commands.add_parser("check", help="fail if a file needs formatting or has lint findings")
    check.add_argument("files", nargs="*", help="limit to these files; default: every tracked or new GDScript file")
    check.add_argument("--staged", action="store_true", help="check the staged content of staged files")
    check.add_argument("--if-cached", action="store_true",
                       help="when the pinned build was never downloaded, skip its checks with a warning instead of fetching it")
    commands.add_parser("install", help="link the pinned build into a directory").add_argument("--link", type=Path, required=True)
    arguments = parser.parse_args(argv)
    staged = getattr(arguments, "staged", False)
    if staged and arguments.files:
        parser.error("--staged takes no file arguments")
    missing = [name for name in arguments.files if not Path(name).is_file()] if hasattr(arguments, "files") else []
    if missing:
        parser.error(f"no such file: {', '.join(missing)}")

    if arguments.command == "install":
        tool = binary()
        print(f"gdscript-formatter {VERSION}: {install(tool, arguments.link)} -> {tool}")
        return 0
    files = selected(ROOT, staged, arguments.files)
    whole_tree = not (staged or arguments.files)
    # A commit without GDScript never needs the formatter, so it never fetches it.
    if not files and not whole_tree:
        return 0
    if getattr(arguments, "if_cached", False):
        try:
            tool = binary(offline=True)
        except FileNotFoundError:
            # A commit must not need the network; `make lint-gd` fetches the build, and the Gate always runs it.
            print("gdscript: the pinned formatter is not downloaded, so formatting and lint were not checked; "
                  "`make lint-gd` downloads it", file=sys.stderr)
            tool = None
    else:
        tool = binary()
    if arguments.command == "format":
        return format_until_stable(tool, files, ROOT) if files else 0
    failed = (failed_staged_checks(tool, ROOT, files) if staged else failed_checks(tool, files, ROOT)) if files else 0
    stale = stale_exclusions(tool, ROOT) if whole_tree and tool else []
    for name in stale:
        print(f"gdscript: remove {name} from EXCLUDED; it was excluded because {EXCLUDED[name]}", file=sys.stderr)
    return 1 if failed or stale else 0


if __name__ == "__main__":
    sys.exit(main())
