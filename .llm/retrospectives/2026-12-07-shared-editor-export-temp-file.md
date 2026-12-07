# Retrospective: 2026-12-07 shared editor export temp file

## Work Under Review

- Scope: 12 files, +771/-13 — `scripts/reference/editor_temp.py` (new),
  `godot_smoke.py`, `owned_process.py`, `run.py`, `ownership_probes.py`,
  29 new tests, two doc files and one knowledge file.
- Trigger: incident (a required CI cell failed), external knowledge (three
  pinned engine sources), and many corrections (eleven review rounds).
- Evidence base: `make gate`, `make lint-source`, the full reference suite
  (56 files), the six-cell admission lane on both pins, a preload control
  with real exports, a mutation campaign, and one fresh-context adversarial
  review.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A reproducible CI failure is not proved by the log alone: the same remove error could come from a shared path or a stuck cleanup. Reading the three pinned engine sources and one `strace` separated "removal is in-engine" from "the path is shared". | technique | `editor_export_platform.cpp` `remove_file_or_error(engine_cfb)`; `os_unix.cpp` returns `"/tmp"`; `strace` shows the rename, read and unlink of one path. |
| 2 | A one-millisecond race cannot be reproduced by repetition; it must be widened. A preload shim that delays only the two syscalls on the contended path reproduced both failure modes deterministically and proved the fix. | technique | `tempshim.c` + `locked_control.py`: raw arm shipped the peer's project name and exited 1; locked arm gave each PCK its own name. |
| 3 | A `flock` belongs to the open file description, so a lock held by a harness dies with it. Passing the descriptor to the child is what keeps it held through the work. | technique | Parent holds, passes the fd, is `kill -9`ed; a probe is blocked until the child dies. |
| 4 | Eleven review rounds produced twenty-one findings. Only the fresh-context adversarial round found the FIFO hang and the acquisition-window unlink; the bot rounds found mostly documentation and mock defects. A review loop that only reads prose will miss hostile-name classes. | rule | The adversarial report's CONFIRMED 1 and 2; each bot round's finding list. |
| 5 | A test can pass for reasons the author did not intend, and only mutation reveals it. Two tests survived their own mutation and had to be rebuilt: an inode-reuse assertion and a "creator crash" test that never crashed a creator. | technique | `inode_reuse: SURVIVED` → replaced by a three-process conflict test; `non_atomic_publish` only started failing after the crash test killed a real creator. |
| 6 | A per-account lock directory is the wrong shape for one contended path. The `host_capacity` lease is per UID because it serializes the machine, but a lock over `/tmp/tmpproject.binary` must be derivable by every process that opens that file. | fact | Three review rounds on the same finding; fixed by `/tmp/tmpproject.binary.lock`. |
| 7 | An age-based cleanup of scratch files cannot tell a paused creator from a dead one, and removing a live creator's staged file breaks its publish. Cheaper to leave an inert file. | fact | `test_a_paused_creator_is_never_swept`; the hour-based sweep was reverted. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded the per-pin temp-path resolution, the flag set, the descriptor pass-through, the hostile-name results and the inode recheck, each with its measurement. | `../knowledge/editor-tooling.md` | `make lint-llm`; a sweep for retired strings finds none |
| 2 | Corrected the knowledge row that still described a superseded holder message and named a deleted test. | `../knowledge/editor-tooling.md` | CodeRabbit found it; `rg` for the old wording returns 0 |
| 3 | Pinned every guard with a mutation that kills its test — 12 guards in `test_editor_temp.py`. | `scripts/reference/test_editor_temp.py` | Kill list in the PR body and the commit bodies |
| 4 | Stated the one limit the code cannot close: a removal after acquisition is not distinguishable by name. | `editor_temp.py` docstring, `../knowledge/editor-tooling.md`, PR body | Recorded, not claimed fixed |

## Prune Ledger

- Retired: the per-account lock path (superseded by the beside-the-file lock);
  the `STALE_SCRATCH_SECONDS` sweep (proved unsafe); the "record is not
  writable here" message (superseded by `Last recorded holder`).
- Merged: two knowledge rows about the holder record became one.
- Fixed at source: the holder row that contradicted the code; the test name it
  cited no longer exists.
- Verify-on-touch: re-ran `rg` for every retired string; 0 hits. Re-ran the
  engine `--help` flag probe on both pins.

## Outcome

Retro: findings-acted
