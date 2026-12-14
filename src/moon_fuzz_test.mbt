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
  // Progressive 3-byte magic sequence: 0x42, 0x00, 0xff
  // Coverage feedback guides the corpus step by step!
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
