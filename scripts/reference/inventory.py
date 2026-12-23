#!/usr/bin/env python3
"""Conservative source inventory; lexical discovery is never semantic coverage."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tomllib

REPO = Path(__file__).resolve().parents[2]
DEFAULT_LEDGER = REPO / "docs/reference/parity-ledger.json"
ISSUE_BASE = "https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/"
STATES = {"pending", "covered", "deferred", "not-applicable", "intentional-divergence"}
RUN_MARKER = "FORTRESS_TEST_RESULT "
RUST_TEST = r"(?:\w+::)*test\b(?=\s*[()\],])"
RUST_TEST_ATTRIBUTE = re.compile(rf"#\[\s*(?:{RUST_TEST}|cfg_attr\s*\([^\]\n]*?,\s*{RUST_TEST})")
FORMAL_MODEL_SUFFIXES = {".tla", ".smt2", ".lean"}
MARKERS = {
    "public_api_candidate": re.compile(r"^\s*pub(?:\([^)]*\))?\s+(?:async\s+|unsafe\s+|const\s+)*(?:fn|struct|enum|trait|type|const|static|use|mod)\b"),
    "test_attribute": re.compile(RUST_TEST_ATTRIBUTE.pattern + r"|#\[\s*kani::proof\b"),
    "property_or_fuzz_candidate": re.compile(r"\b(?:proptest!|quickcheck!|fuzz_target!|loom::model|kani::any)"),
    "configuration_candidate": re.compile(r"#\[cfg(?:_attr)?\b|\b(?:impl\s+Default|fn\s+default|DEFAULT_[A-Z_]+)\b"),
    "doc_fence": re.compile(r"^\s*(?:///|//!|\*)?\s*```"),
    "allocation_candidate": re.compile(r"(?i)\b(?:allocations?|allocation.free|zero.alloc|GlobalAlloc|assert_no_alloc)\b"),
    "formal_obligation_candidate": re.compile(r"^(?:INVARIANTS?\b|PROPERTIES?\b|SPECIFICATION\b)|\b(?:assert!|kani::assert|solver\.assert)"),
    "rust_function_candidate": re.compile(r"^\s*(?:pub(?:\([^)]*\))?\s+)?(?:async\s+|unsafe\s+|const\s+)*fn\s+\w+"),
}
TEXT_SUFFIXES = {".rs", ".md", ".toml", ".cfg", ".txt", ".ndjson"} | FORMAL_MODEL_SUFFIXES


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def owner(path: str) -> tuple[str, int, str]:
    """Conservative initial routing, to be refined during the semantic audit."""
    name = path.lower().replace("_", "").replace("-", "")
    rules = [
        (("hotjoin", "reactivation"), "X6", 50, "Reserved-slot/reactivation safety"),
        (("spectatorfailover", "doublefailurerelay"), "X5", 49, "Spectator host failover safety"),
        (("coordinatedpeerdrop",), "X4", 48, "Confirmed-history protection during coordinated drops"),
        (("spectator",), "X3", 47, "Spectator session lifecycle and confirmed input delivery"),
        (("replay",), "X1", 45, "Deterministic recording, replay and malformed replay rejection"),
        (("inputdelay",), "X2", 46, "Exact input-delay transition frame semantics"),
        (("prediction",), "C2", 26, "Prediction, confirmation and first incorrect frame"),
        (("inputqueue",), "C1", 25, "Bounded queue ordering, capacity and delayed inputs"),
        (("sync\u002flayer", "synclayer", "savedstate", "rollback", "gamestatecell"), "C3", 27, "Complete snapshot restore and ordered rollback resimulation"),
        (("synctest",), "C4", 28, "Sync-test determinism and checksum validation"),
        (("wire", "codec", "serialization", "compression", "rle", "messages"), "P1", 30, "Bounded binary codec, wire compatibility and malformed packet handling"),
        (("handshake",), "P2", 31, "Handshake state transitions, duplicate handling and timeout boundaries"),
        (("timesync", "frameadvantage", "checksumexchange", "peer_drop", "peerdrop", "freezeconvergence"), "P4", 33, "Pacing, checksums, disconnects and confirmed history"),
        (("allocation", "alloc", "benches/"), "R3", 24, "Bounded allocations and measured native/browser costs"),
        (("rng", "hash", "checksum", "frameinfo"), "R1", 22, "Deterministic numeric, checksum and portable representation semantics"),
        (("sessions/", "src/lib.rs", "src/error.rs", "src/prelude.rs"), "C5", 29, "Expert session API, configuration, requests, events and lifecycle errors"),
        (("network/protocol", "network/buffer", "network/socketreceive"), "P3", 32, "Bounded input exchange, acknowledgements and retransmission"),
        (("network", "simulation"), "P5", 34, "Multi-peer network correctness under deterministic faults"),
        (("wasm", "emscripten", "godot"), "S5", 39, "Exported-browser integration and compatibility"),
        (("telemetry", "metrics"), "A3", 42, "Bounded diagnostics and observability"),
        (("examples/",), "A2", 41, "Reproducible client integration and examples"),
        (("specs/", "verification", "loom", "proofvec"), "V5", 20, "Reusable formal/property invariants and counterexample preservation"),
        (("proptestregressions", "fuzz/"), "V4", 19, "Regression corpus preservation and deterministic scenario shrinking"),
    ]
    for tokens, task, issue, behavior in rules:
        if any(token in name for token in tokens):
            return task, issue, behavior
    if Path(path).suffix in FORMAL_MODEL_SUFFIXES:
        return "V5", 20, "Reusable formal/property invariants and counterexample preservation"
    return "B2", 13, "Unknown: semantic behavior and applicability require source audit"


def families(path: str, text: str) -> list[str]:
    result = []
    if path.startswith("src/") and path.endswith(".rs"):
        result.append("library-source")
    prefixes = {"tests/": "integration-test-or-support", "fuzz/": "fuzz",
                "proptest-regressions/": "regression-corpus", "loom-tests/": "loom",
                "specs/": "formal-model-or-trace", "benches/": "benchmark", "examples/": "example"}
    result.extend(value for prefix, value in prefixes.items() if path.startswith(prefix))
    if path.startswith(("docs/specs/", "scripts/verification/")):
        result.append("formal-model-support")
    if Path(path).suffix in FORMAL_MODEL_SUFFIXES:
        result.append("formal-model-or-trace")
    if RUST_TEST_ATTRIBUTE.search(text):
        result.append("rust-tests")
    if path.endswith("Cargo.toml"):
        result.append("feature-and-build-configuration")
    for token, label in [("kani::", "kani"), ("proptest", "property"),
                         ("z3::", "smt"), ("```", "documentation-code-candidate"),
                         ("golden", "wire-golden-or-reference-fixture")]:
        if token in text or token in path:
            result.append(label)
    if MARKERS["allocation_candidate"].search(text):
        result.append("allocation-contract-candidate")
    return sorted(set(result))


def source_contents(root: Path):
    # No filename allowlist: newly introduced source languages and hidden assets
    # remain visible as drift, even before a classifier knows their semantics.
    for file in sorted(root.rglob("*")):
        if file.is_symlink():
            raise ValueError(f"Symlink not supported in source inventory: {file}")
        if file.is_file():
            yield file.relative_to(root).as_posix(), file.read_bytes()


def scan(root: Path, pin: dict) -> dict:
    if not root.is_dir():
        raise ValueError(f"Missing extracted pinned source: {root}")
    return scan_contents(source_contents(root), pin)


def scan_contents(entries, pin: dict) -> dict:
    """Classify an ordered stream of source-relative paths and file bytes."""
    files, records, features = {}, [], {}
    for path, data in entries:
        file = PurePosixPath(path)
        files[path] = digest(data)
        text = data.decode("utf-8") if file.suffix in TEXT_SUFFIXES else ""
        labels = families(path, text)
        if not labels:
            continue
        markers = []
        for line_number, line in enumerate(text.splitlines(), 1):
            for kind, pattern in MARKERS.items():
                if kind == "formal_obligation_candidate" and file.suffix not in {".tla", ".cfg", ".smt2"}:
                    continue
                if kind == "rust_function_candidate" and file.suffix != ".rs":
                    continue
                if pattern.search(line):
                    excerpt = line.strip()
                    markers.append([kind, line_number, excerpt])
        task, issue, behavior = owner(path)
        records.append({"id": f"fortress:{path}", "path": path,
                        "source_sha256": files[path], "source_revision": pin["revision"],
                        "families": labels, "markers": markers,
                        "protected_behavior": behavior,
                        "ownership": {"task": task, "issue": ISSUE_BASE + str(issue),
                                      "milestone_epic": ISSUE_BASE + str({"B": 3, "V": 4, "R": 5, "C": 6, "P": 7, "S": 8, "A": 9, "X": 10}[task[0]]),
                                      "review": "provisional-source-family-routing"}})
        if file.name == "Cargo.toml":
            features[path] = tomllib.loads(text).get("features", {})
    return {"source": {"repository": pin["repository"], "revision": pin["revision"],
                       "archive": pin["archive"]}, "files": files,
            "cargo_features": features, "records": records}


def decision() -> dict:
    return {"status": "pending", "applicability": "unknown",
            "rationale": "Source-family discovery only; semantic contracts and runtime-specific obligations remain unaudited.",
            "port_test_ids": [], "review": None}


def new_ledger(inventory: dict) -> dict:
    return {"schema_version": 1, "discovery": "lexical-source-family; not Rust AST or semantic coverage",
            "semantic_audit_complete": False, "inventory": inventory,
            "decisions": {record["id"]: decision() for record in inventory["records"]}}


IDENTITY_PATTERN = re.compile(r"^(?:res://(?P<suite>\S+?)(?:::(?P<case>\S+))?|(?P<script>\S+\.py)(?:::(?P<qualname>\S+))?)$")
PYTHON_UNITTEST_FILE = re.compile(r"^scripts/(?:oracle|reference|tests)/test_[a-zA-Z0-9_]+\.py$")


def identity_error(identity) -> str | None:
    """Check test identity syntax and its repository file.

    A Godot mapping uses ``res://tests/...gd`` with an optional ``::case``.
    A Python mapping names a repository script. Case registration and execution
    evidence are checked separately.
    """
    if not isinstance(identity, str) or not (match := IDENTITY_PATTERN.fullmatch(identity)):
        return f"unparseable port test identity: {identity!r}"
    relative = match.group("suite") or match.group("script")
    target = (REPO / relative).resolve()
    if not target.is_relative_to(REPO):
        return f"port test identity escapes the repository: {identity}"
    if not target.is_file():
        return f"port test identity names a missing repository file: {identity}"
    if match.group("suite") and (target.suffix != ".gd" or not target.is_relative_to(REPO / "tests")):
        return f"port test identity does not name a repository test suite: {identity}"
    return None


def python_identity_error(identity: str) -> str | None:
    """Require exactly Class.method for Python unittest case identities."""
    match = IDENTITY_PATTERN.fullmatch(identity)
    if match and match.group("script") and PYTHON_UNITTEST_FILE.fullmatch(match.group("script")):
        qualname = match.group("qualname")
        if qualname is not None and (len(qualname.split(".")) != 2 or any(not part for part in qualname.split("."))):
            return f"Python unittest identity must name Class.method: {identity}"
    return None


def identity_errors(ledger: dict) -> list[str]:
    errors = []
    for name, item in ledger.get("decisions", {}).items():
        if not isinstance(item, dict):
            continue
        for identity in item.get("port_test_ids") or []:
            if problem := identity_error(identity) or python_identity_error(identity):
                errors.append(f"{name}: {problem}")
    return errors


def parse_json(contents):
    def unique_object(pairs):
        value = {}
        for key, entry in pairs:
            if key in value:
                raise ValueError(f'duplicate JSON key: {key}')
            value[key] = entry
        return value

    return json.loads(contents, object_pairs_hook=unique_object)


def result_bundle_errors(bundle, origin: str, commit: str, pins_digest: str) -> list[str]:
    """Fail a bundle that did not pass complete work at this candidate commit."""
    errors = []
    if type(bundle) is not dict:
        return [f"{origin}: result bundle is not an object"]
    if type(bundle.get("format")) is not int or bundle["format"] != 1:
        errors.append(f"{origin}: bundle format differs")
    if bundle.get("passed") is not True:
        errors.append(f"{origin}: bundle did not pass")
    if bundle.get("working_tree_dirty") is not False:
        errors.append(f"{origin}: bundle ran on a dirty working tree")
    if bundle.get("commit") != commit:
        errors.append(f"{origin}: bundle commit differs from the candidate commit")
    if bundle.get("pin_manifest_sha256") != pins_digest:
        errors.append(f"{origin}: bundle pin manifest digest differs from this repository")
    for key in ("engine", "platform", "machine", "seed"):
        if type(bundle.get(key)) is not str or not bundle[key]:
            errors.append(f"{origin}: bundle platform evidence is absent: {key}")
    runs = bundle.get("runs")
    if type(runs) is not list or not runs:
        errors.append(f"{origin}: bundle records no executed run")
        return errors
    for run in runs:
        shards = run.get("shards") if type(run) is dict else None
        if type(shards) is not list or not shards:
            errors.append(f"{origin}: bundle run has no shards")
            continue
        for shard in shards:
            if type(shard) is not dict or type(shard.get("exit")) is not int or shard["exit"] != 0:
                errors.append(f"{origin}: bundle contains a failed or unbounded shard")
            command = shard.get("command") if type(shard) is dict else None
            if type(command) is not list or not command or any(type(part) is not str for part in command):
                errors.append(f"{origin}: bundle shard command is absent or malformed")
    return errors


def executed_suite_cases(bundle, origin: str) -> tuple[set, list[str]]:
    """Bind cases to identical fresh runs of the complete runner result."""
    scripts = str(REPO / "scripts")
    if scripts not in sys.path:
        sys.path.insert(0, scripts)
    from run_godot_tests import engine_errors, validate_result

    runs = bundle["runs"]
    if len(runs) != 2 or runs[0].get("result") != runs[1].get("result"):
        return set(), [f"{origin}: native receipt requires two matching fresh runs"]
    try:
        for run in runs:
            merged = validate_result(run.get("result"))
            records = []
            for shard in run["shards"]:
                stdout = shard.get("stdout")
                if not isinstance(stdout, str):
                    raise ValueError("bundle shard stdout is absent or malformed")
                if engine_errors(stdout) or "failure" in shard:
                    raise ValueError("native shard output failed")
                markers = [line[len(RUN_MARKER):] for line in stdout.splitlines() if line.startswith(RUN_MARKER)]
                if len(markers) != 1:
                    raise ValueError("native shard requires one completion marker")
                observed = validate_result(parse_json(markers[0]))
                if not observed["passed"] or observed != validate_result(shard.get("result")):
                    raise ValueError("native shard completion differs from its passing result")
                records.extend(observed["records"])
            if ("failure" in run or not merged["passed"] or records != merged["records"]
                    or any(record["seed"] != bundle["seed"] for record in records)):
                raise ValueError("native run records are incomplete or differ from the declared seed")
    except ValueError as error:
        return set(), [f"{origin}: {error}"]
    observed_inventory = {}
    for record in runs[0]["result"]["records"]:
        observed_inventory.setdefault(record["suite"], []).append(record["case"])
    if "case_inventory" in bundle and bundle["case_inventory"] != observed_inventory:
        return set(), [f"{origin}: native run differs from the recorded case inventory"]
    return {(suite, case) for suite, cases in observed_inventory.items() for case in cases}, []


def missing_native_cases(executed, suite, required):
    return sorted(case for case in required if (suite, case) not in executed)


def checkout_commit():
    def git_output(*args):
        return subprocess.check_output(["git", *args], cwd=REPO, encoding="utf-8", timeout=30).strip()

    commit = git_output("rev-parse", "HEAD")
    if git_output("status", "--porcelain", "--untracked-files=normal"):
        raise ValueError("a clean checkout is required to verify executed coverage")
    return commit


def editor_version(godot):
    scripts = str(REPO / "scripts")
    if scripts not in sys.path:
        sys.path.insert(0, scripts)
    from run_godot_tests import capture

    version = capture([str(godot), "--version"], 30)
    if version.get("exit") != 0 or "failure" in version or not version["stdout"].strip():
        raise ValueError("could not read the Godot case-listing engine version")
    return version["stdout"].strip()


def registered_suite_cases(suites, godot, expected_version):
    """Read case identities from the same engine gate and the project's test runner."""
    if editor_version(godot) != expected_version:
        raise ValueError("Godot case-listing engine differs from the bundle engine gate")
    from run_godot_tests import case_inventory

    command = [str(godot), "--headless", "--path", str(REPO), "--script", "res://tests/runner/run_tests.gd", "--"]
    return case_inventory(command, suites, 60)


