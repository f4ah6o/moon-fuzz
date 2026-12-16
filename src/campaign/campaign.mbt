///|
/// Schema version for campaign snapshots and checkpoints.
pub const SNAPSHOT_SCHEMA_VERSION : Int = 1

///|
/// Errors raised by invalid campaign state transitions, configuration, or snapshots.
#derive(Eq, Debug)
pub(all) suberror CampaignError {
  InvalidConfig(String)
  PendingCaseExists(Int)
  NoPendingCase
  CaseIdMismatch(Int, Int)
  CampaignFinished
  SnapshotError(String)
  IdentityMismatch(String, String)
}

///|
/// Result submitted by the caller/host for one evaluated candidate case.
#derive(Eq, Debug)
pub(all) enum CaseResult {
  Pass(Array[Int])
  Reject(String)
  Fail(@compare.Failure, Array[Int])
  InfraError(String)
}

///|
/// Execution phase of a case issued by `Campaign::next`.
#derive(Eq, Debug)
pub(all) enum Phase {
  Seed
  Explore
  Confirm
  Shrink
  Verify
}

///|
/// Returns the canonical lowercase string for a `Phase`.
pub fn Phase::to_string(self : Phase) -> String {
  match self {
    Seed => "seed"
    Explore => "explore"
    Confirm => "confirm"
    Shrink => "shrink"
    Verify => "verify"
  }
}

///|
/// Confirmation status of a discovered finding.
#derive(Eq, Debug)
pub(all) enum FindingStatus {
  Confirmed
  Flaky
  Unconfirmed
}

///|
/// Returns the canonical lowercase string for `FindingStatus`.
pub fn FindingStatus::to_string(self : FindingStatus) -> String {
  match self {
    Confirmed => "confirmed"
    Flaky => "flaky"
    Unconfirmed => "unconfirmed"
  }
}

///|
/// Reason why the campaign stopped.
#derive(Eq, Debug)
pub(all) enum StopReason {
  Completed
  MaxFindingsReached
  Exhausted
  InfraError(String)
}

///|
/// Returns the canonical string for `StopReason`.
pub fn StopReason::to_string(self : StopReason) -> String {
  match self {
    Completed => "completed"
    MaxFindingsReached => "max_findings_reached"
    Exhausted => "exhausted"
    InfraError(_) => "infra_error"
  }
}

///|
/// Configuration options for a `Campaign`.
#derive(Eq, Debug)
pub struct Options {
  seed : UInt64
  max_iterations : Int
  max_input_len : Int
  max_mutations_per_step : Int
  shrink_budget : Int
  max_findings : Int
  confirm_runs : Int
  target_id : String
  target_version : String
  roles : Array[String]
}

///|
/// Creates `Options` with deterministic defaults.
pub fn Options::new(
  seed~ : UInt64 = 0x517cc1b727220a95UL,
  max_iterations~ : Int = 2000,
  max_input_len~ : Int = 256,
  max_mutations_per_step~ : Int = 4,
  shrink_budget~ : Int = 512,
  max_findings~ : Int = 1,
  confirm_runs~ : Int = 2,
  target_id~ : String = "default",
  target_version~ : String = "0.1.0",
  roles~ : Array[String] = ["reference", "candidate"],
) -> Options {
  {
    seed,
    max_iterations,
    max_input_len,
    max_mutations_per_step,
    shrink_budget,
    max_findings,
    confirm_runs,
    target_id,
    target_version,
    roles,
  }
}

///|
/// A finding recorded by a `Campaign`.
#derive(Eq, Debug)
pub(all) struct CampaignFinding {
  finding_id : String
  key : @compare.FailureKey
  property_id : String
  kind : String
  rule_id : String
  roles : Array[String]
  iteration : Int
  original_input : Bytes
  minimized_input : Bytes
  original_sha256 : String
  minimized_sha256 : String
  status : FindingStatus
  shrink_steps : Int
  original_detail : String
  minimized_detail : String
  mut duplicates : Int
}

///|
/// Summary of a completed or stopped `Campaign`.
#derive(Eq, Debug)
pub struct Summary {
  stop_reason : StopReason
  iterations : Int
  passes : Int
  rejects : Int
  failures : Int
  confirm_evals : Int
  shrink_evals : Int
  verify_evals : Int
  duplicate_failures : Int
  corpus_size : Int
  unique_features : Int
  findings : Array[CampaignFinding]
  flaky_findings : Array[CampaignFinding]
  infra_error : String?
}

///|
/// Next step returned by `Campaign::next`.
#derive(Eq, Debug)
pub(all) enum Step {
  Evaluate(Int, Phase, Bytes)
  Done(Summary)
}

///|
priv struct PendingCase {
  case_id : Int
  phase : Phase
  input : Bytes
}

///|
priv enum ActiveStage {
  Confirming(Int) // remaining confirm runs
  Shrinking(StepShrinker)
  Verifying(Int) // remaining verify runs on minimized input
}

