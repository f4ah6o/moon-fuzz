///|
/// Deterministic byte-stream cursor used to decode structured values from raw
/// fuzzing bytes. Reading past the end of the buffer yields zero bytes so that
/// any mutated byte slice decodes cleanly without panicking.
#derive(Debug)
pub struct Unstructured {
  data : Bytes
  mut pos : Int
}

///|
/// Creates a new `Unstructured` cursor positioned at the start of `data`.
pub fn Unstructured::new(data : Bytes) -> Unstructured {
  { data, pos: 0 }
}

///|
/// Returns the number of unread bytes remaining in the cursor.
pub fn Unstructured::remaining_len(self : Unstructured) -> Int {
  let rem = self.data.length() - self.pos
  if rem < 0 {
    0
  } else {
    rem
  }
}

///|
/// Returns `true` when no unread bytes remain.
pub fn Unstructured::is_empty(self : Unstructured) -> Bool {
  self.pos >= self.data.length()
}

///|
/// Consumes one byte, returning `0x00` if the cursor is exhausted.
pub fn Unstructured::next_byte(self : Unstructured) -> Byte {
  if self.pos < self.data.length() {
    let b = self.data[self.pos]
    self.pos = self.pos + 1
    b
  } else {
    b'\x00'
  }
}

///|
/// Consumes one byte and returns its least-significant bit as a `Bool`.
pub fn Unstructured::next_bool(self : Unstructured) -> Bool {
  (self.next_byte().to_int() & 1) == 1
}

///|
/// Consumes 4 little-endian bytes as an unsigned 32-bit integer.
pub fn Unstructured::next_uint(self : Unstructured) -> UInt {
  let b0 = self.next_byte().to_uint()
  let b1 = self.next_byte().to_uint()
  let b2 = self.next_byte().to_uint()
  let b3 = self.next_byte().to_uint()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
/// Consumes 4 little-endian bytes as a signed 32-bit `Int`.
pub fn Unstructured::next_int(self : Unstructured) -> Int {
  self.next_uint().reinterpret_as_int()
}

///|
/// Consumes 8 little-endian bytes as a `UInt64`.
pub fn Unstructured::next_u64(self : Unstructured) -> UInt64 {
  let lo = self.next_uint().to_uint64()
  let hi = self.next_uint().to_uint64()
  lo | (hi << 32)
}

///|
/// Consumes 8 little-endian bytes as an `Int64`.
pub fn Unstructured::next_int64(self : Unstructured) -> Int64 {
  self.next_u64().reinterpret_as_int64()
}

///|
/// Returns an integer in the inclusive range `[lo, hi]`, consuming only as many
/// bytes as needed for the range span (1, 2, 4, or 8 bytes).
/// If `lo >= hi`, returns `lo` without consuming bytes.
pub fn Unstructured::int_in_range(
  self : Unstructured,
  lo : Int,
  hi : Int,
) -> Int {
  if lo >= hi {
    return lo
  }
  let span = hi.to_int64() - lo.to_int64() + 1L
  let sample : UInt64 = if span <= 256L {
    self.next_byte().to_uint().to_uint64()
  } else if span <= 65536L {
    let b0 = self.next_byte().to_uint().to_uint64()
    let b1 = self.next_byte().to_uint().to_uint64()
    b0 | (b1 << 8)
  } else if span <= 4294967296L {
    self.next_uint().to_uint64()
  } else {
    self.next_u64()
  }
  let raw = sample % span.reinterpret_as_uint64()
  (lo.to_int64() + raw.reinterpret_as_int64()).to_int()
}

///|
/// Returns an index in `[0, len)`. Panics if `len <= 0`.
pub fn Unstructured::choose_index(self : Unstructured, len : Int) -> Int {
  if len <= 0 {
    abort("Unstructured::choose_index requires len > 0")
  }
  if len == 1 {
    return 0
  }
  let sample : UInt = if len <= 256 {
    self.next_byte().to_uint()
  } else {
    self.next_uint()
  }
  (sample % len.reinterpret_as_uint()).reinterpret_as_int()
}

///|
/// Decodes a length-prefixed byte slice up to `max_len` bytes, bounded by remaining input.
pub fn Unstructured::next_bytes(
  self : Unstructured,
  max_len~ : Int = 64,
) -> Bytes {
  if max_len <= 0 || self.is_empty() {
    return b""
  }
  let raw_len = self.next_byte().to_int()
  let capped = raw_len % (max_len + 1)
  let avail = self.remaining_len()
  let len = if capped < avail { capped } else { avail }
  let out = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    out[i] = self.next_byte()
  }
  Bytes::from_array(out)
}

///|
/// Decodes a printable ASCII string (`0x20`..=`0x7e`) up to `max_len` characters.
pub fn Unstructured::next_ascii_string(
  self : Unstructured,
  max_len~ : Int = 64,
) -> String {
  let raw = self.next_bytes(max_len=max_len)
  let buf = StringBuilder()
  for i = 0; i < raw.length(); i = i + 1 {
    let ch = 32 + raw[i].to_int() % 95
    buf.write_char(Int::unsafe_to_char(ch))
  }
  buf.to_string()
}

///|
/// Trait for types that can be deterministically constructed from raw fuzzing bytes.
pub(open) trait Arbitrary {
  arbitrary(Unstructured) -> Self
}

///|
pub impl Arbitrary for Bool with arbitrary(u) {
  u.next_bool()
}

