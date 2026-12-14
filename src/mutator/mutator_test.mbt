///|
test "primitive ops do not mutate base input" {
  let base = b"\x00\xff\x2a"
  let flipped = @mutator.apply_bit_flip(base, 0, 0)
  assert_eq(flipped, b"\x01\xff\x2a")
  assert_eq(base, b"\x00\xff\x2a")
  let replaced = @mutator.apply_byte_replace(base, 1, b'\x42')
  assert_eq(replaced, b"\x00\x42\x2a")
  let inserted = @mutator.apply_byte_insert(base, 1, b'\x80')
  assert_eq(inserted, b"\x00\x80\xff\x2a")
  let deleted = @mutator.apply_byte_delete(base, 1)
  assert_eq(deleted, b"\x00\x2a")
}

///|
test "mutate_once is deterministic across instances with same seed" {
  let cfg = @mutator.MutatorConfig::new(
    seed=12345UL,
    max_input_len=16,
    max_candidates=20,
  )
  let m1 = @mutator.Mutator::new(cfg)
  let m2 = @mutator.Mutator::new(cfg)
  let base = b"hello"
  for i = 0; i < 20; i = i + 1 {
    let c1 = m1.mutate_once(base)
    let c2 = m2.mutate_once(base)
    assert_eq(c1, c2)
    match c1 {
      Some(bytes) => assert_true(bytes.length() <= 16)
      None => abort("expected candidate")
    }
  }
  // Exhausted after max_candidates
  assert_eq(m1.mutate_once(base), None)
  assert_eq(m1.generated_count(), 20)
}

///|
test "empty input and zero bounds edge cases" {
  // Empty input with max_input_len == 0 terminates immediately with None
  let m_zero = @mutator.Mutator::new(
    @mutator.MutatorConfig::new(seed=1UL, max_input_len=0, max_candidates=10),
  )
  assert_eq(m_zero.mutate_once(b""), None)
  assert_eq(m_zero.generated_count(), 0)
  // Empty input with max_input_len >= 1 inserts one byte
  let m_ins = @mutator.Mutator::new(
    @mutator.MutatorConfig::new(seed=1UL, max_input_len=4, max_candidates=5),
  )
  match m_ins.mutate_once(b"") {
    Some(bytes) => assert_eq(bytes.length(), 1)
    None => abort("expected inserted byte")
  }
  // max_candidates == 0 returns None immediately
  let m_budget = @mutator.Mutator::new(
    @mutator.MutatorConfig::new(seed=1UL, max_input_len=4, max_candidates=0),
  )
  assert_eq(m_budget.mutate_once(b"a"), None)
}

///|
test "oversized base input raises InputTooLarge" {
  let m = @mutator.Mutator::new(
    @mutator.MutatorConfig::new(seed=7UL, max_input_len=2, max_candidates=5),
  )
  let raised = try {
    let _ = m.mutate_once(b"abc")
    false
  } catch {
    @mutator.InputTooLarge(3, 2) => true
    _ => false
  }
  assert_true(raised)
}
