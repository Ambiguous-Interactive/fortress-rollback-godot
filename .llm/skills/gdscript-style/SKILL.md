---
name: gdscript-style
description: "GDScript 2.0 conventions for this repo: static typing, naming, signals, autoload policy, error handling, file layout. Use when writing or reviewing any GDScript file."
metadata:
  category: feature
---

# GDScript Style

Boring, typed, reviewable GDScript. The formatter is GDQuest's `gdscript-formatter`,
digest-pinned in `docs/reference/pins.json`. It reads the 180-column limit and tab
indentation from `.editorconfig`.

## Typing

- **Static typing everywhere**: parameter types, return types, typed arrays
  (`Array[int]`), typed dictionaries where available. `Variant` needs a
  comment explaining why.
- Initialize a typed array explicitly before assigning an optional branch.
  Godot 4.3 can treat an empty literal in a conditional expression as an
  untyped array, then reject the assignment at runtime.
- Prefer `class_name` for anything reused; keep one class per file and name
  the file after the class (`session_events.gd` holds `class_name
  SessionEvents`).
- Headless test runs skip the editor import, so `class_name` is not global.
  Reference other scripts through `preload` constants. A script builds its own
  instances with `get_script().new()` and returns `RefCounted`, not its own name.
  On Godot 4.3, `PackedByteArray([...])` is not a constant expression; use a
  `String` constant and convert it at runtime.
- A lambda captures a local variable by value, so a counter that the lambda
  must advance needs a member variable or an array, not a captured local.
- Use `@onready` (not `_ready` assignments) for node refs; prefer `%` unique
  names over long `get_node("A/B/C")` chains.

## Naming

| Thing | Convention | Example |
| --- | --- | --- |
| Files | `snake_case.gd` | `input_serialization.gd` |
| Classes | `PascalCase` | `RollbackSession` |
| Functions/variables | `snake_case` | `advance_frame` |
| Constants | `CONSTANT_CASE` | `MAX_PREDICTION_FRAMES` |
| Signals | `past_tense` | `frame_rolled_back`, `desync_detected` |
| Booleans | `is_/has_/can_` prefix | `is_predicted` |

## Architecture

1. **Autoloads are guilty until proven innocent.** An autoload is hidden
   global state: it breaks determinism-by-construction (tests can't isolate
   it) and replay (state not captured). Allowed for: logging/UI facades.
   Forbidden for: anything the simulation can observe.
2. **Simulation vs presentation split**: `sim/` classes must not import or
   reference `Node`, `SceneTree`, or any engine singleton; they are pure
   `RefCounted`/`Object` data + logic. Presentation reads from the sim and
   never writes to it except through documented input entry points.
3. **Signals are events, not control flow inside a tick.** Emits happen at
   tick end (see rollback-fundamentals).
4. **Error handling**: fail loudly (`push_error` + error code return). No
   silent `if not x: return` swallows in session paths. Never `assert()` for
   runtime validation — asserts vanish in release templates.

