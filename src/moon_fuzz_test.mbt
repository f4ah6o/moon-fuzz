///|
test "verdict bridge codes round-trip" {
  assert_eq(@fuzz.FuzzVerdict::Pass.to_bridge_code(), 0)
  assert_eq(@fuzz.FuzzVerdict::Reject.to_bridge_code(), 1)
  assert_eq(@fuzz.FuzzVerdict::Fail("boom").to_bridge_code(), 2)
  assert_eq(@fuzz.FuzzVerdict::from_bridge_code(0), Some(Pass))
  assert_eq(@fuzz.FuzzVerdict::from_bridge_code(1), Some(Reject))
  assert_eq(
    @fuzz.FuzzVerdict::from_bridge_code(2),
    Some(Fail("property failure")),
  )
  assert_eq(@fuzz.FuzzVerdict::from_bridge_code(3), None)
}

///|
test "hex encoding round-trips arbitrary binary bytes" {
  let raw = b"\x00\x42\xff\x2a"
  let hex = @fuzz.bytes_to_hex(raw)
  assert_eq(hex, "0042ff2a")
  assert_eq(@fuzz.hex_to_bytes(hex), Some(raw))
  assert_eq(@fuzz.hex_to_bytes("abc"), None)
  assert_eq(@fuzz.hex_to_bytes("zz"), None)
}

///|
test "fuzz finds and shrinks single-byte failure deterministically" {
  let target = fn(input : Bytes) -> @fuzz.FuzzVerdict {
    if input.length() > 0 && input[0] == b'R' {
      return Reject
    }
    for i = 0; i < input.length(); i = i + 1 {
      if input[i] == b'!' {
        return Fail("found bang")
      }
    }
    Pass
  }
  let cfg = @fuzz.FuzzConfig::new(
    seed=2026UL,
    max_iterations=1000,
    max_input_len=16,
  )
  let r1 = @fuzz.fuzz(target, seeds=[b"hello"], config=cfg)
  let r2 = @fuzz.fuzz(target, seeds=[b"hello"], config=cfg)
  assert_eq(r1, r2)
  match r1.finding {
    Some(f) => {
      assert_eq(f.reason, "found bang")
      assert_eq(f.minimized_input, b"!")
      assert_eq(@fuzz.replay(target, f.original_input), Fail("found bang"))
      assert_eq(@fuzz.replay(target, f.minimized_input), Fail("found bang"))
    }
    None => abort("expected finding")
  }
}

///|
test "coverage-guided fuzzing climbs multi-byte magic sequence and shrinks" {
  let target = fn(input : Bytes) -> (@fuzz.FuzzVerdict, Array[Int]) {
    let features : Array[Int] = [0]
    if input.length() >= 1 && input[0] == b'\x42' {
      features.push(1)
      if input.length() >= 2 && input[1] == b'\x00' {
        features.push(2)
        if input.length() >= 3 && input[2] == b'\xff' {
          features.push(3)
          return (Fail("magic 42 00 ff reached"), features)
        }
      }
    }
    (Pass, features)
  }
  let cfg = @fuzz.FuzzConfig::new(
    seed=777UL,
    max_iterations=8000,
    max_input_len=8,
    max_mutations_per_step=2,
    shrink_budget=256,
  )
  let report = @fuzz.fuzz_with_feedback(target, seeds=[b""], config=cfg)
  assert_true(report.unique_features >= 3)
  assert_true(report.corpus_size >= 2)
  match report.finding {
    Some(f) => {
      assert_eq(f.reason, "magic 42 00 ff reached")
      assert_eq(f.minimized_input, b"\x42\x00\xff")
    }
    None => abort("expected coverage-guided campaign to reach magic sequence")
  }
}

