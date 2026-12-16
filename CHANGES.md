# Changes

## Unreleased

### Added

- **M06A (Floating-point comparator & Protocol v2 `f64_bits`)**: Added `float-v1` in Pure MoonBit (`src/compare/float_cmp.mbt`) with overflow-safe `abs_tol`/`rel_tol`, configurable `nan` and `signed_zero` policies, canonical config digest/rule_id, Protocol v2 `f64_bits` IEEE 754 bit encoding/decoding (`adapters/protocol-v1.mjs`), strict resume identity validation, `replay --allow-comparator-change` with `comparator_diff`, and regression fixture fallback for non-exact comparators.
- **M06B (Normalized JSON comparator)**: Added `json-v1` in Pure MoonBit (`src/compare/json_cmp.mbt`) implementing strict RFC 8259 parsing, lone-surrogate and duplicate-key rejection (`invalid_output`), exact decimal normalization, Unicode scalar key ordering, RFC 6901 JSON Pointer diffs, and configurable depth/bytes/digits/exponent limits.
- **M07A (Structured differential generators)**: Added `sum-pair-v1` and `bytes-v1` wire generators (`src/gen/structured.mbt`) with single host-side `choices -> wire` generation, `choice_seeds` support, structured finding metadata (`choices_sha256`, `wire_sha256`, `generator_version`, `grammar_digest`), and deterministic replay directly from wire bytes.
- **M07B (Grammar-based generation & AST shrinking)**: Added `int-expr-v1` (`src/gen/expr.mbt`) with budget-aware AST generation (`max_depth=8`, `max_nodes=127`, `max_wire_bytes=4096`), independent parser, mod-65536 reference evaluator, AST mutator, and strictly-decreasing SHA-deduplicated AST shrinking wired into the host runner.
- **M08A (Multi-target coverage collection & attribution)**: Added `MultiCampaign` (`src/campaign/multi_campaign.mbt`), `cli/multi.mjs` (`multi` CLI subcommand), Protocol v2 per-target `target_id`/`layout_id`/`feature_ids` attribution namespaced by `(target_id, layout_id, local_feature_id)`, strict separation of comparison outcomes from exploration feedback, real JS V8 coverage test coverage, and fail-closed checks on missing coverage or layout drift.
- **M08B (Deterministic coverage-guided scheduling)**: Added opt-in `balanced-v1` scheduler alongside default `uniform-v1` with round-robin per-target queues, 1-in-5 uniform exploration, `(min_select_count, ascending wire SHA-256)` tie-breaking, order-invariant updates, and Checkpoint v2 (`schema_version: 2`) exact resume.
- **M01 (`f4ah6o/moon-fuzz/compare` & legacy golden tests)**: Added typed `Value`, `EvalOutcome`, `DiffKind`, `Failure`, deterministic SHA-256 `FailureKey` (`finding_id`), `exact-v1` comparator, full differential judgment table, and legacy API golden regression tests.
- **M02 (`f4ah6o/moon-fuzz/campaign` & `f4ah6o/moon-fuzz/bridge`)**: Added pull-based `Campaign` state machine (`next`/`submit`, `Confirm`/`Shrink`/`Verify` phases, `max_findings`, flaky quarantine, fail-closed `InfraError` handling, exact `snapshot`/`restore` with `Corpus::insert_verified`, and `differential`), plus a thin JS ESM bridge (`src/bridge`) and additive RNG/Mutator/Corpus state snapshot methods.
- **M03 (Host CLI, Protocol v1 adapter, and content-addressed store)**: Added `adapters/protocol-v1.mjs` (fresh-process line-JSON external Oracle protocol with timeouts and size limits), `cli/store.mjs` (`.moon-fuzz/<target_id>/` content-addressed objects, atomic checkpoints, SHA-256 verification, and resume identity checks), and `cli/main.mjs` (`run`, `diff`, `replay`).
- **M04 (`init`/`list`, automatic regression test generation, and `examples/diff-sum`)**: Added `cli/regression.mjs` (template-based MoonBit regression test generation with expected-value recomputation, escaping, idempotency, and no-overwrite safety), `init`/`list` CLI subcommands, and the complete `examples/diff-sum` demonstration project.
- **M05 (Cross-target consistency & CI integration)**: Added `cli/cross.mjs` (`cross` subcommand comparing `js`, `wasm`, and `wasm-gc` pairwise without majority voting), `examples/diff-sum/cross_driver`, `npm run test:e2e`, and updated `.github/workflows/ci.yml`.
- Structured generators package (`f4ah6o/moon-fuzz/gen`) with `Unstructured`, `Arbitrary` trait, and `Gen[T]` combinators, integrated into the root SDK via `fuzz_typed`, `fuzz_typed_with_feedback`, and `fuzz_arbitrary`.
- Pure MoonBit `@coverage.end()` probe dump parser and stateful `CoverageSession` (`f4ah6o/moon-fuzz/coverage`) with exact package selection, layout stability, and zero-reset verification, wired into `fuzz_with_coverage_dumps`.
- Pure MoonBit fuzzing library (`f4ah6o/moon-fuzz`) with deterministic SplitMix64 PRNG (`rng`), SHA-256 (`hash`), versioned byte-level mutator (`mutator`), content-addressed corpus and coverage tracker (`corpus`), delta-debugging byte shrinker (`shrink`), campaign SDK (`fuzz`, `fuzz_with_feedback`, `replay`), and executable demo CLI (`src/cmd/main`).
- Collect experimental MoonBit JS probe coverage for a selected package with `--guidance coverage` and `--coverage-package`. Collection failures are reported without discarding findings.

### Changed

### Fixed

- **M05.1 Review Findings (R1–R5)**:
  - **R1 (`cli/runner.mjs`)**: `replayFinding` now treats `reject` and `skipped` verdicts as `inconclusive` (exit 3) instead of `resolved` (exit 0) and merges exit codes strictly by priority `2 > 1 > 3 > 0`.
  - **R2 (`cli/cross.mjs`)**: `runCrossTarget` now records per-pair `matched`/`mismatched`/`skipped` counts, treats zero comparable pairs as `inconsistent` (exit 3), and rejects duplicate or fewer than 2 targets (exit 2).
  - **R3 (`cli/store.mjs`)**: `TargetStore.readFinding` now verifies hex/binary object integrity and recomputes canonical `finding_id` before any oracle or regression run.
  - **R4 (`cli/config.mjs`, `cli/runner.mjs`, `cli/regression.mjs`)**: Unified `resolveOracleCommand` across execution and identity hashing, incorporating `cwd`, `timeout_ms`, explicit `dependencies`, and `build_id` into campaign identity.
  - **R5 (`cli/runner.mjs`)**: Finding finalization now verifies minimized reproduction and `finding_id` in fresh processes, handles finalization `infra_error` with exit 2 without saving `confirmed` + `null` findings, and quarantines non-reproducing findings as `flaky`.

### Deprecated

### Removed

### Security

### Migration
