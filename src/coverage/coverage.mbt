///|
/// Delimiter marking the start of a MoonBit `@coverage.end()` dump.
pub const BEGIN_MARKER : String = "----- BEGIN MOONBIT COVERAGE -----"

///|
/// Delimiter marking the end of a MoonBit `@coverage.end()` dump.
pub const END_MARKER : String = "----- END MOONBIT COVERAGE -----"

///|
/// Default maximum allowed dump size in bytes (8 MiB).
pub const DEFAULT_MAX_DUMP_BYTES : Int = 8388608

///|
/// Errors raised when parsing or validating MoonBit `@coverage.end()` dumps.
#derive(Eq, Debug)
pub(all) suberror CoverageError {
  DumpTooLarge(Int, Int)
  InvalidDelimiters(String)
  InvalidJson(String)
  InvalidCounter(String)
  PackageNotFound(String)
  LayoutChanged(String)
  ResetFailed(String)
}

///|
/// A single hit probe identified by its MoonBit counter ID and probe index.
#derive(Eq, Debug)
pub(all) struct ProbeFeature {
  counter_id : String
  index : Int
}

///|
priv struct JsonCursor {
  src : String
  mut pos : Int
}

///|
fn JsonCursor::new(src : String) -> JsonCursor {
  { src, pos: 0 }
}

///|
fn JsonCursor::skip_ws(self : JsonCursor) -> Unit {
  while self.pos < self.src.length() {
    let c = self.src[self.pos].to_int()
    if c == 32 || c == 9 || c == 10 || c == 13 {
      self.pos = self.pos + 1
    } else {
      break
    }
  }
}

///|
fn JsonCursor::peek(self : JsonCursor) -> Int? {
  if self.pos < self.src.length() {
    Some(self.src[self.pos].to_int())
  } else {
    None
  }
}

///|
fn JsonCursor::expect_char(
  self : JsonCursor,
  expected : Int,
) -> Unit raise CoverageError {
  self.skip_ws()
  match self.peek() {
    Some(c) if c == expected => self.pos = self.pos + 1
    _ => raise InvalidJson("unexpected character at offset \{self.pos}")
  }
}

///|
fn JsonCursor::parse_string(self : JsonCursor) -> String raise CoverageError {
  self.expect_char('"'.to_int())
  let buf = StringBuilder()
  while self.pos < self.src.length() {
    let c = self.src[self.pos].to_int()
    self.pos = self.pos + 1
    if c == '"'.to_int() {
      return buf.to_string()
    }
    if c == '\\'.to_int() {
      if self.pos >= self.src.length() {
        raise InvalidJson("unterminated escape sequence")
      }
      let esc = self.src[self.pos].to_int()
      self.pos = self.pos + 1
      match esc {
        34 => buf.write_char('"')
        92 => buf.write_char('\\')
        47 => buf.write_char('/')
        98 => buf.write_char('\b')
        102 => buf.write_char('\u{0c}')
        110 => buf.write_char('\n')
        114 => buf.write_char('\r')
        116 => buf.write_char('\t')
        _ => raise InvalidJson("unsupported string escape at \{self.pos}")
      }
    } else if c < 32 {
      raise InvalidJson("unescaped control character in string")
    } else {
      buf.write_char(Int::unsafe_to_char(c))
    }
  }
  raise InvalidJson("unterminated string literal")
}

///|
fn JsonCursor::parse_int(self : JsonCursor) -> Int raise CoverageError {
  self.skip_ws()
  let mut neg = false
  match self.peek() {
    Some(45) => {
      neg = true
      self.pos = self.pos + 1
    }
    _ => ()
  }
  let mut digits = 0
  let mut acc : Int64 = 0L
  while self.pos < self.src.length() {
    let c = self.src[self.pos].to_int()
    if c >= '0'.to_int() && c <= '9'.to_int() {
      acc = acc * 10L + (c - '0'.to_int()).to_int64()
      if acc > 2147483648L {
        raise InvalidCounter("counter integer out of 32-bit range")
      }
      digits = digits + 1
      self.pos = self.pos + 1
    } else {
      break
    }
  }
  if digits == 0 {
    raise InvalidCounter("expected integer at offset \{self.pos}")
  }
  let signed = if neg { -acc } else { acc }
  if signed < -2147483648L || signed > 2147483647L {
    raise InvalidCounter("counter integer out of 32-bit range")
  }
  signed.to_int()
}