def binding_errors(ledger: dict, bundles: list, commit: str, pins_digest: str, *, godot="godot") -> list[str]:
    """Fail every mapping without executed passing evidence at this candidate commit.

    A result bundle is one launcher receipt file (``format: 1``) from
    ``scripts/run_godot_tests.py``: repository commit, working-tree state, engine,
    platform, machine, seed and pin-manifest digest, plus two matching fresh runs.
    Each shard stdout carries one complete ``FORTRESS_TEST_RESULT`` marker.
    Run the launcher at the candidate commit on a clean tree and pass the
    resulting JSON file here with ``--results``.
    """
    scopes, errors = scoped_decisions(ledger, ledger["inventory"])
    executed_receipts = []
    listed = {}
    version = None
    for origin, bundle in enumerate(bundles):
        bundle_errors = result_bundle_errors(bundle, f"results[{origin}]", commit, pins_digest)
        errors += bundle_errors
        # A bundle that failed its envelope cannot contribute evidence: its
        # cases stay out of the satisfied set so stale or foreign bundles are
        # never the reason a mapping appears executed.
        if not bundle_errors:
            executed, marker_errors = executed_suite_cases(bundle, f"results[{origin}]")
            executed_receipts.append((bundle["engine"], executed))
            errors += marker_errors
    for name, item in (ledger.get("decisions", {}) | scopes).items():
        if not isinstance(item, dict):
            continue
        for test_id in item.get("port_test_ids") or []:
            if problem := identity_error(test_id):
                errors.append(f"{name}: {problem}")
                continue
            match = IDENTITY_PATTERN.fullmatch(test_id)
            if match.group("script"):
                errors.append(f"{name}: {test_id} has no implemented receipt binding; a runner bundle cannot bind script identities yet")
                continue
            suite, case = "res://" + match.group("suite"), match.group("case")
            for engine, executed in executed_receipts:
                if case is not None:
                    required = [case]
                else:
                    if not any(executed_suite == suite for executed_suite, _ in executed):
                        continue
                    if version is None:
                        version = editor_version(godot)
                    if engine != version:
                        continue
                    if suite not in listed:
                        listed[suite] = registered_suite_cases([suite], godot, engine).get(suite, [])
                    required = listed[suite]
                if required and not missing_native_cases(executed, suite, required):
                    break
            else:
                errors.append(f"{name}: {test_id} was not executed and passed in any provided bundle")
    return errors