///|
test "fuzz_typed discovers and shrinks structured tuple counterexample" {
  let pair_gen = @gen.pair(@gen.int_range(0, 50), @gen.int_range(0, 50))
  let report = @fuzz.fuzz_typed(
    pair_gen,
    fn(p) {
      if p.0 + p.1 > 75 {
        Fail("sum exceeded 75")
      } else {
        Pass
      }
    },
    seeds=[b""],
    config=@fuzz.FuzzConfig::new(
      seed=101UL,
      max_iterations=500,
      max_input_len=24,
      shrink_budget=256,
    ),
  )
  match report.finding {
    Some(f) => {
      assert_eq(f.reason, "sum exceeded 75")
      let decoded = pair_gen.run(f.minimized_input)
      assert_true(decoded.0 + decoded.1 > 75)
    }
    None => abort("expected structured finding")
  }
}

///|
test "fuzz_with_coverage_dumps drives campaign from @coverage.end() format" {
  let counts : FixedArray[Int] = [1, 0, 0, 0] // Simulate init hit on probe 0
  let driver_counts : FixedArray[Int] = [1]
  let read_dump = fn() -> String {
    let body = "{\"demo/target$main\":[\{counts[0]},\{counts[1]},\{counts[2]},\{counts[3]}],\"demo/driver$run\":[\{driver_counts[0]}]}"
    counts[0] = 0
    counts[1] = 0
    counts[2] = 0
    counts[3] = 0
    driver_counts[0] = 0
    "----- BEGIN MOONBIT COVERAGE -----\n\{body}\n----- END MOONBIT COVERAGE -----\n"
  }
  let target = fn(input : Bytes) -> @fuzz.FuzzVerdict {
    driver_counts[0] = driver_counts[0] + 1
    counts[0] = counts[0] + 1
    if input.length() >= 1 && input[0] == b'\x42' {
      counts[1] = counts[1] + 1
      if input.length() >= 2 && input[1] == b'\x00' {
        counts[2] = counts[2] + 1
        if input.length() >= 3 && input[2] == b'\xff' {
          counts[3] = counts[3] + 1
          return Fail("reached via probe dump")
        }
      }
    }
    Pass
  }
  let report = @fuzz.fuzz_with_coverage_dumps(
    target,
    read_dump,
    "demo/target",
    seeds=[b""],
    config=@fuzz.FuzzConfig::new(
      seed=777UL,
      max_iterations=8000,
      max_input_len=8,
      max_mutations_per_step=2,
      shrink_budget=256,
    ),
  )
  assert_true(report.unique_features >= 3)
  assert_true(report.corpus_size >= 2)
  match report.finding {
    Some(f) => {
      assert_eq(f.reason, "reached via probe dump")
      assert_eq(f.minimized_input, b"\x42\x00\xff")
    }
    None => abort("expected finding from coverage-dump campaign")
  }
}

///|
test "legacy API golden regression: deterministic RNG, iterations, and shrinking" {
  let target = fn(input : Bytes) -> (@fuzz.FuzzVerdict, Array[Int]) {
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
  let report = @fuzz.fuzz_with_feedback(
    target,
    seeds=[b""],
    config=@fuzz.FuzzConfig::new(
      seed=20261214UL,
      max_iterations=20000,
      max_input_len=12,
      max_mutations_per_step=2,
      shrink_budget=256,
    ),
  )
  assert_eq(report.iterations, 9090)
  assert_eq(report.passes, 8974)
  assert_eq(report.rejects, 115)
  assert_eq(report.corpus_size, 4)
  assert_eq(report.unique_features, 5)
  match report.finding {
    Some(f) => {
      assert_eq(f.reason, "reached 42 00 ff 2a")
      assert_eq(@fuzz.bytes_to_hex(f.original_input), "4200ff2a")
      assert_eq(@fuzz.bytes_to_hex(f.minimized_input), "4200ff2a")
      assert_eq(
        f.input_sha256,
        "c871aaabe8103f9c46b4cbc6acbde353bbdb3ef691f173e1c72c089d518edd2d",
      )
      assert_eq(
        f.minimized_sha256,
        "c871aaabe8103f9c46b4cbc6acbde353bbdb3ef691f173e1c72c089d518edd2d",
      )
      assert_eq(f.shrink_steps, 31)
    }
    None => abort("expected golden finding")
  }
}
