///|
/// Serializable snapshot of a `Campaign` taken at a clean exploration boundary.
#derive(Eq, Debug)
pub(all) struct Snapshot {
  schema_version : Int
  identity : String
  options : Options
  seeds : Array[Bytes]
  seed_index : Int
  queue : Array[Bytes]
  corpus_entries : Array[(String, Bytes)]
  seen_features : Array[Int]
  sched_rng_state : UInt64
  mutator_rng_state : UInt64
  mutator_generated : Int
  next_case_id : Int
  iterations : Int
  passes : Int
  rejects : Int
  failures : Int
  confirm_evals : Int
  shrink_evals : Int
  verify_evals : Int
  duplicate_failures : Int
  findings : Array[CampaignFinding]
  flaky_findings : Array[CampaignFinding]
}

///|
/// Captures an exact deterministic `Snapshot` at a clean exploration boundary.
/// Raises `SnapshotError` if a case is pending or a finding is mid-confirm/shrink/verify.
pub fn Campaign::snapshot(self : Campaign) -> Snapshot raise CampaignError {
  match self.pending {
    Some(_) =>
      raise SnapshotError("cannot snapshot while a case is pending submission")
    None => ()
  }
  match self.active {
    Some(_) =>
      raise SnapshotError(
        "cannot snapshot during confirm, shrink, or verify phase",
      )
    None => ()
  }
  let entries = self.corpus.entries_sorted()
  let corpus_entries : Array[(String, Bytes)] = []
  for i = 0; i < entries.length(); i = i + 1 {
    corpus_entries.push((entries[i].id, entries[i].data))
  }
  {
    schema_version: SNAPSHOT_SCHEMA_VERSION,
    identity: self.identity,
    options: self.options,
    seeds: self.seeds.copy(),
    seed_index: self.seed_index,
    queue: self.queue.copy(),
    corpus_entries,
    seen_features: self.tracker.features_sorted(),
    sched_rng_state: self.sched_rng.state(),
    mutator_rng_state: self.mutator.rng_state(),
    mutator_generated: self.mutator.generated_count(),
    next_case_id: self.next_case_id,
    iterations: self.iterations,
    passes: self.passes,
    rejects: self.rejects,
    failures: self.failures,
    confirm_evals: self.confirm_evals,
    shrink_evals: self.shrink_evals,
    verify_evals: self.verify_evals,
    duplicate_failures: self.duplicate_failures,
    findings: self.findings.copy(),
    flaky_findings: self.flaky_findings.copy(),
  }
}

///|
/// Restores a `Campaign` from `snapshot`, verifying `schema_version`,
/// `expected_identity`, and every corpus entry's SHA-256 digest via
/// `Corpus::insert_verified`.
pub fn Campaign::restore(
  snapshot : Snapshot,
  expected_identity : String,
) -> Campaign raise CampaignError {
  if snapshot.schema_version != SNAPSHOT_SCHEMA_VERSION {
    raise SnapshotError(
      "unsupported snapshot schema_version: \{snapshot.schema_version}",
    )
  }
  if snapshot.identity != expected_identity {
    raise IdentityMismatch(expected_identity, snapshot.identity)
  }
  validate_options(snapshot.options)
  let corpus = try {
    @corpus.Corpus::new(max_input_len=snapshot.options.max_input_len)
  } catch {
    _ => raise SnapshotError("invalid corpus max_input_len in snapshot")
  }
  for i = 0; i < snapshot.corpus_entries.length(); i = i + 1 {
    let (id, data) = snapshot.corpus_entries[i]
    try {
      let _ = corpus.insert_verified(id, data)
    } catch {
      _ => raise SnapshotError("corrupt or invalid corpus entry: \{id}")
    }
  }
  let mutator = try {
    @mutator.Mutator::restore(
      @mutator.MutatorConfig::new(
        seed=snapshot.options.seed,
        max_input_len=snapshot.options.max_input_len,
        max_candidates=snapshot.options.max_iterations,
      ),
      snapshot.mutator_rng_state,
      snapshot.mutator_generated,
    )
  } catch {
    _ => raise SnapshotError("invalid mutator state in snapshot")
  }
  let confirmed_index : Map[String, Int] = Map([])
  for i = 0; i < snapshot.findings.length(); i = i + 1 {
    let f = snapshot.findings[i]
    if f.status == Confirmed {
      confirmed_index.set(f.finding_id, i)
    }
  }
  let stop_reason : StopReason? = if snapshot.findings.length() >=
    snapshot.options.max_findings {
    Some(MaxFindingsReached)
  } else {
    None
  }
  {
    options: snapshot.options,
    identity: snapshot.identity,
    seeds: snapshot.seeds.copy(),
    seed_index: snapshot.seed_index,
    corpus,
    tracker: @corpus.CoverageTracker::from_features(snapshot.seen_features),
    queue: snapshot.queue.copy(),
    sched_rng: @rng.Rng::from_state(snapshot.sched_rng_state),
    mutator,
    next_case_id: snapshot.next_case_id,
    pending: None,
    active: None,
    iterations: snapshot.iterations,
    passes: snapshot.passes,
    rejects: snapshot.rejects,
    failures: snapshot.failures,
    confirm_evals: snapshot.confirm_evals,
    shrink_evals: snapshot.shrink_evals,
    verify_evals: snapshot.verify_evals,
    duplicate_failures: snapshot.duplicate_failures,
    findings: snapshot.findings.copy(),
    flaky_findings: snapshot.flaky_findings.copy(),
    confirmed_index,
    stop_reason,
    infra_error: None,
  }
}
