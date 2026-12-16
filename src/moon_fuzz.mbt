///|
/// Outcome returned by a MoonBit fuzz target for one candidate input.
#derive(Eq, Debug)
pub(all) enum FuzzVerdict {
  Pass
  Reject
  Fail(String)
}

///|
/// Converts a `FuzzVerdict` to the P0 JS bridge integer code (`0`, `1`, `2`).
pub fn FuzzVerdict::to_bridge_code(self : FuzzVerdict) -> Int {
  match self {
    Pass => 0
    Reject => 1
    Fail(_) => 2
  }
}

///|
/// Converts a P0 JS bridge integer code (`0`, `1`, `2`) into a `FuzzVerdict`.
pub fn FuzzVerdict::from_bridge_code(code : Int) -> FuzzVerdict? {
  match code {
    0 => Some(Pass)
    1 => Some(Reject)
    2 => Some(Fail("property failure"))
    _ => None
  }
}

///|
/// Configuration for a deterministic fuzzing campaign.
#derive(Eq, Debug)
pub struct FuzzConfig {
  seed : UInt64
  max_iterations : Int
  max_input_len : Int
  max_mutations_per_step : Int
  shrink_budget : Int
}

///|
/// Creates a `FuzzConfig` with sensible deterministic defaults.
pub fn FuzzConfig::new(
  seed~ : UInt64 = 0x517cc1b727220a95UL,
  max_iterations~ : Int = 2000,
  max_input_len~ : Int = 256,
  max_mutations_per_step~ : Int = 4,
  shrink_budget~ : Int = 512,
) -> FuzzConfig {
  { seed, max_iterations, max_input_len, max_mutations_per_step, shrink_budget }
}

///|
/// A reproducible failure discovered during a fuzzing campaign.
/// Preserves both the original failing bytes and the shrunk minimal witness.
#derive(Eq, Debug)
pub struct FuzzFinding {
  original_input : Bytes
  minimized_input : Bytes
  iteration : Int
  seed : UInt64
  reason : String
  input_sha256 : String
  minimized_sha256 : String
  shrink_steps : Int
}

///|
/// Summary report of a completed fuzzing campaign.
#derive(Eq, Debug)
pub struct FuzzReport {
  iterations : Int
  passes : Int
  rejects : Int
  corpus_size : Int
  unique_features : Int
  finding : FuzzFinding?
}

///|
fn hex_char(n : Int) -> Char {
  if n < 10 {
    Int::unsafe_to_char('0'.to_int() + n)
  } else {
    Int::unsafe_to_char('a'.to_int() + (n - 10))
  }
}

///|
fn parse_hex_nibble(c : UInt16) -> Int? {
  let code = c.to_int()
  if code >= '0'.to_int() && code <= '9'.to_int() {
    Some(code - '0'.to_int())
  } else if code >= 'a'.to_int() && code <= 'f'.to_int() {
    Some(10 + code - 'a'.to_int())
  } else if code >= 'A'.to_int() && code <= 'F'.to_int() {
    Some(10 + code - 'A'.to_int())
  } else {
    None
  }
}

///|
/// Encodes raw bytes as a lowercase hexadecimal string.
pub fn bytes_to_hex(data : Bytes) -> String {
  let buf = StringBuilder()
  for i = 0; i < data.length(); i = i + 1 {
    let b = data[i].to_int()
    buf.write_char(hex_char((b >> 4) & 0xf))
    buf.write_char(hex_char(b & 0xf))
  }
  buf.to_string()
}

///|
/// Decodes an even-length hexadecimal string into raw bytes, returning `None` on invalid input.
pub fn hex_to_bytes(hex : String) -> Bytes? {
  if hex.length() % 2 != 0 {
    return None
  }
  let out_len = hex.length() / 2
  let out = FixedArray::make(out_len, b'\x00')
  for i = 0; i < out_len; i = i + 1 {
    match (parse_hex_nibble(hex[i * 2]), parse_hex_nibble(hex[i * 2 + 1])) {
      (Some(hi), Some(lo)) => out[i] = ((hi << 4) | lo).to_byte()
      _ => return None
    }
  }
  Some(Bytes::from_array(out))
}

///|
/// Replays a single saved input against `target`.
pub fn replay(target : (Bytes) -> FuzzVerdict, input : Bytes) -> FuzzVerdict {
  target(input)
}

