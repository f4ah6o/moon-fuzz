///|
let multi_campaigns : Map[Int, @campaign.MultiCampaign] = Map([])

///|
fn parse_u64_hex16(hex : String) -> UInt64? {
  if hex.length() != 16 {
    return None
  }
  let mut acc = 0UL
  for i = 0; i < 16; i = i + 1 {
    match parse_hex_nibble(hex[i]) {
      Some(n) => acc = (acc << 4) | n.to_uint64()
      None => return None
    }
  }
  Some(acc)
}

///|
fn get_double(
  obj : Map[String, Json],
  key : String,
  default_val : Double,
) -> Double {
  match obj.get(key) {
    Some(Number(n, ..)) => n
    _ => default_val
  }
}

///|
fn get_bool(obj : Map[String, Json], key : String, default_val : Bool) -> Bool {
  match obj.get(key) {
    Some(True) => true
    Some(False) => false
    _ => default_val
  }
}

///|
fn parse_comparator_from_json(
  cfg_json : String,
) -> Result[(@compare.Comparator, String, String), String] {
  let parsed = try {
    @json.parse(cfg_json)
  } catch {
    _ => return Err("invalid comparator JSON")
  }
  match parsed {
    String("exact-v1") => {
      let cmp = @compare.exact_v1()
      Ok((cmp, cmp.id, "{\"id\":\"exact-v1\"}"))
    }
    Object(obj) =>
      match get_str(obj, "id", "exact-v1") {
        "exact-v1" => {
          let cmp = @compare.exact_v1()
          Ok((cmp, cmp.id, "{\"id\":\"exact-v1\"}"))
        }
        "float-v1" => {
          let abs_tol = get_double(obj, "abs_tol", 0.0)
          let rel_tol = get_double(obj, "rel_tol", 0.0)
          let nan : @compare.NanPolicy = match get_str(obj, "nan", "unequal") {
            "unequal" => Unequal
            "equal" => Equal
            other => return Err("float-v1 invalid nan policy: \{other}")
          }
          let signed_zero : @compare.SignedZeroPolicy = match
            get_str(obj, "signed_zero", "equal") {
            "equal" => Equal
            "distinct" => Distinct
            other =>
              return Err("float-v1 invalid signed_zero policy: \{other}")
          }
          let cfg = try {
            @compare.FloatConfig::new(
              abs_tol=abs_tol,
              rel_tol=rel_tol,
              nan=nan,
              signed_zero=signed_zero,
            )
          } catch {
            InvalidComparatorConfig(m) => return Err(m)
          }
          let cmp = @compare.float_v1(cfg)
          Ok((cmp, cfg.digest(), cfg.canonical_json()))
        }
        "json-v1" => {
          let numbers = get_str(obj, "numbers", "decimal")
          let max_depth = get_int(obj, "max_depth", 64)
          let max_bytes = get_int(obj, "max_bytes", 1048576)
          let max_digits = get_int(obj, "max_digits", 1024)
          let max_exponent = get_int(obj, "max_exponent", 1000000)
          let cfg = try {
            @compare.JsonConfig::new(
              numbers=numbers,
              max_depth=max_depth,
              max_bytes=max_bytes,
              max_digits=max_digits,
              max_exponent=max_exponent,
            )
          } catch {
            InvalidComparatorConfig(m) => return Err(m)
          }
          let cmp = @compare.json_v1(cfg)
          Ok((cmp, cfg.digest(), cfg.canonical_json()))
        }
        other => Err("unknown comparator id: \{other}")
      }
    _ => Err("expected comparator string or object")
  }
}

///|
/// Validates a comparator config JSON and returns `{ rule_id, digest, canonical_json }`.
pub fn comparator_digest_json(config_json : String) -> String {
  match parse_comparator_from_json(config_json) {
    Err(m) => j_err("invalid_comparator", m)
    Ok((cmp, digest, canonical)) => {
      let obj : Map[String, Json] = Map([])
      obj.set("rule_id", j_str(cmp.id))
      obj.set("digest", j_str(digest))
      obj.set("canonical_json", j_str(canonical))
      j_ok(Json::object(obj))
    }
  }
}