def release_decision_errors(identity: str, item, source_revision: str, *, release=True) -> list[str]:
    """Check a release decision independently of the available receipts."""
    if not isinstance(item, dict) or item.get("status") not in STATES:
        return [f"Invalid status: {identity}"]
    errors = []
    status, applicability = item["status"], item.get("applicability")
    if status == "pending" or applicability == "unknown":
        errors.append(f"Unreviewed behavior blocks release: {identity}")
    if (release and status == "deferred") or (applicability == "supported" and status != "covered"):
        errors.append(f"Uncovered supported or deferred behavior blocks release: {identity}")
    required_applicability = {"covered": "supported", "deferred": "deferred", "not-applicable": "excluded",
                              "intentional-divergence": "divergent"}
    if status in required_applicability and applicability != required_applicability[status]:
        errors.append(f"Status and applicability disagree: {identity}")
    rationale = item.get("rationale")
    if not isinstance(rationale, str) or not rationale.strip():
        errors.append(f"Missing applicability rationale: {identity}")
    review = item.get("review")
    if (not isinstance(review, dict) or review.get("revision") != source_revision
            or any(not isinstance(review.get(key), str) or not review[key].strip() for key in ("reviewer", "evidence"))):
        errors.append(f"Missing reviewed applicability evidence for the pinned revision: {identity}")
    tests = item.get("port_test_ids")
    if status == "covered" and (not isinstance(tests, list) or not tests or any(identity_error(test) for test in tests)):
        errors.append(f"Supported behavior lacks mapped port tests: {identity}")
    return errors


