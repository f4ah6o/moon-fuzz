///|
let campaigns : Map[Int, @campaign.Campaign] = Map([])

///|
let next_handle : Ref[Int] = Ref(1)

///|
fn hex_nibble(n : Int) -> Char {
  if n < 10 {
    Int::unsafe_to_char('0'.to_int() + n)
  } else {
    Int::unsafe_to_char('a'.to_int() + (n - 10))
  }
}

///|
fn parse_hex_nibble(c : UInt16) -> Int? {
  let code = c.to_int()
  if code >= '0'.to_int() && code <= '9'.to_int() {
    Some(code - '0'.to_int())
  } else if code >= 'a'.to_int() && code <= 'f'.to_int() {
    Some(10 + code - 'a'.to_int())
  } else if code >= 'A'.to_int() && code <= 'F'.to_int() {
    Some(10 + code - 'A'.to_int())
  } else {
    None
  }
}

///|
fn bytes_to_hex(data : Bytes) -> String {
  let buf = StringBuilder()
  for i = 0; i < data.length(); i = i + 1 {
    let b = data[i].to_int()
    buf.write_char(hex_nibble((b >> 4) & 0xf))
    buf.write_char(hex_nibble(b & 0xf))
  }
  buf.to_string()
}

///|
fn hex_to_bytes(hex : String) -> Bytes? {
  if hex.length() % 2 != 0 {
    return None
  }
  let out_len = hex.length() / 2
  let out = FixedArray::make(out_len, b'\x00')
  for i = 0; i < out_len; i = i + 1 {
    match (parse_hex_nibble(hex[i * 2]), parse_hex_nibble(hex[i * 2 + 1])) {
      (Some(hi), Some(lo)) => out[i] = ((hi << 4) | lo).to_byte()
      _ => return None
    }
  }
  Some(Bytes::from_array(out))
}

///|
fn parse_u64_decimal(s : String) -> UInt64? {
  if s.length() == 0 {
    return None
  }
  let mut acc = 0UL
  for i = 0; i < s.length(); i = i + 1 {
    let c = s[i].to_int()
    if c < '0'.to_int() || c > '9'.to_int() {
      return None
    }
    acc = acc * 10UL + (c - '0'.to_int()).to_uint64()
  }
  Some(acc)
}

///|
fn parse_i64_decimal(s : String) -> Int64? {
  if s.length() == 0 {
    return None
  }
  let mut neg = false
  let mut start = 0
  if s[0].to_int() == '-'.to_int() {
    neg = true
    start = 1
  }
  if start >= s.length() {
    return None
  }
  let mut acc = 0L
  for i = start; i < s.length(); i = i + 1 {
    let c = s[i].to_int()
    if c < '0'.to_int() || c > '9'.to_int() {
      return None
    }
    acc = acc * 10L + (c - '0'.to_int()).to_int64()
  }
  Some(if neg { -acc } else { acc })
}

///|
fn j_str(s : String) -> Json {
  Json::string(s)
}

///|
fn j_int(n : Int) -> Json {
  Json::number(n.to_double())
}

///|
fn j_ok(data : Json) -> String {
  let obj : Map[String, Json] = Map([])
  obj.set("ok", Json::boolean(true))
  obj.set("data", data)
  Json::object(obj).stringify()
}

///|
fn j_err(code : String, msg : String) -> String {
  let obj : Map[String, Json] = Map([])
  obj.set("ok", Json::boolean(false))
  obj.set("error_code", j_str(code))
  obj.set("error", j_str(msg))
  Json::object(obj).stringify()
}

///|
fn get_str(obj : Map[String, Json], key : String, default_val : String) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    _ => default_val
  }
}

///|
fn get_int(obj : Map[String, Json], key : String, default_val : Int) -> Int {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => default_val
  }
}

///|
fn get_u64(obj : Map[String, Json], key : String, default_val : UInt64) -> UInt64 {
  match obj.get(key) {
    Some(String(s)) =>
      match parse_u64_decimal(s) {
        Some(v) => v
        None => default_val
      }
    Some(Number(n, ..)) => n.to_uint64()
    _ => default_val
  }
}