///|
/// Compares two protocol outcomes using a configured Pure MoonBit comparator (`exact-v1`, `float-v1`, `json-v1`).
pub fn compare_outcomes_with_config_json(
  ref_json : String,
  cand_json : String,
  config_json : String,
) -> String {
  let (cmp, _, _) = match parse_comparator_from_json(config_json) {
    Ok(v) => v
    Err(m) => return j_err("invalid_comparator", m)
  }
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
  let verdict = @compare.compare_outcomes(r_out, c_out, comparator=cmp)
  let obj : Map[String, Json] = Map([])
  match verdict {
    MatchedValue => {
      obj.set("verdict", j_str("matched_value"))
      obj.set("rule_id", j_str(cmp.id))
    }
    MatchedError(code) => {
      obj.set("verdict", j_str("matched_error"))
      obj.set("code", j_str(code))
      obj.set("rule_id", j_str(cmp.id))
    }
    Skipped(reason) => {
      obj.set("verdict", j_str("skipped"))
      obj.set("reason", j_str(reason))
    }
    Mismatch(kind, detail) => {
      obj.set("verdict", j_str("mismatch"))
      obj.set("kind", j_str(kind.to_string()))
      obj.set("rule_id", j_str(cmp.id))
      obj.set("detail", j_str(detail))
    }
  }
  j_ok(Json::object(obj))
}

///|
/// Deterministically generates wire bytes from exploration `choices_hex` using a configured generator.
pub fn generate_wire_json(gen_config_json : String, choices_hex : String) -> String {
  let choices = match hex_to_bytes(choices_hex) {
    Some(b) => b
    None => return j_err("invalid_hex", "invalid choices hex")
  }
  let parsed = try {
    @json.parse(gen_config_json)
  } catch {
    _ => return j_err("parse_error", "invalid generator config JSON")
  }
  let (gen_id, max_depth, max_nodes, max_wire_bytes) = match parsed {
    String(id) => (id, 8, 127, 4096)
    Object(obj) =>
      (
        get_str(obj, "id", "bytes-v1"),
        get_int(obj, "max_depth", 8),
        get_int(obj, "max_nodes", 127),
        get_int(obj, "max_wire_bytes", 4096),
      )
    _ => return j_err("invalid_generator", "expected generator string or object")
  }
  let out : @gen.StructuredOutput = match gen_id {
    "bytes-v1" => @gen.generate_raw_bytes_wire(choices)
    "sum-pair-v1" => @gen.generate_sum_pair_wire(choices)
    "int-expr-v1" => {
      let cfg = @gen.ExprGenConfig::new(
        max_depth=max_depth,
        max_nodes=max_nodes,
        max_wire_bytes=max_wire_bytes,
      )
      match @gen.generate_expr_wire(choices, config=cfg) {
        Ok(v) => v
        Err(reason) => return j_err("generator_failed", reason.to_string())
      }
    }
    other => return j_err("invalid_generator", "unknown generator id: \{other}")
  }
  let res : Map[String, Json] = Map([])
  res.set("choices_sha256", j_str(out.choices_sha256))
  res.set("wire_hex", j_str(bytes_to_hex(out.wire)))
  res.set("wire_sha256", j_str(out.wire_sha256))
  res.set("generator_id", j_str(out.generator_id))
  res.set("generator_version", j_int(out.generator_version))
  res.set("codec", j_str(out.codec))
  res.set("grammar_digest", j_str(out.grammar_digest))
  j_ok(Json::object(res))
}

