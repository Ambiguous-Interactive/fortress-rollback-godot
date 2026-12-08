#!/usr/bin/env bash
# Acceptance harness for the fortress-rollback-godot devcontainer.
#
# Defines the red/green contract for the environment: every requirement the
# devcontainer promises is checked here, so implementation tasks close green
# against data instead of opinion.
#
# Usage:
#   .devcontainer/verify.sh           # full check (used by post-create and CI)
#   .devcontainer/verify.sh --quick   # skip slow checks (godot import, harness
#                                     # tests, MCP discovery/handshake)
#
# Environment overrides:
#   GODOT_VERSION        expected Godot version, e.g. "4.7.2-stable"
#   VERIFY_SKIP_HEAVY=1  same as --quick
set -euo pipefail

GODOT_EXPECTED="${GODOT_VERSION:-4.7.2-stable}"
QUICK=0
for arg in "$@"; do
  case "$arg" in
    --quick) QUICK=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done
[ "${VERIFY_SKIP_HEAVY:-0}" = "1" ] && QUICK=1

# Script lives in <repo>/.devcontainer/, so the repo root is its parent.
# This works both inside the container and on the host, with or without git.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(dirname "$SCRIPT_DIR")"

# The gdscript-formatter link lands in ~/.local/bin, which plain
# `docker exec` sessions (devcontainer exec, CI) do not source from .bashrc.
: "${HOME:?HOME not set — cannot locate ~/.local/bin}"
export PATH="$HOME/.local/bin:$PATH"

pass=0
fail=0
ok() { printf '  \033[32mPASS\033[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=$((fail + 1)); }
section() { printf '\n== %s ==\n' "$1"; }

# shellcheck source=.devcontainer/verify-tools.sh
source "$SCRIPT_DIR/verify-tools.sh"

section "Environment"
if [ -f /.dockerenv ] || grep -qE '(docker|containerd)' /proc/1/cgroup 2>/dev/null; then
  ok "running inside a container"
else
  bad "not running inside a container (host: $(uname -s)) — build with: npx @devcontainers/cli up"
fi

section "Engine"
if command -v godot >/dev/null 2>&1; then
  # `|| true` keeps a crashing engine binary from aborting the whole harness
  # under pipefail; the version check below still fails the run.
  version="$(godot --version 2>/dev/null | head -n 1 || true)"
  expected="${GODOT_EXPECTED//-/.}"
  if [ "${version#"${expected}"}" != "$version" ]; then
    ok "godot ${version} (expected ${expected})"
  else
    bad "godot version mismatch: got '${version}', expected prefix '${expected}'"
  fi
else
  bad "godot not found"
fi

section "Agentic CLIs"
check_cmd claude --version
# OpenCode v2 renamed its MCP config schema (mcp.servers); assert the major
# line so an image built from the v1 tarball cannot pass silently.
check_major opencode 2
check_cmd codex --version
check_codex_package
check_cmd gh --version
check_cmd node --version
check_cmd uv --version

section "npm global packages (user-updatable)"
check_npm_global_writable

section "Modern CLI tools"
check_cmd rg --version
check_cmd fd --version
check_cmd bat --version
check_cmd fzf --version
check_cmd jq --version

section "Browser witnessing capability"
# The pinned real-browser capability acquired at post-create (#385). Skips are
# impossible here by design: in this container a missing browser is a failed
# verification, not a silent skip, on both architectures.
browser_env="$ROOT/.cache/reference/browser-env.sh"
if [ -f "$browser_env" ]; then
  # shellcheck source=/dev/null
  . "$browser_env"
  ok "acquisition record found (${browser_env#"$ROOT"/})"
else
  bad "browser acquisition record missing (${browser_env#"$ROOT"/}) — run .devcontainer/acquire-browsers.sh"
fi
: "${FORTRESS_CHROMIUM_EXECUTABLE:=}"
: "${FORTRESS_FIREFOX_EXECUTABLE:=}"
: "${FORTRESS_PLAYWRIGHT_PACKAGE:=}"
for recorded in FORTRESS_CHROMIUM_EXECUTABLE FORTRESS_FIREFOX_EXECUTABLE FORTRESS_PLAYWRIGHT_PACKAGE; do
  if [ -n "${!recorded:-}" ]; then
    ok "${recorded} recorded"
  else
    bad "${recorded} not recorded by the acquisition"
  fi
done

case "$(uname -m)" in
  x86_64) witness_arch=x86_64 ;;
  aarch64|arm64) witness_arch=arm64 ;;
  *) witness_arch="" ;;