Owned `RefCounted` callback graphs must not keep strong back-references. Use a
`WeakRef` when a game or test fixture refers back to its owning driver/session.
Scenes that own a match or playback must retire it on exit; freeing a Node does not
terminate retained `RefCounted` players, drivers or request views. Test retained handles after teardown.
Scene physics loops must retry temporary `BUSY` results after ownership releases; a controller's safe refusal must not become a permanent scene stop.
Paused scenes must refresh control readiness and committed terminal status even when they skip simulation service.
Temporary ownership must not overwrite clean completion or failure; show waiting separately and retain terminal control gates after ownership releases.
Local inspection focus pauses must preserve accepted callback work and require explicit resume.
Dense example controls should retain readable text size in short windows; scroll controls separately from fitted game drawing.
Verify actual pointer reachability after scrolling, including wheel events over selectors, in a deferred live scene.
Opening an in-application replay chooser needs the same pause; a modal dialog does not imply application focus loss. Cancel and rejected selections preserve pause.
Defer guarded playback mutations until ownership releases and bind that deferral to the exact player lifetime.
Include queued automatic resume after internal navigation; an inactive play flag alone does not prove playback stays paused.
At accelerated playback rates, apply deferred pauses before starting another frame request after the active owner releases.
Keep this local UI policy separate from live network servicing.
Display temporary `BUSY` ownership as waiting, separately from terminal failure, for live matches and replay.
When forwarding failure, retain the originating callback kind, frame and first terminal cause; a facade may return only generic termination.
Commit scene presentation resets only after the owning controller accepts replacement; `BUSY` preserves effect pulses and deduplication frontiers.
Engine resource-leak errors fail verification even if structured assertions pass.
Validate bounded view status separately from callback success and capture it before
expiration. A matching checksum cannot make a failed snapshot write successful.
Public view constructors also need backing-array shape checks before indexing metadata or copying caller buffers;
ordinary engine-created views can hide malformed-constructor failures. Preserve destinations on rejection.
Validate value domains too when scalar reads reserve error sentinels; successful owned and scalar reads must agree.
Validate integer controller inputs before converting to byte arrays: narrowing can silently turn invalid values into valid buttons.
Reject before polling clocks, retaining samples or changing composed controller state.
Validate callback checksum width before encoding diagnostics; a typed `SaveResult`
does not constrain its contained byte array.
Check callback argument counts at configuration before replacing an active game.
Preserve overridable method signatures, including optional arguments. Give a new
call shape its own method and share the implementation. Compile a suite that
loads the existing subclasses before starting a browser witness.
An internal fast path for a public virtual method should apply only to the built-in script.
Follow virtual calls inside the fast path too. Exercise subclass overrides through
the same caller on success and failure, including terminal events.
Method existence alone does not prove a two-argument invocation is valid; accept
additional optional parameters. Reject incompatible reflected built-in parameter types,
but preserve valid Object/RefCounted/Variant views. Compare named script annotations with
the actual supplied view script and its ancestors. Godot may erase script annotations
to RefCounted; those erased types cannot be validated from metadata. Test actual
dispatch as well as rejection, including swapped reader/writer/input views on each pin.
A public `RefCounted` configuration parameter does not validate its properties. Check the owning script type
before property access; resolve scripts at runtime when a preload would create a dependency cycle.
Capture dynamic application callback returns as `Variant`, then validate the exact
contract before typed assignment or boolean use. An engine type error can bypass
guard release; coercion can accept malformed success values. Route rejected
returns through normal failure acknowledgement and test that guards release.

Keep owned diagnostic snapshots out of internal scalar hot paths. A narrow value getter can preserve current-read timing without copying or exposing mutable state.

For bounded native file reads, pass the captured checked length to `get_buffer`; a fresh metadata query can observe growth after the cap check.

## File Hygiene

- Soft target: keep `.gd` files under 300 lines, same as the harness cap.
  Extract subsystems rather than growing a god class.
- No cyclic `preload`; dependencies flow one direction:
  `presentation -> session -> sim`.
- Improve names before adding comments. Keep only non-obvious reasons or
  constraints; retain required determinism explanations. Follow
  [user-copy](../user-copy/SKILL.md) for comments and public API docs.

## Formatting / Linting

```sh
make format-gd  # rewrite; refuses rewrites that change code structure
make lint-gd    # fail on unformatted files or lint findings
```

Both targets cover every tracked GDScript file; `FILES="a.gd b.gd"` limits them.
The git hook checks staged GDScript without using the network: it skips the
formatter's checks until the devcontainer setup or `make lint-gd` downloads the
pinned build. The Gate runs `make lint-gd` and `make compile-gd`, which compiles
every script under both pinned engines.
Format-on-save runs the same pinned build with the same settings. The
`private-access` rule is off: session helpers read their host's state through
the host argument.

The formatter can join a wrapped call into a line over 180 columns, and a hand
re-wrap does not survive the next format. Store part of the expression in a
typed local instead.

An inline lambda inside an `if` condition joined with `and`/`or`, or inside a
conditional expression, formats into code Godot cannot parse, and
`--verify-structure` does not catch it. Name the lambda in a `Callable` local
first, and run `make compile-gd` and `make test-godot` after a large rewrite;
see [gdscript-formatter](../../knowledge/gdscript-formatter.md).

Do not combine `await` with `and`/`or` in one expression. When such a line is
too long, the formatter writes `await (f() or g())`, which awaits the whole
condition. Store the awaited value in a typed local, then test the local;
`make lint-gd` rejects every `await (`. A group Godot needs, as in
`await (a if c else b)`, goes in a typed local too; await the local.

Suppress a finding with `# gdlint-ignore <rule>` at the end of its line, or
`# gdlint-ignore-next-line <rule>` above it; separate rules with commas. Give
the reason in a comment nearby unless the line shows it, as an enum or type
alias such as `const Code = Types.Code` does. gdtoolkit's `# gdlint: disable=`
has no effect.

Related: [determinism](../determinism/SKILL.md),
[rollback-fundamentals](../rollback-fundamentals/SKILL.md).
