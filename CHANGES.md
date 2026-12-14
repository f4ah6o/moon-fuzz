# Changes

## Unreleased

### Added

- Pure MoonBit fuzzing library (`f4ah6o/moon-fuzz`) with deterministic SplitMix64 PRNG (`rng`), SHA-256 (`hash`), versioned byte-level mutator (`mutator`), content-addressed corpus and coverage tracker (`corpus`), delta-debugging byte shrinker (`shrink`), campaign SDK (`fuzz`, `fuzz_with_feedback`, `replay`), and executable demo CLI (`src/cmd/main`).
- Collect experimental MoonBit JS probe coverage for a selected package with `--guidance coverage` and `--coverage-package`. Collection failures are reported without discarding findings.

### Changed

### Fixed

### Deprecated

### Removed

### Security

### Migration