def scoped_decisions(ledger: dict, inventory: dict, *, release=False) -> tuple[dict, list[str]]:
    """Validate named semantic decisions within discovered source families."""
    families = {record["id"]: record for record in inventory["records"]}
    scopes, errors = {}, []
    decisions = ledger.get("decisions", {})
    for family, item in decisions.items():
        if not isinstance(item, dict) or "scopes" not in item:
            continue
        record = families.get(family)
        if record is None or not isinstance(item["scopes"], dict) or not item["scopes"]:
            errors.append(f"{family}: scopes require a discovered source family and a nonempty object")
            continue
        marker_lines = {line for _, line, _ in record["markers"]}
        for name, scope in item["scopes"].items():
            identity = f"{family}::{name}"
            if identity in decisions:
                errors.append(f"{identity}: scope conflicts with a source family decision")
                continue
            if not re.fullmatch(r"[a-z][a-z0-9]*(?:-[a-z0-9]+)*", name) or not isinstance(scope, dict):
                errors.append(f"{identity}: invalid scope identity or decision")
                continue
            scope_errors = release_decision_errors(identity, scope, record["source_revision"], release=release)
            if scope.get("source_sha256") != record["source_sha256"]:
                scope_errors.append(f"{identity}: scope source hash differs from the discovered family")
            lines = scope.get("source_markers")
            if not isinstance(lines, list) or not lines or any(type(line) is not int or line not in marker_lines for line in lines):
                scope_errors.append(f"{identity}: scope source markers are absent from the discovered family")
            for test_id in scope.get("port_test_ids") or []:
                if problem := python_identity_error(test_id):
                    scope_errors.append(f"{identity}: {problem}")
            if scope_errors:
                errors.extend(scope_errors)
            else:
                scopes[identity] = scope
    if scopes or errors:
        for identity in sorted(decisions.keys() - families.keys()):
            errors.append(f"{identity}: decision is absent from the discovered source families")
    return scopes, errors