///|
fn get_str_array(
  obj : Map[String, Json],
  key : String,
  default_val : Array[String],
) -> Array[String] {
  match obj.get(key) {
    Some(Array(arr)) => {
      let out : Array[String] = []
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          String(s) => out.push(s)
          _ => ()
        }
      }
      out
    }
    _ => default_val
  }
}

///|
fn get_int_array(obj : Map[String, Json], key : String) -> Array[Int] {
  match obj.get(key) {
    Some(Array(arr)) => {
      let out : Array[Int] = []
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          Number(n, ..) => out.push(n.to_int())
          _ => ()
        }
      }
      out
    }
    _ => []
  }
}

///|
fn finding_to_json(f : @campaign.CampaignFinding) -> Json {
  let obj : Map[String, Json] = Map([])
  obj.set("finding_id", j_str(f.finding_id))
  obj.set("property_id", j_str(f.property_id))
  obj.set("kind", j_str(f.kind))
  obj.set("rule_id", j_str(f.rule_id))
  let roles_json : Array[Json] = []
  for i = 0; i < f.roles.length(); i = i + 1 {
    roles_json.push(j_str(f.roles[i]))
  }
  obj.set("roles", Json::array(roles_json))
  obj.set("iteration", j_int(f.iteration))
  obj.set("original_hex", j_str(bytes_to_hex(f.original_input)))
  obj.set("minimized_hex", j_str(bytes_to_hex(f.minimized_input)))
  obj.set("original_sha256", j_str(f.original_sha256))
  obj.set("minimized_sha256", j_str(f.minimized_sha256))
  obj.set("status", j_str(f.status.to_string()))
  obj.set("shrink_steps", j_int(f.shrink_steps))
  obj.set("original_detail", j_str(f.original_detail))
  obj.set("minimized_detail", j_str(f.minimized_detail))
  obj.set("duplicates", j_int(f.duplicates))
  Json::object(obj)
}

///|
fn finding_from_json(j : Json, target_id : String) -> @campaign.CampaignFinding? {
  match j {
    Object(obj) => {
      let property_id = get_str(obj, "property_id", "")
      let kind = get_str(obj, "kind", "")
      let rule_id = get_str(obj, "rule_id", "")
      let roles = get_str_array(obj, "roles", ["reference", "candidate"])
      let orig_bytes = match hex_to_bytes(get_str(obj, "original_hex", "")) {
        Some(b) => b
        None => return None
      }
      let min_bytes = match hex_to_bytes(get_str(obj, "minimized_hex", "")) {
        Some(b) => b
        None => return None
      }
      let status : @campaign.FindingStatus = match get_str(obj, "status", "") {
        "confirmed" => Confirmed
        "flaky" => Flaky
        "unconfirmed" => Unconfirmed
        _ => return None
      }
      let key = @compare.FailureKey::new(
        target_id, property_id, kind, rule_id, roles,
      )
      Some({
        finding_id: get_str(obj, "finding_id", key.finding_id()),
        key,
        property_id,
        kind,
        rule_id,
        roles,
        iteration: get_int(obj, "iteration", 0),
        original_input: orig_bytes,
        minimized_input: min_bytes,
        original_sha256: get_str(
          obj,
          "original_sha256",
          @hash.sha256_hex(orig_bytes),
        ),
        minimized_sha256: get_str(
          obj,
          "minimized_sha256",
          @hash.sha256_hex(min_bytes),
        ),
        status,
        shrink_steps: get_int(obj, "shrink_steps", 0),
        original_detail: get_str(obj, "original_detail", ""),
        minimized_detail: get_str(obj, "minimized_detail", ""),
        duplicates: get_int(obj, "duplicates", 0),
      })
    }
    _ => None
  }
}

