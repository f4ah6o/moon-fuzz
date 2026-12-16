///|
test "next/submit enforces single pending case without mutating state on error" {
  let camp = try! @campaign.Campaign::new(
    @campaign.Options::new(max_iterations=5, target_id="proto"),
    [b"\x01"],
  )
  // Submit before next -> NoPendingCase
  let mut got_no_pending = false
  try {
    camp.submit(1, Pass([]))
  } catch {
    @campaign.NoPendingCase => got_no_pending = true
    _ => abort("expected NoPendingCase")
  }
  assert_true(got_no_pending)

  // Issue case 1
  let (id1, phase1, bytes1) = match (try! camp.next()) {
    Evaluate(id, ph, b) => (id, ph, b)
    Done(_) => abort("expected Evaluate")
  }
  assert_eq(id1, 1)
  assert_eq(phase1, Seed)
  assert_eq(bytes1, b"\x01")

  // Calling next again while pending -> PendingCaseExists
  let mut got_pending = false
  try {
    let _ = camp.next()
  } catch {
    @campaign.PendingCaseExists(1) => got_pending = true
    _ => abort("expected PendingCaseExists(1)")
  }
  assert_true(got_pending)

  // Submitting wrong case_id -> CaseIdMismatch without clearing pending
  let mut got_mismatch = false
  try {
    camp.submit(99, Pass([]))
  } catch {
    @campaign.CaseIdMismatch(1, 99) => got_mismatch = true
    _ => abort("expected CaseIdMismatch(1, 99)")
  }
  assert_true(got_mismatch)

  // Now submit valid case_id 1 -> succeeds
  try! camp.submit(1, Pass([]))

  // Duplicate submit of case_id 1 -> NoPendingCase
  let mut got_dup = false
  try {
    camp.submit(1, Pass([]))
  } catch {
    @campaign.NoPendingCase => got_dup = true
    _ => abort("expected NoPendingCase on duplicate submit")
  }
  assert_true(got_dup)
  assert_eq(camp.summary().iterations, 1)
  assert_eq(camp.summary().passes, 1)
}

///|
test "differential diff-sum finds mismatch on ffff and shrinks deterministically to 01ff" {
  let gen = fn(b : Bytes) -> (Int, Int)? {
    if b.length() == 2 {
      Some((b[0].to_int(), b[1].to_int()))
    } else {
      None
    }
  }
  let reference = fn(p : (Int, Int)) -> @compare.EvalOutcome {
    Value(Int64((p.0 + p.1).to_int64()))
  }
  let candidate = fn(p : (Int, Int)) -> @compare.EvalOutcome {
    Value(Int64(((p.0 + p.1) & 0xff).to_int64()))
  }
  let opts = @campaign.Options::new(
    seed=2026UL,
    max_iterations=100,
    max_input_len=8,
    max_findings=1,
    confirm_runs=2,
    shrink_budget=256,
    target_id="sum",
    target_version="0.1.0",
  )
  let diff = try! @campaign.differential(
    gen,
    reference,
    candidate,
    "sum.u8",
    seeds=[b"\x01\x02", b"\xff\xff"],
    options=opts,
  )
  let s = diff.campaign
  assert_eq(s.stop_reason, MaxFindingsReached)
  assert_eq(s.iterations, 2)
  assert_eq(s.passes, 1)
  assert_eq(s.rejects, 0)
  assert_eq(s.failures, 1)
  assert_eq(s.iterations, s.passes + s.rejects + s.failures)
  assert_eq(s.confirm_evals, 2)
  assert_true(s.shrink_evals > 0)
  assert_eq(s.verify_evals, 2)
  assert_eq(diff.matched_values, 1)
  assert_eq(diff.matched_errors, 0)
  assert_eq(diff.mismatched, 1)
  assert_eq(diff.match_rate(), Some(0.5))
  assert_eq(s.findings.length(), 1)
  let f = s.findings[0]
  assert_eq(f.property_id, "sum.u8")
  assert_eq(f.kind, "value_mismatch")
  assert_eq(f.rule_id, "exact-v1")
  assert_eq(f.status, Confirmed)
  assert_eq(f.original_input, b"\xff\xff")
  assert_eq(f.minimized_input, b"\x01\xff")
  assert_eq(f.minimized_input.length(), 2)
  assert_true(f.minimized_input[0].to_int() + f.minimized_input[1].to_int() >= 256)
  assert_true(f.original_detail.contains("i64:510"))
  assert_true(f.original_detail.contains("i64:254"))
  assert_true(f.minimized_detail.contains("i64:256"))
  assert_true(f.minimized_detail.contains("i64:0"))
}