esac
if [ -n "$witness_arch" ]; then
  if digest_report="$(PYTHONPATH="$ROOT/scripts/reference" python3 - "$witness_arch" <<'PY' 2>&1
import sys

from devcontainer_browsers import chromium_zip_name, firefox_zip_name
from fetch import CACHE, digest, load_manifest

data = load_manifest()
browser = data['browser']
problems = []
for name in (chromium_zip_name(data, sys.argv[1]), firefox_zip_name(data, sys.argv[1])):
    pin = data['artifacts'][name]
    path = CACHE / 'downloads' / name
    if not path.is_file():
        problems.append(f'missing download: {path}')
    else:
        actual = digest(path, pin['algorithm'])
        if actual != pin['digest']:
            problems.append(f'digest mismatch: {path}: expected {pin["digest"]}, got {actual}')
for relative in ('@playwright/test', 'playwright', 'playwright-core'):
    if not (CACHE / 'browser/node_modules' / relative).is_dir():
        problems.append(f'missing package: node_modules/{relative}')
registry = CACHE / 'browser/node_modules/playwright-core/browsers.json'
if registry.is_file():
    actual = digest(registry)
    if actual != browser['browser_registry_sha256']:
        problems.append(f'browser registry digest mismatch: expected {browser["browser_registry_sha256"]}, got {actual}')
else:
    problems.append(f'missing Playwright browser registry: {registry}')
if problems:
    print('\n'.join(problems))
    raise SystemExit(1)
PY
)"; then
    ok "pinned downloads, package closure and registry match docs/reference/pins.json (${witness_arch})"
  else
    bad "pinned browser artifacts disagree with docs/reference/pins.json"
    printf '%s\n' "$digest_report"
  fi
  for executable in "$FORTRESS_CHROMIUM_EXECUTABLE" "$FORTRESS_FIREFOX_EXECUTABLE"; do
    if [ -n "$executable" ] && [ -f "$executable" ] && [ -x "$executable" ]; then
      ok "browser executable present and executable (${executable#"$ROOT"/})"
    else
      bad "browser executable missing or not executable (${executable:-<unrecorded>})"
    fi
  done
  if launch="$(timeout 60 node "$SCRIPT_DIR/browser-witness.cjs" chromium 2>&1)"; then
    ok "headless Chromium launch witness: ${launch##*$'\n'}"
  else
    bad "headless Chromium launch witness failed"
    printf '%s\n' "$launch" | tail -n 25
  fi
  if launch="$(timeout 120 xvfb-run -a node "$SCRIPT_DIR/browser-witness.cjs" firefox 2>&1)"; then
    ok "xvfb-run Firefox launch witness: ${launch##*$'\n'}"
  else
    bad "xvfb-run Firefox launch witness failed"
    printf '%s\n' "$launch" | tail -n 25
  fi
else
  bad "unsupported architecture for the pinned browsers: $(uname -m)"
fi

section "GDScript formatter (pinned in docs/reference/pins.json)"
pinned_formatter="$(python3 "$ROOT/scripts/gdscript_format.py" --version)"
if formatter="$(gdscript-formatter --version 2>/dev/null)" && [ "$formatter" = "gdscript-formatter $pinned_formatter" ]; then
  ok "$formatter"
else
  bad "gdscript-formatter ${pinned_formatter} not on PATH (found: ${formatter:-none}); run: python3 scripts/gdscript_format.py install --link ~/.local/bin"
fi

section "Disk hygiene"
check_disk_budget "$ROOT"

section "Secrets (.env passthrough; all optional)"
for secret in GITHUB_TOKEN OPENROUTER_API_KEY ZAI_API_KEY OPENAI_API_KEY ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN; do
  check_secret "$secret"
done

section "Wiring"
hooks="$(git -C "$ROOT" config --path core.hooksPath || true)"
if [ -n "$hooks" ] &&
    hooks_path="$(cd "$ROOT" && cd -P -- "$hooks" 2>/dev/null && pwd -P)" &&
    expected_hooks_path="$(cd "$ROOT/.githooks" 2>/dev/null && pwd -P)" &&
    [ "$hooks_path" = "$expected_hooks_path" ]; then
  ok "git hooks installed (core.hooksPath=$hooks)"