///|
fn summary_to_json(s : @campaign.Summary) -> Json {
  let obj : Map[String, Json] = Map([])
  obj.set("stop_reason", j_str(s.stop_reason.to_string()))
  obj.set("iterations", j_int(s.iterations))
  obj.set("passes", j_int(s.passes))
  obj.set("rejects", j_int(s.rejects))
  obj.set("failures", j_int(s.failures))
  obj.set("confirm_evals", j_int(s.confirm_evals))
  obj.set("shrink_evals", j_int(s.shrink_evals))
  obj.set("verify_evals", j_int(s.verify_evals))
  obj.set("duplicate_failures", j_int(s.duplicate_failures))
  obj.set("corpus_size", j_int(s.corpus_size))
  obj.set("unique_features", j_int(s.unique_features))
  let findings_json : Array[Json] = []
  for i = 0; i < s.findings.length(); i = i + 1 {
    findings_json.push(finding_to_json(s.findings[i]))
  }
  obj.set("findings", Json::array(findings_json))
  let flaky_json : Array[Json] = []
  for i = 0; i < s.flaky_findings.length(); i = i + 1 {
    flaky_json.push(finding_to_json(s.flaky_findings[i]))
  }
  obj.set("flaky_findings", Json::array(flaky_json))
  match s.infra_error {
    Some(e) => obj.set("infra_error", j_str(e))
    None => obj.set("infra_error", Json::null())
  }
  Json::object(obj)
}

///|
fn options_from_json(obj : Map[String, Json]) -> @campaign.Options {
  @campaign.Options::new(
    seed=get_u64(obj, "seed", 0x517cc1b727220a95UL),
    max_iterations=get_int(obj, "max_iterations", 2000),
    max_input_len=get_int(obj, "max_input_len", 256),
    max_mutations_per_step=get_int(obj, "max_mutations_per_step", 4),
    shrink_budget=get_int(obj, "shrink_budget", 512),
    max_findings=get_int(obj, "max_findings", 1),
    confirm_runs=get_int(obj, "confirm_runs", 2),
    target_id=get_str(obj, "target_id", "default"),
    target_version=get_str(obj, "target_version", "0.1.0"),
    roles=get_str_array(obj, "roles", ["reference", "candidate"]),
  )
}

///|
fn options_to_json(o : @campaign.Options) -> Json {
  let obj : Map[String, Json] = Map([])
  obj.set("seed", j_str(o.seed.to_string()))
  obj.set("max_iterations", j_int(o.max_iterations))
  obj.set("max_input_len", j_int(o.max_input_len))
  obj.set("max_mutations_per_step", j_int(o.max_mutations_per_step))
  obj.set("shrink_budget", j_int(o.shrink_budget))
  obj.set("max_findings", j_int(o.max_findings))
  obj.set("confirm_runs", j_int(o.confirm_runs))
  obj.set("target_id", j_str(o.target_id))
  obj.set("target_version", j_str(o.target_version))
  let roles_json : Array[Json] = []
  for i = 0; i < o.roles.length(); i = i + 1 {
    roles_json.push(j_str(o.roles[i]))
  }
  obj.set("roles", Json::array(roles_json))
  Json::object(obj)
}

///|
fn campaign_error_json(err : @campaign.CampaignError) -> String {
  match err {
    InvalidConfig(m) => j_err("invalid_config", m)
    PendingCaseExists(id) =>
      j_err("pending_case_exists", "case \{id} is still pending")
    NoPendingCase => j_err("no_pending_case", "no pending case")
    CaseIdMismatch(exp, got) =>
      j_err("case_id_mismatch", "expected case_id \{exp}, got \{got}")
    CampaignFinished => j_err("campaign_finished", "campaign already finished")
    SnapshotError(m) => j_err("snapshot_error", m)
    IdentityMismatch(exp, got) =>
      j_err("identity_mismatch", "expected identity \{exp}, got \{got}")
  }
}

///|
/// Creates a new `Campaign` from a JSON config string `{ options, seeds_hex, identity }`.
#export_name("campaign_new")
pub fn campaign_new(config_json : String) -> String {
  let parsed = try {
    @json.parse(config_json)
  } catch {
    _ => return j_err("parse_error", "invalid JSON")
  }
  match parsed {
    Object(root) => {
      let opts = match root.get("options") {
        Some(Object(o)) => options_from_json(o)
        _ => options_from_json(root)
      }
      let identity = get_str(root, "identity", "")
      let seeds_hex = get_str_array(root, "seeds_hex", [])
      let seeds : Array[Bytes] = []
      for i = 0; i < seeds_hex.length(); i = i + 1 {
        match hex_to_bytes(seeds_hex[i]) {
          Some(b) => seeds.push(b)
          None => return j_err("invalid_seed", "invalid hex seed: \{seeds_hex[i]}")
        }
      }
      let camp = try {
        @campaign.Campaign::new(opts, seeds, identity=identity)
      } catch {
        err => return campaign_error_json(err)
      }
      let h = next_handle.val
      next_handle.val = h + 1
      campaigns.set(h, camp)
      let res : Map[String, Json] = Map([])
      res.set("handle", j_int(h))
      j_ok(Json::object(res))
    }
    _ => j_err("parse_error", "expected JSON object")
  }
}