///|
fn JsonCursor::parse_int_array(
  self : JsonCursor,
) -> Array[Int] raise CoverageError {
  self.expect_char('['.to_int())
  self.skip_ws()
  let out : Array[Int] = []
  match self.peek() {
    Some(93) => {
      self.pos = self.pos + 1
      return out
    }
    _ => ()
  }
  while true {
    out.push(self.parse_int())
    self.skip_ws()
    match self.peek() {
      Some(44) => self.pos = self.pos + 1
      Some(93) => {
        self.pos = self.pos + 1
        return out
      }
      _ => raise InvalidCounter("expected ',' or ']' in counter array")
    }
  }
  out
}

///|
fn has_dollar(s : String) -> Bool {
  for i = 0; i < s.length(); i = i + 1 {
    if s[i].to_int() == '$'.to_int() {
      return true
    }
  }
  false
}

///|
fn package_prefix(counter_id : String) -> String {
  let buf = StringBuilder()
  for i = 0; i < counter_id.length(); i = i + 1 {
    let c = counter_id[i].to_int()
    if c == '$'.to_int() {
      break
    }
    buf.write_char(Int::unsafe_to_char(c))
  }
  buf.to_string()
}

///|
fn split_lines(raw : String) -> Array[String] {
  let lines : Array[String] = []
  let mut buf = StringBuilder()
  for i = 0; i < raw.length(); i = i + 1 {
    let c = raw[i].to_int()
    if c == 10 {
      lines.push(buf.to_string())
      buf = StringBuilder()
    } else if c != 13 {
      buf.write_char(Int::unsafe_to_char(c))
    }
  }
  let tail = buf.to_string()
  if tail.length() > 0 || lines.length() == 0 {
    lines.push(tail)
  }
  lines
}

///|
/// Parses a raw `@coverage.end()` dump string into a map of `counter_id -> counts`.
/// Enforces exact BEGIN/END delimiters, size limits, and integer counter arrays.
pub fn parse_dump(
  raw : String,
  max_bytes~ : Int = DEFAULT_MAX_DUMP_BYTES,
) -> Map[String, Array[Int]] raise CoverageError {
  if raw.length() > max_bytes {
    raise DumpTooLarge(raw.length(), max_bytes)
  }
  let lines = split_lines(raw)
  // Trim trailing empty line if raw ended with '\n'
  if lines.length() > 0 && lines[lines.length() - 1] == "" {
    let _ = lines.pop()
  }
  if lines.length() < 3 ||
    lines[0] != BEGIN_MARKER ||
    lines[lines.length() - 1] != END_MARKER {
    raise InvalidDelimiters("missing or malformed MoonBit coverage delimiters")
  }
  let body = StringBuilder()
  for i = 1; i < lines.length() - 1; i = i + 1 {
    if i > 1 {
      body.write_char('\n')
    }
    body.write_string(lines[i])
  }
  let cursor = JsonCursor::new(body.to_string())
  cursor.expect_char('{'.to_int())
  cursor.skip_ws()
  let result : Map[String, Array[Int]] = Map([])
  match cursor.peek() {
    Some(125) => {
      cursor.pos = cursor.pos + 1
      cursor.skip_ws()
      if cursor.pos != cursor.src.length() {
        raise InvalidJson("trailing content after JSON object")
      }
      return result
    }
    _ => ()
  }
  while true {
    let key = cursor.parse_string()
    if !has_dollar(key) {
      raise InvalidCounter("counter key missing '$': \{key}")
    }
    cursor.expect_char(':'.to_int())
    let counts = cursor.parse_int_array()
    result.set(key, counts)
    cursor.skip_ws()
    match cursor.peek() {
      Some(44) => cursor.pos = cursor.pos + 1
      Some(125) => {
        cursor.pos = cursor.pos + 1
        break
      }
      _ => raise InvalidJson("expected ',' or '}' in coverage JSON object")
    }
  }
  cursor.skip_ws()
  if cursor.pos != cursor.src.length() {
    raise InvalidJson("trailing content after JSON object")
  }
  result
}

///|
fn same_layout(
  a : Map[String, Array[Int]],
  b : Map[String, Array[Int]],
) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut ok = true
  a.each(fn(k, counts_a) {
    match b.get(k) {
      Some(counts_b) =>
        if counts_a.length() != counts_b.length() {
          ok = false
        }
      None => ok = false
    }
  })
  ok
}