///|
fn build_finding(
  input : Bytes,
  iteration : Int,
  seed : UInt64,
  reason : String,
  shrink_budget : Int,
  reproduces : (Bytes) -> Bool,
) -> FuzzFinding {
  let shrunk = @shrink.shrink(input, reproduces, max_steps=shrink_budget)
  {
    original_input: shrunk.original,
    minimized_input: shrunk.minimized,
    iteration,
    seed,
    reason,
    input_sha256: @hash.sha256_hex(shrunk.original),
    minimized_sha256: @hash.sha256_hex(shrunk.minimized),
    shrink_steps: shrunk.steps,
  }
}

///|
/// Runs a deterministic coverage-guided fuzzing campaign.
/// `target` returns `(FuzzVerdict, features)` where `features` is an array of
/// observed probe/branch IDs for that execution. Inputs discovering novel
/// features are automatically promoted into the deduplicated corpus.
pub fn fuzz_with_feedback(
  target : (Bytes) -> (FuzzVerdict, Array[Int]),
  seeds~ : Array[Bytes] = [b""],
  config~ : FuzzConfig = FuzzConfig::new(),
) -> FuzzReport {
  let max_len = if config.max_input_len < 0 { 0 } else { config.max_input_len }
  let max_iters = if config.max_iterations < 0 {
    0
  } else {
    config.max_iterations
  }
  let max_steps = if config.max_mutations_per_step < 1 {
    1
  } else {
    config.max_mutations_per_step
  }
  let store = try! @corpus.Corpus::new(max_input_len=max_len)
  let tracker = @corpus.CoverageTracker::new()
  let queue : Array[Bytes] = []
  let mut iterations = 0
  let mut passes = 0
  let mut rejects = 0
  let initial_seeds = if seeds.length() == 0 { [b""] } else { seeds }
  // Phase 1: Evaluate and ingest initial seeds
  for i = 0; i < initial_seeds.length(); i = i + 1 {
    if iterations >= max_iters {
      break
    }
    let seed_bytes = initial_seeds[i]
    if seed_bytes.length() > max_len {
      continue
    }
    iterations = iterations + 1
    let (verdict, features) = target(seed_bytes)
    let _ = tracker.record(features)
    match verdict {
      Pass => {
        passes = passes + 1
        let (_, inserted) = try! store.insert(seed_bytes)
        if inserted {
          queue.push(seed_bytes)
        }
      }
      Reject => rejects = rejects + 1
      Fail(reason) => {
        let finding = build_finding(
          seed_bytes,
          iterations,
          config.seed,
          reason,
          config.shrink_budget,
          fn(cand) {
            match target(cand).0 {
              Fail(r) => r == reason
              _ => false
            }
          },
        )
        return {
          iterations,
          passes,
          rejects,
          corpus_size: store.len(),
          unique_features: tracker.unique_count(),
          finding: Some(finding),
        }
      }
    }
  }
  // Ensure at least one valid seed exists in the mutation queue
  if queue.length() == 0 {
    let (_, _) = try! store.insert(b"")
    queue.push(b"")
  }
  // Phase 2: Mutation and coverage-guided exploration loop
  let sched_rng = @rng.Rng::new(config.seed ^ 0xa5a5a5a5a5a5a5a5UL)
  let mutator = try! @mutator.Mutator::new(
    @mutator.MutatorConfig::new(
      seed=config.seed,
      max_input_len=max_len,
      max_candidates=max_iters,
    ),
  )
  while iterations < max_iters {
    let base = queue[sched_rng.next_int_bound(queue.length())]
    let next_candidate = try! mutator.mutate_havoc(base, max_steps=max_steps)
    match next_candidate {
      None => break
      Some(candidate) => {
        iterations = iterations + 1
        let (verdict, features) = target(candidate)
        let is_novel = tracker.record(features)
        match verdict {
          Pass => {
            passes = passes + 1
            if is_novel {
              let (_, inserted) = try! store.insert(candidate)
              if inserted {
                queue.push(candidate)
              }
            }
          }
          Reject => rejects = rejects + 1
          Fail(reason) => {
            let finding = build_finding(
              candidate,
              iterations,
              config.seed,
              reason,
              config.shrink_budget,
              fn(cand) {
                match target(cand).0 {
                  Fail(r) => r == reason
                  _ => false
                }
              },
            )
            return {
              iterations,
              passes,
              rejects,
              corpus_size: store.len(),
              unique_features: tracker.unique_count(),
              finding: Some(finding),
            }
          }
        }
      }
    }
  }
  {
    iterations,
    passes,
    rejects,
    corpus_size: store.len(),
    unique_features: tracker.unique_count(),
    finding: None,
  }
}

