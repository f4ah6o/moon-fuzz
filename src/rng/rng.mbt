///|
/// Version of the deterministic PRNG algorithm and range-mapping contract.
/// Bump this constant whenever the output sequence for a given seed changes.
pub const ALGORITHM_VERSION : Int = 1

///|
/// Deterministic 64-bit SplitMix64 PRNG.
/// Produces bit-identical sequences across Wasm, Wasm-GC, JS, and Native targets.
#derive(Eq, Debug)
pub struct Rng {
  mut state : UInt64
}

///|
/// Creates a new deterministic PRNG from an explicit 64-bit seed.
pub fn Rng::new(seed : UInt64) -> Rng {
  { state: seed }
}

///|
/// Returns the next 64-bit unsigned integer from the SplitMix64 sequence.
pub fn Rng::next_u64(self : Rng) -> UInt64 {
  self.state = self.state + 0x9e3779b97f4a7c15UL
  let mut z = self.state
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebUL
  z ^ (z >> 31)
}

///|
/// Returns a uniformly distributed byte (`0x00`..=`0xff`).
pub fn Rng::next_byte(self : Rng) -> Byte {
  (self.next_u64() & 0xffUL).to_byte()
}

///|
/// Returns a uniformly distributed boolean.
pub fn Rng::next_bool(self : Rng) -> Bool {
  (self.next_u64() & 1UL) == 1UL
}

///|
/// Returns an unbiased integer in `[0, bound)`.
/// Panics if `bound <= 0`.
pub fn Rng::next_int_bound(self : Rng, bound : Int) -> Int {
  if bound <= 0 {
    abort("Rng::next_int_bound requires bound > 0")
  }
  let bound_u = bound.to_uint64()
  let threshold = (0UL - bound_u) % bound_u
  while true {
    let r = self.next_u64()
    if r >= threshold {
      return (r % bound_u).to_int()
    }
  }
  0
}

///|
/// Returns the internal 64-bit state for exact deterministic checkpointing.
pub fn Rng::state(self : Rng) -> UInt64 {
  self.state
}

///|
/// Restores a deterministic PRNG from a previously saved 64-bit state.
pub fn Rng::from_state(state : UInt64) -> Rng {
  { state, }
}
