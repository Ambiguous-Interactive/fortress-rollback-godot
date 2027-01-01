# Install an addon candidate

Build an addon-only archive from a repository checkout with Python 3.12 or later:

```sh
python3 scripts/package_addon.py --output .cache/reference/packages/fortress-addon-candidate.tar
```

The command prints the archive's SHA-256 digest and file count. The uncompressed
tar contains only `addons/fortress_rollback/`, including the runtime GDScript,
script UIDs, MIT license, runtime notice and upstream MIT license. It excludes
examples, tests, downloaded SDKs, native extensions and development tools.
The explicit runtime script manifest in `scripts/package_addon.py` requires every
core, protocol and transport script. Unknown files, symlinks, special files and
missing or changed licenses fail the build. Paired script UIDs are optional.
Update the manifest when intentionally adding or removing runtime scripts. Existing output is replaced atomically after a successful build.

Archives use sorted paths, fixed permissions, zero timestamps and empty owner
names. Identical source bytes produce identical archives, regardless of source
file timestamps, permissions or checkout location. A candidate identifies source
bytes; it does not establish a supported release or complete A5.

## Install in a game

Extract the archive at the root of a Godot 4.3 or later project:

```sh
tar -xf fortress-addon-candidate.tar -C /path/to/game
```

The resulting path must be `res://addons/fortress_rollback/`. No editor plugin
activation, autoload, Rust toolchain, C# support or native extension is required.
Start with the [integration guide](integration.md) and
[peer session guide](peer-session.md).

The archive includes optional SignalFish adapters. Every adapter parses without
installing the SignalFish SDK. A game using those adapters must supply the SDK
objects described in [SignalFish membership](signalfish-membership.md).
For a complete online example with its separate SDK installation, follow the
[online example guide](online-example.md). The SDK and its license are not
redistributed in this archive. The [supported features](supported.md) page
states what the shipped addon supports and what it deliberately does not.

To create a clean project with the archived addon and the offline, integration,
peer, spectator and online examples, run this from the same checkout that built
the archive:

```sh
python3 scripts/reference/clean_project.py --project /path/to/new-project \
  --addon-archive .cache/reference/packages/fortress-addon-candidate.tar
```

The command refuses a nonempty destination and checks that the archive matches
the checkout runtime files before writing. It writes only runtime addon files,
the five examples (offline, integration, peer, spectator and online), a minimal
project and a production Web export preset. The project opens the offline
sync-test by default. Pass `--main-scene res://examples/online/online.tscn` to
open and export the online example after installing the pinned SDK. The online
scene opens with SignalFish installation guidance; its replay and diagnostic
viewers need no server or SDK.

## Verify a candidate locally

Run the clean-project audit from the same checkout:

```sh
python3 scripts/reference/package_audit.py \
  --godot /path/to/godot \
  --output .cache/reference/packages/verified
python3 scripts/reference/test_package_audit.py --godot /path/to/godot -v
python3 -m unittest discover -s scripts/reference -p 'test_package*.py' -v
```

The audit builds `fortress-addon-candidate.tar`, verifies the archived bytes,
then extracts them into a temporary Godot project. That project contains only
the installed addon, minimal project settings and the audit script. It loads
every runtime script without the SDK, advances one local driver tick, runs
70 frames between two byte peers, exchanges checksum and quality messages,
checks terminal timeout behavior, and records three status-sensitive confirmed spectator frames.
The spectator smoke refuses local input, waits for missing host data, exports a
captured final boundary, and validates the portable recording through both callback
and expert replay. Independent expected game states cover disconnected status.

`package-audit.json` records success, archive and engine hashes, and archive
paths. `clean-addon.log` records engine output. A failure clears the prior
success receipt. One negative control adds a missing SDK preload to an existing adapter. Another
disables final replay validation in the installed addon. Both must fail the clean
audit, clear prior success evidence and pass again after repair.
The builder tests also verify reproducibility under changed host metadata and
reject missing scripts or transport families, native files, orphan UIDs and
development scripts.

The onboarding smoke can stage the built archive instead of the source snapshot:

```sh
make onboarding-smoke GODOT=/path/to/godot \
  ARCHIVE=.cache/reference/packages/fortress-addon-candidate.tar
```

It runs every playable example, the online missing-SDK screen, the offline
replay and diagnostic viewers, and the integration loop in the clean project
and reports `archive_sha256` in the receipt.

CI runs packaging controls and the clean audit with the pinned minimum and
current engines. The audit does not verify native platform exports, browser
networking, public hosting or the remaining [release gates](../PLAN.md).