///|
/// Returns ordered, strictly-smaller, SHA-deduplicated AST shrink candidates for an `int-expr-v1` wire payload.
pub fn expr_shrink_candidates_json(wire_hex : String) -> String {
  let wire = match hex_to_bytes(wire_hex) {
    Some(b) => b
    None => return j_err("invalid_hex", "invalid wire hex")
  }
  let expr = match @gen.parse_expr(wire) {
    Ok(e) => e
    Err(m) => return j_err("invalid_expr", m)
  }
  let cands = @gen.shrink_expr_candidates(expr)
  let arr : Array[Json] = []
  for i = 0; i < cands.length(); i = i + 1 {
    let w = cands[i].to_wire_bytes()
    let item : Map[String, Json] = Map([])
    item.set("wire_hex", j_str(bytes_to_hex(w)))
    item.set("wire_text", j_str(cands[i].to_wire_string()))
    item.set("wire_sha256", j_str(@hash.sha256_hex(w)))
    item.set("node_count", j_int(cands[i].node_count()))
    item.set("depth", j_int(cands[i].depth()))
    arr.push(Json::object(item))
  }
  j_ok(Json::array(arr))
}

///|
/// Parses an `int-expr-v1` wire payload and evaluates it with the reference mod-65536 evaluator.
pub fn expr_parse_eval_json(wire_hex : String) -> String {
  let wire = match hex_to_bytes(wire_hex) {
    Some(b) => b
    None => return j_err("invalid_hex", "invalid wire hex")
  }
  match @gen.parse_expr(wire) {
    Err(m) => j_err("invalid_expr", m)
    Ok(e) => {
      let obj : Map[String, Json] = Map([])
      obj.set("wire_text", j_str(e.to_wire_string()))
      obj.set("node_count", j_int(e.node_count()))
      obj.set("depth", j_int(e.depth()))
      obj.set("value_mod65536", j_int(@gen.eval_expr_mod65536(e)))
      obj.set("value_buggy_u8", j_int(@gen.eval_expr_buggy_u8(e)))
      j_ok(Json::object(obj))
    }
  }
}

///|
/// Mutates an `int-expr-v1` AST deterministically with a seed string.
pub fn expr_mutate_json(wire_hex : String, seed_str : String) -> String {
  let wire = match hex_to_bytes(wire_hex) {
    Some(b) => b
    None => return j_err("invalid_hex", "invalid wire hex")
  }
  let seed = match parse_u64_decimal(seed_str) {
    Some(s) => s
    None => return j_err("invalid_seed", "invalid decimal u64 seed")
  }
  let expr = match @gen.parse_expr(wire) {
    Ok(e) => e
    Err(m) => return j_err("invalid_expr", m)
  }
  let mutated = @gen.mutate_expr(expr, @rng.Rng::new(seed))
  let w = mutated.to_wire_bytes()
  let obj : Map[String, Json] = Map([])
  obj.set("wire_hex", j_str(bytes_to_hex(w)))
  obj.set("wire_text", j_str(mutated.to_wire_string()))
  obj.set("wire_sha256", j_str(@hash.sha256_hex(w)))
  obj.set("node_count", j_int(mutated.node_count()))
  obj.set("depth", j_int(mutated.depth()))
  j_ok(Json::object(obj))
}

///|
fn multi_summary_to_json(s : @campaign.MultiSummary) -> Json {
  let obj : Map[String, Json] = Map([])
  obj.set("stop_reason", j_str(s.stop_reason.to_string()))
  obj.set("scheduler", j_str(s.scheduler.to_string()))
  obj.set("iterations", j_int(s.iterations))
  obj.set("passes", j_int(s.passes))
  obj.set("rejects", j_int(s.rejects))
  obj.set("failures", j_int(s.failures))
  obj.set("confirm_evals", j_int(s.confirm_evals))
  obj.set("shrink_evals", j_int(s.shrink_evals))
  obj.set("verify_evals", j_int(s.verify_evals))
  obj.set("duplicate_failures", j_int(s.duplicate_failures))
  obj.set("corpus_size", j_int(s.corpus_size))
  let stats_json : Array[Json] = []
  for i = 0; i < s.target_stats.length(); i = i + 1 {
    let st = s.target_stats[i]
    let t_obj : Map[String, Json] = Map([])
    t_obj.set("target_id", j_str(st.target_id))
    match st.layout_id {
      Some(lid) => t_obj.set("layout_id", j_str(lid))
      None => t_obj.set("layout_id", Json::null())
    }
    t_obj.set("unique_features", j_int(st.unique_features))
    t_obj.set("queue_size", j_int(st.queue_size))
    t_obj.set("selections", j_int(st.selections))
    stats_json.push(Json::object(t_obj))
  }
  obj.set("target_stats", Json::array(stats_json))
  let f_json : Array[Json] = []
  for i = 0; i < s.findings.length(); i = i + 1 {
    f_json.push(finding_to_json(s.findings[i]))
  }
  obj.set("findings", Json::array(f_json))
  let fl_json : Array[Json] = []
  for i = 0; i < s.flaky_findings.length(); i = i + 1 {
    fl_json.push(finding_to_json(s.flaky_findings[i]))
  }
  obj.set("flaky_findings", Json::array(fl_json))
  match s.infra_error {
    Some(e) => obj.set("infra_error", j_str(e))
    None => obj.set("infra_error", Json::null())
  }
  Json::object(obj)
}

