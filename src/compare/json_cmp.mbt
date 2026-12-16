///|
/// Configuration for the `json-v1` normalized JSON comparator.
#derive(Eq, Debug)
pub struct JsonConfig {
  numbers : String
  max_depth : Int
  max_bytes : Int
  max_digits : Int
  max_exponent : Int
}

///|
/// Creates and validates a `JsonConfig`.
pub fn JsonConfig::new(
  numbers~ : String = "decimal",
  max_depth~ : Int = 64,
  max_bytes~ : Int = 1048576,
  max_digits~ : Int = 1024,
  max_exponent~ : Int = 1000000,
) -> JsonConfig raise ComparatorConfigError {
  if numbers != "decimal" {
    raise InvalidComparatorConfig(
      "json-v1 unsupported numbers mode: \{numbers} (supported: decimal)",
    )
  }
  if max_depth < 1 {
    raise InvalidComparatorConfig("json-v1 max_depth must be >= 1")
  }
  if max_bytes < 1 {
    raise InvalidComparatorConfig("json-v1 max_bytes must be >= 1")
  }
  if max_digits < 1 {
    raise InvalidComparatorConfig("json-v1 max_digits must be >= 1")
  }
  if max_exponent < 1 {
    raise InvalidComparatorConfig("json-v1 max_exponent must be >= 1")
  }
  { numbers, max_depth, max_bytes, max_digits, max_exponent }
}

///|
/// Canonical JSON string for `JsonConfig` with fixed key order.
pub fn JsonConfig::canonical_json(self : JsonConfig) -> String {
  "{\"id\":\"json-v1\",\"max_bytes\":\{self.max_bytes},\"max_depth\":\{self.max_depth},\"max_digits\":\{self.max_digits},\"max_exponent\":\{self.max_exponent},\"numbers\":\"\{self.numbers}\"}"
}

///|
/// Deterministic SHA-256 digest of the canonical `JsonConfig`.
pub fn JsonConfig::digest(self : JsonConfig) -> String {
  @hash.sha256_hex(utf8_bytes(self.canonical_json()))
}

///|
/// Canonical rule_id embedding the config digest (`json-v1:<16-hex>`).
pub fn JsonConfig::rule_id(self : JsonConfig) -> String {
  let d = self.digest()
  let short = d[0:16].to_owned()
  "\{JSON_V1_ID}:\{short}"
}

///|
priv struct NormDecimal {
  neg : Bool
  sig : String // non-empty digits, no leading/trailing zeros; "0" for zero
  exp : Int64 // scientific exponent (d0.d1... * 10^exp), 0 for zero
}

///|
fn NormDecimal::eq(a : NormDecimal, b : NormDecimal) -> Bool {
  a.neg == b.neg && a.sig == b.sig && a.exp == b.exp
}

///|
priv enum JNode {
  JNull
  JBool(Bool)
  JNum(NormDecimal)
  JStr(String) // validated UTF-16 string with no lone surrogates
  JArr(Array[JNode])
  JObj(Array[(String, JNode)]) // sorted by Unicode scalar order, unique keys
}

///|
priv enum JParseErr {
  Invalid(String)
  LimitExceeded(String)
}

///|
/// Compares two valid UTF-16 strings by Unicode scalar value order.
fn compare_unicode_scalar(a : String, b : String) -> Int {
  let alen = a.length()
  let blen = b.length()
  let mut ia = 0
  let mut ib = 0
  while ia < alen && ib < blen {
    let ca_hi = a[ia].to_int()
    let cp_a = if ca_hi >= 0xd800 && ca_hi <= 0xdbff && ia + 1 < alen {
      let lo = a[ia + 1].to_int()
      ia = ia + 2
      0x10000 + ((ca_hi - 0xd800) << 10) + (lo - 0xdc00)
    } else {
      ia = ia + 1
      ca_hi
    }
    let cb_hi = b[ib].to_int()
    let cp_b = if cb_hi >= 0xd800 && cb_hi <= 0xdbff && ib + 1 < blen {
      let lo = b[ib + 1].to_int()
      ib = ib + 2
      0x10000 + ((cb_hi - 0xd800) << 10) + (lo - 0xdc00)
    } else {
      ib = ib + 1
      cb_hi
    }
    if cp_a < cp_b {
      return -1
    }
    if cp_a > cp_b {
      return 1
    }
  }
  if ia < alen {
    1
  } else if ib < blen {
    -1
  } else {
    0
  }
}