def inventory_matches(recorded, expected) -> bool:
    """Compare JSON values without equating different JSON number and boolean types."""
    return json.dumps(recorded, sort_keys=True) == json.dumps(expected, sort_keys=True)


def validate(ledger: dict, inventory: dict, release: bool = False) -> list[str]:
    errors = identity_errors(ledger)
    if release:
        errors.append("Source inventory is discovery evidence only; use coverage.py --release to certify executed coverage")
    if ledger.get("schema_version") != 1:
        errors.append("Unsupported parity ledger schema")
    if not inventory_matches(ledger.get("inventory"), inventory):
        old = ledger.get("inventory", {}).get("files", {})
        current = inventory["files"]
        errors.append("Source inventory drift: " + json.dumps({
            "added": sorted(current.keys() - old.keys()), "removed": sorted(old.keys() - current.keys()),
            "changed": sorted(p for p in old.keys() & current.keys() if old[p] != current[p])}))
    expected = {record["id"] for record in inventory["records"]}
    decisions = ledger.get("decisions", {})
    if not isinstance(decisions, dict) or set(decisions) != expected:
        errors.append("Decision identities differ from discovered source families")
        return errors
    _, scope_errors = scoped_decisions(ledger, inventory, release=release)
    errors.extend(scope_errors)
    for identity, item in decisions.items():
        if not isinstance(item, dict) or item.get("status") not in STATES:
            errors.append(f"Invalid status: {identity}")
            continue
        if not isinstance(item.get("rationale"), str) or not item["rationale"].strip():
            errors.append(f"Missing applicability rationale: {identity}")
        if item.get("applicability") not in {"unknown", "supported", "excluded", "deferred", "divergent"}:
            errors.append(f"Invalid applicability: {identity}")
        tests = item.get("port_test_ids")
        if not isinstance(tests, list) or any(not isinstance(t, str) or not t.strip() for t in tests):
            errors.append(f"Invalid port test IDs: {identity}")
        if release:
            errors.extend(release_decision_errors(identity, item, inventory["source"]["revision"]))
    if release and ledger.get("semantic_audit_complete") is not True:
        errors.append("Incomplete semantic audit blocks release; lexical discovery cannot prove behavior coverage")
    return errors