///|
fn parse_target_specs(arr : Array[Json]) -> Array[@campaign.MultiTargetSpec]? {
  let out : Array[@campaign.MultiTargetSpec] = []
  for i = 0; i < arr.length(); i = i + 1 {
    match arr[i] {
      Object(o) => {
        let id = get_str(o, "id", "")
        if id.length() == 0 {
          return None
        }
        let cov = get_bool(o, "coverage_required", false)
        out.push({ id, coverage_required: cov })
      }
      _ => return None
    }
  }
  Some(out)
}

///|
/// Creates a new `MultiCampaign` (M08A/M08B).
pub fn multi_campaign_new(config_json : String) -> String {
  let parsed = try {
    @json.parse(config_json)
  } catch {
    _ => return j_err("parse_error", "invalid JSON")
  }
  match parsed {
    Object(root) => {
      let base = match root.get("options") {
        Some(Object(o)) => options_from_json(o)
        _ => options_from_json(root)
      }
      let scheduler = match
        @campaign.SchedulerKind::from_string(
          get_str(root, "scheduler", "uniform-v1"),
        ) {
        Some(s) => s
        None => return j_err("invalid_config", "unknown scheduler")
      }
      let targets = match root.get("targets") {
        Some(Array(arr)) =>
          match parse_target_specs(arr) {
            Some(t) => t
            None => return j_err("invalid_config", "invalid targets array")
          }
        _ => return j_err("invalid_config", "missing targets array")
      }
      let identity = get_str(root, "identity", "")
      let generator_digest = get_str(root, "generator_digest", "bytes-v1")
      let comparator_digest = get_str(root, "comparator_digest", "exact-v1")
      let seeds_hex = get_str_array(root, "seeds_hex", [])
      let seeds : Array[Bytes] = []
      for i = 0; i < seeds_hex.length(); i = i + 1 {
        match hex_to_bytes(seeds_hex[i]) {
          Some(b) => seeds.push(b)
          None => return j_err("invalid_seed", "invalid hex seed")
        }
      }
      let mopts = @campaign.MultiOptions::new(
        base,
        targets,
        scheduler=scheduler,
        generator_digest=generator_digest,
        comparator_digest=comparator_digest,
      )
      let camp = try {
        @campaign.MultiCampaign::new(mopts, seeds, identity=identity)
      } catch {
        err => return campaign_error_json(err)
      }
      let h = next_handle.val
      next_handle.val = h + 1
      multi_campaigns.set(h, camp)
      let res : Map[String, Json] = Map([])
      res.set("handle", j_int(h))
      j_ok(Json::object(res))
    }
    _ => j_err("parse_error", "expected JSON object")
  }
}

///|
/// Advances `MultiCampaign` `handle` by one step.
pub fn multi_campaign_next(handle : Int) -> String {
  let camp = match multi_campaigns.get(handle) {
    Some(c) => c
    None =>
      return j_err("invalid_handle", "unknown multi_campaign handle \{handle}")
  }
  let step = try {
    camp.next()
  } catch {
    err => return campaign_error_json(err)
  }
  match step {
    Some((case_id, phase, bytes)) => {
      let obj : Map[String, Json] = Map([])
      obj.set("kind", j_str("evaluate"))
      obj.set("case_id", j_int(case_id))
      obj.set("phase", j_str(phase.to_string()))
      obj.set("input_hex", j_str(bytes_to_hex(bytes)))
      j_ok(Json::object(obj))
    }
    None => {
      let obj : Map[String, Json] = Map([])
      obj.set("kind", j_str("done"))
      obj.set("summary", multi_summary_to_json(camp.summary()))
      j_ok(Json::object(obj))
    }
  }
}