///|
priv struct JParser {
  s : String
  len : Int
  mut pos : Int
  config : JsonConfig
}

///|
fn JParser::skip_ws(self : JParser) -> Unit {
  while self.pos < self.len {
    let c = self.s[self.pos].to_int()
    if c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d {
      self.pos = self.pos + 1
    } else {
      break
    }
  }
}

///|
fn parse_hex4(s : String, start : Int) -> Int? {
  if start + 4 > s.length() {
    return None
  }
  let mut val = 0
  for i = 0; i < 4; i = i + 1 {
    let c = s[start + i].to_int()
    let d = if c >= 0x30 && c <= 0x39 {
      c - 0x30
    } else if c >= 0x61 && c <= 0x66 {
      10 + c - 0x61
    } else if c >= 0x41 && c <= 0x46 {
      10 + c - 0x41
    } else {
      return None
    }
    val = (val << 4) | d
  }
  Some(val)
}

///|
fn JParser::parse_string(self : JParser) -> Result[String, JParseErr] {
  if self.pos >= self.len || self.s[self.pos].to_int() != 0x22 {
    return Err(Invalid("expected '\"'"))
  }
  self.pos = self.pos + 1
  let buf = StringBuilder()
  while self.pos < self.len {
    let c = self.s[self.pos].to_int()
    if c == 0x22 {
      self.pos = self.pos + 1
      return Ok(buf.to_string())
    }
    if c < 0x20 {
      return Err(Invalid("unescaped control character in string"))
    }
    if c == 0x5c {
      self.pos = self.pos + 1
      if self.pos >= self.len {
        return Err(Invalid("unterminated escape sequence"))
      }
      let esc = self.s[self.pos].to_int()
      self.pos = self.pos + 1
      match esc {
        0x22 => buf.write_char('"')
        0x5c => buf.write_char('\\')
        0x2f => buf.write_char('/')
        0x62 => buf.write_char('\b')
        0x66 => buf.write_char('\u000c')
        0x6e => buf.write_char('\n')
        0x72 => buf.write_char('\r')
        0x74 => buf.write_char('\t')
        0x75 => {
          let code = match parse_hex4(self.s, self.pos) {
            Some(v) => v
            None => return Err(Invalid("invalid \\uXXXX escape"))
          }
          self.pos = self.pos + 4
          if code >= 0xd800 && code <= 0xdbff {
            // High surrogate: MUST be followed by \uYYYY low surrogate
            if self.pos + 6 > self.len ||
              self.s[self.pos].to_int() != 0x5c ||
              self.s[self.pos + 1].to_int() != 0x75 {
              return Err(Invalid("lone_surrogate: unpaired high surrogate escape"))
            }
            let lo = match parse_hex4(self.s, self.pos + 2) {
              Some(v) => v
              None => return Err(Invalid("invalid low surrogate \\uXXXX escape"))
            }
            if lo < 0xdc00 || lo > 0xdfff {
              return Err(Invalid("lone_surrogate: high surrogate not followed by low surrogate"))
            }
            self.pos = self.pos + 6
            let cp = 0x10000 + ((code - 0xd800) << 10) + (lo - 0xdc00)
            buf.write_char(Int::unsafe_to_char(cp))
          } else if code >= 0xdc00 && code <= 0xdfff {
            return Err(Invalid("lone_surrogate: unpaired low surrogate escape"))
          } else {
            buf.write_char(Int::unsafe_to_char(code))
          }
        }
        _ => return Err(Invalid("invalid escape character"))
      }
    } else if c >= 0xd800 && c <= 0xdbff {
      // Raw high surrogate in UTF-16 string
      if self.pos + 1 >= self.len {
        return Err(Invalid("lone_surrogate: trailing raw high surrogate"))
      }
      let lo = self.s[self.pos + 1].to_int()
      if lo < 0xdc00 || lo > 0xdfff {
        return Err(Invalid("lone_surrogate: unpaired raw high surrogate"))
      }
      let cp = 0x10000 + ((c - 0xd800) << 10) + (lo - 0xdc00)
      buf.write_char(Int::unsafe_to_char(cp))
      self.pos = self.pos + 2
    } else if c >= 0xdc00 && c <= 0xdfff {
      return Err(Invalid("lone_surrogate: unpaired raw low surrogate"))
    } else {
      buf.write_char(Int::unsafe_to_char(c))
      self.pos = self.pos + 1
    }
  }
  Err(Invalid("unterminated string"))
}

