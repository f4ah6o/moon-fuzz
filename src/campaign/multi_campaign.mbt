///|
/// Schema version for M08B multi-target checkpoints (distinct from v1 snapshots).
pub const MULTI_SNAPSHOT_SCHEMA_VERSION : Int = 2

///|
/// Scheduling policy for multi-target coverage-guided campaigns.
#derive(Eq, Debug)
pub(all) enum SchedulerKind {
  UniformV1
  BalancedV1
}

///|
pub fn SchedulerKind::to_string(self : SchedulerKind) -> String {
  match self {
    UniformV1 => "uniform-v1"
    BalancedV1 => "balanced-v1"
  }
}

///|
pub fn SchedulerKind::from_string(s : String) -> SchedulerKind? {
  match s {
    "uniform-v1" => Some(UniformV1)
    "balanced-v1" => Some(BalancedV1)
    _ => None
  }
}

///|
/// Specification of one target participating in a multi-target campaign.
#derive(Eq, Debug)
pub(all) struct MultiTargetSpec {
  id : String
  coverage_required : Bool
}

///|
/// Per-target coverage report attached to a case evaluation.
/// `feature_ids = None` means unmeasured; `Some([])` means measured with 0 features.
#derive(Eq, Debug)
pub(all) struct TargetCoverageReport {
  target_id : String
  layout_id : String?
  feature_ids : Array[Int]?
}

///|
/// Outcome submitted for a single multi-target case.
#derive(Eq, Debug)
pub(all) enum MultiCaseResult {
  /// All required target pairs were comparable and matched.
  AllMatched(Array[TargetCoverageReport])
  /// At least one target pair diverged (primary failure + all pair failures in fixed order).
  Diverged(@compare.Failure, Array[String])
  /// Common rejection or inconclusive comparison (must not advance coverage/queues).
  Rejected(String)
  /// Infrastructure or coverage attribution error (fail closed).
  InfraError(String)
}

///|
/// Configuration for `MultiCampaign`.
#derive(Eq, Debug)
pub struct MultiOptions {
  base : Options
  scheduler : SchedulerKind
  targets : Array[MultiTargetSpec]
  generator_digest : String
  comparator_digest : String
}

///|
pub fn MultiOptions::new(
  base : Options,
  targets : Array[MultiTargetSpec],
  scheduler~ : SchedulerKind = UniformV1,
  generator_digest~ : String = "bytes-v1",
  comparator_digest~ : String = "exact-v1",
) -> MultiOptions {
  { base, scheduler, targets, generator_digest, comparator_digest }
}

///|
/// Per-target coverage & scheduling statistics in `MultiSummary`.
#derive(Eq, Debug)
pub(all) struct TargetStats {
  target_id : String
  layout_id : String?
  unique_features : Int
  queue_size : Int
  selections : Int
}

///|
/// Summary of a `MultiCampaign`.
#derive(Eq, Debug)
pub struct MultiSummary {
  stop_reason : StopReason
  scheduler : SchedulerKind
  iterations : Int
  passes : Int
  rejects : Int
  failures : Int
  confirm_evals : Int
  shrink_evals : Int
  verify_evals : Int
  duplicate_failures : Int
  corpus_size : Int
  target_stats : Array[TargetStats]
  findings : Array[CampaignFinding]
  flaky_findings : Array[CampaignFinding]
  infra_error : String?
}

