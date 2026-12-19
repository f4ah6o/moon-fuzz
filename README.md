# moon-fuzz

A Pure MoonBit fuzzing library, differential testing engine, and coverage-guided
campaign state machine, with a Node.js host CLI for process-isolated external
oracles, atomic checkpoint/resume, automatic MoonBit regression test generation,
and cross-target (`js`, `wasm`, `wasm-gc`) consistency verification.

## Pure MoonBit Fuzzing Library (`f4ah6o/moon-fuzz`)

The root module (`moon.mod`, `source = "src"`) provides a zero-dependency Pure
MoonBit fuzzer that runs on `wasm-gc`, `wasm`, and `js` targets:

| Package | Responsibility |
| --- | --- |
| `f4ah6o/moon-fuzz` | Public SDK (`FuzzVerdict`, `FuzzConfig`, `FuzzFinding`, `FuzzReport`, `fuzz`, `fuzz_with_feedback`, `fuzz_typed`, `fuzz_typed_with_feedback`, `fuzz_arbitrary`, `fuzz_with_coverage_dumps`, `differential`, `replay`, hex helpers) |
| `f4ah6o/moon-fuzz/compare` | Typed comparable `Value`, `EvalOutcome`, `DiffKind`, `FailureKey` (SHA-256 `finding_id`), `exact-v1` comparator, and full differential judgment table |
| `f4ah6o/moon-fuzz/campaign` | Pull-based `Campaign` state machine (`next`/`submit`, confirm, shrink, verify, `max_findings`, flaky quarantine, `InfraError` fail-closed handling, exact `snapshot`/`restore`, and `differential`) |
| `f4ah6o/moon-fuzz/bridge` | Thin JS ESM bridge exposing the Pure MoonBit `Campaign` and `compare` engine to the Node.js CLI |
| `f4ah6o/moon-fuzz/rng` | Versioned deterministic 64-bit SplitMix64 PRNG (`ALGORITHM_VERSION = 1`) with snapshot/restore state accessors |
| `f4ah6o/moon-fuzz/hash` | Pure MoonBit SHA-256 (`sha256`, `sha256_hex`) |
| `f4ah6o/moon-fuzz/mutator` | Deterministic byte-level mutator (`MUTATOR_VERSION = 1`: `BitFlip`, `ByteReplace`, `ByteInsert`, `ByteDelete`, plus stacked havoc mutations) |
| `f4ah6o/moon-fuzz/corpus` | Content-addressed byte corpus (SHA-256 deduplication, integrity verification, deterministic sorted listing) and `CoverageTracker` |
| `f4ah6o/moon-fuzz/shrink` | Deterministic delta-debugging and byte-simplification shrinker preserving the original witness |
| `f4ah6o/moon-fuzz/gen` | Structured generators (`Unstructured`, `Arbitrary` trait, `Gen[T]` combinators: `map`, `flat_map`, `int_range`, `one_of`, `array_of`, `ascii_string`, `bytes_of`, `option_of`, `pair`) |
| `f4ah6o/moon-fuzz/coverage` | Pure MoonBit `@coverage.end()` dump parser (`parse_dump`) and stateful `CoverageSession` enforcing exact package selection, layout stability, and zero-reset checks |
| `f4ah6o/moon-fuzz/cmd/main` | Executable demo running coverage-guided and structured fuzzing campaigns |

### Quick start (Pure MoonBit)

```sh
moon check
moon test --target wasm-gc
moon test --target wasm
moon test --target js
moon run src/cmd/main
```

Example usage inside a MoonBit package:

```moonbit
// Raw byte fuzzing
let report = @fuzz.fuzz(
  fn(input : Bytes) -> @fuzz.FuzzVerdict {
    if input.length() > 0 && input[0] == b'!' {
      Fail("found bang")
    } else {
      Pass
    }
  },
  seeds=[b"hello"],
  config=@fuzz.FuzzConfig::new(seed=2026UL, max_iterations=1000),
)

// Structured fuzzing with Gen[T] combinators
let pair_gen = @gen.pair(@gen.int_range(0, 100), @gen.int_range(0, 100))
let typed_report = @fuzz.fuzz_typed(
  pair_gen,
  fn(p) { if p.0 + p.1 > 150 { Fail("sum > 150") } else { Pass } },
)
```

## Differential Fuzzing CLI & `examples/diff-sum` Walkthrough

The Node.js host CLI (`cli/main.mjs`, Node.js 20+) drives the compiled Pure
MoonBit `Campaign` bridge against process-isolated Protocol v1 external oracles,
stores verified artifacts under `.moon-fuzz/<target_id>/`, generates standalone
MoonBit regression tests from project templates, and verifies cross-target
consistency across `js`, `wasm`, and `wasm-gc`.

