///|
/// Rule identifier for exact typed value comparison.
pub const EXACT_V1_ID : String = "exact-v1"

///|
/// Rule identifier prefix for floating-point comparison.
pub const FLOAT_V1_ID : String = "float-v1"

///|
/// Rule identifier prefix for normalized JSON comparison.
pub const JSON_V1_ID : String = "json-v1"

///|
/// Typed comparable value returned by a differential target.
/// 64-bit integers are preserved without precision loss.
#derive(Eq, Debug)
pub(all) enum Value {
  Unit
  Bool(Bool)
  Int(Int)
  Int64(Int64)
  UInt64(UInt64)
  Float(Double)
  Str(String)
  Bytes(Bytes)
  Array(Array[Value])
  Map(Array[(String, Value)])
}

///|
/// Outcome returned by one side (reference or candidate) of a differential evaluation.
#derive(Eq, Debug)
pub(all) enum EvalOutcome {
  Value(Value)
  DomainError(String)
  Unsupported(String)
}

///|
/// Classification of a differential mismatch between reference and candidate.
#derive(Eq, Debug)
pub(all) enum DiffKind {
  ValueMismatch
  UnexpectedError
  UnexpectedSuccess
  ErrorMismatch
  InvalidOutput
}

///|
/// Returns the canonical snake_case wire string for `DiffKind`.
pub fn DiffKind::to_string(self : DiffKind) -> String {
  match self {
    ValueMismatch => "value_mismatch"
    UnexpectedError => "unexpected_error"
    UnexpectedSuccess => "unexpected_success"
    ErrorMismatch => "error_mismatch"
    InvalidOutput => "invalid_output"
  }
}

///|
/// Parses a canonical snake_case wire string into a `DiffKind`.
pub fn DiffKind::from_string(s : String) -> DiffKind? {
  match s {
    "value_mismatch" => Some(ValueMismatch)
    "unexpected_error" => Some(UnexpectedError)
    "unexpected_success" => Some(UnexpectedSuccess)
    "error_mismatch" => Some(ErrorMismatch)
    "invalid_output" => Some(InvalidOutput)
    _ => None
  }
}

///|
/// Result of comparing reference and candidate outcomes.
#derive(Eq, Debug)
pub(all) enum DiffVerdict {
  MatchedValue
  MatchedError(String)
  Mismatch(DiffKind, String)
  Skipped(String)
}

///|
/// Structured failure reported by a target or comparator.
#derive(Eq, Debug)
pub struct Failure {
  property_id : String
  kind : String
  rule_id : String
  detail : String
}

///|
/// Creates a structured `Failure`.
pub fn Failure::new(
  property_id : String,
  kind : String,
  rule_id : String,
  detail : String,
) -> Failure {
  { property_id, kind, rule_id, detail }
}

///|
/// Canonical identity key for deduplicating and confirming failures.
/// Excludes volatile details such as values, diagnostic messages, timestamps,
/// stack traces, and build numbers.
#derive(Eq, Debug)
pub struct FailureKey {
  target_id : String
  property_id : String
  kind : String
  rule_id : String
  roles : Array[String]
}

///|
/// Creates a `FailureKey` from its identifying fields.
pub fn FailureKey::new(
  target_id : String,
  property_id : String,
  kind : String,
  rule_id : String,
  roles : Array[String],
) -> FailureKey {
  { target_id, property_id, kind, rule_id, roles }
}

///|
/// Creates a `FailureKey` from a `Failure` plus target ID and role names.
pub fn FailureKey::from_failure(
  target_id : String,
  failure : Failure,
  roles : Array[String],
) -> FailureKey {
  {
    target_id,
    property_id: failure.property_id,
    kind: failure.kind,
    rule_id: failure.rule_id,
    roles,
  }
}

///|
fn hex_nibble(n : Int) -> Char {
  if n < 10 {
    Int::unsafe_to_char('0'.to_int() + n)
  } else {
    Int::unsafe_to_char('a'.to_int() + (n - 10))
  }
}

///|
fn bytes_to_lower_hex(data : Bytes) -> String {
  let buf = StringBuilder()
  for i = 0; i < data.length(); i = i + 1 {
    let b = data[i].to_int()
    buf.write_char(hex_nibble((b >> 4) & 0xf))
    buf.write_char(hex_nibble(b & 0xf))
  }
  buf.to_string()
}