else
  bad "git hooks not installed (core.hooksPath='${hooks:-<unset>}') — run: make hooks"
fi

for cfg in "$ROOT/.mcp.json" "$ROOT/opencode.json"; do
  if jq -e . "$cfg" >/dev/null 2>&1; then
    ok "$(basename "$cfg") is valid JSON"
  else
    bad "$(basename "$cfg") is missing or invalid JSON"
  fi
done

if jq -e '
        (.mcpServers | has("godot") and has("context7") and has("github"))
        and (.mcpServers.godot.command == "godot-mcp")
        and (.mcpServers.godot.env.GODOT_PATH == "/usr/local/bin/godot")
        and (.mcpServers.context7.url | test("^https://"))
        and (.mcpServers.github.url | test("^https://"))
    ' "$ROOT/.mcp.json" >/dev/null 2>&1; then
  ok ".mcp.json wires godot, context7, github servers"
else
  bad ".mcp.json: each of godot/context7/github must exist with a real command/URL"
fi

# Assert server *content*, not just key presence: an all-empty
# mcp.servers object passes a `has()` check while leaving the agent with no
# MCP tools at all. v2 also inverts the opt-out to `disabled`.
if jq -e '
        (.mcp.servers | has("godot") and has("context7") and has("github"))
        and ([.mcp.servers[] | (if has("disabled") then .disabled else false end)] | all(. == false))
        and (.mcp.servers.godot.type == "local")
        and (.mcp.servers.godot.command == ["godot-mcp"])
        and (.mcp.servers.godot.environment.GODOT_PATH == "/usr/local/bin/godot")
        and (.mcp.servers.context7.type == "remote")
        and (.mcp.servers.context7.url | test("^https://"))
        and (.mcp.servers.github.type == "remote")
        and (.mcp.servers.github.url | test("^https://"))
        and (.mcp.servers.github.oauth == false)
    ' "$ROOT/opencode.json" >/dev/null 2>&1; then
  ok "opencode.json wires godot, context7, github servers (v2 mcp.servers schema)"
else
  bad "opencode.json: godot/context7/github must exist under .mcp.servers with correct type/command/url and must not be disabled (OpenCode v2 moved servers out of .mcp)"
fi

if [ "$QUICK" = "1" ]; then
  printf '\n  (--quick: skipped godot import, harness tests, MCP discovery/handshake; browser witnessing always runs)\n'
else
  section "OpenCode runtime MCP discovery"
  check_opencode_runtime "$ROOT"

  section "MCP handshake (godot server over stdio)"
  handshake='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"verify","version":"1.0"}}}'
  # Exercises the image-installed `godot-mcp` binary directly (not npx), so
  # the pinned version in the image is what gets validated.
  # `|| true` neutralizes pipefail/SIGPIPE from `head`; the response content
  # alone decides pass/fail below.
  response="$(cd "$ROOT" && printf '%s\n' "$handshake" | \
    timeout 120 env GODOT_PATH="$(command -v godot)" godot-mcp 2>/dev/null | head -n 5 || true)"
  if printf '%s' "$response" | grep -q '"serverInfo"'; then
    ok "godot MCP server answered initialize"
  else
    bad "godot MCP server did not answer initialize (response: ${response:-<empty>})"
  fi

  section "Repository harness"
  # A rejected check must name its own failure: capture each command's output
  # and print it whole when the check rejects the environment, so no failure
  # name or earlier case is clipped away.
  harness_output="$(mktemp)"
  if make -C "$ROOT" lint-llm >"$harness_output" 2>&1; then
    ok "make lint-llm"
  else
    bad "make lint-llm"
    cat "$harness_output"
  fi
  if make -C "$ROOT" test-llm >"$harness_output" 2>&1; then
    ok "make test-llm"
  else
    bad "make test-llm"
    cat "$harness_output"
  fi
  rm -f "$harness_output"

  section "Godot headless import"
  if godot --headless --path "$ROOT" --import >/dev/null 2>&1; then
    ok "godot --headless --import"
  else
    bad "godot --headless --import"
  fi
fi

printf '\n== Summary: %d passed, %d failed ==\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