///|
/// Runs a deterministic black-box fuzzing campaign against `target`.
pub fn fuzz(
  target : (Bytes) -> FuzzVerdict,
  seeds~ : Array[Bytes] = [b""],
  config~ : FuzzConfig = FuzzConfig::new(),
) -> FuzzReport {
  fuzz_with_feedback(
    fn(input) { (target(input), []) },
    seeds=seeds,
    config=config,
  )
}

///|
/// Runs a structured fuzzing campaign by decoding each mutated byte input with
/// `generator` into a typed value `T` before invoking `target`.
/// Findings preserve both raw and shrunk byte witnesses decodable via `generator.run(...)`.
pub fn[T] fuzz_typed(
  generator : @gen.Gen[T],
  target : (T) -> FuzzVerdict,
  seeds~ : Array[Bytes] = [b""],
  config~ : FuzzConfig = FuzzConfig::new(),
) -> FuzzReport {
  fuzz(fn(bytes) { target(generator.run(bytes)) }, seeds=seeds, config=config)
}

///|
/// Runs a coverage-guided structured fuzzing campaign with `generator`.
pub fn[T] fuzz_typed_with_feedback(
  generator : @gen.Gen[T],
  target : (T) -> (FuzzVerdict, Array[Int]),
  seeds~ : Array[Bytes] = [b""],
  config~ : FuzzConfig = FuzzConfig::new(),
) -> FuzzReport {
  fuzz_with_feedback(
    fn(bytes) { target(generator.run(bytes)) },
    seeds=seeds,
    config=config,
  )
}

///|
/// Runs a structured fuzzing campaign for any type `T` implementing `@gen.Arbitrary`.
pub fn[T : @gen.Arbitrary] fuzz_arbitrary(
  target : (T) -> FuzzVerdict,
  seeds~ : Array[Bytes] = [b""],
  config~ : FuzzConfig = FuzzConfig::new(),
) -> FuzzReport {
  fuzz_typed(@gen.from_arbitrary(), target, seeds=seeds, config=config)
}

///|
/// Runs a coverage-guided fuzzing campaign driven directly by MoonBit
/// `@coverage.end()` probe dumps returned by `read_dump`.
///
/// Fails closed with `@coverage.CoverageError` if instrumentation is missing,
/// delimiters/JSON are malformed, layouts drift, or counters fail to reset.
/// Findings are always preserved and shrunk independently of coverage collection.
pub fn fuzz_with_coverage_dumps(
  target : (Bytes) -> FuzzVerdict,
  read_dump : () -> String,
  package_name : String,
  seeds~ : Array[Bytes] = [b""],
  config~ : FuzzConfig = FuzzConfig::new(),
) -> FuzzReport raise @coverage.CoverageError {
  let init_dump = read_dump()
  let reset_dump = read_dump()
  let session = @coverage.CoverageSession::init(
    package_name, init_dump, reset_dump,
  )
  let mut pending_err : @coverage.CoverageError? = None
  let report = fuzz_with_feedback(
    fn(bytes) {
      match pending_err {
        Some(_) => (Reject, [])
        None => {
          let verdict = target(bytes)
          match verdict {
            Fail(_) => {
              // Drain counters so the session stays clean, but never lose a finding
              try {
                let _ = session.collect_feature_ids(read_dump(), read_dump())
              } catch {
                _ => ()
              }
              (verdict, [])
            }
            _ => {
              let features = try {
                session.collect_feature_ids(read_dump(), read_dump())
              } catch {
                err => {
                  pending_err = Some(err)
                  return (Reject, [])
                }
              }
              (verdict, features)
            }
          }
        }
      }
    },
    seeds=seeds,
    config=config,
  )
  match report.finding {
    Some(_) => report
    None =>
      match pending_err {
        Some(err) => raise err
        None => report
      }
  }
}

///|
/// Runs a synchronous differential fuzzing campaign using the unified
/// `f4ah6o/moon-fuzz/campaign` state machine and `f4ah6o/moon-fuzz/compare`
/// judgment table.
pub fn[T] differential(
  generate : (Bytes) -> T?,
  reference : (T) -> @compare.EvalOutcome,
  candidate : (T) -> @compare.EvalOutcome,
  property_id : String,
  seeds~ : Array[Bytes] = [b""],
  comparator~ : @compare.Comparator = @compare.exact_v1(),
  options~ : @campaign.Options = @campaign.Options::new(),
) -> @campaign.DifferentialSummary raise @campaign.CampaignError {
  @campaign.differential(
    generate,
    reference,
    candidate,
    property_id,
    seeds=seeds,
    comparator=comparator,
    options=options,
  )
}
