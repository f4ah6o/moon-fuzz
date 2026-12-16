///|
test "failure key ignores diagnostic detail and distinguishes property/kind/rule/roles" {
  let f1 = @compare.Failure::new(
    "sum.u8",
    "value_mismatch",
    "exact-v1",
    "reference=i64:510 candidate=i64:254",
  )
  let f2 = @compare.Failure::new(
    "sum.u8",
    "value_mismatch",
    "exact-v1",
    "reference=i64:256 candidate=i64:0",
  )
  let k1 = @compare.FailureKey::from_failure("sum", f1, [
    "reference", "candidate",
  ])
  let k2 = @compare.FailureKey::from_failure("sum", f2, [
    "reference", "candidate",
  ])
  assert_eq(k1, k2)
  assert_eq(k1.finding_id(), k2.finding_id())
  assert_eq(
    k1.to_canonical_json(),
    "[\"sum\",\"sum.u8\",\"value_mismatch\",\"exact-v1\",\"reference\",\"candidate\"]",
  )

  // Different property_id -> different key & finding_id
  let k_prop = @compare.FailureKey::new(
    "sum",
    "sum.u16",
    "value_mismatch",
    "exact-v1",
    ["reference", "candidate"],
  )
  assert_true(k1 != k_prop)
  assert_true(k1.finding_id() != k_prop.finding_id())

  // Different kind -> different key & finding_id
  let k_kind = @compare.FailureKey::new(
    "sum",
    "sum.u8",
    "unexpected_error",
    "exact-v1",
    ["reference", "candidate"],
  )
  assert_true(k1 != k_kind)
  assert_true(k1.finding_id() != k_kind.finding_id())

  // Different rule_id -> different key & finding_id
  let k_rule = @compare.FailureKey::new(
    "sum",
    "sum.u8",
    "value_mismatch",
    "float-v1",
    ["reference", "candidate"],
  )
  assert_true(k1 != k_rule)
  assert_true(k1.finding_id() != k_rule.finding_id())

  // Different roles -> different key & finding_id
  let k_roles = @compare.FailureKey::new(
    "sum",
    "sum.u8",
    "value_mismatch",
    "exact-v1",
    ["js", "wasm"],
  )
  assert_true(k1 != k_roles)
  assert_true(k1.finding_id() != k_roles.finding_id())
}

///|
test "compare_outcomes covers complete differential judgment table" {
  // Value vs Value (match)
  assert_eq(
    @compare.compare_outcomes(Value(Int64(510L)), Value(Int64(510L))),
    MatchedValue,
  )

  // Value vs Value (mismatch)
  match @compare.compare_outcomes(Value(Int64(510L)), Value(Int64(254L))) {
    Mismatch(ValueMismatch, detail) => {
      assert_true(detail.contains("i64:510"))
      assert_true(detail.contains("i64:254"))
    }
    _ => abort("expected ValueMismatch")
  }

  // Value vs Value (different types never match under exact-v1)
  match @compare.compare_outcomes(Value(Int(510)), Value(Int64(510L))) {
    Mismatch(ValueMismatch, _) => ()
    _ => abort("expected ValueMismatch for Int vs Int64")
  }

  // Value vs DomainError -> unexpected_error
  match @compare.compare_outcomes(Value(Int64(510L)), DomainError("overflow")) {
    Mismatch(UnexpectedError, _) => ()
    _ => abort("expected UnexpectedError")
  }

  // DomainError vs Value -> unexpected_success
  match @compare.compare_outcomes(DomainError("overflow"), Value(Int64(254L))) {
    Mismatch(UnexpectedSuccess, _) => ()
    _ => abort("expected UnexpectedSuccess")
  }

  // DomainError vs DomainError (normalized match)
  assert_eq(
    @compare.compare_outcomes(
      DomainError("  DIV_ZERO "),
      DomainError("DIV_ZERO"),
    ),
    MatchedError("DIV_ZERO"),
  )

  // DomainError vs DomainError (mismatch)
  match
    @compare.compare_outcomes(DomainError("DIV_ZERO"), DomainError("OVERFLOW")) {
    Mismatch(ErrorMismatch, _) => ()
    _ => abort("expected ErrorMismatch")
  }

  // Unsupported on either side -> Skipped
  assert_eq(
    @compare.compare_outcomes(Unsupported("no_tz"), Value(Int(1))),
    Skipped("reference:no_tz"),
  )
  assert_eq(
    @compare.compare_outcomes(Value(Int(1)), Unsupported("no_tz")),
    Skipped("candidate:no_tz"),
  )
  assert_eq(
    @compare.compare_outcomes(
      DomainError("E1"),
      Unsupported("not_implemented"),
    ),
    Skipped("candidate:not_implemented"),
  )
  assert_eq(
    @compare.compare_outcomes(
      Unsupported("not_implemented"),
      DomainError("E1"),
    ),
    Skipped("reference:not_implemented"),
  )
}

///|
test "exact-v1 preserves 64-bit integer precision and canonical byte hex" {
  let big1 = 9007199254740993L // 2^53 + 1
  let big2 = 9007199254740992L // 2^53
  assert_eq(
    @compare.compare_outcomes(Value(Int64(big1)), Value(Int64(big1))),
    MatchedValue,
  )
  match @compare.compare_outcomes(Value(Int64(big1)), Value(Int64(big2))) {
    Mismatch(ValueMismatch, detail) => {
      assert_true(detail.contains("i64:9007199254740993"))
      assert_true(detail.contains("i64:9007199254740992"))
    }
    _ => abort("expected exact-v1 to distinguish 2^53+1 and 2^53")
  }
  assert_eq(
    @compare.Value::Bytes(b"\x01\x02\xff").to_canonical_string(),
    "bytes:0102ff",
  )
}

///|
test "diff_verdict_to_failure wires property_id and comparator rule_id" {
  let verdict = @compare.compare_outcomes(
    Value(Int64(510L)),
    Value(Int64(254L)),
  )
  match @compare.diff_verdict_to_failure("sum.u8", verdict) {
    Some(f) => {
      assert_eq(f.property_id, "sum.u8")
      assert_eq(f.kind, "value_mismatch")
      assert_eq(f.rule_id, "exact-v1")
    }
    None => abort("expected Failure")
  }
  assert_eq(
    @compare.diff_verdict_to_failure("sum.u8", MatchedValue),
    None,
  )
  assert_eq(
    @compare.diff_verdict_to_failure("sum.u8", Skipped("unsupported")),
    None,
  )
}