///|
pub impl Arbitrary for Byte with arbitrary(u) {
  u.next_byte()
}

///|
pub impl Arbitrary for Int with arbitrary(u) {
  u.next_int()
}

///|
pub impl Arbitrary for UInt with arbitrary(u) {
  u.next_uint()
}

///|
pub impl Arbitrary for UInt64 with arbitrary(u) {
  u.next_u64()
}

///|
pub impl Arbitrary for Int64 with arbitrary(u) {
  u.next_int64()
}

///|
pub impl Arbitrary for Bytes with arbitrary(u) {
  u.next_bytes()
}

///|
pub impl Arbitrary for String with arbitrary(u) {
  u.next_ascii_string()
}

///|
pub impl[T : Arbitrary] Arbitrary for T? with arbitrary(u) {
  if u.next_bool() {
    Some(Arbitrary::arbitrary(u))
  } else {
    None
  }
}

///|
pub impl[T : Arbitrary] Arbitrary for Array[T] with arbitrary(u) {
  if u.is_empty() {
    return []
  }
  let count = u.next_byte().to_int() % 17
  let out : Array[T] = []
  for i = 0; i < count; i = i + 1 {
    if u.is_empty() {
      break
    }
    out.push(Arbitrary::arbitrary(u))
  }
  out
}

///|
pub impl[A : Arbitrary, B : Arbitrary] Arbitrary for (A, B) with arbitrary(u) {
  (Arbitrary::arbitrary(u), Arbitrary::arbitrary(u))
}

///|
/// Composable structured generator backed by an `Unstructured` byte stream.
pub struct Gen[T] {
  decode_fn : (Unstructured) -> T
}

///|
/// Constructs a `Gen[T]` from a decoding function.
pub fn[T] Gen::new(decode_fn : (Unstructured) -> T) -> Gen[T] {
  { decode_fn, }
}

///|
/// Decodes a value from an existing `Unstructured` cursor.
pub fn[T] Gen::decode(self : Gen[T], u : Unstructured) -> T {
  (self.decode_fn)(u)
}

///|
/// Decodes a value from raw `Bytes`.
pub fn[T] Gen::run(self : Gen[T], data : Bytes) -> T {
  (self.decode_fn)(Unstructured::new(data))
}

///|
/// Transforms the output of a generator using `f`.
pub fn[T, U] Gen::map(self : Gen[T], f : (T) -> U) -> Gen[U] {
  { decode_fn: fn(u) { f((self.decode_fn)(u)) } }
}

///|
/// Chains a dependent generator based on the previously decoded value.
pub fn[T, U] Gen::flat_map(self : Gen[T], f : (T) -> Gen[U]) -> Gen[U] {
  {
    decode_fn: fn(u) {
      let first = (self.decode_fn)(u)
      (f(first).decode_fn)(u)
    },
  }
}

///|
/// Generator that always yields `value` without consuming input bytes.
pub fn[T] pure(value : T) -> Gen[T] {
  { decode_fn: fn(_u) { value } }
}

///|
/// Generator derived from any type implementing `Arbitrary`.
pub fn[T : Arbitrary] from_arbitrary() -> Gen[T] {
  { decode_fn: fn(u) { Arbitrary::arbitrary(u) } }
}

///|
/// Generator for integers in the inclusive range `[lo, hi]`.
pub fn int_range(lo : Int, hi : Int) -> Gen[Int] {
  { decode_fn: fn(u) { u.int_in_range(lo, hi) } }
}

///|
/// Generator selecting uniformly from a non-empty array of `choices`.
pub fn[T] one_of(choices : Array[T]) -> Gen[T] {
  if choices.length() == 0 {
    abort("gen::one_of requires a non-empty array")
  }
  { decode_fn: fn(u) { choices[u.choose_index(choices.length())] } }
}

///|
/// Generator for raw byte slices up to `max_len` bytes.
pub fn bytes_of(max_len~ : Int = 64) -> Gen[Bytes] {
  { decode_fn: fn(u) { u.next_bytes(max_len=max_len) } }
}

///|
/// Generator for printable ASCII strings up to `max_len` characters.
pub fn ascii_string(max_len~ : Int = 64) -> Gen[String] {
  { decode_fn: fn(u) { u.next_ascii_string(max_len=max_len) } }
}

///|
/// Generator for arrays of elements produced by `elem`, up to `max_len` items.
pub fn[T] array_of(elem : Gen[T], max_len~ : Int = 32) -> Gen[Array[T]] {
  {
    decode_fn: fn(u) {
      if max_len <= 0 || u.is_empty() {
        return []
      }
      let count = u.next_byte().to_int() % (max_len + 1)
      let out : Array[T] = []
      for i = 0; i < count; i = i + 1 {
        if u.is_empty() {
          break
        }
        out.push(elem.decode(u))
      }
      out
    },
  }
}

///|
/// Generator for optional values.
pub fn[T] option_of(inner : Gen[T]) -> Gen[T?] {
  {
    decode_fn: fn(u) {
      if u.next_bool() {
        Some(inner.decode(u))
      } else {
        None
      }
    },
  }
}

///|
/// Generator combining two generators into a 2-tuple.
pub fn[A, B] pair(a : Gen[A], b : Gen[B]) -> Gen[(A, B)] {
  { decode_fn: fn(u) { (a.decode(u), b.decode(u)) } }
}
