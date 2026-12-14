# moon-fuzz

A Pure MoonBit fuzzing library and coverage-guided campaign engine, with an
accompanying Node.js P0 process-isolation runner for compiled MoonBit JS targets.

## Pure MoonBit Fuzzing Library (`f4ah6o/moon-fuzz`)

The root module (`moon.mod`, `source = "src"`) provides a zero-dependency Pure
MoonBit fuzzer that runs on `wasm-gc`, `wasm`, and `js` targets:

| Package | Responsibility |
| --- | --- |
| `f4ah6o/moon-fuzz` | Public SDK (`FuzzVerdict`, `FuzzConfig`, `FuzzFinding`, `FuzzReport`, `fuzz`, `fuzz_with_feedback`, `fuzz_typed`, `fuzz_typed_with_feedback`, `fuzz_arbitrary`, `fuzz_with_coverage_dumps`, `replay`, hex helpers) |
| `f4ah6o/moon-fuzz/rng` | Versioned deterministic 64-bit SplitMix64 PRNG (`ALGORITHM_VERSION = 1`) |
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

For coverage-guided exploration, pass either `(FuzzVerdict, Array[Int])` to
`@fuzz.fuzz_with_feedback`, or connect real `@coverage.end()` dumps directly via
`@fuzz.fuzz_with_coverage_dumps(target, read_dump, package_name)`. Inputs
discovering novel feature IDs are automatically promoted to the deduplicated
corpus, and discovered failures are shrunk while preserving both
`original_input` and `minimized_input` with their SHA-256 digests.

## P0 Node.js Runner & Experimental JS Coverage

The `poc/` directory retains the early P0 experiment that runs one supplied
input against one JS target in a fresh Node.js process. It separates target
output from control messages, enforces startup and execution deadlines, saves
failing inputs and diagnostic metadata, and includes an experimental adapter for
MoonBit JS probe coverage.

### Prerequisites (P0 Node.js Runner)

- Node.js 20 or later.
- For the MoonBit P0 example and acceptance tests (`examples/moonbit`), MoonBit
  toolchain and core `0.10.17+d971670cd` (moon `0.1.20261023`, commit `3778465`):

  ```sh
  curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash -s -- '0.10.17+d971670cd'
  export PATH="$HOME/.moon/bin:$PATH"
  ```

### Run the P0

The target is a CommonJS module exporting a synchronous `fuzz_one(Uint8Array)`
function. Return `0` for pass, `1` for reject, and `2` for a property failure.
Thrown errors, abnormal process exits, and execution timeouts are recorded as
findings. Invalid exports or return values and startup failures are infrastructure
errors.

```sh
printf '\002' > /tmp/moon-fuzz-input
node poc/cli.mjs run --module fixtures/target.cjs --input /tmp/moon-fuzz-input --out fuzz/artifacts/p0
```

Options: `--timeout` (execution milliseconds, default 1000),
`--startup-timeout` (milliseconds, default 5000), `--coverage-timeout`
(milliseconds, default 1000), `--guidance` (`none` by default or `coverage`),
`--coverage-package` (exact MoonBit package name), and `--out` (default
`fuzz/artifacts/p0`).

### MoonBit JS target (P0)

```sh
cd examples/moonbit
moon build --target js
```

The artifact is `examples/moonbit/_build/js/debug/build/target/target.js`.
From the repository root:

```sh
printf '!' > /tmp/moon-fuzz-input
node poc/cli.mjs run --module examples/moonbit/_build/js/debug/build/target/target.js --input /tmp/moon-fuzz-input
```

### Experimental JS coverage (P0)

```sh
cd examples/moonbit
moon build --target js --enable-coverage
cd ../..
node poc/cli.mjs run --module examples/moonbit/_build/js/debug/build/driver/driver.js --input /tmp/moon-fuzz-input --guidance coverage --coverage-package f4ah6o/moon-fuzz-p0-example/target
```

### P0 Tests

```sh
npm test
npm run test:moonbit
```

## Implementation planning

The repository-local [implementation roadmap](issues/open/20261029-js-fuzzing-roadmap.md)
tracks open research and design issues.