///|
fn JParser::parse_number(self : JParser) -> Result[NormDecimal, JParseErr] {
  let mut neg = false
  if self.pos < self.len && self.s[self.pos].to_int() == 0x2d {
    neg = true
    self.pos = self.pos + 1
  }
  if self.pos >= self.len {
    return Err(Invalid("unexpected end of number"))
  }
  let int_start = self.pos
  let first = self.s[self.pos].to_int()
  if first == 0x30 {
    self.pos = self.pos + 1
    if self.pos < self.len {
      let next_c = self.s[self.pos].to_int()
      if next_c >= 0x30 && next_c <= 0x39 {
        return Err(Invalid("leading zero in JSON number"))
      }
    }
  } else if first >= 0x31 && first <= 0x39 {
    while self.pos < self.len {
      let c = self.s[self.pos].to_int()
      if c >= 0x30 && c <= 0x39 {
        self.pos = self.pos + 1
      } else {
        break
      }
    }
  } else {
    return Err(Invalid("invalid number start"))
  }
  let int_end = self.pos
  let int_len = int_end - int_start

  let mut frac_start = self.pos
  let mut frac_end = self.pos
  if self.pos < self.len && self.s[self.pos].to_int() == 0x2e {
    self.pos = self.pos + 1
    frac_start = self.pos
    while self.pos < self.len {
      let c = self.s[self.pos].to_int()
      if c >= 0x30 && c <= 0x39 {
        self.pos = self.pos + 1
      } else {
        break
      }
    }
    frac_end = self.pos
    if frac_end == frac_start {
      return Err(Invalid("empty fractional part in JSON number"))
    }
  }

  let mut raw_exp : Int64 = 0L
  let mut exp_overflow = false
  if self.pos < self.len {
    let ec = self.s[self.pos].to_int()
    if ec == 0x65 || ec == 0x45 {
      self.pos = self.pos + 1
      let mut exp_neg = false
      if self.pos < self.len {
        let sc = self.s[self.pos].to_int()
        if sc == 0x2d {
          exp_neg = true
          self.pos = self.pos + 1
        } else if sc == 0x2b {
          self.pos = self.pos + 1
        }
      }
      let exp_start = self.pos
      let limit : Int64 = self.config.max_exponent.to_int64() + 1000000L
      while self.pos < self.len {
        let c = self.s[self.pos].to_int()
        if c >= 0x30 && c <= 0x39 {
          let d = (c - 0x30).to_int64()
          if raw_exp <= limit {
            raw_exp = raw_exp * 10L + d
          } else {
            exp_overflow = true
          }
          self.pos = self.pos + 1
        } else {
          break
        }
      }
      if self.pos == exp_start {
        return Err(Invalid("empty exponent in JSON number"))
      }
      if exp_neg {
        raw_exp = -raw_exp
      }
    }
  }

  // Collect all digits (int + frac) and strip leading/trailing zeros
  let total_digits = int_len + (frac_end - frac_start)
  let mut first_nz = -1
  let mut last_nz = -1
  for i = 0; i < total_digits; i = i + 1 {
    let c = if i < int_len {
      self.s[int_start + i].to_int()
    } else {
      self.s[frac_start + (i - int_len)].to_int()
    }
    if c != 0x30 {
      if first_nz < 0 {
        first_nz = i
      }
      last_nz = i
    }
  }

  // Zero ignores sign and exponent
  if first_nz < 0 {
    return Ok({ neg: false, sig: "0", exp: 0L })
  }

  let sig_len = last_nz - first_nz + 1
  if sig_len > self.config.max_digits {
    return Err(
      LimitExceeded(
        "json_max_digits_exceeded: \{sig_len} > \{self.config.max_digits}",
      ),
    )
  }

  let max_exp = self.config.max_exponent.to_int64()
  if exp_overflow {
    return Err(
      LimitExceeded("json_max_exponent_exceeded: exponent > \{max_exp}"),
    )
  }
  let adj_exp = (int_len - 1 - first_nz).to_int64() + raw_exp
  if adj_exp > max_exp || adj_exp < -max_exp {
    return Err(
      LimitExceeded(
        "json_max_exponent_exceeded: \{adj_exp} outside [-\{max_exp}, \{max_exp}]",
      ),
    )
  }

  let sig_buf = StringBuilder()
  for i = first_nz; i <= last_nz; i = i + 1 {
    let c = if i < int_len {
      self.s[int_start + i].to_int()
    } else {
      self.s[frac_start + (i - int_len)].to_int()
    }
    sig_buf.write_char(Int::unsafe_to_char(c))
  }
  Ok({ neg, sig: sig_buf.to_string(), exp: adj_exp })
}

