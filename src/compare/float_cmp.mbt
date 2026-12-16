///|
/// NaN comparison policy for `float-v1`.
#derive(Eq, Debug)
pub(all) enum NanPolicy {
  Unequal
  Equal
}

///|
/// Returns the canonical wire string for `NanPolicy`.
pub fn NanPolicy::to_string(self : NanPolicy) -> String {
  match self {
    Unequal => "unequal"
    Equal => "equal"
  }
}

///|
/// Signed zero comparison policy for `float-v1`.
#derive(Eq, Debug)
pub(all) enum SignedZeroPolicy {
  Equal
  Distinct
}

///|
/// Returns the canonical wire string for `SignedZeroPolicy`.
pub fn SignedZeroPolicy::to_string(self : SignedZeroPolicy) -> String {
  match self {
    Equal => "equal"
    Distinct => "distinct"
  }
}

///|
/// Configuration for the `float-v1` floating-point comparator.
#derive(Eq, Debug)
pub struct FloatConfig {
  abs_tol : Double
  rel_tol : Double
  nan : NanPolicy
  signed_zero : SignedZeroPolicy
}

///|
fn f64_is_nan(x : Double) -> Bool {
  let bits = x.reinterpret_as_uint64()
  let exp = (bits >> 52) & 0x7ffUL
  let mant = bits & 0x000fffffffffffffUL
  exp == 0x7ffUL && mant != 0UL
}

///|
fn f64_is_inf(x : Double) -> Bool {
  let bits = x.reinterpret_as_uint64()
  let exp = (bits >> 52) & 0x7ffUL
  let mant = bits & 0x000fffffffffffffUL
  exp == 0x7ffUL && mant == 0UL
}

///|
fn f64_is_finite(x : Double) -> Bool {
  let bits = x.reinterpret_as_uint64()
  let exp = (bits >> 52) & 0x7ffUL
  exp != 0x7ffUL
}

///|
fn f64_is_zero(x : Double) -> Bool {
  let bits = x.reinterpret_as_uint64()
  (bits & 0x7fffffffffffffffUL) == 0UL
}

///|
/// Creates and validates a `FloatConfig`.
/// Defaults: `abs_tol = 0.0`, `rel_tol = 0.0`, `nan = Unequal`, `signed_zero = Equal`.
pub fn FloatConfig::new(
  abs_tol~ : Double = 0.0,
  rel_tol~ : Double = 0.0,
  nan~ : NanPolicy = Unequal,
  signed_zero~ : SignedZeroPolicy = Equal,
) -> FloatConfig raise ComparatorConfigError {
  if !f64_is_finite(abs_tol) || abs_tol < 0.0 {
    raise InvalidComparatorConfig(
      "float-v1 abs_tol must be finite and >= 0 (got \{abs_tol})",
    )
  }
  if !f64_is_finite(rel_tol) || rel_tol < 0.0 || rel_tol > 1.0 {
    raise InvalidComparatorConfig(
      "float-v1 rel_tol must be finite and in [0, 1] (got \{rel_tol})",
    )
  }
  // Normalize -0.0 tolerances to +0.0 for canonical representation
  let norm_abs = if f64_is_zero(abs_tol) { 0.0 } else { abs_tol }
  let norm_rel = if f64_is_zero(rel_tol) { 0.0 } else { rel_tol }
  { abs_tol: norm_abs, rel_tol: norm_rel, nan, signed_zero }
}

///|
/// Canonical JSON string for `FloatConfig` with fixed key order and IEEE 754 bit encoding.
pub fn FloatConfig::canonical_json(self : FloatConfig) -> String {
  let abs_bits = u64_to_lower_hex16(self.abs_tol.reinterpret_as_uint64())
  let rel_bits = u64_to_lower_hex16(self.rel_tol.reinterpret_as_uint64())
  "{\"abs_tol_bits\":\"\{abs_bits}\",\"id\":\"float-v1\",\"nan\":\"\{self.nan.to_string()}\",\"rel_tol_bits\":\"\{rel_bits}\",\"signed_zero\":\"\{self.signed_zero.to_string()}\"}"
}

///|
/// Deterministic SHA-256 digest of the canonical `FloatConfig`.
pub fn FloatConfig::digest(self : FloatConfig) -> String {
  @hash.sha256_hex(utf8_bytes(self.canonical_json()))
}

///|
/// Canonical rule_id embedding the config digest (`float-v1:<16-hex>`).
pub fn FloatConfig::rule_id(self : FloatConfig) -> String {
  let d = self.digest()
  let short = d[0:16].to_owned()
  "\{FLOAT_V1_ID}:\{short}"
}

///|
/// Compares two IEEE 754 `Double` values according to `FloatConfig`.
/// Overflow-safe for finite differences (e.g., `+MAX_VALUE` vs `-MAX_VALUE`).
pub fn float_equal(a : Double, b : Double, config : FloatConfig) -> Bool {
  let a_nan = f64_is_nan(a)
  let b_nan = f64_is_nan(b)
  if a_nan || b_nan {
    return a_nan && b_nan && config.nan == Equal
  }
  let a_inf = f64_is_inf(a)
  let b_inf = f64_is_inf(b)
  if a_inf || b_inf {
    return a_inf && b_inf && a.reinterpret_as_uint64() == b.reinterpret_as_uint64()
  }
  // Both finite
  if f64_is_zero(a) && f64_is_zero(b) {
    return match config.signed_zero {
      Equal => true
      Distinct => a.reinterpret_as_uint64() == b.reinterpret_as_uint64()
    }
  }
  if a == b {
    return true
  }
  let abs_a = if a < 0.0 { -a } else { a }
  let abs_b = if b < 0.0 { -b } else { b }
  let scale = if abs_a >= abs_b { abs_a } else { abs_b }
  let diff = if a >= b { a - b } else { b - a }
  if f64_is_finite(diff) {
    if diff <= config.abs_tol {
      return true
    }
    if scale > 0.0 && diff / scale <= config.rel_tol {
      return true
    }
    false
  } else {
    // Difference overflowed to +Inf (opposite signs with large magnitudes).
    // Check abs_tol without overflow via halving: (|a|/2 + |b|/2) <= abs_tol/2.
    let half_diff = abs_a * 0.5 + abs_b * 0.5
    if half_diff <= config.abs_tol * 0.5 {
      return true
    }
    // For opposite-sign values with min(|a|,|b|) > 0, |a - b| / max(|a|,|b|) > 1.0 >= rel_tol.
    false
  }
}

///|
/// Creates a `float-v1` comparator from a validated `FloatConfig`.
/// Strictly requires both values to be `Value::Float`; rejects implicit conversions.
pub fn float_v1(config : FloatConfig) -> Comparator {
  let rid = config.rule_id()
  Comparator::new_verdict(rid, 1, fn(rv, cv) {
    match (rv, cv) {
      (Float(a), Float(b)) =>
        if float_equal(a, b, config) {
          MatchedValue
        } else {
          Mismatch(
            ValueMismatch,
            "reference=\{rv.to_canonical_string()} candidate=\{cv.to_canonical_string()}",
          )
        }
      _ =>
        Mismatch(
          ValueMismatch,
          "type_mismatch: float-v1 requires f64 on both sides (reference=\{rv.to_canonical_string()} candidate=\{cv.to_canonical_string()})",
        )
    }
  })
}
