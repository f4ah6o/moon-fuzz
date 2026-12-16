///|
/// Common input validator: accepts only 2-byte inputs.
pub fn decode_pair(input : Bytes) -> (Int, Int)? {
  if input.length() != 2 {
    None
  } else {
    Some((input[0].to_int(), input[1].to_int()))
  }
}

///|
/// Reference implementation: exact sum of two unsigned bytes (0..=510).
pub fn reference_sum(input : Bytes) -> Int? {
  match decode_pair(input) {
    None => None
    Some((a, b)) => Some(a + b)
  }
}

///|
/// Demonstration-only buggy candidate: truncates sum to 8 bits.
/// Kept strictly inside examples/diff-sum, never in the main library.
pub fn candidate_sum_buggy(input : Bytes) -> Int? {
  match decode_pair(input) {
    None => None
    Some((a, b)) => Some((a + b) & 0xff)
  }
}

///|
/// Fixed candidate implementation matching the reference.
pub fn candidate_sum_fixed(input : Bytes) -> Int? {
  match decode_pair(input) {
    None => None
    Some((a, b)) => Some(a + b)
  }
}

///|
/// Active candidate entrypoint tested by generated regression tests.
pub fn candidate_sum(input : Bytes) -> Int? {
  candidate_sum_buggy(input)
}
