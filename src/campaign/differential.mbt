///|
/// Summary of a synchronous differential fuzzing campaign.
#derive(Eq, Debug)
pub struct DifferentialSummary {
  campaign : Summary
  matched_values : Int
  matched_errors : Int
  mismatched : Int
  skipped : Int
  skipped_by_reason : Array[(String, Int)]
}

///|
/// Computes the initial-evaluation match rate: `matched / (matched + mismatched)`.
/// Returns `None` if there were 0 comparable cases (never treated as 100% success).
pub fn DifferentialSummary::match_rate(self : DifferentialSummary) -> Double? {
  let matched = self.matched_values + self.matched_errors
  let total = matched + self.mismatched
  if total == 0 {
    None
  } else {
    Some(matched.to_double() / total.to_double())
  }
}

///|
/// Runs a synchronous differential fuzzing campaign using `Campaign`.
/// Decodes each raw byte input once via `generate`, evaluates `reference` and
/// `candidate` on the same decoded value, compares with `comparator`, and
/// excludes confirm/shrink/verify evaluations from match-rate denominators.
pub fn[T] differential(
  generate : (Bytes) -> T?,
  reference : (T) -> @compare.EvalOutcome,
  candidate : (T) -> @compare.EvalOutcome,
  property_id : String,
  seeds~ : Array[Bytes] = [b""],
  comparator~ : @compare.Comparator = @compare.exact_v1(),
  options~ : Options = Options::new(),
) -> DifferentialSummary raise CampaignError {
  let camp = Campaign::new(options, seeds)
  let mut matched_values = 0
  let mut matched_errors = 0
  let mut mismatched = 0
  let mut skipped = 0
  let skipped_counts : Map[String, Int] = Map([])
  while true {
    match camp.next() {
      Done(summary) => {
        let reasons : Array[String] = []
        skipped_counts.each(fn(k, _v) { reasons.push(k) })
        reasons.sort()
        let skipped_by_reason : Array[(String, Int)] = []
        for i = 0; i < reasons.length(); i = i + 1 {
          let r = reasons[i]
          match skipped_counts.get(r) {
            Some(c) => skipped_by_reason.push((r, c))
            None => ()
          }
        }
        return {
          campaign: summary,
          matched_values,
          matched_errors,
          mismatched,
          skipped,
          skipped_by_reason,
        }
      }
      Evaluate(case_id, phase, bytes) => {
        let is_initial = phase == Seed || phase == Explore
        match generate(bytes) {
          None => camp.submit(case_id, Reject("invalid_input"))
          Some(decoded) => {
            let ref_out = reference(decoded)
            let cand_out = candidate(decoded)
            let verdict = @compare.compare_outcomes(
              ref_out,
              cand_out,
              comparator=comparator,
            )
            match verdict {
              MatchedValue => {
                if is_initial {
                  matched_values = matched_values + 1
                }
                camp.submit(case_id, Pass([]))
              }
              MatchedError(_) => {
                if is_initial {
                  matched_errors = matched_errors + 1
                }
                camp.submit(case_id, Pass([]))
              }
              Skipped(reason) => {
                if is_initial {
                  skipped = skipped + 1
                  let prev = match skipped_counts.get(reason) {
                    Some(c) => c
                    None => 0
                  }
                  skipped_counts.set(reason, prev + 1)
                }
                camp.submit(case_id, Reject("skipped:\{reason}"))
              }
              Mismatch(_, _) => {
                if is_initial {
                  mismatched = mismatched + 1
                }
                match
                  @compare.diff_verdict_to_failure(
                    property_id,
                    verdict,
                    comparator=comparator,
                  ) {
                  Some(failure) => camp.submit(case_id, Fail(failure, []))
                  None => camp.submit(case_id, Pass([]))
                }
              }
            }
          }
        }
      }
    }
  }
  abort("unreachable")
}