///|
/// Advances campaign `handle` by one step.
#export_name("campaign_next")
pub fn campaign_next(handle : Int) -> String {
  let camp = match campaigns.get(handle) {
    Some(c) => c
    None => return j_err("invalid_handle", "unknown campaign handle \{handle}")
  }
  let step = try {
    camp.next()
  } catch {
    err => return campaign_error_json(err)
  }
  match step {
    Evaluate(case_id, phase, bytes) => {
      let obj : Map[String, Json] = Map([])
      obj.set("kind", j_str("evaluate"))
      obj.set("case_id", j_int(case_id))
      obj.set("phase", j_str(phase.to_string()))
      obj.set("input_hex", j_str(bytes_to_hex(bytes)))
      j_ok(Json::object(obj))
    }
    Done(summary) => {
      let obj : Map[String, Json] = Map([])
      obj.set("kind", j_str("done"))
      obj.set("summary", summary_to_json(summary))
      j_ok(Json::object(obj))
    }
  }
}

///|
/// Submits a JSON `CaseResult` for `case_id` on campaign `handle`.
#export_name("campaign_submit")
pub fn campaign_submit(
  handle : Int,
  case_id : Int,
  result_json : String,
) -> String {
  let camp = match campaigns.get(handle) {
    Some(c) => c
    None => return j_err("invalid_handle", "unknown campaign handle \{handle}")
  }
  let parsed = try {
    @json.parse(result_json)
  } catch {
    _ => return j_err("parse_error", "invalid result JSON")
  }
  let res : @campaign.CaseResult = match parsed {
    Object(obj) =>
      match get_str(obj, "tag", "") {
        "pass" => Pass(get_int_array(obj, "features"))
        "reject" => Reject(get_str(obj, "code", "rejected"))
        "fail" => {
          let property_id = get_str(obj, "property_id", "default")
          let kind = get_str(obj, "kind", "value_mismatch")
          let rule_id = get_str(obj, "rule_id", "exact-v1")
          let detail = get_str(obj, "detail", "")
          let features = get_int_array(obj, "features")
          Fail(
            @compare.Failure::new(property_id, kind, rule_id, detail),
            features,
          )
        }
        "infra_error" => InfraError(get_str(obj, "message", "infra error"))
        other => return j_err("invalid_result", "unknown result tag: \{other}")
      }
    _ => return j_err("parse_error", "expected JSON object for result")
  }
  try {
    camp.submit(case_id, res)
  } catch {
    err => return campaign_error_json(err)
  }
  j_ok(Json::null())
}

