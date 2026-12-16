# Changes

## Unreleased

### Added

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

### Deprecated

### Removed

### Security

### Migration
