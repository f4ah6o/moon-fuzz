///|
/// Demo coverage-guided target mirroring the moon-fuzz magic sequence (`42 00 ff 2a`).
fn demo_target(input : Bytes) -> (@fuzz.FuzzVerdict, Array[Int]) {
  let features : Array[Int] = [0]
  if input.length() >= 1 && input[0] == b'R' {
    return (Reject, features)
  }
  if input.length() >= 1 && input[0] == b'\x42' {
    features.push(1)
    if input.length() >= 2 && input[1] == b'\x00' {
      features.push(2)
      if input.length() >= 3 && input[2] == b'\xff' {
        features.push(3)
        if input.length() >= 4 && input[3] == b'\x2a' {
          features.push(4)
          return (Fail("reached 42 00 ff 2a"), features)
        }
      }
    }
  }
  (Pass, features)
}

///|
fn main {
  let config = @fuzz.FuzzConfig::new(
    seed=20261214UL,
    max_iterations=20000,
    max_input_len=12,
    max_mutations_per_step=2,
    shrink_budget=256,
  )
  let report = @fuzz.fuzz_with_feedback(
    demo_target,
    seeds=[b""],
    config=config,
  )
  println("moon-fuzz campaign summary:")
  println("  iterations: \{report.iterations}")
  println("  passes: \{report.passes}, rejects: \{report.rejects}")
  println(
    "  corpus_size: \{report.corpus_size}, unique_features: \{report.unique_features}",
  )
  match report.finding {
    Some(f) => {
      println("  finding: \{f.reason}")
      println(
        "  original_hex: \{@fuzz.bytes_to_hex(f.original_input)} (sha256=\{f.input_sha256})",
      )
      println(
        "  minimized_hex: \{@fuzz.bytes_to_hex(f.minimized_input)} (sha256=\{f.minimized_sha256}, steps=\{f.shrink_steps})",
      )
    }
    None => println("  finding: none")
  }
  // Structured generator demo
  let pair_gen = @gen.pair(@gen.int_range(0, 100), @gen.int_range(0, 100))
  let typed_report = @fuzz.fuzz_typed(
    pair_gen,
    fn(p) {
      if p.0 + p.1 > 150 {
        Fail("pair sum > 150")
      } else {
        Pass
      }
    },
    config=@fuzz.FuzzConfig::new(seed=20261214UL, max_iterations=1000),
  )
  match typed_report.finding {
    Some(f) => {
      let witness = pair_gen.run(f.minimized_input)
      println(
        "  structured_finding: \{f.reason}, witness=(\{witness.0}, \{witness.1}), bytes=\{@fuzz.bytes_to_hex(f.minimized_input)}",
      )
    }
    None => println("  structured_finding: none")
  }
}
