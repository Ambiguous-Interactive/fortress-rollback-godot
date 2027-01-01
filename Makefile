.PHONY: replay-probes p2p-probes drop-history-probes handshake-probes spectator-model formal-controls queue-probes oracle-probes test-oracle
.PHONY: hot-path-probes representation-probes lint-source format-gd lint-gd compile-gd hooks lint-llm test-llm
.PHONY: test-reference reference-baseline llm-index llm-index-prune pre-commit suite-inventory
.PHONY: godot-check test-godot test-focus test-changed gate prune prune-apply disk scratch
.PHONY: onboarding-smoke product-scorecard product-health check-journeys

PY ?= python3
GODOT ?= godot
CATEGORY ?= unit
SUITE ?=
FILTER ?=

## Enforce the 180-character maximum across repository source files
lint-source:
	$(PY) scripts/check_source_line_lengths.py

## Format GDScript with the pinned gdscript-formatter; FILES="a.gd b.gd" limits it to those files
format-gd:
	$(PY) scripts/gdscript_format.py format $(FILES)

## Fail when GDScript needs formatting or has lint findings; FILES="a.gd b.gd" limits it to those files
lint-gd:
	$(PY) scripts/gdscript_format.py check $(FILES)

## Compile every GDScript file under both pinned engines in a project copy; probe scripts compile in a probe layout
compile-gd:
	$(PY) scripts/gdscript_compile.py

## Install git hooks (sets core.hooksPath to .githooks/)
hooks:
	git config core.hooksPath .githooks
	@echo "Installed hooks: commits now run the .llm harness and staged GDScript checks."

## Report reclaimable machine-local caches and scratch; delete nothing
prune:
	$(PY) scripts/prune_caches.py

## Delete reclaimable machine-local caches and scratch (cited evidence is never removed)
prune-apply:
	$(PY) scripts/prune_caches.py --apply

## Report how much disk the machine-local caches and scratch occupy
disk:
	@echo "repository cache:"; du -sh .cache 2>/dev/null || true
	@echo "session progress:"; du -sh progress 2>/dev/null || true
	@echo "container scratch:"; du -sh /tmp 2>/dev/null || true
	@echo "reclaimable:"; $(PY) scripts/prune_caches.py --scope workspace | head -n 1

## Validate the developer journey scorecard in docs/user-journeys.md
check-journeys:
	$(PY) scripts/check_user_journeys.py

## Run the clean-project onboarding smoke on a pinned engine (ARCHIVE=tarname uses a built addon archive)
onboarding-smoke:
	$(PY) scripts/reference/onboarding_smoke.py --godot $(GODOT) $(if $(ARCHIVE),--archive "$(ARCHIVE)")

## Refresh onboarding and hot-path scorecard receipts on a pinned engine
product-scorecard:
	@mkdir -p .cache/reference/results
	@printf '{"passed": false, "failure": "in_progress"}\n' > .cache/reference/results/onboarding-smoke.json
	@printf '{"passed": false, "failure": "in_progress"}\n' > .cache/reference/results/hot-path-scorecard.json
	$(PY) scripts/reference/onboarding_smoke.py --godot $(GODOT) --output .cache/reference/results/onboarding-smoke.json
	$(PY) scripts/reference/hot_path_scorecard.py --godot $(GODOT) --output .cache/reference/results/hot-path-scorecard.json

## Classify the last ten merged commits; health=replan pauses selection
product-health:
	$(PY) scripts/product_health.py --count $(or $(COUNT),10)

## Create a scratch copy of the working tree without its caches (scratch=<name>)
scratch:
	$(PY) scripts/scratch_workspace.py create $(or $(SCRATCH),session)

## Validate the entire .llm harness (lengths, index, stubs, meta-lint)
lint-llm:
	$(PY) scripts/llm/check_llm_file_lengths.py
	$(PY) scripts/llm/generate_llm_index.py --check
	$(PY) scripts/llm/generate_skill_stubs.py --check
	$(PY) scripts/llm/lint_llm_instructions.py

## Run the harness tooling self-tests
test-llm:
	$(PY) scripts/parallel_unittests.py --start-dir scripts/tests --top-level scripts --jobs 4

