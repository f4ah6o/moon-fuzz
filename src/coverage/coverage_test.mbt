///|
fn make_dump(json_body : String) -> String {
  "----- BEGIN MOONBIT COVERAGE -----\n\{json_body}\n----- END MOONBIT COVERAGE -----\n"
}

///|
test "CoverageSession selects exact package, discards init, and verifies reset" {
  let init_dump = make_dump(
    "{\"pkg/target$a\":[5,0,0],\"pkg/target-extra$a\":[9],\"pkg/driver$main\":[3,1]}",
  )
  let zero_dump = make_dump(
    "{\"pkg/target$a\":[0,0,0],\"pkg/target-extra$a\":[0],\"pkg/driver$main\":[0,0]}",
  )
  let session = @coverage.CoverageSession::init(
    "pkg/target", init_dump, zero_dump,
  )
  assert_eq(session.package_name(), "pkg/target")
  assert_eq(session.total_probes(), 3)
  let run_a = make_dump(
    "{\"pkg/target$a\":[0,2,0],\"pkg/target-extra$a\":[4],\"pkg/driver$main\":[1,1]}",
  )
  let run_b = make_dump(
    "{\"pkg/target$a\":[0,0,1],\"pkg/target-extra$a\":[4],\"pkg/driver$main\":[1,1]}",
  )
  let features_a = session.collect(run_a, zero_dump)
  assert_eq(features_a, [{ counter_id: "pkg/target$a", index: 1 }])
  assert_eq(session.collect_feature_ids(run_a, zero_dump), [1])
  assert_eq(session.collect_feature_ids(run_b, zero_dump), [2])
  // Empty run returns empty feature list when reset is valid
  assert_eq(session.collect_feature_ids(zero_dump, zero_dump), [])
}

///|
test "CoverageSession rejects failed reset, layout drift, and missing package" {
  let init_dump = make_dump("{\"pkg/target$a\":[1,0]}")
  let non_zero = make_dump("{\"pkg/target$a\":[1,0]}")
  let zero_dump = make_dump("{\"pkg/target$a\":[0,0]}")
  let reset_failed = try {
    let _ = @coverage.CoverageSession::init("pkg/target", init_dump, non_zero)
    false
  } catch {
    @coverage.ResetFailed(_) => true
    _ => false
  }
  assert_true(reset_failed)
  let pkg_missing = try {
    let _ = @coverage.CoverageSession::init("pkg/other", init_dump, zero_dump)
    false
  } catch {
    @coverage.PackageNotFound(_) => true
    _ => false
  }
  assert_true(pkg_missing)
  let session = @coverage.CoverageSession::init(
    "pkg/target", init_dump, zero_dump,
  )
  let drifted = make_dump("{\"pkg/target$a\":[0,0,0]}")
  let layout_failed = try {
    let _ = session.collect(drifted, zero_dump)
    false
  } catch {
    @coverage.LayoutChanged(_) => true
    _ => false
  }
  assert_true(layout_failed)
}

///|
test "parse_dump rejects malformed delimiters and invalid counters" {
  let bad_delim = try {
    let _ = @coverage.parse_dump("{\"pkg/a$b\":[0]}")
    false
  } catch {
    @coverage.InvalidDelimiters(_) => true
    _ => false
  }
  assert_true(bad_delim)
  let bad_key = try {
    let _ = @coverage.parse_dump(make_dump("{\"no_dollar\":[0]}"))
    false
  } catch {
    @coverage.InvalidCounter(_) => true
    _ => false
  }
  assert_true(bad_key)
}
