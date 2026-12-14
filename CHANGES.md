# Changes

## Unreleased

### Added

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
