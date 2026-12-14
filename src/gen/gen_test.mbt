///|
test "Unstructured decodes primitives deterministically and handles EOF safely" {
  let empty = @gen.Unstructured::new(b"")
  assert_true(empty.is_empty())
  assert_eq(empty.remaining_len(), 0)
  assert_eq(empty.next_byte(), b'\x00')
  assert_eq(empty.next_bool(), false)
  assert_eq(empty.next_int(), 0)
  let u = @gen.Unstructured::new(b"\x01\x02\x03\x04\x05")
  assert_eq(u.remaining_len(), 5)
  assert_eq(u.next_bool(), true)
  assert_eq(u.next_uint(), 0x05040302U)
  assert_true(u.is_empty())
}

///|
test "int_range stays within inclusive bounds" {
  let g = @gen.int_range(-10, 10)
  let samples : Array[Bytes] = [
    b"",
    b"\x00\x00\x00\x00\x00\x00\x00\x00",
    b"\xff\xff\xff\xff\xff\xff\xff\xff",
    b"\x12\x34\x56\x78\x9a\xbc\xde\xf0",
  ]
  for i = 0; i < samples.length(); i = i + 1 {
    let v = g.run(samples[i])
    assert_true(v >= -10 && v <= 10)
  }
  assert_eq(@gen.int_range(5, 5).run(b"\xff"), 5)
}

///|
test "Gen combinators map, flat_map, one_of, pair, array_of, ascii_string" {
  let g = @gen.pair(
    @gen.one_of(["red", "green", "blue"]),
    @gen.array_of(@gen.int_range(0, 9), max_len=4),
  )
  let a = g.run(b"\x01\x00\x00\x00\x02\x03\x04\x05\x06\x07\x08\x09\x0a")
  let b = g.run(b"\x01\x00\x00\x00\x02\x03\x04\x05\x06\x07\x08\x09\x0a")
  assert_eq(a, b)
  assert_eq(a.0, "green")
  assert_true(a.1.length() <= 4)
  let mapped = @gen.int_range(1, 5).map(fn(x) { x * 2 })
  let mv = mapped.run(b"\x02\x00\x00\x00\x00\x00\x00\x00")
  assert_true(mv >= 2 && mv <= 10 && mv % 2 == 0)
  let s = @gen.ascii_string(max_len=8).run(b"\x04\x00\x01\x02\x03")
  assert_eq(s.length(), 4)
}

///|
test "Arbitrary trait works for tuples, options, and arrays" {
  let g : @gen.Gen[(Bool, Array[Byte])] = @gen.from_arbitrary()
  let res = g.run(b"\x01\x03\x41\x42\x43")
  assert_eq(res.0, true)
  assert_eq(res.1, [b'\x41', b'\x42', b'\x43'])
}
