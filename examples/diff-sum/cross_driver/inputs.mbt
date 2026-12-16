// Default embedded input set for cross-target verification.
///|
pub fn cross_input_cases() -> Array[(Int, String, Bytes)] {
  [
    (1, "402e61263638641122026f554f4440c6f3e2666e46a7d396a951404520c64234", b"\x01\x02"),
    (2, "0a2142006684003c32528f75101500037062332c20728f8d04754a82a2c44d8f", b"\xff\xff"),
  ]
}