///|
test "flaky original finding is quarantined and does not stop campaign" {
  let camp = try! @campaign.Campaign::new(
    @campaign.Options::new(
      seed=1UL,
      max_iterations=3,
      max_findings=1,
      confirm_runs=2,
      target_id="flaky-orig",
    ),
    [b"\xaa", b"\xbb", b"\xcc"],
  )
  let mut calls_for_aa = 0
  while true {
    match (try! camp.next()) {
      Done(summary) => {
        assert_eq(summary.stop_reason, Completed)
        assert_eq(summary.findings.length(), 0)
        assert_eq(summary.flaky_findings.length(), 1)
        assert_eq(summary.flaky_findings[0].status, Flaky)
        assert_eq(summary.flaky_findings[0].original_input, b"\xaa")
        assert_eq(summary.iterations, 3)
        assert_eq(summary.passes, 2)
        assert_eq(summary.failures, 1)
        assert_eq(summary.confirm_evals, 1)
        break
      }
      Evaluate(id, _phase, bytes) =>
        if bytes == b"\xaa" {
          calls_for_aa = calls_for_aa + 1
          if calls_for_aa == 1 {
            try! camp.submit(
              id,
              Fail(
                @compare.Failure::new("p1", "value_mismatch", "exact-v1", "once"),
                [],
              ),
            )
          } else {
            try! camp.submit(id, Pass([]))
          }
        } else {
          try! camp.submit(id, Pass([]))
        }
    }
  }
}

///|
test "flaky minimized witness falls back to confirmed original input" {
  let camp = try! @campaign.Campaign::new(
    @campaign.Options::new(
      seed=1UL,
      max_iterations=5,
      max_findings=1,
      confirm_runs=2,
      shrink_budget=64,
      target_id="flaky-min",
    ),
    [b"\xff\xff"],
  )
  let mut verify_calls = 0
  while true {
    match (try! camp.next()) {
      Done(summary) => {
        assert_eq(summary.stop_reason, MaxFindingsReached)
        assert_eq(summary.findings.length(), 1)
        assert_eq(summary.findings[0].original_input, b"\xff\xff")
        assert_eq(summary.findings[0].minimized_input, b"\xff\xff")
        assert_eq(summary.findings[0].status, Confirmed)
        assert_true(summary.verify_evals >= 1)
        break
      }
      Evaluate(id, phase, bytes) =>
        match phase {
          Verify => {
            verify_calls = verify_calls + 1
            // Minimized input fails verification!
            try! camp.submit(id, Pass([]))
          }
          _ =>
            if bytes.length() >= 1 && bytes[0] != b'\x00' {
              try! camp.submit(
                id,
                Fail(
                  @compare.Failure::new("p", "value_mismatch", "exact-v1", "d"),
                  [],
                ),
              )
            } else {
              try! camp.submit(id, Pass([]))
            }
        }
    }
  }
}

///|
test "max_findings=2 collects two distinct keys and deduplicates repeats" {
  let camp = try! @campaign.Campaign::new(
    @campaign.Options::new(
      seed=1UL,
      max_iterations=10,
      max_findings=2,
      confirm_runs=2,
      shrink_budget=16,
      target_id="multi",
    ),
    [b"\x01", b"\x01", b"\x02"],
  )
  while true {
    match (try! camp.next()) {
      Done(summary) => {
        assert_eq(summary.stop_reason, MaxFindingsReached)
        assert_eq(summary.findings.length(), 2)
        assert_eq(summary.duplicate_failures, 1)
        assert_eq(summary.findings[0].property_id, "prop.one")
        assert_eq(summary.findings[0].duplicates, 1)
        assert_eq(summary.findings[1].property_id, "prop.two")
        assert_eq(summary.findings[1].duplicates, 0)
        assert_eq(summary.iterations, 3)
        assert_eq(summary.failures, 3)
        break
      }
      Evaluate(id, _phase, bytes) =>
        if bytes == b"\x01" {
          try! camp.submit(
            id,
            Fail(
              @compare.Failure::new("prop.one", "value_mismatch", "exact-v1", "1"),
              [],
            ),
          )
        } else if bytes == b"\x02" {
          try! camp.submit(
            id,
            Fail(
              @compare.Failure::new("prop.two", "value_mismatch", "exact-v1", "2"),
              [],
            ),
          )
        } else {
          try! camp.submit(id, Pass([]))
        }
    }
  }
}

