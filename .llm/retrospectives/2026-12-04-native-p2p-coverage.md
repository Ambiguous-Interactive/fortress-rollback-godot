# Native P2P coverage

## Work under review

Launch queue pilot session 2 selected #671. Main Gate run `47441731603`
passed at `2cf85243`. There were no open PRs and no blocked-by links for #671.
`python3 -B scripts/reference/inventory.py --release` exited 1 with
`Uncovered supported or deferred behavior blocks release: fortress:src/lib.rs::p2p-event-and-frame-surface`.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| A projected event can appear without the transition the witness intends to exercise. | Cold review found that the terminal checks could pass on a pre-contact desync, a first-step sync timeout, or metadata populated by a stopped retry. It also found that the interruption loop could accept a stale endpoint. | Require a confirmed startup before the checksum failure, timed silence before sync timeout, a healthy endpoint list before silence, and matching terminal observations before and after retry. |
| Portable test identity and installed extension evidence require different inputs. | `python3 -B -m unittest discover -s scripts/reference -p 'test_coverage*.py'` ran 43 tests and returned `OK`. The native P2P bundle control rejects a partial second run and changed archive bytes. | Record the installed-addon receipt boundary in [harness tooling facts](../knowledge/harness-tooling.md). |

## Prune ledger

The launch contract and plan link the executed audit in place of the
missing-coverage pointer. The pinned inventory keeps the Rust event
declarations and links the installed observations beside them.

## Outcome

Findings acted on. The full semantic audit remains open. #670 tracks the
browser launch matrix.