///|
pub fn u64_to_lower_hex16(v : UInt64) -> String {
  let buf = StringBuilder()
  for shift = 60; shift >= 0; shift = shift - 4 {
    let nib = ((v >> shift) & 0xfUL).to_int()
    buf.write_char(hex_nibble(nib))
  }
  buf.to_string()
}

///|
fn write_json_escaped(buf : StringBuilder, s : String) -> Unit {
  buf.write_char('"')
  for i = 0; i < s.length(); i = i + 1 {
    let code = s[i].to_int()
    match code {
      0x22 => buf.write_string("\\\"")
      0x5c => buf.write_string("\\\\")
      0x08 => buf.write_string("\\b")
      0x0c => buf.write_string("\\f")
      0x0a => buf.write_string("\\n")
      0x0d => buf.write_string("\\r")
      0x09 => buf.write_string("\\t")
      _ =>
        if code < 0x20 {
          buf.write_string("\\u00")
          buf.write_char(hex_nibble((code >> 4) & 0xf))
          buf.write_char(hex_nibble(code & 0xf))
        } else {
          buf.write_char(Int::unsafe_to_char(code))
        }
    }
  }
  buf.write_char('"')
}

///|
fn utf8_bytes(s : String) -> Bytes {
  let out : Array[Byte] = []
  let len = s.length()
  let mut i = 0
  while i < len {
    let c = s[i].to_int()
    if c < 0x80 {
      out.push(c.to_byte())
      i = i + 1
    } else if c < 0x800 {
      out.push((0xc0 | (c >> 6)).to_byte())
      out.push((0x80 | (c & 0x3f)).to_byte())
      i = i + 1
    } else if c >= 0xd800 && c <= 0xdbff && i + 1 < len {
      let lo = s[i + 1].to_int()
      if lo >= 0xdc00 && lo <= 0xdfff {
        let cp = 0x10000 + ((c - 0xd800) << 10) + (lo - 0xdc00)
        out.push((0xf0 | (cp >> 18)).to_byte())
        out.push((0x80 | ((cp >> 12) & 0x3f)).to_byte())
        out.push((0x80 | ((cp >> 6) & 0x3f)).to_byte())
        out.push((0x80 | (cp & 0x3f)).to_byte())
        i = i + 2
      } else {
        out.push((0xe0 | (c >> 12)).to_byte())
        out.push((0x80 | ((c >> 6) & 0x3f)).to_byte())
        out.push((0x80 | (c & 0x3f)).to_byte())
        i = i + 1
      }
    } else {
      out.push((0xe0 | (c >> 12)).to_byte())
      out.push((0x80 | ((c >> 6) & 0x3f)).to_byte())
      out.push((0x80 | (c & 0x3f)).to_byte())
      i = i + 1
    }
  }
  Bytes::from_array(out)
}

///|
/// Serializes `FailureKey` as a fixed-order JSON string array:
/// `[target_id, property_id, kind, rule_id, ...roles]`.
pub fn FailureKey::to_canonical_json(self : FailureKey) -> String {
  let buf = StringBuilder()
  buf.write_char('[')
  write_json_escaped(buf, self.target_id)
  buf.write_char(',')
  write_json_escaped(buf, self.property_id)
  buf.write_char(',')
  write_json_escaped(buf, self.kind)
  buf.write_char(',')
  write_json_escaped(buf, self.rule_id)
  for i = 0; i < self.roles.length(); i = i + 1 {
    buf.write_char(',')
    write_json_escaped(buf, self.roles[i])
  }
  buf.write_char(']')
  buf.to_string()
}

///|
/// Computes the deterministic SHA-256 `finding_id` for this `FailureKey`.
pub fn FailureKey::finding_id(self : FailureKey) -> String {
  @hash.sha256_hex(utf8_bytes(self.to_canonical_json()))
}

