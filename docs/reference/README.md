# Reference baseline

[B1](https://github.com/wallstop/fortress-rollback-godot/issues/12) establishes
an executable research baseline before the GDScript port. [pins.json](pins.json)
is the machine-readable source/tool manifest. The source and tool revisions were refreshed on 2026-10-28.
Godot current stable was checked against the upstream release API and remains 4.7.2.
Frozen historical receipts and golden files retain their original provenance.

The contract is that an unavailable source, corrupt archive, missing tool,
unavailable feature, empty/partial test run or browser script error fails
explicitly. Successful runs mean only the selected existing upstream tests and
engine/codec probes passed. They do not establish addon parity.

## Setup and reproduction

Run commands from the repository root on Linux arm64 or x86_64. Python 3.12+
provides the stdlib downloader and safe tar extraction. Rust is development
only and installs below `.cache/reference`, never in the addon.

Native prerequisites are a C compiler, `clang`, `lld` (required by the pinned
upstream Cargo configuration), and Godot's system libraries. On Ubuntu 24.04:

```sh
sudo apt-get update
sudo apt-get install -y clang lld libfontconfig1 libx11-6 libxcursor1 libxinerama1 libxi6 libxrandr2 libasound2t64
python3 -m unittest discover -s scripts/reference -p 'test_*.py'
python3 scripts/reference/fetch.py
python3 scripts/reference/run.py --setup-rust
python3 scripts/reference/godot_smoke.py
```

If you used the previous SDK and server pins in this checkout, move their
fixed-name archives aside before fetching the new pins. Run this from the
repository root with network access.

```sh
if [ -d .cache/reference/downloads ]; then
  previous=$(mktemp -d .cache/reference/previous-pins.XXXXXX)
  for archive in sdk server; do
    path=".cache/reference/downloads/$archive.tar.gz"
    if [ -f "$path" ]; then mv "$path" "$previous/"; fi
  done
fi
python3 scripts/reference/fetch.py
```

The fetch verifies SHA-256 against the current manifest. Keep the old
archives in the separate directory if you need to reproduce earlier pins.

The Rust runner selects five cases, runs each twice, verifies completed nonempty
passing test identities/counts, and stores JSON and raw logs in
`.cache/reference/results`. Each invocation deletes its prior report and owned
logs before loading pins or tools. A failed run leaves no successful report;
partial timeout output is saved with an explicit `TIMEOUT` diagnostic. Artifacts
from the other runner are preserved. It uses Rust 1.99.1, the upstream checked-in lockfile,
`--locked --no-default-features`, no optional features, one test thread,
`PROPTEST_RNG_SEED=1` and `PROPTEST_RNG_ALGORITHM=xs`. The network smoke uses
upstream's fixed seeds `1,2,3,5,8,13,21,34` for 2, 3 and 4 players.

Two local probes that share `.cache/reference/` damage each other: one deletes
the other's logs and both write the same project and export trees. The
ownership probe therefore claims those paths before it uses them. A second
local run reports who holds the claim instead of overwriting the first run's
work. Continuous integration never contends, because every job has its own
checkout and cache directory.

Pinned editor exports also contend on one path outside every checkout. Godot
4.7.2 resolves its export configuration file from `OS::get_temp_path()`, which
is the literal `/tmp` on Unix, so every export on the machine publishes, reads
and removes `/tmp/tmpproject.binary`. Godot 4.3 uses the per-project
`XDG_CACHE_HOME` cache directory for the same file. `godot_smoke.run` therefore
holds an exclusive lock on `/tmp/tmpproject.binary.lock` for every editor
export and leaves imports, headless runs and browser commands parallel. The
lock name is derived from the contended file, so every process that shares the
temp file also shares the lock. The cost is a few seconds of wall time when a
lane starts two exports together, which is exactly the pair that used to
corrupt each other ([#674](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/674)).

The repeated-trace test compares real upstream traces internally; the outer
runner additionally compares test outcome records. Outcome equality alone
cannot establish byte/state/trace identity. The planted state-divergence test
verifies that the upstream oracle and in-band detector reject that fault.

For a web export and browser run, install the locked Playwright packages in
the cache. Current probes select Node 26.12.1 and Playwright 1.64.1.
The [headed WebKit recording lane](../signalfish-webrtc.md) uses the separate
`playwright-webkit` alias for Playwright Core 1.65.1.
Chromium executable paths are pinned per architecture because archive layouts differ. `npm ci` verifies
all package tarball integrity from the checked-in lockfile. Chromium downloads
are separately verified against the SHA256 manifest and their installed members;
the Playwright browser registry must also match its pinned digest.

```sh
mkdir -p .cache/reference/browser
cp scripts/reference/browser/package*.json .cache/reference/browser/
npm ci --ignore-scripts --prefix .cache/reference/browser
sudo .cache/reference/browser/node_modules/.bin/playwright install-deps chromium
python3 scripts/reference/godot_smoke.py --web
```

Each editor archive and its matching export-template package has a reviewed
digest. The runner builds isolated generated projects, runs the little-endian
codec probe twice headless, rejects an actually invalid GDScript program,
exports the same probe for web, and launches pinned Chromium. It requires the
marker set by the exported GDScript, rejects browser errors, and records the
actual browser version. A served page or HTTP 200 is insufficient.

## Cache and provenance

The [SignalFish relay guide](../signalfish-relay.md) provides a pinned local-server
build and real native 2/4/8-player gameplay witness. Its native evidence remains
separate from browser and direct WebRTC release gates.

`fetch.py` verifies cached archives on every use and compares their extraction
against source caches before a Rust run. Byte-identical trees retain timestamps;
changed trees are replaced. Changes made to cached upstream sources are
intentionally discarded; cache trees are not working checkouts. Do not run
source-consuming commands concurrently with source re-extraction.

Godot editor and Chromium preparation compare every archive member's bytes and
permissions. Unchanged files keep their inode and timestamps. Changed files are
written beside the destination, verified, then atomically replaced. An already
running executable keeps its original inode until it exits; preparation never
truncates it. Concurrent preparations of the same immutable pin need no cache
lock or per-run engine copies. Launcher project, export and receipt ownership
still requires serialization. Firefox's fresh installation remains serialized.

`--offline` requires all selected artifacts to exist and match their digests.
A missing or corrupt cache fails; it is never silently repaired or replaced by
`main`, a tag, a floating stable compiler, an installed Godot or another browser.
Rust offline runs additionally need the compiler and Cargo dependency cache.
First fetch all sources and execute the desired native/web baseline online,
then repeat with:

```sh
python3 scripts/reference/run.py --offline
python3 scripts/reference/godot_smoke.py --offline --web
```

The cache and the container's scratch are machine-local and disposable. The
[cache hygiene guide](../cache-hygiene.md) documents how to report and reclaim
them without touching cited evidence.

Source archives preserve upstream notices in their original locations:
Fortress `LICENSE`, `LICENSE-MIT`, `LICENSE-APACHE`; SignalFish SDK
`addons/signal_fish/LICENSE`; SignalFish server `LICENSE`. These sources and
their tests/models have not been copied into a runtime addon. Any later translated
fixture, model or implementation must retain its source revision, transformation
and applicable attribution. Godot and Chromium notices are preserved within
cached upstream distributions.

## Upstream drift classification

Task M1 (#51) owns conservative drift detection between the reviewed pin and
an observed upstream tree. `drift.py` compares two trees of one pinned source,
classifies every changed path (production source, tests/models/fixtures,
dependencies, build logic, documentation), narrows Rust diffs into signals
(whitespace/comment-only, constants, attributes/macros, cfg gates), pairs
same-content renames, and maps each path onto its parity-ledger decision. It
never claims semantic equivalence: every non-noise change lands in the report's
`requires_review` list, unmatched paths fail closed, and a broken input is a
tooling error with a nonzero exit instead of a no-drift report:

```sh
python3 scripts/reference/drift.py --source fortress --old REVIEWED_TREE --new OBSERVED_TREE \
    --ledger docs/reference/parity-ledger.json --report drift-report.json
```

### Observation and advancement

The reviewed Fortress baseline is `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`.
The advance from `d124c890` records 320 path decisions. The exact candidate
passed the paired source oracles on Godot 4.3 and 4.7.2. The native package
rehearsal at `fc9d3f9e` used the same Fortress archive, extension source,
extension lockfile, and workflow as this advance. All 12 platform and editor
cells passed. The pin manifest also records the SDK and server identities.
[Archive report](pin-reviews/fortress-25e8020d1a5fd40c4f16b37f97b5ec5329a8566d.json) ·
[Path evidence](pin-reviews/fortress-v6-evidence.md) ·
[Native package qualification](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46072793492)

The pin flow binds the compared trees to the archives you supply before any
bookkeeping is recorded: the candidate archive is digested, extracted and
required to match the compared tree byte for byte, and `--old` must byte-match
the reviewed pin's cached archive (taken offline from the fetch cache against
the manifest digest — run `python3 scripts/reference/fetch.py` first; a cold
cache refuses with a named error). Supply the codeload archive for the
claimed revision: the recorded candidate digest is proven to be the upstream
archive when the next fetch verifies it. Without `--advance` the tool only
records the observation under
`sources[name].review` (`observed_revision`, `observed_on`, and the report and
archive digests). Copy the observation report's `review_binding` into the
decision file under `binding`. Its `paths` array needs exactly one entry for
every path in `requires_review`. Each entry has a `path`, a `disposition` of
`ported`, `inapplicable`, or `intentional_divergence`, and an `evidence` string
referencing the test result or review rationale.

```sh
mkdir -p docs/reference/pin-reviews
python3 scripts/reference/drift.py --source fortress \
    --old "$reviewed_tree" --new "$candidate_tree" \
    --pins docs/reference/pins.json --new-revision "$revision" --archive "$candidate_archive" \
    --ledger docs/reference/parity-ledger.json \
    --report "docs/reference/pin-reviews/fortress-$revision.json" \
    --advance --decisions "$decisions"
```

An advancement requires drift between the extracted archives. If the report
records drift with zero flagged paths, advance without a decision file.
Commit the advancement report with the manifest so Gate can rebuild the
comparison and verify the decisions against both archives. Maintainers review
the cited evidence. The grouped Reference Baseline runs full oracle
requalification before merge. Extract both trees and run the tool under the
same umask to match file modes. Gate fetches the manifest archives and verifies
the recorded digests.

The P2P, handshake, spectator, sync-test, queue, sync-floor, and replay launchers use
the Fortress source selected in the manifest. The Cargo dependency must resolve
to that archive's verified tree and use the expected features. The source
observers that carry a wire profile check their linked wire version before
reporting a revision. Historical protocol-v2 receipts and saved schedules
remain associated with the revision that produced them. Standalone P2P
validation accepts `--source-revision` with `--source` or `--expected` and
checks the corresponding raw fields before comparing Godot observations.

When a pin or generator change invalidates the tracked P2P schedules, build
the observer against the selected source with
`python3 scripts/oracle/p2p_launch.py --godot "$editor" --case mesh_2_delay_0 --output "$output"`.
Then run
`python3 scripts/oracle/p2p_schedule.py --binary .cache/reference/target/debug/p2p`
and include the generated bundle. `make test-oracle` checks the fingerprint
and the full mesh and lifecycle inventory.

### SignalFish server archive review

Server `fc75b0e0` adds an explicit relay-to-mesh promotion for finalized
rooms. Native relay gameplay passed at two, four, and eight seats on both
Godot pins. The archive review records the production paths and controls.
[Archive report](pin-reviews/server-fc75b0e0622a39d5b1536aae5729b969c18d53ce.json) ·
[Path evidence](pin-reviews/signalfish-promotion-evidence.md)

### SignalFish SDK archive review

The [current manifest](pins.json) selects the SDK with a v3 promotion request
and correlated decision. The online browser matrix exercises the decision
and keeps using the latest server plan as the routing authority.
The squash merge preserved all 33 exported addon files, including their
bytes and modes. The archive report binds the six review decisions to the
merged revision and its archive digest.
[SDK implementation](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/pull/597) ·
[Archive report](pin-reviews/sdk-d285d38407e7858172cc1f0e63b785c618af5ff9.json)

### Previous SDK archive review

The SDK pin stayed at `a634bf7ee3c19fd81eb66eec56e089f963670d86` after reviewing
`95efd25218583768737735d7a7831b92ff81a290` on 2026-11-30. The upstream commit
changes three files in its CI workflow, export script, and test suite. Its
archive rules export only `addons/`. Both archives contain the same 31 files
under `addons/signal_fish`, with identical bytes and modes. The drift report
has zero changed, added, deleted, renamed, or flagged paths.
[Upstream commit](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/commit/95efd25218583768737735d7a7831b92ff81a290) ·
[Archive rules](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/95efd25218583768737735d7a7831b92ff81a290/.gitattributes) ·
[SDK drift stream](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/388)

Use the review's [pinned manifest](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/blob/19df2118e2a96163b0bc928dd1f9e7146af3f272/docs/reference/pins.json)
in an isolated checkout to reproduce the comparison. Run the report into a
fresh directory.

```sh
python3 scripts/reference/drift_report.py --stage --source sdk \
    --latest sdk=95efd25218583768737735d7a7831b92ff81a290 \
    --output .cache/scratch/sdk-drift-review
```

The report digest is `88a1c19162a2fccca916a31c8d0bf6c4fe3b9f5da48bd5e40a5b6d3ebc6ea92f`.
The reviewed archive SHA-256 is `33187cf315acc5b301cb91255308ba8c31b5297c4c296e07b2aaf24f3d20b93f`.
The candidate archive SHA-256 is `7bef371fb179b3b2df1f0fc84e77305579c2bb074ee10f3cddef7049668dcf81`.
Its download and root are
[`95efd252`](https://codeload.github.com/Ambiguous-Interactive/signal-fish-client-godot/tar.gz/95efd25218583768737735d7a7831b92ff81a290)
and `signal-fish-client-godot-95efd25218583768737735d7a7831b92ff81a290`.
The SDK probe passed with both archives on Linux arm64 with Godot 4.3 and
4.7.2. For each editor the probe executed identical addon files and matched
all 76, 152, and 304 confirmed player-frame comparisons in the injected
2-, 4-, and 8-player relay cases. To repeat the candidate probe, set its SDK
revision, archive URL, SHA-256, and root in the manifest of an isolated
checkout with a fresh cache. Run
`python3 scripts/reference/signalfish_probe.py --godot "$editor" --output "$output"`
for each editor and save each result to a separate directory.

### Weekly reporting

The scheduled/manual cadence and its deduplicated issue reporting are M2
(#52). The `Drift Report` workflow (Mondays 06:17 UTC, plus
`workflow_dispatch`) runs `scripts/reference/drift_report.py`: for each pinned
source it resolves the repository's default-branch revision, stops when that
revision is the reviewed pin, and otherwise downloads the candidate archive,
extracts the reviewed tree from the digest-verified pinned archive and the
candidate tree from its download, classifies the drift
through `drift.py`, and appends one observation comment — carrying a stable
`report-digest` — to exactly one ongoing issue per source. The carrier issue
is found by the tool's title plus a stable marker in its body across open
*and* closed issues, not through the search API (whose index lags behind
writes), so a closed stream is reopened when a new observation arrives rather
than duplicated and a repeated observation of an identical state writes
nothing; observation digests are read only from marker-carried comments
authored by the run's own reporting identity, and two carrier issues for one
stream are a tooling error that fails the run before any write. The reporter only reports: it never
rewrites `pins.json`, never advances a pin and never regenerates fixtures —
advancing stays the reviewed operator flow above, and the issue body carries
that checklist. Run it by hand the same way the workflow does:

```sh
GITHUB_REPOSITORY=Ambiguous-Interactive/fortress-rollback-godot \
python3 scripts/reference/drift_report.py --source fortress \
    --summary /tmp/drift-report-summary.md
```

Exit code 0 reports or no-ops every requested source; exit 1 names the failed
sources after the remaining ones still reported (partial failure is visible
in the workflow summary, never a silent no-drift result). The scheduled
workflow passes `--reporting-identity github-actions[bot]` explicitly, because
the Actions installation token cannot resolve the authenticated user
(`gh api user` answers HTTP 403 for installation tokens); a hand run without
the flag resolves its identity the same way. Digest trust follows whichever
identity produced the observation, so a maintainer run after a scheduled bot
re-observes once before settling quiet. The candidate
archive's sha256 is recorded in each observation, not proven: the download is
bound to the codeload URL over TLS, and a recorded digest is proven to be the
upstream archive only when a later fetch verifies it.

An observation that exceeds the issue comment budget keeps its counts and
digests in the issue. Read every changed path and affected test in
`<source>.json` inside the linked artifact or in the local `--output` directory.
The workflow uploads successful reports under an attempt-specific artifact name.
It downloads that exact artifact by ID and publishes from the verified copy.
Each hosted observation includes the checkout revision and a command pinned
to the upstream candidate. Use them to regenerate the JSON and compare
`report_digest` after the artifact expires or a rerun drops it. A repeat of
the exact digest preserves a working link. If GitHub confirms that the
linked artifact is absent, the reporter updates the same authored comment
with the new verified artifact. The suite covers oversized observations,
digest-quiet repeats, carrier adoption, resolver and archive-binding failures,
and the `gh api` JSON input contract.

## Coverage certification

Task #55 owns the boundary between source-family discovery and executable
coverage certification. `scripts/reference/coverage.py` verifies a result
bundle against the parity ledger: a `covered` + `supported` decision counts
only when every `port_test_ids` entry names a result that passed and
completed at the ledger's pinned source revision, on the bundle's declared
engine gate, with its cited artifact present in the evidence directory and
byte-identical to its recorded digest. The artifact must be a passing launcher
receipt for the checkout commit and pins. Verify it from a clean checkout of
the recorded commit. For native Godot tests, the receipt must show two matching
fresh runs on the declared engine and seed. Both tools check the receipt's engine
SHA-256 against the editor from the verified archive for the local architecture. Each run
must include the mapped case or every independently listed case in a mapped
suite. The producer and verifier check each shard’s completion marker against
the stored results. When the launcher records its case inventory, both runs
must match that inventory. Pass
`--godot` for the executable that lists native cases on that engine gate.

A Python unittest mapping names a tracked test file or an exact
`path/to/test_file.py::TestClass.test_method`. The receipt records the whole
file's discovered cases and their verdicts from one bounded fresh interpreter.
The verifier lists the cases again using the same Python interpreter bytes.
A case mapping requires that case to pass. A file mapping requires every case
to pass. Python unittest receipts establish interpreter execution independently
of Godot. For `scripts/oracle/spectator_runtime.py::check`, the spectator
launcher receipt must include both production observations, all comparison
groups and the controls on the declared Godot engine. The verifier checks the
full source inventory, the pinned editor, the model and the raw Rust and Godot
observations in the model launcher's `runtime/` directory. It reconstructs the
formal projections, checks TLC configurations and matches logged completion
or rejection to each trace. Model-only execution cannot verify that
mapping. Use seed 0 for both Python receipt types.

The [native P2P coverage launcher](../../scripts/reference/native_p2p_coverage.py)
builds the locked native addon and checks the
[public driver surface](INVENTORY.md#pinned-event-surface) in two fresh
installations. The verifier requires every case in both runs, the pinned
editor digest, and the retained addon archive. Use the same Rust toolchain
as the native qualification workflow and prepare the digest-verified
Fortress source and editor archives first.

Run these commands from a clean Linux checkout. Set `editor` to one pinned Godot
executable and `evidence` to a new directory under `.cache/scratch/`. Repeat
with separate evidence for the other editor pin. The reference cache must
contain both pinned Linux editor archives and the verified Fortress archive.

```sh
python3 scripts/run_godot_tests.py --godot "$editor" --jobs 1 --seed 1701 --verify-inventory \
    --suite res://tests/unit/test_input_queue.gd --suite res://tests/unit/test_rollback.gd \
    --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_session_config.gd \
    --suite res://tests/unit/test_session.gd --suite res://tests/unit/test_snapshot_history.gd \
    --suite res://tests/unit/test_endpoint_lifecycle.gd --suite res://tests/unit/test_driver_lifecycle_parity.gd \
    --suite res://tests/unit/test_protocol_events.gd --suite res://tests/unit/test_handshake.gd --suite res://tests/unit/test_peer_drop.gd \
    --suite res://tests/unit/test_peer_lifecycle.gd --suite res://tests/unit/test_peer_session.gd \
    --results "$evidence/native.json"
python3 scripts/reference/native_p2p_coverage.py --godot "$editor" --output "$evidence/p2p"
python3 scripts/reference/python_coverage.py scripts/oracle/test_spectator_runtime.py --output "$evidence/unit"
python3 scripts/oracle/spectator_launch.py --godot "$editor" --output "$evidence/model"
python3 scripts/reference/coverage_bundle.py --ledger docs/reference/parity-ledger.json --godot "$editor" --seed 1701 \
    --native "$evidence/native.json" --native-p2p "$evidence/p2p" --python "$evidence/unit" \
    --spectator "$evidence/model" --output "$evidence/coverage"
python3 scripts/reference/coverage.py --ledger "$evidence/coverage/ledger.json" --godot "$editor" \
    --bundle "$evidence/coverage/bundle.json" --artifacts "$evidence/coverage/artifacts"
```

Pass each receipt that supplies a claimed identity. The producer rejects
overlapping receipts for the same identity and inputs with no mapped tests.
It copies the complete Python and model evidence trees and publishes a new
directory after verifying its bundle. Keep the directory together.
`provenance.json` records the checkout, editor and pin identities, artifact
hashes, observed native commands, and commands to reproduce the Python and
model runs. The bundle's `run_id` identifies its results array and
`ledger_sha256` identifies the exact ledger bytes.

Pass `--release` to both commands for a release verdict. The flag requires
`semantic_audit_complete` to be true. When that field is true, the verifier rebuilds the inventory from the
cached Fortress archive and checks its digest against the checkout's pins.
Each discovered family requires a compatible applicability decision reviewed
against the pinned revision. Pending and
deferred decisions block certification, and the verified set must equal the
declared supported set. A scoped check requires at least one supported claim.
Forged identities, flipped flags,
stale success JSON, partial completions, missing artifacts and stale
revisions each fail for their specific reason. The verifier exits 0 on success,
1 on verification failure and 2 on tooling error. The producer exits 1 when
assembly or verification fails.

## Evidence and remaining gates

[baseline.md](baseline.md) records actual results, exact selections, negative
controls and limitations. Checked-in JSON summaries preserve the observed
source/tool versions, test identities, semantic equality and artifact hashes.
CI uploads raw logs; local logs stay in the ignored cache.

The addon-only candidate exclusion audit is reproducible independently of the
development cache. It includes runtime attribution, rejects tools and symlinks,
and executes a driver tick plus real two-peer handshake/input/ACK delivery
in a clean project using only the addon:

```sh
python3 scripts/reference/package_audit.py \
  --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 \
  --output /tmp/fortress-addon-b1-4.3
```

Repeat with 4.7.2 and the corresponding verified executable.
[package-baseline.json](package-baseline.json) records both observed passes,
archive contents/digests and engine identity. This is a candidate packaging audit,
not release publication or supported browser/networking evidence.

B1 requires formal-tool pinning, not model execution. The TLC 1.8.0 jar was
downloaded and its manifest digest verified; scoped formal execution belongs to V5.
The reviewed October 6 build is preserved at
[`scripts/oracle/tools/tla2tools-94d0c507.jar`](../../scripts/oracle/tools/tla2tools-94d0c507.jar).
Its SHA256 remains `7beec0f04818732a62fa193731711a99aa4f11279499b2360a7d156c519ea78d`.
The artifact's `repository_path` is authoritative; its original URL records provenance.
Upstream's prerelease workflow deletes and replaces the `v1.8.0` artifact and tag
on master builds. Fresh online and offline runs verify the repository fixture before
using a cache. See the [tool provenance and licenses](../../scripts/oracle/tools/README.md).
B1's baseline and packaging evidence is now available for closure review.
The selected baseline does not cover optional Rust features, the full upstream
suite, all player counts, SignalFish runtime, mixed browsers or Safari devices.
This baseline does not claim a model execution.
The Firefox and headed WebKit revisions come from their pinned Playwright registries.
The baseline executes Chromium; the separate [WebRTC witness](../signalfish-webrtc.md)
also offers experimental manual Firefox and mixed Chromium/Firefox selection;
eight-player CI acceptance remains unresolved. Platform-specific overrides remain
in that registry. Rust-specific Kani/Z3/Loom gates belong to the later scoped verification
work, not this representative native test selection.

Artifacts use upstream published hashes when available (Godot 4.3 uses its
published SHA512 sums; newer Godot/TLC use release API SHA256 digests). Source
and browser archive SHA256 hashes were measured from the fetched immutable
revision/build URLs. This establishes reproducible integrity, not a signature
or independent trust proof. Review intentional pin updates together with evidence.

## Primary references

- [Pinned Fortress source](https://github.com/wallstop/fortress-rollback/tree/d124c89080004d96971a629bb0427056ee1805e3)
- [Upstream session interface](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/src/sessions/session_trait.rs)
- [Confirmed-state simulation oracle](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/tests/simulation/harness/oracle.rs)
- [Handshake runtime-to-model trace contract](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/specs/tla/traces/sync-handshake-v1/README.md)
- [Pinned SignalFish Godot SDK manifest](pins.json)
- [SignalFish transport fallback contract](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1/docs/architecture/transport-fallback.md)
- [SignalFish delivery and incarnation contract](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1/docs/adr/0006-protocol-v3-delivery-reliability.md)
- [Godot packed-array ownership](https://docs.godotengine.org/en/4.3/classes/class_packedbytearray.html)
- [Godot web export constraints](https://docs.godotengine.org/en/4.3/tutorials/export/exporting_for_web.html)
