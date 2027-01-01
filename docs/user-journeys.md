# Developer journeys and product scorecard

This is the product scorecard for the Godot integration. Each journey is a
developer-visible outcome. Status is `ready` (works today in this checkout),
`partial` (some supported surfaces remain), or `planned`. The check
`python3 scripts/check_user_journeys.py` verifies every evidence path and
`make` target in this file, and `make test-llm` runs it against the repository.

| Journey | Status | Try it | Acceptance evidence | Gap owner |
| --- | --- | --- | --- | --- |
| Offline sync-test | ready | `godot --path . res://examples/offline/offline.tscn` | `tests/unit/test_offline_example.gd`, `tests/unit/test_offline_scene_controls.gd`, `scripts/qualify_native_offline.gd`, `scripts/reference/clean_project.py`, `make onboarding-smoke` | — |
| Effects integration example | ready | `godot --path . res://examples/integration/integration.tscn` | `docs/integration.md`, `tests/unit/test_integration_example.gd`, `scripts/reference/clean_project.py`, `make onboarding-smoke` | — |
| In-process peer session | ready | `godot --path . res://examples/peer/peer.tscn` | `docs/peer-example.md`, `tests/unit/test_peer_example.gd`, `tests/unit/test_peer_example_lifecycle.gd`, `scripts/reference/clean_project.py`, `make onboarding-smoke` | — |
| Browser online room | partial | `docs/online-example.md` | `tests/unit/test_online_example.gd`, `tests/unit/test_online_promotion.gd`, `scripts/reference/test_online_install.py`, `scripts/reference/online_example_probe.py`, `scripts/reference/browser/webrtc.cjs` | #38, #39, #75, #612, #638 |
| Record and play replay | ready | `docs/online-example.md` | `docs/integration.md`, `tests/unit/test_replay.gd`, `tests/unit/test_replay_expert.gd`, `tests/unit/test_replay_drop.gd`, `scripts/reference/clean_project.py`, `make onboarding-smoke` | #45 (release matrix) |
| Spectator playback | ready | `godot --path . res://examples/spectator/spectator.tscn` | `docs/spectators.md`, `tests/unit/test_spectator_session.gd`, `tests/unit/test_spectator_demo.gd`, `scripts/reference/clean_project.py`, `make onboarding-smoke` | #47 (live networking excluded) |
| Diagnostics and desync artifacts | ready | `docs/diagnostic-reproduction.md` | `tests/unit/test_diagnostic_trace.gd`, `tests/unit/test_diagnostic_viewer.gd`, `tests/unit/test_online_diagnostics.gd`, `scripts/reference/diagnostic_json_probe.gd`, `scripts/reference/clean_project.py`, `make onboarding-smoke` | — |
| Native backend | partial | `docs/native-backend-migration.md` | `docs/native-launch-contract.md`, `docs/native-browser-matrix.md`, `scripts/qualify_native_sync.gd`, `scripts/qualify_native_offline.gd`, `scripts/reference/ownership_probes.py`, `scripts/reference/test_native_archive.py`, `scripts/reference/test_online_install.py`, `experiments/gdextension/platform_test.py`, `scripts/reference/native_online_probe.py`, `experiments/gdextension/README.md` | #444 |

## How sessions use this scorecard

