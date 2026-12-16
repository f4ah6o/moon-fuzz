///|
/// Version of the deterministic byte mutation algorithm and candidate ordering.
/// Bump this constant whenever the candidate sequence for a given seed/config changes.
pub const MUTATOR_VERSION : Int = 1

///|
/// Primitive byte-level mutation operations.
#derive(Eq, Debug)
pub(all) enum MutationOp {
  BitFlip
  ByteReplace
  ByteInsert
  ByteDelete
}

///|
/// Explicit errors returned by the mutator when configuration or inputs violate bounds.
#derive(Eq, Debug)
pub(all) suberror MutatorError {
  InvalidConfig(String)
  InputTooLarge(Int, Int)
}

///|
/// Configuration for deterministic byte candidate generation.
#derive(Eq, Debug)
pub struct MutatorConfig {
  seed : UInt64
  max_input_len : Int
  max_candidates : Int
}

///|
/// Creates a `MutatorConfig` with explicit seed and bounds.
pub fn MutatorConfig::new(
  seed~ : UInt64 = 0x9e3779b97f4a7c15UL,
  max_input_len~ : Int = 4096,
  max_candidates~ : Int = 10000,
) -> MutatorConfig {
  { seed, max_input_len, max_candidates }
}

///|
/// Deterministic byte-level mutator.
/// Never mutates the caller's base input buffer and enforces `max_input_len`
/// and `max_candidates` strictly.
#derive(Debug)
pub struct Mutator {
  config : MutatorConfig
  rng : @rng.Rng
  mut generated : Int
}

///|
/// Validates configuration and initializes a deterministic `Mutator`.
pub fn Mutator::new(config : MutatorConfig) -> Mutator raise MutatorError {
  if config.max_input_len < 0 {
    raise InvalidConfig("max_input_len must be >= 0")
  }
  if config.max_candidates < 0 {
    raise InvalidConfig("max_candidates must be >= 0")
  }
  { config, rng: @rng.Rng::new(config.seed), generated: 0 }
}

///|
/// Returns the configuration used to initialize this mutator.
pub fn Mutator::config(self : Mutator) -> MutatorConfig {
  self.config
}

///|
/// Returns the number of candidates generated so far.
pub fn Mutator::generated_count(self : Mutator) -> Int {
  self.generated
}

///|
/// Flips a single bit (`bit_index` in `0..8`) at `byte_index` without modifying `input`.
pub fn apply_bit_flip(
  input : Bytes,
  byte_index : Int,
  bit_index : Int,
) -> Bytes {
  let len = input.length()
  let out = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    out[i] = input[i]
  }
  let mask = (1 << (bit_index & 7)).to_byte()
  out[byte_index] = out[byte_index] ^ mask
  Bytes::from_array(out)
}

///|
/// Replaces a single byte at `byte_index` with `value` without modifying `input`.
pub fn apply_byte_replace(
  input : Bytes,
  byte_index : Int,
  value : Byte,
) -> Bytes {
  let len = input.length()
  let out = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    out[i] = input[i]
  }
  out[byte_index] = value
  Bytes::from_array(out)
}

///|
/// Inserts `value` at `insert_index` (`0..=input.length()`) without modifying `input`.
pub fn apply_byte_insert(
  input : Bytes,
  insert_index : Int,
  value : Byte,
) -> Bytes {
  let len = input.length()
  let out = FixedArray::make(len + 1, b'\x00')
  for i = 0; i < insert_index; i = i + 1 {
    out[i] = input[i]
  }
  out[insert_index] = value
  for i = insert_index; i < len; i = i + 1 {
    out[i + 1] = input[i]
  }
  Bytes::from_array(out)
}

///|
/// Deletes the byte at `delete_index` without modifying `input`.
pub fn apply_byte_delete(input : Bytes, delete_index : Int) -> Bytes {
  let len = input.length()
  let out = FixedArray::make(len - 1, b'\x00')
  for i = 0; i < delete_index; i = i + 1 {
    out[i] = input[i]
  }
  for i = delete_index + 1; i < len; i = i + 1 {
    out[i - 1] = input[i]
  }
  Bytes::from_array(out)
}

///|
let interesting_bytes : FixedArray[Byte] = [
  b'\x00', b'\x01', b'\x02', b'\x07', b'\x0a', b'\x20', b'\x21', b'\x2a', b'\x42',
  b'\x7e', b'\x7f', b'\x80', b'\xfe', b'\xff',
]

