///|
/// Failure reason when a structured or grammar-based generator cannot produce
/// a valid value within the configured bounds.
#derive(Eq, Debug)
pub(all) enum GenFailureReason {
  InvalidLimits(String)
  BudgetExhausted(String)
  EncodeFailed(String)
}

///|
/// Returns a canonical string describing `GenFailureReason`.
pub fn GenFailureReason::to_string(self : GenFailureReason) -> String {
  match self {
    InvalidLimits(m) => "invalid_limits:\{m}"
    BudgetExhausted(m) => "budget_exhausted:\{m}"
    EncodeFailed(m) => "encode_failed:\{m}"
  }
}

///|
/// Result of deterministically mapping `choices` -> typed value -> `wire` bytes.
#derive(Eq, Debug)
pub struct StructuredOutput {
  choices_sha256 : String
  wire : Bytes
  wire_sha256 : String
  generator_id : String
  generator_version : Int
  codec : String
  grammar_digest : String
}

///|
fn ascii_bytes(s : String) -> Bytes {
  let out = FixedArray::make(s.length(), b'\x00')
  for i = 0; i < s.length(); i = i + 1 {
    out[i] = (s[i].to_int() & 0xff).to_byte()
  }
  Bytes::from_array(out)
}

///|
/// Structured generator for a 2-byte unsigned sum pair (`sum-pair-v1`).
/// Reuses `Gen` and `Arbitrary` for `(Byte, Byte)` and encodes to 2 raw wire bytes.
pub fn sum_pair_gen() -> Gen[(Byte, Byte)] {
  pair(from_arbitrary(), from_arbitrary())
}

///|
/// Encodes a `(Byte, Byte)` pair into canonical 2-byte wire format.
pub fn encode_sum_pair(p : (Byte, Byte)) -> Bytes {
  Bytes::from_array([p.0, p.1])
}

///|
/// Canonical grammar digest for `sum-pair-v1`.
pub fn sum_pair_grammar_digest() -> String {
  @hash.sha256_hex(
    ascii_bytes("{\"codec\":\"raw-bytes-v1\",\"id\":\"sum-pair-v1\",\"version\":1}"),
  )
}

///|
/// Deterministically generates `sum-pair-v1` wire bytes from exploration `choices`.
pub fn generate_sum_pair_wire(choices : Bytes) -> StructuredOutput {
  let typed = sum_pair_gen().run(choices)
  let wire = encode_sum_pair(typed)
  {
    choices_sha256: @hash.sha256_hex(choices),
    wire,
    wire_sha256: @hash.sha256_hex(wire),
    generator_id: "sum-pair-v1",
    generator_version: 1,
    codec: "raw-bytes-v1",
    grammar_digest: sum_pair_grammar_digest(),
  }
}

///|
/// Passthrough raw-bytes generator (`bytes-v1`) preserving existing byte-level behavior.
pub fn generate_raw_bytes_wire(choices : Bytes) -> StructuredOutput {
  let sha = @hash.sha256_hex(choices)
  {
    choices_sha256: sha,
    wire: choices,
    wire_sha256: sha,
    generator_id: "bytes-v1",
    generator_version: 1,
    codec: "identity",
    grammar_digest: @hash.sha256_hex(
      ascii_bytes("{\"codec\":\"identity\",\"id\":\"bytes-v1\",\"version\":1}"),
    ),
  }
}