///|
/// Serializable Checkpoint v2 for `MultiCampaign`.
#derive(Eq, Debug)
pub(all) struct MultiSnapshot {
  schema_version : Int
  identity : String
  options : Options
  scheduler : SchedulerKind
  target_specs : Array[MultiTargetSpec]
  layout_ids : Array[(String, String?)]
  per_target_features : Array[(String, Array[Int])]
  all_parents : Array[(String, Bytes)]
  target_queues : Array[(String, Array[String])]
  parent_select_counts : Array[(String, Int)]
  target_selections : Array[(String, Int)]
  rr_cursor : Int
  explore_step_count : Int
  sched_rng_state : UInt64
  mutator_rng_state : UInt64
  mutator_generated : Int
  generator_digest : String
  comparator_digest : String
  seeds : Array[Bytes]
  seed_index : Int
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
priv struct MultiPending {
  case_id : Int
  phase : Phase
  input : Bytes
}

///|
priv struct MultiActiveFinding {
  finding_id : String
  key : @compare.FailureKey
  property_id : String
  kind : String
  rule_id : String
  roles : Array[String]
  iteration : Int
  original_input : Bytes
  original_sha256 : String
  original_detail : String
  mut best_input : Bytes
  mut best_detail : String
  mut shrink_steps : Int
  mut stage : ActiveStage
}

///|
/// Multi-target coverage-guided campaign engine (M08A + M08B).
pub struct MultiCampaign {
  options : MultiOptions
  identity : String
  seeds : Array[Bytes]
  mut seed_index : Int
  corpus : @corpus.Corpus
  all_parents : Array[String] // ordered wire_sha256s in shared corpus
  parent_bytes : Map[String, Bytes]
  parent_select_counts : Map[String, Int]
  target_order : Array[String]
  instrumented_targets : Array[String]
  coverage_required : Map[String, Bool]
  layout_ids : Map[String, String?]
  target_features : Map[String, Map[Int, Bool]]
  target_queues : Map[String, Array[String]]
  target_queue_seen : Map[String, Map[String, Bool]]
  target_selections : Map[String, Int]
  mut rr_cursor : Int
  mut explore_step_count : Int
  sched_rng : @rng.Rng
  mutator : @mutator.Mutator
  mut next_case_id : Int
  priv mut pending : MultiPending?
  priv mut active : MultiActiveFinding?
  mut iterations : Int
  mut passes : Int
  mut rejects : Int
  mut failures : Int
  mut confirm_evals : Int
  mut shrink_evals : Int
  mut verify_evals : Int
  mut duplicate_failures : Int
  findings : Array[CampaignFinding]
  flaky_findings : Array[CampaignFinding]
  confirmed_index : Map[String, Int]
  mut stop_reason : StopReason?
  mut infra_error : String?
}

///|
pub fn MultiCampaign::new(
  options : MultiOptions,
  seeds : Array[Bytes],
  identity~ : String = "",
) -> MultiCampaign raise CampaignError {
  validate_options(options.base)
  if options.targets.length() < 2 {
    raise InvalidConfig("multi-target campaign requires at least 2 targets")
  }
  let target_order : Array[String] = []
  let instrumented_targets : Array[String] = []
  let coverage_required : Map[String, Bool] = Map([])
  let layout_ids : Map[String, String?] = Map([])
  let target_features : Map[String, Map[Int, Bool]] = Map([])
  let target_queues : Map[String, Array[String]] = Map([])
  let target_queue_seen : Map[String, Map[String, Bool]] = Map([])
  let target_selections : Map[String, Int] = Map([])

  for i = 0; i < options.targets.length(); i = i + 1 {
    let spec = options.targets[i]
    if spec.id.length() == 0 {
      raise InvalidConfig("target id must not be empty")
    }
    if coverage_required.get(spec.id) is Some(_) {
      raise InvalidConfig("duplicate target id: \{spec.id}")
    }
    target_order.push(spec.id)
    coverage_required.set(spec.id, spec.coverage_required)
    if spec.coverage_required {
      instrumented_targets.push(spec.id)
    }
    layout_ids.set(spec.id, None)
    target_features.set(spec.id, Map([]))
    target_queues.set(spec.id, [])
    target_queue_seen.set(spec.id, Map([]))
    target_selections.set(spec.id, 0)
  }

  let corpus = try {
    @corpus.Corpus::new(max_input_len=options.base.max_input_len)
  } catch {
    _ => raise InvalidConfig("invalid corpus max_input_len")
  }
  let mutator = try {
    @mutator.Mutator::new(
      @mutator.MutatorConfig::new(
        seed=options.base.seed,
        max_input_len=options.base.max_input_len,
        max_candidates=options.base.max_iterations,
      ),
    )
  } catch {
    _ => raise InvalidConfig("invalid mutator config")
  }
  let initial_seeds : Array[Bytes] = []
  for i = 0; i < seeds.length(); i = i + 1 {
    if seeds[i].length() <= options.base.max_input_len {
      initial_seeds.push(seeds[i])
    }
  }
  let effective_seeds = if initial_seeds.length() == 0 {
    [b""]
  } else {
    initial_seeds
  }
  let effective_identity = if identity.length() > 0 {
    identity
  } else {
    "\{options.base.target_id}@\{options.base.target_version}:\{options.scheduler.to_string()}"
  }
  {
    options,
    identity: effective_identity,
    seeds: effective_seeds,
    seed_index: 0,
    corpus,
    all_parents: [],
    parent_bytes: Map([]),
    parent_select_counts: Map([]),
    target_order,
    instrumented_targets,
    coverage_required,
    layout_ids,
    target_features,
    target_queues,
    target_queue_seen,
    target_selections,
    rr_cursor: 0,
    explore_step_count: 0,
    sched_rng: @rng.Rng::new(options.base.seed ^ 0xa5a5a5a5a5a5a5a5UL),
    mutator,
    next_case_id: 1,
    pending: None,
    active: None,
    iterations: 0,
    passes: 0,
    rejects: 0,
    failures: 0,
    confirm_evals: 0,
    shrink_evals: 0,
    verify_evals: 0,
    duplicate_failures: 0,
    findings: [],
    flaky_findings: [],
    confirmed_index: Map([]),
    stop_reason: None,
    infra_error: None,
  }
}

///|
pub fn MultiCampaign::summary(self : MultiCampaign) -> MultiSummary {
  let reason = match self.stop_reason {
    Some(r) => r
    None => Completed
  }
  let stats : Array[TargetStats] = []
  for i = 0; i < self.target_order.length(); i = i + 1 {
    let tid = self.target_order[i]
    let feats = self.target_features.get(tid).unwrap()
    let q = self.target_queues.get(tid).unwrap()
    let sel = self.target_selections.get(tid).unwrap_or(0)
    let lid = self.layout_ids.get(tid).unwrap_or(None)
    stats.push({
      target_id: tid,
      layout_id: lid,
      unique_features: feats.length(),
      queue_size: q.length(),
      selections: sel,
    })
  }
  {
    stop_reason: reason,
    scheduler: self.options.scheduler,
    iterations: self.iterations,
    passes: self.passes,
    rejects: self.rejects,
    failures: self.failures,
    confirm_evals: self.confirm_evals,
    shrink_evals: self.shrink_evals,
    verify_evals: self.verify_evals,
    duplicate_failures: self.duplicate_failures,
    corpus_size: self.corpus.len(),
    target_stats: stats,
    findings: self.findings.copy(),
    flaky_findings: self.flaky_findings.copy(),
    infra_error: self.infra_error,
  }
}

///|
fn MultiCampaign::issue(
  self : MultiCampaign,
  phase : Phase,
  input : Bytes,
) -> (Int, Phase, Bytes) {
  let id = self.next_case_id
  self.next_case_id = id + 1
  self.pending = Some({ case_id: id, phase, input })
  (id, phase, input)
}

///|
fn MultiCampaign::pick_parent_uniform(self : MultiCampaign) -> Bytes {
  if self.all_parents.length() == 0 {
    return b""
  }
  let idx = self.sched_rng.next_int_bound(self.all_parents.length())
  let sha = self.all_parents[idx]
  let cur = self.parent_select_counts.get(sha).unwrap_or(0)
  self.parent_select_counts.set(sha, cur + 1)
  self.parent_bytes.get(sha).unwrap_or(b"")
}

///|
fn MultiCampaign::pick_parent(self : MultiCampaign) -> Bytes {
  if self.all_parents.length() == 0 {
    return b""
  }
  match self.options.scheduler {
    UniformV1 => self.pick_parent_uniform()
    BalancedV1 => {
      let step_idx = self.explore_step_count
      self.explore_step_count = step_idx + 1
      // 1 out of 5 steps: uniform random draw from all parents
      if step_idx % 5 == 4 || self.instrumented_targets.length() == 0 {
        return self.pick_parent_uniform()
      }
      // Round-robin across instrumented targets in configured order
      let tid = self.instrumented_targets[self.rr_cursor % self.instrumented_targets.length()]
      self.rr_cursor = (self.rr_cursor + 1) % self.instrumented_targets.length()
      let prev_sel = self.target_selections.get(tid).unwrap_or(0)
      self.target_selections.set(tid, prev_sel + 1)

      let q = self.target_queues.get(tid).unwrap()
      if q.length() == 0 {
        return self.pick_parent_uniform()
      }
      // Pick parent with minimum selection count; tie-break by ascending wire SHA
      let mut best_sha = q[0]
      let mut best_cnt = self.parent_select_counts.get(best_sha).unwrap_or(0)
      for i = 1; i < q.length(); i = i + 1 {
        let cand_sha = q[i]
        let cand_cnt = self.parent_select_counts.get(cand_sha).unwrap_or(0)
        if cand_cnt < best_cnt || (cand_cnt == best_cnt && cand_sha < best_sha) {
          best_sha = cand_sha
          best_cnt = cand_cnt
        }
      }
      self.parent_select_counts.set(best_sha, best_cnt + 1)
      self.parent_bytes.get(best_sha).unwrap_or(b"")
    }
  }
}

///|
fn MultiCampaign::finalize_confirmed(
  self : MultiCampaign,
  af : MultiActiveFinding,
  use_original : Bool,
) -> Unit {
  let min_input = if use_original { af.original_input } else { af.best_input }
  let min_detail = if use_original {
    af.original_detail
  } else {
    af.best_detail
  }
  let min_sha = @hash.sha256_hex(min_input)
  let finding : CampaignFinding = {
    finding_id: af.finding_id,
    key: af.key,
    property_id: af.property_id,
    kind: af.kind,
    rule_id: af.rule_id,
    roles: af.roles,
    iteration: af.iteration,
    original_input: af.original_input,
    minimized_input: min_input,
    original_sha256: af.original_sha256,
    minimized_sha256: min_sha,
    status: Confirmed,
    shrink_steps: af.shrink_steps,
    original_detail: af.original_detail,
    minimized_detail: min_detail,
    duplicates: 0,
  }
  let idx = self.findings.length()
  self.findings.push(finding)
  self.confirmed_index.set(af.finding_id, idx)
  self.active = None
  if self.findings.length() >= self.options.base.max_findings {
    self.stop_reason = Some(MaxFindingsReached)
  }
}

///|
fn MultiCampaign::preserve_unconfirmed_on_infra(
  self : MultiCampaign,
  af : MultiActiveFinding,
) -> Unit {
  let min_input = af.best_input
  let min_sha = @hash.sha256_hex(min_input)
  let finding : CampaignFinding = {
    finding_id: af.finding_id,
    key: af.key,
    property_id: af.property_id,
    kind: af.kind,
    rule_id: af.rule_id,
    roles: af.roles,
    iteration: af.iteration,
    original_input: af.original_input,
    minimized_input: min_input,
    original_sha256: af.original_sha256,
    minimized_sha256: min_sha,
    status: Unconfirmed,
    shrink_steps: af.shrink_steps,
    original_detail: af.original_detail,
    minimized_detail: af.best_detail,
    duplicates: 0,
  }
  self.findings.push(finding)
  self.active = None
}

///|
fn MultiCampaign::record_flaky(
  self : MultiCampaign,
  af : MultiActiveFinding,
) -> Unit {
  let finding : CampaignFinding = {
    finding_id: af.finding_id,
    key: af.key,
    property_id: af.property_id,
    kind: af.kind,
    rule_id: af.rule_id,
    roles: af.roles,
    iteration: af.iteration,
    original_input: af.original_input,
    minimized_input: af.original_input,
    original_sha256: af.original_sha256,
    minimized_sha256: af.original_sha256,
    status: Flaky,
    shrink_steps: 0,
    original_detail: af.original_detail,
    minimized_detail: af.original_detail,
    duplicates: 0,
  }
  self.flaky_findings.push(finding)
  self.active = None
}

///|
fn MultiCampaign::start_shrink_or_finalize(
  self : MultiCampaign,
  af : MultiActiveFinding,
) -> Unit {
  if self.options.base.shrink_budget > 0 && af.original_input.length() > 0 {
    let shrinker = StepShrinker::new(
      af.original_input,
      self.options.base.shrink_budget,
    )
    af.stage = Shrinking(shrinker)
  } else {
    self.finalize_confirmed(af, true)
  }
}

///|
/// Returns the next case `(case_id, phase, input)` or `None` when done.
pub fn MultiCampaign::next(
  self : MultiCampaign,
) -> (Int, Phase, Bytes)? raise CampaignError {
  match self.pending {
    Some(p) => raise PendingCaseExists(p.case_id)
    None => ()
  }
  match self.stop_reason {
    Some(_) => return None
    None => ()
  }
  while true {
    match self.active {
      Some(af) =>
        match af.stage {
          Confirming(rem) =>
            if rem > 0 {
              return Some(self.issue(Confirm, af.original_input))
            } else {
              self.start_shrink_or_finalize(af)
              match self.stop_reason {
                Some(_) => return None
                None => continue
              }
            }
          Shrinking(shrinker) =>
            match shrinker.next_candidate() {
              Some(cand) => return Some(self.issue(Shrink, cand))
              None =>
                if af.best_input != af.original_input &&
                  self.options.base.confirm_runs > 0 {
                  af.stage = Verifying(self.options.base.confirm_runs)
                  continue
                } else {
                  self.finalize_confirmed(af, false)
                  match self.stop_reason {
                    Some(_) => return None
                    None => break
                  }
                }
            }
          Verifying(rem) =>
            if rem > 0 {
              return Some(self.issue(Verify, af.best_input))
            } else {
              self.finalize_confirmed(af, false)
              match self.stop_reason {
                Some(_) => return None
                None => break
              }
            }
        }
      None => break
    }
  }
  if self.iterations >= self.options.base.max_iterations {
    self.stop_reason = Some(Completed)
    return None
  }
  if self.seed_index < self.seeds.length() {
    let seed_bytes = self.seeds[self.seed_index]
    self.seed_index = self.seed_index + 1
    return Some(self.issue(Seed, seed_bytes))
  }
  let base = self.pick_parent()
  let next_cand = try {
    self.mutator.mutate_havoc(
      base,
      max_steps=self.options.base.max_mutations_per_step,
    )
  } catch {
    _ => None
  }
  match next_cand {
    None => {
      self.stop_reason = Some(Exhausted)
      None
    }
    Some(cand) => Some(self.issue(Explore, cand))
  }
}

///|
fn MultiCampaign::ensure_parent_stored(
  self : MultiCampaign,
  input : Bytes,
) -> String? {
  let sha = @hash.sha256_hex(input)
  if self.parent_bytes.get(sha) is Some(_) {
    return Some(sha)
  }
  let inserted = try {
    let (_, ins) = self.corpus.insert(input)
    ins
  } catch {
    _ => false
  }
  if inserted {
    self.all_parents.push(sha)
    self.parent_bytes.set(sha, input)
    if self.parent_select_counts.get(sha) is None {
      self.parent_select_counts.set(sha, 0)
    }
    Some(sha)
  } else {
    self.parent_bytes.get(sha).map(fn(_) { sha })
  }
}

///|
fn MultiCampaign::submit_matched_coverage(
  self : MultiCampaign,
  phase : Phase,
  input : Bytes,
  reports : Array[TargetCoverageReport],
) -> Unit {
  // Index reports by target_id so response arrival order NEVER affects state!
  let by_target : Map[String, TargetCoverageReport] = Map([])
  for i = 0; i < reports.length(); i = i + 1 {
    let rep = reports[i]
    by_target.set(rep.target_id, rep)
  }

  // Validate coverage_required and layout_id stability in configured target order
  for i = 0; i < self.target_order.length(); i = i + 1 {
    let tid = self.target_order[i]
    let req = self.coverage_required.get(tid).unwrap_or(false)
    match by_target.get(tid) {
      None =>
        if req {
          let msg = "missing coverage report for required target \{tid}"
          self.infra_error = Some(msg)
          self.stop_reason = Some(InfraError(msg))
          return
        }
      Some(rep) => {
        if req && (rep.feature_ids is None || rep.layout_id is None) {
          let msg = "missing required coverage fields (layout_id/feature_ids) for target \{tid}"
          self.infra_error = Some(msg)
          self.stop_reason = Some(InfraError(msg))
          return
        }
        match rep.layout_id {
          Some(lid) =>
            match self.layout_ids.get(tid).unwrap_or(None) {
              None => self.layout_ids.set(tid, Some(lid))
              Some(prev_lid) =>
                if prev_lid != lid {
                  let msg = "layout_id changed for target \{tid}: expected \{prev_lid}, got \{lid}"
                  self.infra_error = Some(msg)
                  self.stop_reason = Some(InfraError(msg))
                  return
                }
            }
          None => ()
        }
      }
    }
  }

  // Record novel features independently per (target_id, layout_id, local_feature_id)
  let mut any_novel = false
  let novel_targets : Array[String] = []
  for i = 0; i < self.target_order.length(); i = i + 1 {
    let tid = self.target_order[i]
    match by_target.get(tid) {
      Some(rep) =>
        match rep.feature_ids {
          Some(fids) => {
            let fset = self.target_features.get(tid).unwrap()
            let mut target_novel = false
            for j = 0; j < fids.length(); j = j + 1 {
              let fid = fids[j]
              if fset.get(fid) is None {
                fset.set(fid, true)
                target_novel = true
                any_novel = true
              }
            }
            if target_novel {
              novel_targets.push(tid)
            }
          }
          None => ()
        }
      None => ()
    }
  }

  // Promote parent to shared corpus and per-target queues if Seed or any target saw novel feature
  if phase == Seed || any_novel {
    match self.ensure_parent_stored(input) {
      Some(sha) => {
        for i = 0; i < novel_targets.length(); i = i + 1 {
          let tid = novel_targets[i]
          let qseen = self.target_queue_seen.get(tid).unwrap()
          if qseen.get(sha) is None {
            qseen.set(sha, true)
            self.target_queues.get(tid).unwrap().push(sha)
          }
        }
      }
      None => ()
    }
  }
}

///|
pub fn MultiCampaign::submit(
  self : MultiCampaign,
  case_id : Int,
  result : MultiCaseResult,
) -> Unit raise CampaignError {
  let pending = match self.pending {
    Some(p) => p
    None => raise NoPendingCase
  }
  if pending.case_id != case_id {
    raise CaseIdMismatch(pending.case_id, case_id)
  }
  self.pending = None
  match pending.phase {
    Seed | Explore =>
      match result {
        InfraError(msg) => {
          self.infra_error = Some(msg)
          self.stop_reason = Some(InfraError(msg))
        }
        AllMatched(reports) => {
          self.iterations = self.iterations + 1
          self.passes = self.passes + 1
          self.submit_matched_coverage(pending.phase, pending.input, reports)
        }
        Rejected(_reason) => {
          // Reject / inconclusive MUST NOT advance coverage or parent queues
          self.iterations = self.iterations + 1
          self.rejects = self.rejects + 1
        }
        Diverged(failure, pair_roles) => {
          self.iterations = self.iterations + 1
          self.failures = self.failures + 1
          let roles = if pair_roles.length() > 0 {
            pair_roles
          } else {
            self.options.base.roles.copy()
          }
          let key = @compare.FailureKey::from_failure(
            self.options.base.target_id,
            failure,
            roles,
          )
          let fid = key.finding_id()
          match self.confirmed_index.get(fid) {
            Some(existing_idx) => {
              self.duplicate_failures = self.duplicate_failures + 1
              self.findings[existing_idx].duplicates =
                self.findings[existing_idx].duplicates + 1
            }
            None => {
              let orig_sha = @hash.sha256_hex(pending.input)
              let af : MultiActiveFinding = {
                finding_id: fid,
                key,
                property_id: failure.property_id,
                kind: failure.kind,
                rule_id: failure.rule_id,
                roles,
                iteration: self.iterations,
                original_input: pending.input,
                original_sha256: orig_sha,
                original_detail: failure.detail,
                best_input: pending.input,
                best_detail: failure.detail,
                shrink_steps: 0,
                stage: Confirming(self.options.base.confirm_runs),
              }
              self.active = Some(af)
              if self.options.base.confirm_runs == 0 {
                self.start_shrink_or_finalize(af)
              }
            }
          }
        }
      }
    Confirm => {
      self.confirm_evals = self.confirm_evals + 1
      match self.active {
        None => ()
        Some(af) =>
          match result {
            InfraError(msg) => {
              self.preserve_unconfirmed_on_infra(af)
              self.infra_error = Some(msg)
              self.stop_reason = Some(InfraError(msg))
            }
            Diverged(failure, pair_roles) => {
              let roles = if pair_roles.length() > 0 {
                pair_roles
              } else {
                af.roles
              }
              let key = @compare.FailureKey::from_failure(
                self.options.base.target_id,
                failure,
                roles,
              )
              if key == af.key {
                match af.stage {
                  Confirming(rem) =>
                    if rem <= 1 {
                      self.start_shrink_or_finalize(af)
                    } else {
                      af.stage = Confirming(rem - 1)
                    }
                  _ => ()
                }
              } else {
                self.record_flaky(af)
              }
            }
            _ => self.record_flaky(af)
          }
      }
    }
    Shrink => {
      self.shrink_evals = self.shrink_evals + 1
      match self.active {
        None => ()
        Some(af) =>
          match result {
            InfraError(msg) => {
              self.preserve_unconfirmed_on_infra(af)
              self.infra_error = Some(msg)
              self.stop_reason = Some(InfraError(msg))
            }
            Diverged(failure, pair_roles) => {
              // Origin pair and failure key are locked during shrinking!
              let key = @compare.FailureKey::from_failure(
                self.options.base.target_id,
                failure,
                pair_roles,
              )
              let matched = key == af.key
              af.shrink_steps = af.shrink_steps + 1
              if matched {
                af.best_input = pending.input
                af.best_detail = failure.detail
              }
              match af.stage {
                Shrinking(shrinker) => shrinker.report(matched)
                _ => ()
              }
            }
            _ => {
              af.shrink_steps = af.shrink_steps + 1
              match af.stage {
                Shrinking(shrinker) => shrinker.report(false)
                _ => ()
              }
            }
          }
      }
    }
    Verify => {
      self.verify_evals = self.verify_evals + 1
      match self.active {
        None => ()
        Some(af) =>
          match result {
            InfraError(msg) => {
              self.finalize_confirmed(af, true)
              self.infra_error = Some(msg)
              self.stop_reason = Some(InfraError(msg))
            }
            Diverged(failure, pair_roles) => {
              let key = @compare.FailureKey::from_failure(
                self.options.base.target_id,
                failure,
                pair_roles,
              )
              if key == af.key {
                af.best_detail = failure.detail
                match af.stage {
                  Verifying(rem) =>
                    if rem <= 1 {
                      self.finalize_confirmed(af, false)
                    } else {
                      af.stage = Verifying(rem - 1)
                    }
                  _ => ()
                }
              } else {
                self.finalize_confirmed(af, true)
              }
            }
            _ => self.finalize_confirmed(af, true)
          }
      }
    }
  }
}

///|
/// Captures a deterministic Checkpoint v2 at a clean post-all-responses boundary.
pub fn MultiCampaign::snapshot(
  self : MultiCampaign,
) -> MultiSnapshot raise CampaignError {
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
  let layout_ids : Array[(String, String?)] = []
  let per_target_features : Array[(String, Array[Int])] = []
  let target_queues : Array[(String, Array[String])] = []
  let target_selections : Array[(String, Int)] = []
  for i = 0; i < self.target_order.length(); i = i + 1 {
    let tid = self.target_order[i]
    layout_ids.push((tid, self.layout_ids.get(tid).unwrap_or(None)))
    let fset = self.target_features.get(tid).unwrap()
    let f_arr : Array[Int] = []
    fset.each(fn(k, _) { f_arr.push(k) })
    f_arr.sort()
    per_target_features.push((tid, f_arr))
    target_queues.push((tid, self.target_queues.get(tid).unwrap().copy()))
    target_selections.push((tid, self.target_selections.get(tid).unwrap_or(0)))
  }
  let all_parents : Array[(String, Bytes)] = []
  let parent_select_counts : Array[(String, Int)] = []
  for i = 0; i < self.all_parents.length(); i = i + 1 {
    let sha = self.all_parents[i]
    let data = self.parent_bytes.get(sha).unwrap()
    all_parents.push((sha, data))
    parent_select_counts.push((sha, self.parent_select_counts.get(sha).unwrap_or(0)))
  }
  {
    schema_version: MULTI_SNAPSHOT_SCHEMA_VERSION,
    identity: self.identity,
    options: self.options.base,
    scheduler: self.options.scheduler,
    target_specs: self.options.targets.copy(),
    layout_ids,
    per_target_features,
    all_parents,
    target_queues,
    parent_select_counts,
    target_selections,
    rr_cursor: self.rr_cursor,
    explore_step_count: self.explore_step_count,
    sched_rng_state: self.sched_rng.state(),
    mutator_rng_state: self.mutator.rng_state(),
    mutator_generated: self.mutator.generated_count(),
    generator_digest: self.options.generator_digest,
    comparator_digest: self.options.comparator_digest,
    seeds: self.seeds.copy(),
    seed_index: self.seed_index,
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
/// Restores a `MultiCampaign` from a Checkpoint v2, verifying schema_version (2),
/// identity, corpus SHA-256 digests, and target configuration.
pub fn MultiCampaign::restore(
  snap : MultiSnapshot,
  expected_identity : String,
) -> MultiCampaign raise CampaignError {
  if snap.schema_version != MULTI_SNAPSHOT_SCHEMA_VERSION {
    raise SnapshotError(
      "unsupported multi-snapshot schema_version: \{snap.schema_version} (expected \{MULTI_SNAPSHOT_SCHEMA_VERSION})",
    )
  }
  if snap.identity != expected_identity {
    raise IdentityMismatch(expected_identity, snap.identity)
  }
  validate_options(snap.options)
  let opts = MultiOptions::new(
    snap.options,
    snap.target_specs.copy(),
    scheduler=snap.scheduler,
    generator_digest=snap.generator_digest,
    comparator_digest=snap.comparator_digest,
  )
  let camp = MultiCampaign::new(opts, snap.seeds, identity=snap.identity)
  camp.seed_index = snap.seed_index
  camp.rr_cursor = snap.rr_cursor
  camp.explore_step_count = snap.explore_step_count
  camp.next_case_id = snap.next_case_id
  camp.iterations = snap.iterations
  camp.passes = snap.passes
  camp.rejects = snap.rejects
  camp.failures = snap.failures
  camp.confirm_evals = snap.confirm_evals
  camp.shrink_evals = snap.shrink_evals
  camp.verify_evals = snap.verify_evals
  camp.duplicate_failures = snap.duplicate_failures

  // Restore shared corpus with SHA-256 verification
  for i = 0; i < snap.all_parents.length(); i = i + 1 {
    let (sha, data) = snap.all_parents[i]
    try {
      let _ = camp.corpus.insert_verified(sha, data)
    } catch {
      _ => raise SnapshotError("corrupt parent in multi-snapshot: \{sha}")
    }
    camp.all_parents.push(sha)
    camp.parent_bytes.set(sha, data)
  }
  for i = 0; i < snap.parent_select_counts.length(); i = i + 1 {
    let (sha, cnt) = snap.parent_select_counts[i]
    camp.parent_select_counts.set(sha, cnt)
  }
  for i = 0; i < snap.layout_ids.length(); i = i + 1 {
    let (tid, lid) = snap.layout_ids[i]
    camp.layout_ids.set(tid, lid)
  }
  for i = 0; i < snap.per_target_features.length(); i = i + 1 {
    let (tid, fids) = snap.per_target_features[i]
    let fset : Map[Int, Bool] = Map([])
    for j = 0; j < fids.length(); j = j + 1 {
      fset.set(fids[j], true)
    }
    camp.target_features.set(tid, fset)
  }
  for i = 0; i < snap.target_queues.length(); i = i + 1 {
    let (tid, q) = snap.target_queues[i]
    let qseen : Map[String, Bool] = Map([])
    for j = 0; j < q.length(); j = j + 1 {
      qseen.set(q[j], true)
    }
    camp.target_queues.set(tid, q.copy())
    camp.target_queue_seen.set(tid, qseen)
  }
  for i = 0; i < snap.target_selections.length(); i = i + 1 {
    let (tid, sel) = snap.target_selections[i]
    camp.target_selections.set(tid, sel)
  }
  let restored_mutator = try {
    @mutator.Mutator::restore(
      @mutator.MutatorConfig::new(
        seed=snap.options.seed,
        max_input_len=snap.options.max_input_len,
        max_candidates=snap.options.max_iterations,
      ),
      snap.mutator_rng_state,
      snap.mutator_generated,
    )
  } catch {
    _ => raise SnapshotError("invalid mutator state in multi-snapshot")
  }
  let confirmed_index : Map[String, Int] = Map([])
  for i = 0; i < snap.findings.length(); i = i + 1 {
    let f = snap.findings[i]
    if f.status == Confirmed {
      confirmed_index.set(f.finding_id, i)
    }
  }
  {
    ..camp,
    sched_rng: @rng.Rng::from_state(snap.sched_rng_state),
    mutator: restored_mutator,
    findings: snap.findings.copy(),
    flaky_findings: snap.flaky_findings.copy(),
    confirmed_index,
  }
}