///|
/// Captures a JSON-serialized `Snapshot` of campaign `handle`.
#export_name("campaign_snapshot")
pub fn campaign_snapshot(handle : Int) -> String {
  let camp = match campaigns.get(handle) {
    Some(c) => c
    None => return j_err("invalid_handle", "unknown campaign handle \{handle}")
  }
  let snap = try {
    camp.snapshot()
  } catch {
    err => return campaign_error_json(err)
  }
  let obj : Map[String, Json] = Map([])
  obj.set("schema_version", j_int(snap.schema_version))
  obj.set("identity", j_str(snap.identity))
  obj.set("options", options_to_json(snap.options))
  let seeds_json : Array[Json] = []
  for i = 0; i < snap.seeds.length(); i = i + 1 {
    seeds_json.push(j_str(bytes_to_hex(snap.seeds[i])))
  }
  obj.set("seeds_hex", Json::array(seeds_json))
  obj.set("seed_index", j_int(snap.seed_index))
  let queue_json : Array[Json] = []
  for i = 0; i < snap.queue.length(); i = i + 1 {
    queue_json.push(j_str(bytes_to_hex(snap.queue[i])))
  }
  obj.set("queue_hex", Json::array(queue_json))
  let corpus_json : Array[Json] = []
  for i = 0; i < snap.corpus_entries.length(); i = i + 1 {
    let (id, data) = snap.corpus_entries[i]
    let e : Map[String, Json] = Map([])
    e.set("id", j_str(id))
    e.set("hex", j_str(bytes_to_hex(data)))
    corpus_json.push(Json::object(e))
  }
  obj.set("corpus_entries", Json::array(corpus_json))
  let feats_json : Array[Json] = []
  for i = 0; i < snap.seen_features.length(); i = i + 1 {
    feats_json.push(j_int(snap.seen_features[i]))
  }
  obj.set("seen_features", Json::array(feats_json))
  obj.set("sched_rng_state", j_str(snap.sched_rng_state.to_string()))
  obj.set("mutator_rng_state", j_str(snap.mutator_rng_state.to_string()))
  obj.set("mutator_generated", j_int(snap.mutator_generated))
  obj.set("next_case_id", j_int(snap.next_case_id))
  obj.set("iterations", j_int(snap.iterations))
  obj.set("passes", j_int(snap.passes))
  obj.set("rejects", j_int(snap.rejects))
  obj.set("failures", j_int(snap.failures))
  obj.set("confirm_evals", j_int(snap.confirm_evals))
  obj.set("shrink_evals", j_int(snap.shrink_evals))
  obj.set("verify_evals", j_int(snap.verify_evals))
  obj.set("duplicate_failures", j_int(snap.duplicate_failures))
  let f_json : Array[Json] = []
  for i = 0; i < snap.findings.length(); i = i + 1 {
    f_json.push(finding_to_json(snap.findings[i]))
  }
  obj.set("findings", Json::array(f_json))
  let fl_json : Array[Json] = []
  for i = 0; i < snap.flaky_findings.length(); i = i + 1 {
    fl_json.push(finding_to_json(snap.flaky_findings[i]))
  }
  obj.set("flaky_findings", Json::array(fl_json))
  j_ok(Json::object(obj))
}

