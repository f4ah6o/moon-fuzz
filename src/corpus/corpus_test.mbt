///|
test "corpus deduplicates and preserves raw binary bytes" {
  let c = @corpus.Corpus::new(max_input_len=16)
  let (id_empty, inserted_empty) = c.insert(b"")
  assert_true(inserted_empty)
  let (id_empty_dup, inserted_dup) = c.insert(b"")
  assert_false(inserted_dup)
  assert_eq(id_empty, id_empty_dup)
  let binary = b"\x00\xff\x80\x2a"
  let (id_bin, inserted_bin) = c.insert(binary)
  assert_true(inserted_bin)
  assert_eq(c.get(id_bin), Some(binary))
  assert_eq(c.len(), 2)
}

///|
test "entries_sorted is independent of insertion order" {
  let c1 = @corpus.Corpus::new(max_input_len=16)
  let _ = c1.insert(b"alpha")
  let _ = c1.insert(b"beta")
  let _ = c1.insert(b"\x00\xff")
  let c2 = @corpus.Corpus::new(max_input_len=16)
  let _ = c2.insert(b"\x00\xff")
  let _ = c2.insert(b"beta")
  let _ = c2.insert(b"alpha")
  assert_eq(c1.entries_sorted(), c2.entries_sorted())
}

///|
test "insert_verified rejects hash mismatch and oversized input" {
  let c = @corpus.Corpus::new(max_input_len=4)
  let bad_hash = try {
    let _ = c.insert_verified(
      "0000000000000000000000000000000000000000000000000000000000000000",
      b"abc",
    )
    false
  } catch {
    @corpus.CorruptEntry(_, _) => true
    _ => false
  }
  assert_true(bad_hash)
  let too_large = try {
    let _ = c.insert(b"12345")
    false
  } catch {
    @corpus.InputTooLarge(5, 4) => true
    _ => false
  }
  assert_true(too_large)
}

///|
test "CoverageTracker detects novel features" {
  let tracker = @corpus.CoverageTracker::new()
  assert_false(tracker.record([]))
  assert_true(tracker.record([1, 2]))
  assert_false(tracker.record([1, 2]))
  assert_true(tracker.record([2, 3]))
  assert_eq(tracker.unique_count(), 3)
}