## Reference fetch/inventory negative controls (no network or downloaded tools)
test-reference:
	$(PY) scripts/parallel_unittests.py --start-dir scripts/reference

## Offline scenario/trace and process-receipt negative controls
test-oracle:
	$(PY) scripts/parallel_unittests.py --start-dir scripts/oracle

## Actual pinned Rust and production Godot queue comparison
queue-probes:
	$(PY) scripts/oracle/queue_launch.py --godot $(GODOT)

## Actual pinned upstream P2P gameplay over injected packet faults
p2p-probes:
	$(PY) scripts/oracle/p2p_launch.py --godot $(GODOT)

## Actual pinned upstream and Godot original-history donor recovery
drop-history-probes:
	$(PY) scripts/oracle/drop_history_launch.py --godot $(GODOT)

## Actual pinned SyncLayer and session-engine global-floor comparison
sync-floor-probes:
	$(PY) scripts/oracle/sync_floor_launch.py --godot $(GODOT)

## Actual pinned upstream P2P handshake and production Godot byte endpoint
handshake-probes:
	$(PY) scripts/oracle/handshake_launch.py --godot $(GODOT)

## Pinned upstream SpectatorSession model and its unsafe-mutant control
spectator-model:
	$(PY) scripts/oracle/spectator_launch.py --godot $(GODOT)

## The four registered upstream TLA+ controls, each with its named counterexample
formal-controls:
	$(PY) scripts/oracle/formal_controls.py --offline

## Actual pinned upstream replay and production Godot playback
replay-probes:
	$(PY) scripts/oracle/replay_launch.py --godot $(GODOT)

## Actual upstream sync-test traces and independent canonical history
oracle-probes:
	$(PY) scripts/oracle/launch.py --godot $(GODOT)

## Measured session hot path, snapshot copy and codec cost
hot-path-probes:
	$(GODOT) --headless --path . --script scripts/benchmark_session_hot_path.gd

## Fail-closed native GDScript tests, repeated in fresh processes
test-godot:
	$(PY) scripts/run_godot_tests.py --godot $(GODOT) --timeout 180

## Fastest local loop: only suites that load files changed since BASE (default origin/main); any untraced change runs all
BASE ?= origin/main
test-changed:
	$(PY) scripts/run_godot_tests.py --godot $(GODOT) --category $(CATEGORY) --timeout 120 --changed $(BASE)

## Focused local iteration, preserving both fresh-process and in-process repetitions
test-focus:
	$(PY) scripts/run_godot_tests.py --godot $(GODOT) --category $(CATEGORY) $(if $(SUITE),--suite $(SUITE)) $(if $(FILTER),--filter $(FILTER))

## Minimum/current native and exported-Web representation and protocol checks
representation-probes:
	$(PY) scripts/reference/ownership_probes.py --web

## Pinned upstream reference tests, repeated with explicit seed and feature flags
reference-baseline:
	$(PY) scripts/reference/run.py --setup-rust
	FORTRESS_REQUIRE_PINNED_SOURCE=1 $(PY) -m unittest scripts/reference/test_pinned_v6_fixture.py

## Regenerate the skills index + agent discovery stubs (after .llm edits)
llm-index:
	$(PY) scripts/llm/generate_llm_index.py --write
	$(PY) scripts/llm/generate_skill_stubs.py --write

## Regenerate AND remove orphaned stub directories
llm-index-prune:
	$(PY) scripts/llm/generate_llm_index.py --write
	$(PY) scripts/llm/generate_skill_stubs.py --write --prune

## Everything the pre-commit hook runs
pre-commit: lint-source lint-gd lint-llm test-llm

## Guard selected-suite case declarations against the ownership inventory
suite-inventory:
	$(PY) -m unittest discover -s scripts/reference -p test_ownership_probes.py -k test_selected_suite_declarations_match_inventory

## Fast pre-push loop: the harness checks plus only suites affected by changes
## since BASE (default origin/main). The minimum bar before every push; the
## Gate workflow runs the same selection in CI.
gate: pre-commit compile-gd suite-inventory test-changed

## Import the Godot project headless; it does not compile scripts, so a syntax error passes (see compile-gd)
godot-check:
	godot --headless --path . --import
