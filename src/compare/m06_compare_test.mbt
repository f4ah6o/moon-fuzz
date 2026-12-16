///|
test "M06A: float-v1 config validation and canonical digest" {
  let def = @compare.FloatConfig::new()
  assert_eq(def.abs_tol, 0.0)
  assert_eq(def.rel_tol, 0.0)
  assert_eq(def.nan, Unequal)
  assert_eq(def.signed_zero, Equal)

  let c1 = @compare.FloatConfig::new(abs_tol=1.0e-12, rel_tol=1.0e-9)
  let c2 = @compare.FloatConfig::new(abs_tol=1.0e-11, rel_tol=1.0e-9)
  assert_true(c1.digest() != c2.digest())
  assert_true(c1.rule_id().has_prefix("float-v1:"))
  assert_eq(@compare.exact_v1().id, "exact-v1")

  // Invalid configs rejected
  let neg_abs = try {
    let _ = @compare.FloatConfig::new(abs_tol=-1.0)
    false
  } catch {
    InvalidComparatorConfig(_) => true
  }
  assert_true(neg_abs)

  let gt1_rel = try {
    let _ = @compare.FloatConfig::new(rel_tol=1.0001)
    false
  } catch {
    InvalidComparatorConfig(_) => true
  }
  assert_true(gt1_rel)

  let nan_val = (0x7ff8000000000000UL).reinterpret_as_double()
  let inf_val = (0x7ff0000000000000UL).reinterpret_as_double()
  let nan_tol = try {
    let _ = @compare.FloatConfig::new(abs_tol=nan_val)
    false
  } catch {
    InvalidComparatorConfig(_) => true
  }
  assert_true(nan_tol)

  let inf_tol = try {
    let _ = @compare.FloatConfig::new(rel_tol=inf_val)
    false
  } catch {
    InvalidComparatorConfig(_) => true
  }
  assert_true(inf_tol)
}

///|
test "M06A: float-v1 tolerances, boundary, overflow, subnormals, signed zero, inf, nan, strict typing" {
  let pos_zero = 0.0
  let neg_zero = (0x8000000000000000UL).reinterpret_as_double()
  let pos_inf = (0x7ff0000000000000UL).reinterpret_as_double()
  let neg_inf = (0xfff0000000000000UL).reinterpret_as_double()
  let nan1 = (0x7ff8000000000000UL).reinterpret_as_double()
  let nan2 = (0x7ff8000000000001UL).reinterpret_as_double()
  let max_fin = (0x7fefffffffffffffUL).reinterpret_as_double()
  let min_fin = (0xffefffffffffffffUL).reinterpret_as_double()
  let min_sub = (0x0000000000000001UL).reinterpret_as_double()

  let cfg_default = @compare.FloatConfig::new()
  // Default: ±0 equal, NaN unequal, ±Inf same sign equal
  assert_true(@compare.float_equal(pos_zero, neg_zero, cfg_default))
  assert_false(@compare.float_equal(nan1, nan2, cfg_default))
  assert_true(@compare.float_equal(pos_inf, pos_inf, cfg_default))
  assert_true(@compare.float_equal(neg_inf, neg_inf, cfg_default))
  assert_false(@compare.float_equal(pos_inf, neg_inf, cfg_default))
  assert_true(@compare.float_equal(min_sub, min_sub, cfg_default))
  assert_false(@compare.float_equal(min_sub, 0.0, cfg_default))

  // Distinct signed zero & equal NaN
  let cfg_strict_z = @compare.FloatConfig::new(nan=Equal, signed_zero=Distinct)
  assert_false(@compare.float_equal(pos_zero, neg_zero, cfg_strict_z))
  assert_true(@compare.float_equal(nan1, nan2, cfg_strict_z))
  assert_false(@compare.float_equal(nan1, 0.0, cfg_strict_z))

  // Tolerance inside, on boundary, and outside
  let cfg_tol = @compare.FloatConfig::new(abs_tol=1.0e-6, rel_tol=1.0e-3)
  assert_true(@compare.float_equal(0.0, 5.0e-7, cfg_tol)) // inside abs_tol
  assert_true(@compare.float_equal(0.0, 1.0e-6, cfg_tol)) // on boundary
  assert_false(@compare.float_equal(0.0, 1.1e-6, cfg_tol)) // outside abs_tol and rel_tol
  assert_true(@compare.float_equal(1000.0, 1000.5, cfg_tol)) // inside rel_tol (0.5/1000.5 < 1e-3)
  assert_true(@compare.float_equal(1000.0, 1001.0, cfg_tol)) // 1/1001 < 1e-3
  assert_false(@compare.float_equal(1000.0, 1002.0, cfg_tol)) // 2/1002 > 1e-3

  // Overflow-safe: +MAX_VALUE vs -MAX_VALUE must NOT overflow into false match
  let cfg_rel1 = @compare.FloatConfig::new(abs_tol=1.0, rel_tol=1.0)
  assert_false(@compare.float_equal(max_fin, min_fin, cfg_rel1))
  assert_true(@compare.float_equal(max_fin, max_fin, cfg_rel1))

  // Non-transitivity check (a ~= b and b ~= c, but a != c)
  let cfg_abs = @compare.FloatConfig::new(abs_tol=1.0, rel_tol=0.0)
  assert_true(@compare.float_equal(0.0, 0.7, cfg_abs))
  assert_true(@compare.float_equal(0.7, 1.4, cfg_abs))
  assert_false(@compare.float_equal(0.0, 1.4, cfg_abs))

  // Strict typing: no implicit Int -> Float conversion
  let cmp = @compare.float_v1(cfg_tol)
  match @compare.compare_outcomes(Value(Float(1.0)), Value(Int(1)), comparator=cmp) {
    Mismatch(ValueMismatch, detail) => assert_true(detail.contains("type_mismatch"))
    _ => fail("expected type_mismatch")
  }
}