///|
/// Restores a `Campaign` from a JSON snapshot string and verifies `expected_identity`.
#export_name("campaign_restore")
pub fn campaign_restore(
  snapshot_json : String,
  expected_identity : String,
) -> String {
  let parsed = try {
    @json.parse(snapshot_json)
  } catch {
    _ => return j_err("parse_error", "invalid snapshot JSON")
  }
  let root = match parsed {
    Object(o) => o
    _ => return j_err("parse_error", "expected JSON object for snapshot")
  }
  let schema_version = get_int(root, "schema_version", -1)
  let identity = get_str(root, "identity", "")
  let opts = match root.get("options") {
    Some(Object(o)) => options_from_json(o)
    _ => return j_err("snapshot_error", "missing options in snapshot")
  }
  let seeds_hex = get_str_array(root, "seeds_hex", [])
  let seeds : Array[Bytes] = []
  for i = 0; i < seeds_hex.length(); i = i + 1 {
    match hex_to_bytes(seeds_hex[i]) {
      Some(b) => seeds.push(b)
      None => return j_err("snapshot_error", "invalid seed hex in snapshot")
    }
  }
  let queue_hex = get_str_array(root, "queue_hex", [])
  let queue : Array[Bytes] = []
  for i = 0; i < queue_hex.length(); i = i + 1 {
    match hex_to_bytes(queue_hex[i]) {
      Some(b) => queue.push(b)
      None => return j_err("snapshot_error", "invalid queue hex in snapshot")
    }
  }
  let corpus_entries : Array[(String, Bytes)] = []
  match root.get("corpus_entries") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          Object(e) => {
            let id = get_str(e, "id", "")
            match hex_to_bytes(get_str(e, "hex", "")) {
              Some(b) => corpus_entries.push((id, b))
              None =>
                return j_err(
                  "snapshot_error",
                  "invalid corpus hex for entry \{id}",
                )
            }
          }
          _ => return j_err("snapshot_error", "invalid corpus entry object")
        }
      }
    _ => ()
  }
  let findings : Array[@campaign.CampaignFinding] = []
  match root.get("findings") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match finding_from_json(arr[i], opts.target_id) {
          Some(f) => findings.push(f)
          None => return j_err("snapshot_error", "invalid finding in snapshot")
        }
      }
    _ => ()
  }
  let flaky_findings : Array[@campaign.CampaignFinding] = []
  match root.get("flaky_findings") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match finding_from_json(arr[i], opts.target_id) {
          Some(f) => flaky_findings.push(f)
          None =>
            return j_err("snapshot_error", "invalid flaky finding in snapshot")
        }
      }
    _ => ()
  }
  let sched_rng_state = match
    parse_u64_decimal(get_str(root, "sched_rng_state", "")) {
    Some(v) => v
    None => return j_err("snapshot_error", "invalid sched_rng_state")
  }
  let mutator_rng_state = match
    parse_u64_decimal(get_str(root, "mutator_rng_state", "")) {
    Some(v) => v
    None => return j_err("snapshot_error", "invalid mutator_rng_state")
  }
  let snap : @campaign.Snapshot = {
    schema_version,
    identity,
    options: opts,
    seeds,
    seed_index: get_int(root, "seed_index", 0),
    queue,
    corpus_entries,
    seen_features: get_int_array(root, "seen_features"),
    sched_rng_state,
    mutator_rng_state,
    mutator_generated: get_int(root, "mutator_generated", 0),
    next_case_id: get_int(root, "next_case_id", 1),
    iterations: get_int(root, "iterations", 0),
    passes: get_int(root, "passes", 0),
    rejects: get_int(root, "rejects", 0),
    failures: get_int(root, "failures", 0),
    confirm_evals: get_int(root, "confirm_evals", 0),
    shrink_evals: get_int(root, "shrink_evals", 0),
    verify_evals: get_int(root, "verify_evals", 0),
    duplicate_failures: get_int(root, "duplicate_failures", 0),
    findings,
    flaky_findings,
  }
  let camp = try {
    @campaign.Campaign::restore(snap, expected_identity)
  } catch {
    err => return campaign_error_json(err)
  }
  let h = next_handle.val
  next_handle.val = h + 1
  campaigns.set(h, camp)
  let res : Map[String, Json] = Map([])
  res.set("handle", j_int(h))
  j_ok(Json::object(res))
}

///|
/// Returns the current JSON `Summary` of campaign `handle`.
#export_name("campaign_summary")
pub fn campaign_summary(handle : Int) -> String {
  match campaigns.get(handle) {
    Some(c) => j_ok(summary_to_json(c.summary()))
    None => j_err("invalid_handle", "unknown campaign handle \{handle}")
  }
}

///|
/// Releases campaign `handle` from memory.
#export_name("campaign_drop")
pub fn campaign_drop(handle : Int) -> String {
  campaigns.remove(handle)
  j_ok(Json::null())
}

///|
fn parse_typed_value(obj : Map[String, Json]) -> @compare.Value? {
  match get_str(obj, "type", "") {
    "unit" => Some(Unit)
    "bool" =>
      match obj.get("value") {
        Some(True) => Some(Bool(true))
        Some(False) => Some(Bool(false))
        _ => None
      }
    "i32" =>
      match obj.get("value") {
        Some(Number(n, ..)) => Some(Int(n.to_int()))
        Some(String(s)) =>
          match parse_i64_decimal(s) {
            Some(v) => Some(Int(v.to_int()))
            None => None
          }
        _ => None
      }
    "i64" =>
      match obj.get("value") {
        Some(String(s)) =>
          match parse_i64_decimal(s) {
            Some(v) => Some(Int64(v))
            None => None
          }
        Some(Number(n, ..)) => Some(Int64(n.to_int64()))
        _ => None
      }
    "u64" =>
      match obj.get("value") {
        Some(String(s)) =>
          match parse_u64_decimal(s) {
            Some(v) => Some(UInt64(v))
            None => None
          }
        Some(Number(n, ..)) => Some(UInt64(n.to_uint64()))
        _ => None
      }
    "f64" =>
      match obj.get("value") {
        Some(Number(n, ..)) => Some(Float(n))
        _ => None
      }
    "str" =>
      match obj.get("value") {
        Some(String(s)) => Some(Str(s))
        _ => None
      }
    "bytes" =>
      match obj.get("value") {
        Some(String(hex)) =>
          match hex_to_bytes(hex) {
            Some(b) => Some(Bytes(b))
            None => None
          }
        _ => None
      }
    _ => None
  }
}

