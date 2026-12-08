"""Value: protects=CLI health and MCP discovery; fails_when=broken commands pass;
why_new=version/key smoke checks miss failures; seam=production shell helpers.
"""

from pathlib import Path
import os
import json
import re
import subprocess
import sys
import tempfile
import unittest


HELPERS = Path(__file__).resolve().parents[2] / ".devcontainer/verify-tools.sh"
ROOT = HELPERS.parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
from git_test_environment import fixture_environment


class ToolProbeTests(unittest.TestCase):
    def test_hooks_paths_resolve_to_repository_hooks(self):
        # Value: protects=equivalent hook paths and missing hooks; fails_when=raw strings decide; why_new=no hook validation coverage; seam=actual wiring block.
        script = (ROOT / ".devcontainer/verify.sh").read_text(encoding="utf-8")
        wiring = script.split('section "Wiring"\n', 1)[1].split('\nfor cfg in ', 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            env = fixture_environment()
            repository = Path(directory) / "repository with spaces"
            repository.mkdir()
            subprocess.run(["git", "init", "-q", str(repository)], check=True, env=env, timeout=30)
            hooks = repository / ".githooks"
            hooks.mkdir()
            (repository / "other-hooks").mkdir()
            (repository / "hooks-link").symlink_to(hooks, target_is_directory=True)
            external = Path(directory) / "external"
            (external / "nested").mkdir(parents=True)
            (external / ".githooks").mkdir()
            (repository / "external-link").symlink_to(external / "nested", target_is_directory=True)
            (repository / "other-hooks/nested").mkdir()
            (repository / "internal-link").symlink_to(repository / "other-hooks/nested", target_is_directory=True)
            cases = [
                (".githooks", True),
                (".githooks/", True),
                (str(hooks), True),
                ("./other-hooks/../.githooks", True),
                ("hooks-link", True),
                ("external-link/../.githooks", False),
                ("internal-link/../../.githooks", True),
                (None, False),
                ("", False),
                ("other-hooks", False),
                ("missing-hooks", False),
            ]
            for configured, valid in cases:
                with self.subTest(configured=configured):
                    subprocess.run(["git", "-C", str(repository), "config", "--local", "--unset-all", "core.hooksPath"], check=False, env=env, timeout=30)
                    if configured is not None:
                        subprocess.run(["git", "-C", str(repository), "config", "--local", "core.hooksPath", configured], check=True, env=env, timeout=30)
                    result = subprocess.run(
                        ["bash", "-c", 'set -euo pipefail; ROOT="$1"; source "$2"; '
                         'ok() { echo PASS; }; bad() { echo FAIL; }; ' + wiring,
                         "probe", str(repository), str(HELPERS)],
                        cwd=directory, env=env, capture_output=True, text=True, check=True,
                        timeout=30,
                    )
                    self.assertEqual(result.stdout.strip(), "PASS" if valid else "FAIL")

    def probe(self, body, call):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / "probe-tool"
            executable.write_text("#!/bin/sh\n" + body + "\n", encoding="utf-8")
            executable.chmod(0o755)
            env = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"])
            result = subprocess.run(
                ["bash", "-c", '''
set -euo pipefail
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; }
source "$1"
eval "$2"
''', "probe", str(HELPERS), call],
                env=env, capture_output=True, text=True, check=True,
                timeout=30,
            )
            return result.stdout

    def test_command_probe_checks_exit_status(self):
        cases = [
            ("echo 2.0.26", "PASS"),
            ("exit 42", "FAIL"),
            ("echo 2.0.26; exit 42", "FAIL"),
        ]
        for body, expected in cases:
            with self.subTest(body=body):
                self.assertIn(expected + ":", self.probe(body, "check_cmd probe-tool --version"))

    def test_major_probe_checks_exit_status_and_version(self):
        cases = [
            ("echo 'opencode v2.0.26'", "PASS"),
            ("echo 3.0.0", "PASS"),
            ("echo 1.99.0", "FAIL"),
            ("echo 'build 2000 unknown'", "FAIL"),
            ("exit 42", "FAIL"),
            ("echo 2.0.26; exit 42", "FAIL"),
        ]
        for body, expected in cases:
            with self.subTest(body=body):
                self.assertIn(expected + ":", self.probe(body, "check_major probe-tool 2"))

    def test_missing_command_fails(self):
        for call in ("check_cmd missing-fortress-tool --version", "check_major missing-fortress-tool 2"):
            with self.subTest(call=call):
                self.assertIn("FAIL:", self.probe("exit 0", call))

    def test_codex_requires_the_launched_executable_to_be_packaged(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            package = base / "packages/@openai/codex"
            (package / "bin").mkdir(parents=True)
            (package / "package.json").write_text("{}\n")
            launcher = package / "bin/codex.js"
            launcher.write_text("#!/bin/sh\nexit 0\n")
            launcher.chmod(0o755)
            bin_dir = base / "bin"
            bin_dir.mkdir()
            npm = bin_dir / "npm"
            npm.write_text(f"#!/bin/sh\nprintf '%s\\n' '{base / 'packages'}'\n")
            npm.chmod(0o755)
            codex = bin_dir / "codex"
            env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ["PATH"])
            for packaged in (True, False):
                with self.subTest(packaged=packaged):
                    if packaged:
                        codex.symlink_to(launcher)
                    else:
                        codex.unlink()
                        codex.write_text("#!/bin/sh\nexit 0\n")
                        codex.chmod(0o755)
                    result = subprocess.run(
                        ["bash", "-c", 'ok() { echo PASS; }; bad() { echo FAIL; }; source "$1"; check_codex_package',
                         "probe", str(HELPERS)], env=env, capture_output=True, text=True, check=True,
                        timeout=30,
                    )
                    self.assertEqual(result.stdout.strip(), "PASS" if packaged else "FAIL")

    def test_runtime_discovery_initializes_and_checks_all_names_without_logging_secrets(self):
        def catalog(entries):
            return json.dumps({"data": [
                {"name": name, "status": {"status": status}}
                for name, status in entries
            ]})

        all_names = [("godot", "connected"), ("context7", "failed"), ("github", "pending")]
        cases = [
            (catalog(all_names), "PASS", 0, 0),
            (catalog([]), "FAIL", 0, 0),
            (catalog(all_names[:2]), "FAIL", 0, 0),
            (catalog(all_names), "FAIL", 42, 0),
            (catalog(all_names), "FAIL", 0, 42),
            ('{"error":"godot context7 github PRIVATE-SECRET"}', "FAIL", 0, 0),
            ('{"data":[{"name":null}]}', "FAIL", 0, 0),
        ]
        for status in ("needs_auth", "expired", "disabled", "future_status"):
            cases.append((catalog([(name, status) for name, _ in all_names]), "PASS", 0, 0))
        for output, expected, exit_code, init_exit in cases:
            with self.subTest(output=output, exit_code=exit_code, init_exit=init_exit), tempfile.TemporaryDirectory() as directory:
                base = Path(directory)
                executable = base / "opencode"
                executable.write_text(
                    '#!/bin/sh\n'
                    'if [ "$1 $2" = "debug config" ]; then\n'
                    f'  touch initialized; echo PRIVATE-SECRET; exit {init_exit}\n'
                    'fi\n'
                    '[ -f initialized ] || exit 43\n'
                    '[ \"$1 $2 $3\" = \"api mcp.list --param\" ] || exit 44\n'
                    '[ \"$4\" = \"location[directory]=$PWD\" ] || exit 45\n'
                    f"cat <<'OUTPUT'\n{output}\nOUTPUT\nexit {exit_code}\n"
                )
                executable.chmod(0o755)
                env = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"])
                result = subprocess.run(
                    ["bash", "-c", 'ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; }; source "$1"; check_opencode_runtime "$2" 1',
                     "probe", str(HELPERS), directory],
                    env=env, capture_output=True, text=True, check=True,
                    timeout=30,
                )
                self.assertIn(expected + ":", result.stdout)
                if expected == "PASS":
                    self.assertNotIn("FAIL:", result.stdout)
                self.assertNotIn("PRIVATE-SECRET", result.stdout + result.stderr)

    def test_runtime_discovery_waits_for_asynchronous_catalog(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            executable = base / "opencode"
            catalog = json.dumps({"data": [
                {"name": "godot", "status": {"status": "pending"}},
                {"name": "context7", "status": {"status": "needs_auth"}},
                {"name": "github", "status": {"status": "failed", "error": "PRIVATE-SECRET"}},
            ]})
            executable.write_text(
                '#!/bin/sh\n'
                'if [ "$1 $2" = "debug config" ]; then\n'
                '  touch initialized; echo PRIVATE-SECRET; exit 0\n'
                'fi\n'
                '[ -f initialized ] || exit 43\n'
                '[ "$1 $2 $3" = "api mcp.list --param" ] || exit 44\n'
                '[ "$4" = "location[directory]=$PWD" ] || exit 45\n'
                'if [ ! -f listed ]; then\n'
                "  touch listed; echo '{\"data\":[]}'; exit 0\n"
                'fi\n'
                f"cat <<'OUTPUT'\n{catalog}\nOUTPUT\n"
            )
            executable.chmod(0o755)
            env = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"])
            result = subprocess.run(
                ["bash", "-c", 'ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; }; source "$1"; check_opencode_runtime "$2" 5',
                 "probe", str(HELPERS), directory],
                env=env, capture_output=True, text=True, check=True, timeout=10,
            )
            self.assertEqual(result.stdout.count("PASS:"), 3)
            self.assertNotIn("FAIL:", result.stdout)
            self.assertNotIn("PRIVATE-SECRET", result.stdout + result.stderr)

    def test_real_mcp_predicates_reject_bad_commands_and_disabled_servers(self):
        config = json.loads((ROOT / "opencode.json").read_text())
        variants = [(config, True)]
        for command in (["does-not-exist", "godot-mcp"], "godot-mcp", []):
            variant = json.loads(json.dumps(config))
            variant["mcp"]["servers"]["godot"]["command"] = command
            variants.append((variant, False))
        for disabled in (True, None, "false"):
            variant = json.loads(json.dumps(config))
            variant["mcp"]["servers"]["godot"]["disabled"] = disabled
            variants.append((variant, False))
        for path in (ROOT / ".devcontainer/verify.sh", ROOT / ".github/workflows/devcontainer.yml"):
            # Exercise the actual production predicates; do not duplicate jq logic.
            predicates = re.findall(r"jq -e '\n(.*?)\n\s*'", path.read_text(), re.S)
            predicate = next(item for item in predicates if ".mcp.servers" in item)
            for variant, valid in variants:
                with self.subTest(path=path, valid=valid, godot=variant["mcp"]["servers"]["godot"]):
                    result = subprocess.run(
                        ["jq", "-e", predicate], input=json.dumps(variant), capture_output=True, text=True,
                        timeout=30,
                    )
                    self.assertEqual(result.returncode == 0, valid)


# The pinned @playwright/test 1.64.1 nativeDeps union for ubuntu24.04
# (chromium + firefox lists) plus xvfb and xdotool for the Firefox witnesses.
BROWSER_LAYER_PACKAGES = [
    "xvfb", "xdotool",
    "libasound2t64", "libatk-bridge2.0-0t64", "libatk1.0-0t64", "libatspi2.0-0t64",
    "libavcodec60", "libcairo-gobject2", "libcairo2", "libcups2t64", "libdbus-1-3",
    "libdrm2", "libfontconfig1", "libfreetype6", "libgbm1", "libgdk-pixbuf-2.0-0",
    "libglib2.0-0t64", "libgtk-3-0t64", "libnspr4", "libnss3", "libpango-1.0-0",
    "libpangocairo-1.0-0", "libx11-6", "libx11-xcb1", "libxcb-shm0", "libxcb1",
    "libxcomposite1", "libxcursor1", "libxdamage1", "libxext6", "libxfixes3",
    "libxi6", "libxkbcommon0", "libxrandr2", "libxrender1",
]


def browser_layer_packages():
    """The package names inside the Dockerfile's browser runtime layer."""
    text = (ROOT / ".devcontainer/Dockerfile").read_text(encoding="utf-8")
    block = text.split("# Browser witnessing runtime libraries", 1)[1]
    block = block.split("RUN apt-get update", 1)[1].split("--no-install-recommends", 1)[1]
    block = block.split("&& rm -rf /var/lib/apt/lists/*", 1)[0]
    return [line.strip().rstrip("\\").strip() for line in block.splitlines()
            if line.strip().rstrip("\\").strip()]


class BrowserCapabilityTests(unittest.TestCase):
    """The devcontainer's real-browser capability (#385): acquisition and the
    verify contract must fail closed — a missing browser is a failed
    verification, never a silent skip, on both architectures."""

    def test_dockerfile_installs_the_exact_pinned_library_set(self):
        self.assertEqual(browser_layer_packages(), BROWSER_LAYER_PACKAGES)

    def test_dockerfile_keeps_one_apt_update_per_layer_and_bakes_no_browser_builds(self):
        text = (ROOT / ".devcontainer/Dockerfile").read_text(encoding="utf-8")
        self.assertEqual(text.count("apt-get update"), 2, "one apt layer per acquisition group")
        self.assertNotIn("cdn.playwright.dev", text, "browser builds are post-create acquisitions, not image layers")

    def test_verify_browser_section_runs_before_the_quick_gate(self):
        script = (ROOT / ".devcontainer/verify.sh").read_text(encoding="utf-8")
        section_at = script.index('section "Browser witnessing capability"')
        quick_at = script.index('if [ "$QUICK" = "1" ]')
        self.assertLess(section_at, quick_at, "the browser section must run in --quick too")
        self.assertIn("xvfb-run -a node", script)
        self.assertIn('browser-witness.cjs" chromium', script)
        self.assertIn("docs/reference/pins.json", script)
        self.assertIn("acquire-browsers.sh", script)
        # Success labels print only the identity line, never captured stderr.
        self.assertIn(r"${launch##*$'\n'}", script)
        # The digest check names artifacts through the module's builders, so a
        # pin-name change cannot fork the two spellings.
        self.assertIn("from devcontainer_browsers import chromium_zip_name, firefox_zip_name", script)

    def test_verify_refuses_to_skip_when_the_acquisition_record_is_missing(self):
        script = (ROOT / ".devcontainer/verify.sh").read_text(encoding="utf-8")
        section = script.split('section "Browser witnessing capability"', 1)[1].split('\nsection ', 1)[0]
        self.assertIn("bad \"browser acquisition record missing", section)
        for variable in ("FORTRESS_CHROMIUM_EXECUTABLE", "FORTRESS_FIREFOX_EXECUTABLE", "FORTRESS_PLAYWRIGHT_PACKAGE"):
            self.assertIn(variable, section)
        # Executables are checked for presence AND the executable bit, so a
        # non-executable install cannot pass the file check unnoticed.
        self.assertIn('[ -f "$executable" ] && [ -x "$executable" ]', section)

    def test_post_create_acquires_browsers_before_verifying(self):
        script = (ROOT / ".devcontainer/post-create.sh").read_text(encoding="utf-8")
        acquire_at = script.index("acquire-browsers.sh")
        verify_at = script.index("verify.sh")
        self.assertLess(acquire_at, verify_at)

    def test_post_create_stamps_every_step_with_utc_time(self):
        # Value: the devcontainer CLI buffers lifecycle-script output, so a hung
        # post-create step's log can hold only its already-printed lines (#249).
        # Each step must stamp its UTC start, so the last surviving line
        # localizes a silent hang to one step without per-step wrappers.
        script = (ROOT / ".devcontainer/post-create.sh").read_text(encoding="utf-8")
        self.assertIn("""step() {
    echo "[post-create $(date -u '+%Y-%m-%dT%H:%M:%SZ')] $*"
}""", script, "one stamping helper owns the step format")
        lines = script.splitlines()
        steps = [(index, line) for index, line in enumerate(lines) if line.startswith('step "')]
        # Each stamped step is followed by the command it runs, in order, and no
        # other echo exists, so the stamped prefix can only come from the helper.
        commands = ["npm-global-perms.sh", "make -C", "gdscript_format.py", "acquire-browsers.sh", "verify.sh"]
        self.assertEqual(len(steps), len(commands), "every post-create step must be stamped")
        for (index, line), command in zip(steps, commands):
            with self.subTest(step=line):
                self.assertIn(command, lines[index + 1])
        self.assertEqual(script.count('echo "'), 1, "no step may echo without the stamping helper")

    def test_acquire_script_installs_the_pinned_package_exactly_like_ci(self):
        script = (ROOT / ".devcontainer/acquire-browsers.sh").read_text(encoding="utf-8")
        # The python module owns the npm install (single ownership point, with
        # its timeout and named errors); the shell wrapper only maps the arch
        # and invokes it, so there is no second npm ci to drift from CI.
        self.assertNotIn("npm ci", script)
        self.assertIn("devcontainer_browsers.py", script)
        self.assertIn("x86_64) ARCH=x86_64", script)
        self.assertIn("aarch64|arm64) ARCH=arm64", script)
        self.assertIn('echo "unsupported architecture for the pinned browsers', script)

    def test_witness_refuses_missing_configuration_with_named_errors(self):
        witness = ROOT / ".devcontainer/browser-witness.cjs"
        base = dict(os.environ)
        for variable in ("FORTRESS_PLAYWRIGHT_PACKAGE", "FORTRESS_CHROMIUM_EXECUTABLE", "FORTRESS_FIREFOX_EXECUTABLE"):
            base.pop(variable, None)
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory) / "package"
            package.mkdir()
            (package / "package.json").write_text('{"name":"stub","main":"stub.js"}')
            (package / "stub.js").write_text("module.exports = {};")
            cases = [
                # (env overrides, argv, expected exit, expected diagnostic fragment)
                ({}, ["chromium"], 2, "FORTRESS_PLAYWRIGHT_PACKAGE is not recorded"),
                ({"FORTRESS_PLAYWRIGHT_PACKAGE": str(package)}, ["webkit"], 2, "unknown witness browser"),
                ({"FORTRESS_PLAYWRIGHT_PACKAGE": str(package)}, [], 2, "unknown witness browser"),
                ({"FORTRESS_PLAYWRIGHT_PACKAGE": str(package)}, ["chromium"], 2, "chromium executable is not recorded"),
                ({"FORTRESS_PLAYWRIGHT_PACKAGE": str(package)}, ["firefox"], 2, "firefox executable is not recorded"),
            ]
            for env_overrides, argv, expected_exit, expected_diagnostic in cases:
                with self.subTest(argv=argv):
                    result = subprocess.run(
                        ["node", str(witness), *argv],
                        env={**base, **env_overrides}, capture_output=True, text=True, timeout=30)
                    self.assertEqual(result.returncode, expected_exit)
                    self.assertIn(expected_diagnostic, result.stderr)
                    self.assertNotIn("ERR_INVALID_ARG_TYPE", result.stderr)

    def test_witness_unknown_kind_is_rejected_before_any_launch(self):
        # The guard must run before require(): a package that would throw on
        # import cannot mask an argument error with a crash dump.
        witness = (ROOT / ".devcontainer/browser-witness.cjs").read_text(encoding="utf-8")
        self.assertLess(witness.index("unknown witness browser"), witness.index("require(playwrightPackage)"))


if __name__ == "__main__":
    unittest.main()