///|
fn pick_byte(rng : @rng.Rng, use_interesting : Bool) -> Byte {
  if use_interesting && rng.next_int_bound(4) == 0 {
    interesting_bytes[rng.next_int_bound(interesting_bytes.length())]
  } else {
    rng.next_byte()
  }
}

///|
fn apply_random_single_op(
  rng : @rng.Rng,
  base : Bytes,
  max_input_len : Int,
  use_interesting : Bool,
) -> Bytes? {
  let len = base.length()
  let ops : Array[MutationOp] = []
  if len > 0 {
    ops.push(BitFlip)
    ops.push(ByteReplace)
    ops.push(ByteDelete)
  }
  if len < max_input_len {
    ops.push(ByteInsert)
  }
  if ops.length() == 0 {
    return None
  }
  let op = ops[rng.next_int_bound(ops.length())]
  match op {
    BitFlip => {
      let idx = rng.next_int_bound(len)
      let bit = rng.next_int_bound(8)
      Some(apply_bit_flip(base, idx, bit))
    }
    ByteReplace => {
      let idx = rng.next_int_bound(len)
      let value = pick_byte(rng, use_interesting)
      Some(apply_byte_replace(base, idx, value))
    }
    ByteInsert => {
      let idx = rng.next_int_bound(len + 1)
      let value = pick_byte(rng, use_interesting)
      Some(apply_byte_insert(base, idx, value))
    }
    ByteDelete => {
      let idx = rng.next_int_bound(len)
      Some(apply_byte_delete(base, idx))
    }
  }
}

///|
/// Generates one deterministic candidate by applying a single primitive byte
/// operation (`BitFlip`, `ByteReplace`, `ByteInsert`, or `ByteDelete`).
/// Returns `None` when `max_candidates` is exhausted or no operation is applicable
/// (for example, empty input with `max_input_len == 0`).
pub fn Mutator::mutate_once(
  self : Mutator,
  base : Bytes,
) -> Bytes? raise MutatorError {
  if base.length() > self.config.max_input_len {
    raise InputTooLarge(base.length(), self.config.max_input_len)
  }
  if self.generated >= self.config.max_candidates {
    return None
  }
  match apply_random_single_op(self.rng, base, self.config.max_input_len, false) {
    Some(candidate) => {
      self.generated = self.generated + 1
      Some(candidate)
    }
    None => None
  }
}

///|
/// Generates one deterministic candidate by stacking `1..=max_steps` primitive
/// mutations (with boundary/interesting-byte bias) for fuzzing campaigns.
pub fn Mutator::mutate_havoc(
  self : Mutator,
  base : Bytes,
  max_steps~ : Int = 4,
) -> Bytes? raise MutatorError {
  if max_steps < 1 {
    raise InvalidConfig("max_steps must be >= 1")
  }
  if base.length() > self.config.max_input_len {
    raise InputTooLarge(base.length(), self.config.max_input_len)
  }
  if self.generated >= self.config.max_candidates {
    return None
  }
  let steps = 1 + self.rng.next_int_bound(max_steps)
  let mut current = base
  let mut applied = false
  for i = 0; i < steps; i = i + 1 {
    match
      apply_random_single_op(
        self.rng,
        current,
        self.config.max_input_len,
        true,
      ) {
      Some(next) => {
        current = next
        applied = true
      }
      None => break
    }
  }
  if !applied {
    return None
  }
  self.generated = self.generated + 1
  Some(current)
}

///|
/// Returns the internal PRNG state for exact deterministic checkpointing.
pub fn Mutator::rng_state(self : Mutator) -> UInt64 {
  self.rng.state()
}

///|
/// Restores a `Mutator` from a previously saved configuration, PRNG state, and generated count.
pub fn Mutator::restore(
  config : MutatorConfig,
  rng_state : UInt64,
  generated : Int,
) -> Mutator raise MutatorError {
  if config.max_input_len < 0 {
    raise InvalidConfig("max_input_len must be >= 0")
  }
  if config.max_candidates < 0 {
    raise InvalidConfig("max_candidates must be >= 0")
  }
  if generated < 0 {
    raise InvalidConfig("generated must be >= 0")
  }
  { config, rng: @rng.Rng::from_state(rng_state), generated }
}