///|
priv struct ActiveFinding {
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
/// Stateful pull-based fuzzing campaign engine (`next` / `submit`).
/// Shared by both synchronous SDK entrypoints and external host runners.
pub struct Campaign {
  options : Options
  identity : String
  seeds : Array[Bytes]
  mut seed_index : Int
  corpus : @corpus.Corpus
  tracker : @corpus.CoverageTracker
  queue : Array[Bytes]
  sched_rng : @rng.Rng
  mutator : @mutator.Mutator
  mut next_case_id : Int
  priv mut pending : PendingCase?
  priv mut active : ActiveFinding?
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
fn validate_options(options : Options) -> Unit raise CampaignError {
  if options.max_iterations < 0 {
    raise InvalidConfig("max_iterations must be >= 0")
  }
  if options.max_input_len < 0 {
    raise InvalidConfig("max_input_len must be >= 0")
  }
  if options.max_mutations_per_step < 1 {
    raise InvalidConfig("max_mutations_per_step must be >= 1")
  }
  if options.shrink_budget < 0 {
    raise InvalidConfig("shrink_budget must be >= 0")
  }
  if options.max_findings < 1 {
    raise InvalidConfig("max_findings must be >= 1")
  }
  if options.confirm_runs < 0 {
    raise InvalidConfig("confirm_runs must be >= 0")
  }
  if options.target_id.length() == 0 {
    raise InvalidConfig("target_id must not be empty")
  }
}

///|
/// Creates a new `Campaign` with the given `options` and initial `seeds`.
/// Optionally pass an `identity` string (e.g. manifest/build hash) verified on `restore`.
pub fn Campaign::new(
  options : Options,
  seeds : Array[Bytes],
  identity~ : String = "",
) -> Campaign raise CampaignError {
  validate_options(options)
  let corpus = try {
    @corpus.Corpus::new(max_input_len=options.max_input_len)
  } catch {
    _ => raise InvalidConfig("invalid corpus max_input_len")
  }
  let mutator = try {
    @mutator.Mutator::new(
      @mutator.MutatorConfig::new(
        seed=options.seed,
        max_input_len=options.max_input_len,
        max_candidates=options.max_iterations,
      ),
    )
  } catch {
    _ => raise InvalidConfig("invalid mutator config")
  }
  let initial_seeds : Array[Bytes] = []
  for i = 0; i < seeds.length(); i = i + 1 {
    if seeds[i].length() <= options.max_input_len {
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
    "\{options.target_id}@\{options.target_version}"
  }
  {
    options,
    identity: effective_identity,
    seeds: effective_seeds,
    seed_index: 0,
    corpus,
    tracker: @corpus.CoverageTracker::new(),
    queue: [],
    sched_rng: @rng.Rng::new(options.seed ^ 0xa5a5a5a5a5a5a5a5UL),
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
/// Returns the current `Summary` of the campaign.
pub fn Campaign::summary(self : Campaign) -> Summary {
  let reason = match self.stop_reason {
    Some(r) => r
    None => Completed
  }
  {
    stop_reason: reason,
    iterations: self.iterations,
    passes: self.passes,
    rejects: self.rejects,
    failures: self.failures,
    confirm_evals: self.confirm_evals,
    shrink_evals: self.shrink_evals,
    verify_evals: self.verify_evals,
    duplicate_failures: self.duplicate_failures,
    corpus_size: self.corpus.len(),
    unique_features: self.tracker.unique_count(),
    findings: self.findings.copy(),
    flaky_findings: self.flaky_findings.copy(),
    infra_error: self.infra_error,
  }
}

///|
fn Campaign::finalize_confirmed(
  self : Campaign,
  af : ActiveFinding,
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
  if self.findings.length() >= self.options.max_findings {
    self.stop_reason = Some(MaxFindingsReached)
  }
}

///|
fn Campaign::preserve_unconfirmed_on_infra(
  self : Campaign,
  af : ActiveFinding,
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
fn Campaign::start_shrink_or_finalize(
  self : Campaign,
  af : ActiveFinding,
) -> Unit {
  if self.options.shrink_budget > 0 && af.original_input.length() > 0 {
    let shrinker = StepShrinker::new(
      af.original_input,
      self.options.shrink_budget,
    )
    af.stage = Shrinking(shrinker)
  } else {
    self.finalize_confirmed(af, true)
  }
}

///|
fn Campaign::issue(self : Campaign, phase : Phase, input : Bytes) -> Step {
  let id = self.next_case_id
  self.next_case_id = id + 1
  self.pending = Some({ case_id: id, phase, input })
  Evaluate(id, phase, input)
}

///|
/// Advances the campaign state machine and returns the next candidate to
/// evaluate or `Done(Summary)`.
/// Raises `PendingCaseExists` without modifying state if a previous case has
/// not yet been submitted.
pub fn Campaign::next(self : Campaign) -> Step raise CampaignError {
  match self.pending {
    Some(p) => raise PendingCaseExists(p.case_id)
    None => ()
  }
  match self.stop_reason {
    Some(_) => return Done(self.summary())
    None => ()
  }
  // 1. Handle active finding confirmation / shrinking / verification
  while true {
    match self.active {
      Some(af) =>
        match af.stage {
          Confirming(remaining) =>
            if remaining > 0 {
              return self.issue(Confirm, af.original_input)
            } else {
              self.start_shrink_or_finalize(af)
              match self.stop_reason {
                Some(_) => return Done(self.summary())
                None => continue
              }
            }
          Shrinking(shrinker) =>
            match shrinker.next_candidate() {
              Some(cand) => return self.issue(Shrink, cand)
              None =>
                if af.best_input != af.original_input &&
                  self.options.confirm_runs > 0 {
                  af.stage = Verifying(self.options.confirm_runs)
                  continue
                } else {
                  self.finalize_confirmed(af, false)
                  match self.stop_reason {
                    Some(_) => return Done(self.summary())
                    None => break
                  }
                }
            }
          Verifying(remaining) =>
            if remaining > 0 {
              return self.issue(Verify, af.best_input)
            } else {
              self.finalize_confirmed(af, false)
              match self.stop_reason {
                Some(_) => return Done(self.summary())
                None => break
              }
            }
        }
      None => break
    }
  }
  // 2. Check exploration iteration budget
  if self.iterations >= self.options.max_iterations {
    self.stop_reason = Some(Completed)
    return Done(self.summary())
  }
  // 3. Seed phase
  if self.seed_index < self.seeds.length() {
    let seed_bytes = self.seeds[self.seed_index]
    self.seed_index = self.seed_index + 1
    return self.issue(Seed, seed_bytes)
  }
  // 4. Explore phase: pick base from queue (or b"" without counting as Pass if all seeds rejected)
  let base = if self.queue.length() > 0 {
    self.queue[self.sched_rng.next_int_bound(self.queue.length())]
  } else {
    b""
  }
  let next_cand = try {
    self.mutator.mutate_havoc(
      base,
      max_steps=self.options.max_mutations_per_step,
    )
  } catch {
    _ => None
  }
  match next_cand {
    None => {
      self.stop_reason = Some(Exhausted)
      Done(self.summary())
    }
    Some(cand) => self.issue(Explore, cand)
  }
}

///|
/// Submits the evaluation result for `case_id`.
/// Raises `NoPendingCase` or `CaseIdMismatch` without modifying state on
/// protocol errors.
pub fn Campaign::submit(
  self : Campaign,
  case_id : Int,
  result : CaseResult,
) -> Unit raise CampaignError {
  let pending = match self.pending {
    Some(p) => p
    None => raise NoPendingCase
  }
  if pending.case_id != case_id {
    raise CaseIdMismatch(pending.case_id, case_id)
  }
  // Valid case_id: clear pending before applying transition
  self.pending = None
  match pending.phase {
    Seed | Explore => {
      match result {
        InfraError(msg) => {
          self.infra_error = Some(msg)
          self.stop_reason = Some(InfraError(msg))
        }
        Pass(features) => {
          self.iterations = self.iterations + 1
          self.passes = self.passes + 1
          let is_novel = self.tracker.record(features)
          if pending.phase == Seed || is_novel {
            let inserted = try {
              let (_, ins) = self.corpus.insert(pending.input)
              ins
            } catch {
              _ => false
            }
            if inserted {
              self.queue.push(pending.input)
            }
          }
        }
        Reject(_code) => {
          // Reject MUST NOT consume novel features in tracker
          self.iterations = self.iterations + 1
          self.rejects = self.rejects + 1
        }
        Fail(failure, _features) => {
          self.iterations = self.iterations + 1
          self.failures = self.failures + 1
          let key = @compare.FailureKey::from_failure(
            self.options.target_id,
            failure,
            self.options.roles,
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
              let af : ActiveFinding = {
                finding_id: fid,
                key,
                property_id: failure.property_id,
                kind: failure.kind,
                rule_id: failure.rule_id,
                roles: self.options.roles.copy(),
                iteration: self.iterations,
                original_input: pending.input,
                original_sha256: orig_sha,
                original_detail: failure.detail,
                best_input: pending.input,
                best_detail: failure.detail,
                shrink_steps: 0,
                stage: Confirming(self.options.confirm_runs),
              }
              self.active = Some(af)
              if self.options.confirm_runs == 0 {
                self.start_shrink_or_finalize(af)
              }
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
            Fail(failure, _) => {
              let key = @compare.FailureKey::from_failure(
                self.options.target_id,
                failure,
                self.options.roles,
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
                // Reproduced a different key -> original finding is flaky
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
            Fail(failure, _) => {
              let key = @compare.FailureKey::from_failure(
                self.options.target_id,
                failure,
                self.options.roles,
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
              // Fallback to confirmed original input on infra failure during verify
              self.finalize_confirmed(af, true)
              self.infra_error = Some(msg)
              self.stop_reason = Some(InfraError(msg))
            }
            Fail(failure, _) => {
              let key = @compare.FailureKey::from_failure(
                self.options.target_id,
                failure,
                self.options.roles,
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
                // Minimized input unstable -> fallback to confirmed original
                self.finalize_confirmed(af, true)
              }
            }
            _ =>
              // Minimized input unstable -> fallback to confirmed original
              self.finalize_confirmed(af, true)
          }
      }
    }
  }
}

///|
fn Campaign::record_flaky(self : Campaign, af : ActiveFinding) -> Unit {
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