///|
fn parse_eval_outcome(obj : Map[String, Json]) -> @compare.EvalOutcome? {
  match get_str(obj, "tag", "") {
    "value" =>
      match parse_typed_value(obj) {
        Some(v) => Some(Value(v))
        None => None
      }
    "domain_error" => Some(DomainError(get_str(obj, "code", "")))
    "unsupported" => Some(Unsupported(get_str(obj, "reason", "")))
    _ => None
  }
}

///|
/// Compares two protocol-v1 JSON outcomes using Pure MoonBit `@compare.compare_outcomes`.
#export_name("compare_outcomes_json")
pub fn compare_outcomes_json(ref_json : String, cand_json : String) -> String {
  let r_parsed = try {
    @json.parse(ref_json)
  } catch {
    _ => return j_err("parse_error", "invalid reference JSON")
  }
  let c_parsed = try {
    @json.parse(cand_json)
  } catch {
    _ => return j_err("parse_error", "invalid candidate JSON")
  }
  let r_out = match r_parsed {
    Object(o) =>
      match parse_eval_outcome(o) {
        Some(v) => v
        None => return j_err("invalid_outcome", "invalid reference outcome")
      }
    _ => return j_err("parse_error", "expected reference JSON object")
  }
  let c_out = match c_parsed {
    Object(o) =>
      match parse_eval_outcome(o) {
        Some(v) => v
        None => return j_err("invalid_outcome", "invalid candidate outcome")
      }
    _ => return j_err("parse_error", "expected candidate JSON object")
  }
  let verdict = @compare.compare_outcomes(r_out, c_out)
  let obj : Map[String, Json] = Map([])
  match verdict {
    MatchedValue => {
      obj.set("verdict", j_str("matched_value"))
      obj.set("rule_id", j_str(@compare.EXACT_V1_ID))
    }
    MatchedError(code) => {
      obj.set("verdict", j_str("matched_error"))
      obj.set("code", j_str(code))
      obj.set("rule_id", j_str(@compare.EXACT_V1_ID))
    }
    Skipped(reason) => {
      obj.set("verdict", j_str("skipped"))
      obj.set("reason", j_str(reason))
    }
    Mismatch(kind, detail) => {
      obj.set("verdict", j_str("mismatch"))
      obj.set("kind", j_str(kind.to_string()))
      obj.set("rule_id", j_str(@compare.EXACT_V1_ID))
      obj.set("detail", j_str(detail))
    }
  }
  j_ok(Json::object(obj))
}

///|
/// Computes the canonical `finding_id` SHA-256 for a JSON `{ target_id, property_id, kind, rule_id, roles }`.
#export_name("finding_id_json")
pub fn finding_id_json(key_json : String) -> String {
  let parsed = try {
    @json.parse(key_json)
  } catch {
    _ => return j_err("parse_error", "invalid key JSON")
  }
  match parsed {
    Object(o) => {
      let key = @compare.FailureKey::new(
        get_str(o, "target_id", ""),
        get_str(o, "property_id", ""),
        get_str(o, "kind", ""),
        get_str(o, "rule_id", ""),
        get_str_array(o, "roles", []),
      )
      let res : Map[String, Json] = Map([])
      res.set("finding_id", j_str(key.finding_id()))
      res.set("canonical_json", j_str(key.to_canonical_json()))
      j_ok(Json::object(res))
    }
    _ => j_err("parse_error", "expected JSON object")
  }
}

///|
/// Computes the SHA-256 hex digest of a hex-encoded byte buffer using Pure MoonBit `@hash`.
#export_name("sha256_hex_from_hex")
pub fn sha256_hex_from_hex(input_hex : String) -> String {
  match hex_to_bytes(input_hex) {
    Some(b) => j_ok(j_str(@hash.sha256_hex(b)))
    None => j_err("invalid_hex", "invalid hex input")
  }
}