///|
/// Submits a `MultiCaseResult` JSON for `case_id` on `MultiCampaign` `handle`.
pub fn multi_campaign_submit(
  handle : Int,
  case_id : Int,
  result_json : String,
) -> String {
  let camp = match multi_campaigns.get(handle) {
    Some(c) => c
    None =>
      return j_err("invalid_handle", "unknown multi_campaign handle \{handle}")
  }
  let parsed = try {
    @json.parse(result_json)
  } catch {
    _ => return j_err("parse_error", "invalid result JSON")
  }
  let res : @campaign.MultiCaseResult = match parsed {
    Object(obj) =>
      match get_str(obj, "tag", "") {
        "all_matched" => {
          let reports : Array[@campaign.TargetCoverageReport] = []
          match obj.get("coverage") {
            Some(Array(arr)) =>
              for i = 0; i < arr.length(); i = i + 1 {
                match arr[i] {
                  Object(ro) => {
                    let tid = get_str(ro, "target_id", "")
                    let lid : String? = match ro.get("layout_id") {
                      Some(String(s)) => Some(s)
                      _ => None
                    }
                    let fids : Array[Int]? = match ro.get("feature_ids") {
                      Some(Array(fa)) => {
                        let out : Array[Int] = []
                        for k = 0; k < fa.length(); k = k + 1 {
                          match fa[k] {
                            Number(n, ..) => out.push(n.to_int())
                            _ => ()
                          }
                        }
                        Some(out)
                      }
                      _ => None
                    }
                    reports.push({
                      target_id: tid,
                      layout_id: lid,
                      feature_ids: fids,
                    })
                  }
                  _ => ()
                }
              }
            _ => ()
          }
          AllMatched(reports)
        }
        "diverged" => {
          let property_id = get_str(obj, "property_id", "default")
          let kind = get_str(obj, "kind", "value_mismatch")
          let rule_id = get_str(obj, "rule_id", "exact-v1")
          let detail = get_str(obj, "detail", "")
          let pair_details = get_str_array(obj, "pair_details", [])
          Diverged(
            @compare.Failure::new(property_id, kind, rule_id, detail),
            pair_details,
          )
        }
        "rejected" => Rejected(get_str(obj, "reason", "rejected"))
        "infra_error" => InfraError(get_str(obj, "message", "infra error"))
        other => return j_err("invalid_result", "unknown result tag: \{other}")
      }
    _ => return j_err("parse_error", "expected JSON object")
  }
  try {
    camp.submit(case_id, res)
  } catch {
    err => return campaign_error_json(err)
  }
  j_ok(Json::null())
}