///|
fn JParser::expect_lit(self : JParser, lit : String) -> Bool {
  if self.pos + lit.length() > self.len {
    return false
  }
  for i = 0; i < lit.length(); i = i + 1 {
    if self.s[self.pos + i] != lit[i] {
      return false
    }
  }
  self.pos = self.pos + lit.length()
  true
}

///|
fn JParser::parse_value(self : JParser, depth : Int) -> Result[JNode, JParseErr] {
  self.skip_ws()
  if self.pos >= self.len {
    return Err(Invalid("unexpected end of JSON"))
  }
  let c = self.s[self.pos].to_int()
  if c == 0x6e {
    if self.expect_lit("null") {
      return Ok(JNull)
    }
    return Err(Invalid("invalid literal"))
  }
  if c == 0x74 {
    if self.expect_lit("true") {
      return Ok(JBool(true))
    }
    return Err(Invalid("invalid literal"))
  }
  if c == 0x66 {
    if self.expect_lit("false") {
      return Ok(JBool(false))
    }
    return Err(Invalid("invalid literal"))
  }
  if c == 0x22 {
    return match self.parse_string() {
      Ok(s) => Ok(JStr(s))
      Err(e) => Err(e)
    }
  }
  if c == 0x5b {
    if depth + 1 > self.config.max_depth {
      return Err(
        LimitExceeded("json_max_depth_exceeded: depth > \{self.config.max_depth}"),
      )
    }
    self.pos = self.pos + 1
    self.skip_ws()
    let items : Array[JNode] = []
    if self.pos < self.len && self.s[self.pos].to_int() == 0x5d {
      self.pos = self.pos + 1
      return Ok(JArr(items))
    }
    while true {
      match self.parse_value(depth + 1) {
        Ok(v) => items.push(v)
        Err(e) => return Err(e)
      }
      self.skip_ws()
      if self.pos >= self.len {
        return Err(Invalid("unterminated array"))
      }
      let sep = self.s[self.pos].to_int()
      if sep == 0x5d {
        self.pos = self.pos + 1
        return Ok(JArr(items))
      }
      if sep != 0x2c {
        return Err(Invalid("expected ',' or ']' in array"))
      }
      self.pos = self.pos + 1
    }
  }
  if c == 0x7b {
    if depth + 1 > self.config.max_depth {
      return Err(
        LimitExceeded("json_max_depth_exceeded: depth > \{self.config.max_depth}"),
      )
    }
    self.pos = self.pos + 1
    self.skip_ws()
    let entries : Array[(String, JNode)] = []
    let seen : Map[String, Bool] = Map([])
    if self.pos < self.len && self.s[self.pos].to_int() == 0x7d {
      self.pos = self.pos + 1
      return Ok(JObj(entries))
    }
    while true {
      self.skip_ws()
      let key = match self.parse_string() {
        Ok(k) => k
        Err(e) => return Err(e)
      }
      if seen.get(key) is Some(_) {
        return Err(Invalid("duplicate_key: \{key}"))
      }
      seen.set(key, true)
      self.skip_ws()
      if self.pos >= self.len || self.s[self.pos].to_int() != 0x3a {
        return Err(Invalid("expected ':' after object key"))
      }
      self.pos = self.pos + 1
      let val = match self.parse_value(depth + 1) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      entries.push((key, val))
      self.skip_ws()
      if self.pos >= self.len {
        return Err(Invalid("unterminated object"))
      }
      let sep = self.s[self.pos].to_int()
      if sep == 0x7d {
        self.pos = self.pos + 1
        entries.sort_by(fn(a, b) { compare_unicode_scalar(a.0, b.0) })
        return Ok(JObj(entries))
      }
      if sep != 0x2c {
        return Err(Invalid("expected ',' or '}' in object"))
      }
      self.pos = self.pos + 1
    }
  }
  if c == 0x2d || (c >= 0x30 && c <= 0x39) {
    return match self.parse_number() {
      Ok(n) => Ok(JNum(n))
      Err(e) => Err(e)
    }
  }
  Err(Invalid("unexpected token in JSON"))
}