- Select the highest-priority gap in a `ready`/`partial` journey, a
  reproducible defect, or a named release gate from the
  [session queue rules](verification-policy.md#session-queue-and-discovery).
- Record `Developer/player impact:` in the session log and PR. If a session
  cannot name one, it must unblock a named journey or gate, or stop and report
  the blocker; verification bookkeeping is not a fallback.
- Update a row only with executed evidence: link the acceptance test or script
  and the issue that owns the gap. Never mark a journey `ready` without a
  `tests/` or `scripts/` acceptance path.

## Onboarding baseline

The documented clean-project flow copies only runtime addon files plus the
offline, integration, peer, spectator and online examples, a Web export preset
and a minimal project. It imports them headlessly, and runs every playable example
scene, the online missing-SDK screen, the offline replay and diagnostic viewers,
and the integration loop. It needs no Rust toolchain, tests, scripts, or native
extension. Run it on either pinned engine:

```sh
make onboarding-smoke GODOT=/path/to/godot
make product-scorecard GODOT=/path/to/godot
```

`make onboarding-smoke` stages the project, runs two engine commands
(`--editor --import` then the headless smoke), and reports JSON with
`commands: 2`, file counts and `duration_ms`. The duration is a host-specific
observation, not a test threshold. Both pinned engines run the same smoke in
the qualification matrix and the nightly model job. These are fresh-project
acceptance checks, not replacements for the full unit suites.
[`scripts/reference/clean_project.py`](../scripts/reference/clean_project.py)
creates the same project for a developer. Add `--archive <tar>` to
`onboarding_smoke.py` or `ARCHIVE=<tar>` to `make onboarding-smoke` to stage a
built addon archive instead of the source snapshot; the receipt records its
SHA-256 and refuses an archive that differs from the checkout runtime files.

The archive-backed smoke also passed on both pinned engines on 2027-01-01 with
`files: 157` (`runtime_files: 107`, `example_files: 47`) and archive SHA-256
`610ba3b53eaf25b9980f397a74206fd0619d3382412fa17e618915de8295a75f`.

Browser online setup uses `online_install.py --project <dir> --fetch-sdk` to
download, digest-check and install only the pinned SignalFish addon directory.
The online scene reports setup guidance instead of the missing-SDK prompt once
those SDK files are installed; the missing-SDK screen remains unchanged without
them.

| Engine | Commands | Runtime files | Total files | Smoke duration |
| --- | ---: | ---: | ---: | ---: |
| Godot 4.3 | 2 | 107 | 157 | 5046 ms |
| Godot 4.7.2 | 2 | 107 | 157 | 3605 ms |

The durations above were measured on 2027-01-01 in the devcontainer; they are
host-specific observations, not a CI threshold.

## Performance scorecard

[Session hot-path measurements](experiments/session-hot-path-performance.md)
own the commands, workload shapes, checksums and published numbers. The
current published baseline is host-specific and was measured on 2026-12-26:

| Engine | Steady p50 us (2 / 4 / 8) | Rollback p50 us (2 / 4 / 8) | Codec p50 us (2 / 4 / 8) |
| --- | --- | --- | --- |
| Godot 4.7.2 | 29.3 / 39.2 / 60.5 | 45.5 / 62.1 / 91.9 | 16.5 / 19.7 / 25.2 |
| Godot 4.3 | 41.8 / 55.4 / 78.4 | 65.4 / 86.5 / 116.3 | 20.9 / 23.3 / 31.4 |

`make product-scorecard GODOT=/path/to/godot` refreshes the onboarding and
hot-path JSON receipts under `.cache/reference/results/`. The qualification
matrix and nightly `models` job both run the onboarding smoke and hot-path
scorecard on the two pinned engines. Any measured optimization updates the
report, this table and the owning performance issue with the same canonical
checksums.

The same receipts report p95 us (the shared-host slowest sample of each 15
sample workload; p99 equals p95 with 15 samples):

| Engine | Steady p95 us (2 / 4 / 8) | Rollback p95 us (2 / 4 / 8) | Codec p95 us (2 / 4 / 8) |
| --- | --- | --- | --- |
| Godot 4.7.2 | 30.1 / 40.1 / 64.9 | 48.3 / 66.2 / 95.3 | 17.5 / 20.5 / 26.4 |
| Godot 4.3 | 43.3 / 57.7 / 82.4 | 68.8 / 88.8 / 123.0 | 21.1 / 24.5 / 33.1 |

Path-specific allocation separation and 8,192-frame bounded-memory controls are
published in the same [hot-path report](experiments/session-hot-path-performance.md#allocation-separation-and-long-run-memory-control).
The standard workload retained 42,526–104,662 live bytes and 17–23 objects
after configuration on Godot 4.7.2, and 46,105–115,057 bytes and 17–23 objects
on Godot 4.3, below the configured 16 MiB budget. All 2/4/8-player long runs
kept the same first and last live bytes and object count while exercising wrap,
rollback and backpressure, with the published checksums unchanged.

## Product health review

Every ten merges, or after five consecutive runtime-free merges, run:

```sh
make product-health
```

The command reads the last ten merged commits and classifies changed paths.
`health: replan` means no recent merge changed shipped behavior or a
user-facing surface: pause feature and verification selection, then re-plan
scope with the repository owner instead of landing another audit PR.