///|
fn is_all_zero(dump : Map[String, Array[Int]]) -> Bool {
  let mut ok = true
  dump.each(fn(_k, counts) {
    for i = 0; i < counts.length(); i = i + 1 {
      if counts[i] != 0 {
        ok = false
      }
    }
  })
  ok
}

///|
/// Stateful MoonBit `@coverage.end()` probe session.
/// Discards initialization counts, validates layout stability and zero-reset
/// invariants on every collection, and maps `(counter_id, index)` pairs in the
/// selected package to deterministic contiguous integer feature IDs.
#derive(Debug)
pub struct CoverageSession {
  package_name : String
  baseline_layout : Map[String, Array[Int]]
  selected_ids : Array[String]
  offsets : Map[String, Int]
  total_probes : Int
}

///|
/// Initializes a `CoverageSession` from an initial post-load dump (discarded)
/// and an immediate post-reset verification dump.
pub fn CoverageSession::init(
  package_name : String,
  init_dump : String,
  reset_dump : String,
) -> CoverageSession raise CoverageError {
  if package_name.length() == 0 || has_dollar(package_name) {
    raise PackageNotFound("invalid coverage package name: \{package_name}")
  }
  let baseline = parse_dump(init_dump)
  let selected : Array[String] = []
  baseline.each(fn(id, _counts) {
    if package_prefix(id) == package_name {
      selected.push(id)
    }
  })
  selected.sort()
  let mut total_probes = 0
  let offsets : Map[String, Int] = Map([])
  for i = 0; i < selected.length(); i = i + 1 {
    let id = selected[i]
    offsets.set(id, total_probes)
    match baseline.get(id) {
      Some(counts) => total_probes = total_probes + counts.length()
      None => ()
    }
  }
  if selected.length() == 0 || total_probes == 0 {
    raise PackageNotFound("no coverage counters for package \{package_name}")
  }
  let reset = parse_dump(reset_dump)
  if !same_layout(baseline, reset) {
    raise LayoutChanged("coverage counter layout changed during reset check")
  }
  if !is_all_zero(reset) {
    raise ResetFailed("coverage counters did not reset to zero")
  }
  {
    package_name,
    baseline_layout: baseline,
    selected_ids: selected,
    offsets,
    total_probes,
  }
}

///|
/// Returns the exact MoonBit package name selected by this session.
pub fn CoverageSession::package_name(self : CoverageSession) -> String {
  self.package_name
}

///|
/// Returns the total number of probe slots tracked for `package_name`.
pub fn CoverageSession::total_probes(self : CoverageSession) -> Int {
  self.total_probes
}

///|
/// Validates a `(run_dump, reset_dump)` pair and returns all non-zero
/// `ProbeFeature`s belonging to `package_name`.
pub fn CoverageSession::collect(
  self : CoverageSession,
  run_dump : String,
  reset_dump : String,
) -> Array[ProbeFeature] raise CoverageError {
  let current = parse_dump(run_dump)
  if !same_layout(self.baseline_layout, current) {
    raise LayoutChanged("coverage counter layout changed during run")
  }
  let next = parse_dump(reset_dump)
  if !same_layout(self.baseline_layout, next) {
    raise LayoutChanged("coverage counter layout changed during reset")
  }
  if !is_all_zero(next) {
    raise ResetFailed("coverage counters did not reset after run")
  }
  let features : Array[ProbeFeature] = []
  for i = 0; i < self.selected_ids.length(); i = i + 1 {
    let id = self.selected_ids[i]
    match current.get(id) {
      Some(counts) =>
        for idx = 0; idx < counts.length(); idx = idx + 1 {
          if counts[idx] != 0 {
            features.push({ counter_id: id, index: idx })
          }
        }
      None => ()
    }
  }
  features
}

///|
/// Validates a `(run_dump, reset_dump)` pair and returns deterministic
/// contiguous integer feature IDs (`0..total_probes`) for use with
/// `@fuzz.fuzz_with_feedback`.
pub fn CoverageSession::collect_feature_ids(
  self : CoverageSession,
  run_dump : String,
  reset_dump : String,
) -> Array[Int] raise CoverageError {
  let probes = self.collect(run_dump, reset_dump)
  let ids : Array[Int] = []
  for i = 0; i < probes.length(); i = i + 1 {
    let p = probes[i]
    match self.offsets.get(p.counter_id) {
      Some(base) => ids.push(base + p.index)
      None => ()
    }
  }
  ids
}