///|
/// Captures a Checkpoint v2 JSON snapshot of `MultiCampaign` `handle`.
pub fn multi_campaign_snapshot(handle : Int) -> String {
  let camp = match multi_campaigns.get(handle) {
    Some(c) => c
    None =>
      return j_err("invalid_handle", "unknown multi_campaign handle \{handle}")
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
  obj.set("scheduler", j_str(snap.scheduler.to_string()))
  obj.set("generator_digest", j_str(snap.generator_digest))
  obj.set("comparator_digest", j_str(snap.comparator_digest))
  let specs_json : Array[Json] = []
  for i = 0; i < snap.target_specs.length(); i = i + 1 {
    let ts = snap.target_specs[i]
    let m : Map[String, Json] = Map([])
    m.set("id", j_str(ts.id))
    m.set("coverage_required", Json::boolean(ts.coverage_required))
    specs_json.push(Json::object(m))
  }
  obj.set("target_specs", Json::array(specs_json))
  let lids_json : Map[String, Json] = Map([])
  for i = 0; i < snap.layout_ids.length(); i = i + 1 {
    let (tid, lid) = snap.layout_ids[i]
    match lid {
      Some(s) => lids_json.set(tid, j_str(s))
      None => lids_json.set(tid, Json::null())
    }
  }
  obj.set("layout_ids", Json::object(lids_json))
  let ptf_json : Map[String, Json] = Map([])
  for i = 0; i < snap.per_target_features.length(); i = i + 1 {
    let (tid, feats) = snap.per_target_features[i]
    let fa : Array[Json] = []
    for k = 0; k < feats.length(); k = k + 1 {
      fa.push(j_int(feats[k]))
    }
    ptf_json.set(tid, Json::array(fa))
  }
  obj.set("per_target_features", Json::object(ptf_json))
  let ap_json : Array[Json] = []
  for i = 0; i < snap.all_parents.length(); i = i + 1 {
    let (sha, data) = snap.all_parents[i]
    let e : Map[String, Json] = Map([])
    e.set("sha", j_str(sha))
    e.set("hex", j_str(bytes_to_hex(data)))
    ap_json.push(Json::object(e))
  }
  obj.set("all_parents", Json::array(ap_json))
  let tq_json : Map[String, Json] = Map([])
  for i = 0; i < snap.target_queues.length(); i = i + 1 {
    let (tid, q) = snap.target_queues[i]
    let qa : Array[Json] = []
    for k = 0; k < q.length(); k = k + 1 {
      qa.push(j_str(q[k]))
    }
    tq_json.set(tid, Json::array(qa))
  }
  obj.set("target_queues", Json::object(tq_json))
  let psc_json : Map[String, Json] = Map([])
  for i = 0; i < snap.parent_select_counts.length(); i = i + 1 {
    let (sha, cnt) = snap.parent_select_counts[i]
    psc_json.set(sha, j_int(cnt))
  }
  obj.set("parent_select_counts", Json::object(psc_json))
  let ts_json : Map[String, Json] = Map([])
  for i = 0; i < snap.target_selections.length(); i = i + 1 {
    let (tid, cnt) = snap.target_selections[i]
    ts_json.set(tid, j_int(cnt))
  }
  obj.set("target_selections", Json::object(ts_json))
  obj.set("rr_cursor", j_int(snap.rr_cursor))
  obj.set("explore_step_count", j_int(snap.explore_step_count))
  obj.set("sched_rng_state", j_str(snap.sched_rng_state.to_string()))
  obj.set("mutator_rng_state", j_str(snap.mutator_rng_state.to_string()))
  obj.set("mutator_generated", j_int(snap.mutator_generated))
  let seeds_json : Array[Json] = []
  for i = 0; i < snap.seeds.length(); i = i + 1 {
    seeds_json.push(j_str(bytes_to_hex(snap.seeds[i])))
  }
  obj.set("seeds_hex", Json::array(seeds_json))
  obj.set("seed_index", j_int(snap.seed_index))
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
/// Restores a `MultiCampaign` from a Checkpoint v2 JSON snapshot string.
pub fn multi_campaign_restore(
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
    _ => return j_err("snapshot_error", "missing options")
  }
  let scheduler = match
    @campaign.SchedulerKind::from_string(
      get_str(root, "scheduler", "uniform-v1"),
    ) {
    Some(s) => s
    None => return j_err("snapshot_error", "invalid scheduler")
  }
  let target_specs = match root.get("target_specs") {
    Some(Array(arr)) =>
      match parse_target_specs(arr) {
        Some(t) => t
        None => return j_err("snapshot_error", "invalid target_specs")
      }
    _ => return j_err("snapshot_error", "missing target_specs")
  }
  let layout_ids : Array[(String, String?)] = []
  match root.get("layout_ids") {
    Some(Object(m)) =>
      for i = 0; i < target_specs.length(); i = i + 1 {
        let tid = target_specs[i].id
        match m.get(tid) {
          Some(String(s)) => layout_ids.push((tid, Some(s)))
          _ => layout_ids.push((tid, None))
        }
      }
    _ => ()
  }
  let per_target_features : Array[(String, Array[Int])] = []
  match root.get("per_target_features") {
    Some(Object(m)) =>
      for i = 0; i < target_specs.length(); i = i + 1 {
        let tid = target_specs[i].id
        per_target_features.push((tid, get_int_array(m, tid)))
      }
    _ => ()
  }
  let all_parents : Array[(String, Bytes)] = []
  match root.get("all_parents") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match arr[i] {
          Object(e) => {
            let sha = get_str(e, "sha", "")
            match hex_to_bytes(get_str(e, "hex", "")) {
              Some(b) => all_parents.push((sha, b))
              None => return j_err("snapshot_error", "invalid parent hex")
            }
          }
          _ => return j_err("snapshot_error", "invalid parent entry")
        }
      }
    _ => ()
  }
  let target_queues : Array[(String, Array[String])] = []
  match root.get("target_queues") {
    Some(Object(m)) =>
      for i = 0; i < target_specs.length(); i = i + 1 {
        let tid = target_specs[i].id
        target_queues.push((tid, get_str_array(m, tid, [])))
      }
    _ => ()
  }
  let parent_select_counts : Array[(String, Int)] = []
  match root.get("parent_select_counts") {
    Some(Object(m)) =>
      for i = 0; i < all_parents.length(); i = i + 1 {
        let (sha, _) = all_parents[i]
        parent_select_counts.push((sha, get_int(m, sha, 0)))
      }
    _ => ()
  }
  let target_selections : Array[(String, Int)] = []
  match root.get("target_selections") {
    Some(Object(m)) =>
      for i = 0; i < target_specs.length(); i = i + 1 {
        let tid = target_specs[i].id
        target_selections.push((tid, get_int(m, tid, 0)))
      }
    _ => ()
  }
  let seeds_hex = get_str_array(root, "seeds_hex", [])
  let seeds : Array[Bytes] = []
  for i = 0; i < seeds_hex.length(); i = i + 1 {
    match hex_to_bytes(seeds_hex[i]) {
      Some(b) => seeds.push(b)
      None => return j_err("snapshot_error", "invalid seed hex")
    }
  }
  let findings : Array[@campaign.CampaignFinding] = []
  match root.get("findings") {
    Some(Array(arr)) =>
      for i = 0; i < arr.length(); i = i + 1 {
        match finding_from_json(arr[i], opts.target_id) {
          Some(f) => findings.push(f)
          None => return j_err("snapshot_error", "invalid finding")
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
          None => return j_err("snapshot_error", "invalid flaky finding")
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
  let snap : @campaign.MultiSnapshot = {
    schema_version,
    identity,
    options: opts,
    scheduler,
    target_specs,
    layout_ids,
    per_target_features,
    all_parents,
    target_queues,
    parent_select_counts,
    target_selections,
    rr_cursor: get_int(root, "rr_cursor", 0),
    explore_step_count: get_int(root, "explore_step_count", 0),
    sched_rng_state,
    mutator_rng_state,
    mutator_generated: get_int(root, "mutator_generated", 0),
    generator_digest: get_str(root, "generator_digest", "bytes-v1"),
    comparator_digest: get_str(root, "comparator_digest", "exact-v1"),
    seeds,
    seed_index: get_int(root, "seed_index", 0),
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
    @campaign.MultiCampaign::restore(snap, expected_identity)
  } catch {
    err => return campaign_error_json(err)
  }
  let h = next_handle.val
  next_handle.val = h + 1
  multi_campaigns.set(h, camp)
  let res : Map[String, Json] = Map([])
  res.set("handle", j_int(h))
  j_ok(Json::object(res))
}

///|
/// Returns the current JSON `MultiSummary` of `MultiCampaign` `handle`.
pub fn multi_campaign_summary(handle : Int) -> String {
  match multi_campaigns.get(handle) {
    Some(c) => j_ok(multi_summary_to_json(c.summary()))
    None => j_err("invalid_handle", "unknown multi_campaign handle \{handle}")
  }
}

///|
/// Releases `MultiCampaign` `handle` from memory.
pub fn multi_campaign_drop(handle : Int) -> String {
  multi_campaigns.remove(handle)
  j_ok(Json::null())
}
