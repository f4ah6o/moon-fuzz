///|
test "shrinks noisy input containing magic byte to single byte" {
  let noisy = b"zzzzzz!yyyyyy"
  let res = @shrink.shrink(
    noisy,
    fn(bytes) {
      for i = 0; i < bytes.length(); i = i + 1 {
        if bytes[i] == b'!' {
          return true
        }
      }
      false
    },
    max_steps=256,
  )
  assert_eq(res.original, noisy)
  assert_eq(res.minimized, b"!")
  assert_true(res.improved)
  assert_true(res.steps <= 256)
}

///|
test "shrinks byte values toward zero while preserving failure" {
  let res = @shrink.shrink(
    b"\xff\xfe\xfd",
    fn(bytes) { bytes.length() >= 2 && bytes[0].to_int() >= 10 },
    max_steps=256,
  )
  assert_eq(res.minimized, b"\x0a\x00")
  assert_true(res.improved)
}

///|
test "respects zero step budget" {
  let orig = b"abcdef"
  let res = @shrink.shrink(orig, fn(_) { true }, max_steps=0)
  assert_eq(res.minimized, orig)
  assert_eq(res.steps, 0)
  assert_false(res.improved)
}
