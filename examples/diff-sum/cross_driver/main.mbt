///|
fn main {
  let cases = cross_input_cases()
  for i = 0; i < cases.length(); i = i + 1 {
    let (case_id, sha, input) = cases[i]
    match @sum.candidate_sum_fixed(input) {
      None =>
        println(
          "{\"v\":1,\"case_id\":\{case_id},\"input_sha256\":\"\{sha}\",\"tag\":\"reject\",\"code\":\"invalid_length\"}",
        )
      Some(v) =>
        println(
          "{\"v\":1,\"case_id\":\{case_id},\"input_sha256\":\"\{sha}\",\"tag\":\"value\",\"type\":\"i64\",\"value\":\"\{v}\"}",
        )
    }
  }
}
