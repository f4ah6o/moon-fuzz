///|
test "SplitMix64 determinism and known sequence" {
  let a = @rng.Rng::new(0UL)
  let b = @rng.Rng::new(0UL)
  assert_eq(@rng.ALGORITHM_VERSION, 1)
  // Standard SplitMix64(0) first two outputs
  assert_eq(a.next_u64(), 0xe220a8397b1dcdafUL)
  assert_eq(a.next_u64(), 0x6e789e6aa1b965f4UL)
  assert_eq(b.next_u64(), 0xe220a8397b1dcdafUL)
  assert_eq(b.next_u64(), 0x6e789e6aa1b965f4UL)
}

///|
test "next_int_bound stays within range" {
  let r = @rng.Rng::new(42UL)
  for i = 0; i < 200; i = i + 1 {
    let v = r.next_int_bound(7)
    assert_true(v >= 0 && v < 7)
  }
  assert_eq(r.next_int_bound(1), 0)
}