///|
fn parse_json_strict(s : String, config : JsonConfig) -> Result[JNode, JParseErr] {
  let byte_len = utf8_bytes(s).length()
  if byte_len > config.max_bytes {
    return Err(
      LimitExceeded("json_max_bytes_exceeded: \{byte_len} > \{config.max_bytes}"),
    )
  }
  let parser : JParser = { s, len: s.length(), pos: 0, config }
  let node = match parser.parse_value(0) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  parser.skip_ws()
  if parser.pos != parser.len {
    return Err(Invalid("trailing characters after JSON value"))
  }
  Ok(node)
}

///|
fn escape_json_pointer_token(tok : String) -> String {
  let buf = StringBuilder()
  for i = 0; i < tok.length(); i = i + 1 {
    let c = tok[i].to_int()
    if c == 0x7e {
      buf.write_string("~0")
    } else if c == 0x2f {
      buf.write_string("~1")
    } else {
      buf.write_char(Int::unsafe_to_char(c))
    }
  }
  buf.to_string()
}

///|
fn diff_json_nodes(a : JNode, b : JNode, pointer : String) -> String? {
  let loc = if pointer.length() == 0 { "/" } else { pointer }
  match (a, b) {
    (JNull, JNull) => None
    (JBool(x), JBool(y)) =>
      if x == y {
        None
      } else {
        Some("path=\{loc} reference=\{x} candidate=\{y}")
      }
    (JNum(x), JNum(y)) =>
      if NormDecimal::eq(x, y) {
        None
      } else {
        let sx = if x.neg { "-\{x.sig}e\{x.exp}" } else { "\{x.sig}e\{x.exp}" }
        let sy = if y.neg { "-\{y.sig}e\{y.exp}" } else { "\{y.sig}e\{y.exp}" }
        Some("path=\{loc} reference=\{sx} candidate=\{sy}")
      }
    (JStr(x), JStr(y)) =>
      if x == y {
        None
      } else {
        Some("path=\{loc} string_mismatch")
      }
    (JArr(xs), JArr(ys)) => {
      let min_len = if xs.length() < ys.length() { xs.length() } else { ys.length() }
      for i = 0; i < min_len; i = i + 1 {
        let child_ptr = "\{pointer}/\{i}"
        match diff_json_nodes(xs[i], ys[i], child_ptr) {
          Some(d) => return Some(d)
          None => ()
        }
      }
      if xs.length() != ys.length() {
        return Some(
          "path=\{loc} array_length_mismatch reference=\{xs.length()} candidate=\{ys.length()}",
        )
      }
      None
    }
    (JObj(xs), JObj(ys)) => {
      let mut i = 0
      let mut j = 0
      while i < xs.length() && j < ys.length() {
        let (kx, vx) = xs[i]
        let (ky, vy) = ys[j]
        let ord = compare_unicode_scalar(kx, ky)
        if ord == 0 {
          let child_ptr = "\{pointer}/\{escape_json_pointer_token(kx)}"
          match diff_json_nodes(vx, vy, child_ptr) {
            Some(d) => return Some(d)
            None => ()
          }
          i = i + 1
          j = j + 1
        } else if ord < 0 {
          let child_ptr = "\{pointer}/\{escape_json_pointer_token(kx)}"
          return Some("path=\{child_ptr} missing_in_candidate")
        } else {
          let child_ptr = "\{pointer}/\{escape_json_pointer_token(ky)}"
          return Some("path=\{child_ptr} unexpected_in_candidate")
        }
      }
      if i < xs.length() {
        let child_ptr = "\{pointer}/\{escape_json_pointer_token(xs[i].0)}"
        return Some("path=\{child_ptr} missing_in_candidate")
      }
      if j < ys.length() {
        let child_ptr = "\{pointer}/\{escape_json_pointer_token(ys[j].0)}"
        return Some("path=\{child_ptr} unexpected_in_candidate")
      }
      None
    }
    _ => Some("path=\{loc} json_type_mismatch")
  }
}