def encode_ledger(ledger: dict) -> str:
    """Keep generated marker tuples on one line to reduce review/checkout noise."""
    encoded = json.dumps(ledger, indent=2, sort_keys=True)
    pattern = r'\[\n\s*("[^"\n]+"),\n\s*(\d+),\n\s*("(?:[^"\\]|\\.)*")\n\s*\]'
    return re.sub(pattern, lambda m: "[" + ", ".join(m.groups()) + "]", encoded) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path)
    parser.add_argument("--pins", type=Path, default=REPO / "docs/reference/pins.json")
    parser.add_argument("--ledger", type=Path, default=DEFAULT_LEDGER)
    parser.add_argument("--write", action="store_true", help="Create initial ledger only; refuses overwrite")
    parser.add_argument("--release", action="store_true", help="Legacy option; use coverage.py --release to certify executed coverage")
    parser.add_argument("--results", type=Path, action="append",
                        help="Launcher result bundle (format 1) binding mapped port tests to executed passing evidence")
    parser.add_argument("--godot", default="godot", help="Editor matching the result gate for whole-suite mappings")
    args = parser.parse_args()
    try:
        commit = checkout_commit() if args.results and not args.write else None
        pins_bytes = args.pins.read_bytes()
        pin = json.loads(pins_bytes)["sources"]["fortress"]
        root = args.root or REPO / ".cache/reference" / pin["root"]
        inventory = scan(root, pin)
        if args.write:
            if args.release:
                raise ValueError("--write and --release cannot be combined")
            with args.ledger.open("x", encoding="utf-8") as out:
                out.write(encode_ledger(new_ledger(inventory)))
        else:
            ledger = json.loads(args.ledger.read_text())
            errors = validate(ledger, inventory, args.release)
            if args.results:
                pins_digest = hashlib.sha256(pins_bytes).hexdigest()
                bundles = []
                for path in args.results:
                    try:
                        bundles.append(parse_json(path.read_bytes()))
                    except (OSError, ValueError) as error:
                        errors.append(f"results[{path}]: unreadable result bundle: {error}")
                errors += binding_errors(ledger, bundles, commit, pins_digest, godot=args.godot)
                if checkout_commit() != commit:
                    raise ValueError("the checkout changed during coverage verification")
            if errors:
                for error in errors[:20]:
                    print(error, file=sys.stderr)
                if len(errors) > 20:
                    print(f"{len(errors) - 20} additional coverage failures omitted", file=sys.stderr)
                return 1
        print(f"Inventory verified: {len(inventory['files'])} files; {len(inventory['records'])} source families; revision {pin['revision']}")
        return 0
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print(f"Inventory failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