///|
test "infra error stops immediately without turning remaining iterations into rejects" {
  let camp = try! @campaign.Campaign::new(
    @campaign.Options::new(
      seed=1UL,
      max_iterations=100,
      confirm_runs=2,
      target_id="infra",
    ),
    [b"\x01", b"\x02", b"\x03"],
  )
  let mut step = 0
  while true {
    match (try! camp.next()) {
      Done(summary) => {
        assert_eq(summary.stop_reason, InfraError("coverage counter did not reset"))
        assert_eq(summary.infra_error, Some("coverage counter did not reset"))
        assert_eq(summary.iterations, 1)
        assert_eq(summary.passes, 1)
        assert_eq(summary.rejects, 0)
        break
      }
      Evaluate(id, _phase, _bytes) => {
        step = step + 1
        if step == 1 {
          try! camp.submit(id, Pass([1]))
        } else {
          try! camp.submit(id, InfraError("coverage counter did not reset"))
        }
      }
    }
  }
}

///|
test "reject does not consume novel features and all-rejected seeds use empty base without pass" {
  let camp = try! @campaign.Campaign::new(
    @campaign.Options::new(
      seed=42UL,
      max_iterations=5,
      max_input_len=8,
      target_id="reject-features",
    ),
    [b"bad"],
  )
  let mut seen_explore = false
  while true {
    match (try! camp.next()) {
      Done(summary) => {
        assert_eq(summary.stop_reason, Completed)
        assert_eq(summary.iterations, 5)
        assert_eq(summary.rejects, 1)
        assert_eq(summary.passes, 4)
        // Feature 99 was returned with Reject on seed, so it MUST still be novel on first Explore Pass!
        assert_eq(summary.unique_features, 1)
        assert_eq(summary.corpus_size, 1)
        assert_true(seen_explore)
        break
      }
      Evaluate(id, phase, _bytes) =>
        match phase {
          Seed => try! camp.submit(id, Reject("invalid_seed"))
          Explore => {
            seen_explore = true
            try! camp.submit(id, Pass([99]))
          }
          _ => try! camp.submit(id, Pass([]))
        }
    }
  }
}

///|
test "1000-iteration continuous run equals 400 + snapshot/restore + 600 run" {
  let eval_target = fn(b : Bytes) -> @campaign.CaseResult {
    if b.length() == 0 {
      return Pass([0])
    }
    if b[0] == b'R' {
      return Reject("starts_with_R")
    }
    let feats : Array[Int] = [1]
    if b[0] == b'\x42' {
      feats.push(2)
    }
    if b.length() >= 2 && b[1] == b'\x00' {
      feats.push(3)
    }
    Pass(feats)
  }
  let opts = @campaign.Options::new(
    seed=2026UL,
    max_iterations=1000,
    max_input_len=16,
    max_mutations_per_step=3,
    target_id="resume-equiv",
    target_version="1.0.0",
  )

  // Continuous 1000-iteration run
  let c1 = try! @campaign.Campaign::new(opts, [b"\x01\x02"], identity="id-v1")
  let inputs1 : Array[Bytes] = []
  let mut sum1 : @campaign.Summary? = None
  while true {
    match (try! c1.next()) {
      Done(s) => {
        sum1 = Some(s)
        break
      }
      Evaluate(id, _phase, bytes) => {
        inputs1.push(bytes)
        try! c1.submit(id, eval_target(bytes))
      }
    }
  }

  // Split 400 + snapshot/restore + 600 run
  let c2 = try! @campaign.Campaign::new(opts, [b"\x01\x02"], identity="id-v1")
  let inputs2 : Array[Bytes] = []
  let mut count = 0
  while count < 400 {
    match (try! c2.next()) {
      Done(_) => abort("unexpected early done")
      Evaluate(id, _phase, bytes) => {
        inputs2.push(bytes)
        try! c2.submit(id, eval_target(bytes))
        count = count + 1
      }
    }
  }
  let snap = try! c2.snapshot()
  // Wrong identity must be rejected
  let mut rejected_id = false
  try {
    let _ = @campaign.Campaign::restore(snap, "id-v2")
  } catch {
    @campaign.IdentityMismatch("id-v2", "id-v1") => rejected_id = true
    _ => abort("expected IdentityMismatch")
  }
  assert_true(rejected_id)

  let c2_resumed = try! @campaign.Campaign::restore(snap, "id-v1")
  let mut sum2 : @campaign.Summary? = None
  while true {
    match (try! c2_resumed.next()) {
      Done(s) => {
        sum2 = Some(s)
        break
      }
      Evaluate(id, _phase, bytes) => {
        inputs2.push(bytes)
        try! c2_resumed.submit(id, eval_target(bytes))
      }
    }
  }

  assert_eq(inputs1.length(), 1000)
  assert_eq(inputs2, inputs1)
  assert_eq(sum2, sum1)
}