///|
/// Creates a `json-v1` normalized JSON comparator from a validated `JsonConfig`.
/// Inputs must be `Value::Str` containing raw JSON text.
pub fn json_v1(config : JsonConfig) -> Comparator {
  let rid = config.rule_id()
  Comparator::new_verdict(rid, 1, fn(rv, cv) {
    match (rv, cv) {
      (Str(rs), Str(cs)) => {
        let rp = parse_json_strict(rs, config)
        let cp = parse_json_strict(cs, config)
        match (rp, cp) {
          (Ok(rn), Ok(cn)) =>
            match diff_json_nodes(rn, cn, "") {
              None => MatchedValue
              Some(detail) => Mismatch(ValueMismatch, detail)
            }
          (Err(LimitExceeded(m)), _) => Skipped("reference:\{m}")
          (_, Err(LimitExceeded(m))) => Skipped("candidate:\{m}")
          (Err(Invalid(rm)), Err(Invalid(cm))) =>
            Mismatch(
              InvalidOutput,
              "both_invalid: reference=\{rm}; candidate=\{cm}",
            )
          (Err(Invalid(rm)), Ok(_)) =>
            Mismatch(InvalidOutput, "reference_invalid: \{rm}")
          (Ok(_), Err(Invalid(cm))) =>
            Mismatch(InvalidOutput, "candidate_invalid: \{cm}")
        }
      }
      _ =>
        Mismatch(
          ValueMismatch,
          "type_mismatch: json-v1 requires str on both sides (reference=\{rv.to_canonical_string()} candidate=\{cv.to_canonical_string()})",
        )
    }
  })
}
