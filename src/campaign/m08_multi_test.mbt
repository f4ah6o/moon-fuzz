///|
test "M08A+M08B: independent feature IDs per target, single-side promotion, reversed response order invariance" {
  let base = @campaign.Options::new(
    seed=2026UL,
    max_iterations=30,
    max_input_len=16,
    max_mutations_per_step=2,
    target_id="multi-test",
  )
  let targets : Array[@campaign.MultiTargetSpec] = [
    { id: "tA", coverage_required: true },
    { id: "tB", coverage_required: true },
  ]
  let opts = @campaign.MultiOptions::new(base, targets, scheduler=BalancedV1)

  let run_with_order = fn(reverse_reports : Bool) -> (Array[Bytes], @campaign.MultiSummary) raise {
    let camp = @campaign.MultiCampaign::new(opts, [b"\x01\x02"])
    let inputs : Array[Bytes] = []
    while true {
      match camp.next() {
        None => break
        Some((cid, _phase, data)) => {
          inputs.push(data)
          // Same local feature ID 7 on both tA and tB must be judged independently novel!
          let fA : Array[Int] = if data.length() > 0 && data[0] == b'\x01' { [7] } else { [1] }
          let fB : Array[Int] = if data.length() > 1 && data[1] == b'\x02' { [7] } else if data.length() > 0 && (data[0].to_int() & 1) == 0 { [9] } else { [] }
          let rA : @campaign.TargetCoverageReport = {
            target_id: "tA",
            layout_id: Some("layA-v1"),
            feature_ids: Some(fA),
          }
          let rB : @campaign.TargetCoverageReport = {
            target_id: "tB",
            layout_id: Some("layB-v1"),
            feature_ids: Some(fB),
          }
          let reps = if reverse_reports { [rB, rA] } else { [rA, rB] }
          camp.submit(cid, AllMatched(reps))
        }
      }
    }
    (inputs, camp.summary())
  }

  let (in_fwd, sum_fwd) = run_with_order(false)
  let (in_rev, sum_rev) = run_with_order(true)
  assert_eq(in_fwd, in_rev)
  assert_eq(sum_fwd, sum_rev)
  assert_eq(sum_fwd.target_stats.length(), 2)
  // Both targets recorded feature 7 independently
  assert_true(sum_fwd.target_stats[0].unique_features >= 1)
  assert_true(sum_fwd.target_stats[1].unique_features >= 1)
  // Non-empty 2-target round-robin selection counts differ by at most 1
  let selA = sum_fwd.target_stats[0].selections
  let selB = sum_fwd.target_stats[1].selections
  let diff = if selA >= selB { selA - selB } else { selB - selA }
  assert_true(diff <= 1)
}

///|
test "M08B: 400 + checkpoint v2 + 600 resume produces identical input sequence and summary" {
  let base = @campaign.Options::new(
    seed=4242UL,
    max_iterations=1000,
    max_input_len=16,
    max_mutations_per_step=3,
    target_id="multi-resume",
  )
  let targets : Array[@campaign.MultiTargetSpec] = [
    { id: "js", coverage_required: true },
    { id: "synth", coverage_required: true },
  ]
  let opts = @campaign.MultiOptions::new(base, targets, scheduler=BalancedV1)
  let eval_case = fn(data : Bytes) -> @campaign.MultiCaseResult {
    let f1 : Array[Int] = if data.length() == 0 {
      [0]
    } else {
      [data[0].to_int() % 16]
    }
    let f2 : Array[Int] = if data.length() < 2 {
      [0]
    } else {
      [data[1].to_int() % 8]
    }
    AllMatched([
      { target_id: "js", layout_id: Some("l-js"), feature_ids: Some(f1) },
      { target_id: "synth", layout_id: Some("l-synth"), feature_ids: Some(f2) },
    ])
  }

  // Continuous 1000
  let c1 = @campaign.MultiCampaign::new(opts, [b"\x01\x02"], identity="id-m08")
  let in1 : Array[Bytes] = []
  while true {
    match c1.next() {
      None => break
      Some((cid, _, data)) => {
        in1.push(data)
        c1.submit(cid, eval_case(data))
      }
    }
  }
  let s1 = c1.summary()

  // Split 400 + snapshot + restore + 600
  let c2 = @campaign.MultiCampaign::new(opts, [b"\x01\x02"], identity="id-m08")
  let in2 : Array[Bytes] = []
  for i = 0; i < 400; i = i + 1 {
    match c2.next() {
      None => fail("stopped early at \{i}")
      Some((cid, _, data)) => {
        in2.push(data)
        c2.submit(cid, eval_case(data))
      }
    }
  }
  let snap = c2.snapshot()
  assert_eq(snap.schema_version, @campaign.MULTI_SNAPSHOT_SCHEMA_VERSION)

  // Strict resume rejects wrong identity
  let bad_id = try {
    let _ = @campaign.MultiCampaign::restore(snap, "wrong-id")
    false
  } catch {
    IdentityMismatch(_, _) => true
    _ => false
  }
  assert_true(bad_id)

  let c3 = @campaign.MultiCampaign::restore(snap, "id-m08")
  while true {
    match c3.next() {
      None => break
      Some((cid, _, data)) => {
        in2.push(data)
        c3.submit(cid, eval_case(data))
      }
    }
  }
  let s2 = c3.summary()
  assert_eq(in1.length(), 1000)
  assert_eq(in2, in1)
  assert_eq(s2, s1)
}

///|
test "M08A: layout_id change and missing required coverage stop with InfraError" {
  let base = @campaign.Options::new(seed=1UL, max_iterations=10, target_id="err-test")
  let targets : Array[@campaign.MultiTargetSpec] = [
    { id: "t1", coverage_required: true },
    { id: "t2", coverage_required: false },
  ]
  let opts = @campaign.MultiOptions::new(base, targets, scheduler=BalancedV1)

  // Missing required coverage -> InfraError
  let c1 = @campaign.MultiCampaign::new(opts, [b"\x01"])
  let (cid1, _, _) = c1.next().unwrap()
  c1.submit(
    cid1,
    AllMatched([
      { target_id: "t1", layout_id: Some("l1"), feature_ids: None },
      { target_id: "t2", layout_id: None, feature_ids: None },
    ]),
  )
  assert_eq(c1.summary().stop_reason.to_string(), "infra_error")

  // Layout change mid-run -> InfraError
  let c2 = @campaign.MultiCampaign::new(opts, [b"\x01", b"\x02"])
  let (cid2a, _, _) = c2.next().unwrap()
  c2.submit(
    cid2a,
    AllMatched([
      { target_id: "t1", layout_id: Some("l1"), feature_ids: Some([1]) },
    ]),
  )
  let (cid2b, _, _) = c2.next().unwrap()
  c2.submit(
    cid2b,
    AllMatched([
      { target_id: "t1", layout_id: Some("l2-changed"), feature_ids: Some([1]) },
    ]),
  )
  assert_eq(c2.summary().stop_reason.to_string(), "infra_error")
}