///|
test "M06B: json-v1 key order, decimals, invalid outputs, limits, and JSON Pointer" {
  let cfg = @compare.JsonConfig::new()
  let cmp = @compare.json_v1(cfg)

  // Key order & exact decimal normalization (1 == 1.0 == 1e0, -0 == 0.0 == 0e5)
  assert_eq(
    @compare.compare_outcomes(
      Value(Str("{\"b\": 1.0, \"a\": [1, -0.0, 0e5]}")),
      Value(Str("{\"a\": [1e0, 0, 0.0], \"b\": 1}")),
      comparator=cmp,
    ),
    MatchedValue,
  )

  // Precision beyond IEEE 754 f64 safe integer range: 9007199254740992 != 9007199254740993
  match
    @compare.compare_outcomes(
      Value(Str("{\"id\": 9007199254740992}")),
      Value(Str("{\"id\": 9007199254740993}")),
      comparator=cmp,
    ) {
    Mismatch(ValueMismatch, detail) => assert_true(detail.contains("path=/id"))
    _ => fail("expected ValueMismatch for 2^53 vs 2^53+1")
  }

  // Array order preserved and JSON Pointer in detail (not in FailureKey)
  let v1 = @compare.compare_outcomes(
    Value(Str("{\"items\": [1, 2]}")),
    Value(Str("{\"items\": [1, 3]}")),
    comparator=cmp,
  )
  let v2 = @compare.compare_outcomes(
    Value(Str("{\"items\": [1, 2, 4]}")),
    Value(Str("{\"items\": [1, 2, 5]}")),
    comparator=cmp,
  )
  match (v1, v2) {
    (Mismatch(ValueMismatch, d1), Mismatch(ValueMismatch, d2)) => {
      assert_true(d1.contains("path=/items/1"))
      assert_true(d2.contains("path=/items/2"))
      let f1 = @compare.diff_verdict_to_failure("p", v1, comparator=cmp).unwrap()
      let f2 = @compare.diff_verdict_to_failure("p", v2, comparator=cmp).unwrap()
      let k1 = @compare.FailureKey::from_failure("t", f1, ["reference", "candidate"])
      let k2 = @compare.FailureKey::from_failure("t", f2, ["reference", "candidate"])
      assert_eq(k1.finding_id(), k2.finding_id())
    }
    _ => fail("expected ValueMismatch for array diffs")
  }

  // Duplicate key detected even via escape sequence
  match
    @compare.compare_outcomes(
      Value(Str("{\"a\": 1, \"\\u0061\": 2}")),
      Value(Str("{\"a\": 2}")),
      comparator=cmp,
    ) {
    Mismatch(InvalidOutput, detail) => {
      assert_true(detail.contains("reference_invalid"))
      assert_true(detail.contains("duplicate_key"))
    }
    _ => fail("expected InvalidOutput for duplicate key")
  }

  // Both sides invalid JSON MUST NOT match
  match
    @compare.compare_outcomes(
      Value(Str("{bad")),
      Value(Str("{bad")),
      comparator=cmp,
    ) {
    Mismatch(InvalidOutput, detail) => assert_true(detail.contains("both_invalid"))
    _ => fail("expected InvalidOutput when both sides invalid")
  }

  // Lone surrogate rejected as invalid_output
  match
    @compare.compare_outcomes(
      Value(Str("\"\\uD800\"")),
      Value(Str("\"a\"")),
      comparator=cmp,
    ) {
    Mismatch(InvalidOutput, detail) => assert_true(detail.contains("lone_surrogate"))
    _ => fail("expected InvalidOutput for lone surrogate")
  }

  // Valid surrogate pair accepted and compared by exact code points
  assert_eq(
    @compare.compare_outcomes(
      Value(Str("\"\\uD83D\\uDE00\"")),
      Value(Str("\"😀\"")),
      comparator=cmp,
    ),
    MatchedValue,
  )

  // No Unicode normalization: NFC vs NFD differ
  match
    @compare.compare_outcomes(
      Value(Str("\"\\u00e9\"")),
      Value(Str("\"e\\u0301\"")),
      comparator=cmp,
    ) {
    Mismatch(ValueMismatch, _) => ()
    _ => fail("expected NFC and NFD strings to differ")
  }

  // Exponent limit exceeded -> Skipped (inconclusive with reason)
  let small_cfg = @compare.JsonConfig::new(max_exponent=100, max_depth=4)
  let small_cmp = @compare.json_v1(small_cfg)
  match
    @compare.compare_outcomes(
      Value(Str("1e500")),
      Value(Str("1e500")),
      comparator=small_cmp,
    ) {
    Skipped(reason) => assert_true(reason.contains("json_max_exponent_exceeded"))
    _ => fail("expected Skipped on exponent limit")
  }

  // Depth limit exceeded -> Skipped
  match
    @compare.compare_outcomes(
      Value(Str("[[[[[1]]]]]")),
      Value(Str("[[[[[1]]]]]")),
      comparator=small_cmp,
    ) {
    Skipped(reason) => assert_true(reason.contains("json_max_depth_exceeded"))
    _ => fail("expected Skipped on depth limit")
  }
}