### Install the CLI

With Node.js 20+ and [moon-binstall](https://github.com/f4ah6o/moon-binstall)
on macOS or Linux (arm64 or x86_64), run:

```sh
moon binstall f4ah6o/moon-fuzz
moon-fuzz --help
moon fuzz list --config moon-fuzz.json
```

The executable includes the compiled MoonBit bridge. Use `moon-fuzz` or
`moon fuzz` in place of `node cli/main.mjs` below. Run `moon-fuzz init` to
create a starter config and replace its example paths with your own oracles
and templates. The `cross` command also requires the MoonBit toolchain.

Maintainers can run **Release CLI** on `main` to create a GitHub Release
tagged with the current `moon.mod` version after testing the bundled CLI.
Run this once per version, separately from publishing the library.

### Commands from a checkout

```sh
npm run build:bridge
node cli/main.mjs init
node cli/main.mjs list --config examples/diff-sum/moon-fuzz.json
node cli/main.mjs diff sum --config examples/diff-sum/moon-fuzz.json --seed 2026 --iterations 100
node cli/main.mjs replay sum --config examples/diff-sum/moon-fuzz.json --run <RUN> --finding <ID> --input both
node cli/main.mjs regression generate sum --config examples/diff-sum/moon-fuzz.json --run <RUN> --finding <ID> --out <DIR>
node cli/main.mjs cross sum --config examples/diff-sum/moon-fuzz.json --targets js,wasm,wasm-gc --run <RUN>
node cli/main.mjs run sum --config examples/diff-sum/moon-fuzz.json --resume <RUN>
```

### Exit codes

Priority order: `2 > 1 > 3 > 0`.

- `0`: completed with no confirmed diff (or regression test generated / replay resolved)
- `1`: confirmed differential mismatch or cross-target divergence detected
- `2`: configuration, protocol, integrity, or execution/infrastructure error
- `3`: flaky findings only or zero comparable cases

### End-to-End Verification (`examples/diff-sum`)

`examples/diff-sum` demonstrates the complete M01–M05 workflow on a 2-byte
unsigned sum reference vs. an 8-bit truncating candidate:

1. Evaluates seeds `0102` and `ffff`, detects `510` vs. `254` (`property_id=sum.u8`, `kind=value_mismatch`, `rule_id=exact-v1`), confirms 2x, shrinks deterministically to `01ff` (`256` vs. `0`), and verifies 2x.
2. Replays both original (`ffff`) and minimized (`01ff`) inputs in fresh processes.
3. Generates a standalone `moon test` from `examples/diff-sum/regression.mbt.tmpl`, verifying it fails on the assertion in the buggy implementation and passes once fixed.
4. Runs the fixed input set across `js`, `wasm`, and `wasm-gc` and verifies pairwise agreement (plus single-backend divergence pinpointing).

Run the full automated suite:

```sh
npm run build:bridge
npm test
npm run test:e2e
```

## P0 Node.js Runner & Experimental JS Coverage

The `poc/` directory retains the early P0 experiment that runs one supplied
input against one JS target in a fresh Node.js process.

### Prerequisites (P0 Node.js Runner)

- Node.js 20 or later.
- For the MoonBit P0 example and acceptance tests (`examples/moonbit`), MoonBit
  toolchain and core `0.10.17+d971670cd` (moon `0.1.20261023`, commit `3778465`):

  ```sh
  curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash -s -- '0.10.17+d971670cd'
  export PATH="$HOME/.moon/bin:$PATH"
  ```

### P0 Tests

```sh
npm test
npm run test:moonbit
```

## Publishing to Mooncakes

Maintainers can run **Publish to Mooncakes** from GitHub Actions on `main`.
Configure the `MOONCAKES_CREDENTIALS` Actions secret with the Mooncakes
credentials JSON. The workflow needs permission to push version bumps to `main`.

Choose `none` to publish the version in `moon.mod`, including a retry after
a successful version commit. The default `patch`, or `minor` or `major`,
increments the version, runs checks and tests, then pushes the version
commit before publishing. The Mooncakes archive excludes the CLI and examples.

## Implementation planning

The repository-local [implementation roadmap](https://github.com/f4ah6o/moon-fuzz/blob/main/issues/open/20261029-js-fuzzing-roadmap.md)
tracks historical P0 research issues alongside the M01–M05 Pure MoonBit v1
implementation mapping.