///|
/// Formats a `Value` as a canonical type-tagged string.
/// 64-bit integers are emitted as decimal strings (`i64:...`, `u64:...`) and
/// bytes as lowercase hex (`bytes:...`).
pub fn Value::to_canonical_string(self : Value) -> String {
  match self {
    Unit => "unit"
    Bool(b) => if b { "bool:true" } else { "bool:false" }
    Int(n) => "i32:\{n}"
    Int64(n) => "i64:\{n}"
    UInt64(n) => "u64:\{n}"
    Float(f) => "f64:\{f}(0x\{u64_to_lower_hex16(f.reinterpret_as_uint64())})"
    Str(s) => {
      let buf = StringBuilder()
      buf.write_string("str:")
      write_json_escaped(buf, s)
      buf.to_string()
    }
    Bytes(b) => "bytes:\{bytes_to_lower_hex(b)}"
    Array(items) => {
      let buf = StringBuilder()
      buf.write_string("array:[")
      for i = 0; i < items.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(items[i].to_canonical_string())
      }
      buf.write_char(']')
      buf.to_string()
    }
    Map(entries) => {
      let buf = StringBuilder()
      buf.write_string("map:{")
      for i = 0; i < entries.length(); i = i + 1 {
        if i > 0 {
          buf.write_char(',')
        }
        let (k, v) = entries[i]
        write_json_escaped(buf, k)
        buf.write_char(':')
        buf.write_string(v.to_canonical_string())
      }
      buf.write_char('}')
      buf.to_string()
    }
  }
}

///|
/// Errors raised when constructing an invalid comparator configuration.
#derive(Eq, Debug)
pub(all) suberror ComparatorConfigError {
  InvalidComparatorConfig(String)
}

///|
/// Versioned comparator contract for differential value comparison.
pub struct Comparator {
  id : String
  version : Int
  compare : (Value, Value) -> Bool
  compare_verdict : ((Value, Value) -> DiffVerdict)?
}

///|
/// Creates a custom comparator with mandatory `id` and `version`.
pub fn Comparator::new(
  id : String,
  version : Int,
  compare : (Value, Value) -> Bool,
) -> Comparator {
  { id, version, compare, compare_verdict: None }
}

///|
/// Creates a custom comparator returning a full `DiffVerdict` (supporting
/// `InvalidOutput`, `Skipped`, and rich `detail` strings).
pub fn Comparator::new_verdict(
  id : String,
  version : Int,
  compare_verdict : (Value, Value) -> DiffVerdict,
) -> Comparator {
  {
    id,
    version,
    compare: fn(a, b) {
      match compare_verdict(a, b) {
        MatchedValue => true
        _ => false
      }
    },
    compare_verdict: Some(compare_verdict),
  }
}

///|
/// Exact typed equality comparator (`exact-v1`).
/// Checks both runtime type tag and value; 64-bit integers and bytes are
/// compared without lossy conversions.
pub fn exact_v1() -> Comparator {
  {
    id: EXACT_V1_ID,
    version: 1,
    compare: fn(a, b) { a == b },
    compare_verdict: None,
  }
}

///|
fn normalize_error_code(code : String) -> String {
  code.trim().to_owned()
}

///|
/// Evaluates the full differential judgment table for `reference` vs `candidate`.
pub fn compare_outcomes(
  reference : EvalOutcome,
  candidate : EvalOutcome,
  comparator~ : Comparator = exact_v1(),
) -> DiffVerdict {
  match (reference, candidate) {
    (Unsupported(reason), _) => Skipped("reference:\{reason}")
    (_, Unsupported(reason)) => Skipped("candidate:\{reason}")
    (Value(rv), Value(cv)) =>
      match comparator.compare_verdict {
        Some(f) => f(rv, cv)
        None =>
          if (comparator.compare)(rv, cv) {
            MatchedValue
          } else {
            Mismatch(
              ValueMismatch,
              "reference=\{rv.to_canonical_string()} candidate=\{cv.to_canonical_string()}",
            )
          }
      }
    (Value(rv), DomainError(ce)) =>
      Mismatch(
        UnexpectedError,
        "reference=\{rv.to_canonical_string()} candidate=error(\{ce})",
      )
    (DomainError(re), Value(cv)) =>
      Mismatch(
        UnexpectedSuccess,
        "reference=error(\{re}) candidate=\{cv.to_canonical_string()}",
      )
    (DomainError(re), DomainError(ce)) => {
      let nr = normalize_error_code(re)
      let nc = normalize_error_code(ce)
      if nr == nc {
        MatchedError(nr)
      } else {
        Mismatch(ErrorMismatch, "reference=error(\{nr}) candidate=error(\{nc})")
      }
    }
  }
}

///|
/// Converts a `DiffVerdict::Mismatch` into a structured `Failure` using
/// `property_id` and `comparator.id`. Returns `None` for matches or skips.
pub fn diff_verdict_to_failure(
  property_id : String,
  verdict : DiffVerdict,
  comparator~ : Comparator = exact_v1(),
) -> Failure? {
  match verdict {
    Mismatch(kind, detail) =>
      Some(Failure::new(property_id, kind.to_string(), comparator.id, detail))
    _ => None
  }
}
