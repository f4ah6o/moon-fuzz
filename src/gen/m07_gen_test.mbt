///|
test "M07A: sum-pair-v1 deterministic choices -> wire mapping for 1000 fixed cases" {
  let rng = @rng.Rng::new(2026UL)
  let hashes : Array[String] = []
  for i = 0; i < 1000; i = i + 1 {
    let buf = FixedArray::make(4, b'\x00')
    for j = 0; j < 4; j = j + 1 {
      buf[j] = (rng.next_u64().to_int() & 0xff).to_byte()
    }
    let choices = Bytes::from_array(buf)
    let out = @gen.generate_sum_pair_wire(choices)
    assert_eq(out.wire.length(), 2)
    assert_eq(out.generator_id, "sum-pair-v1")
    hashes.push(out.wire_sha256)
  }
  // Determinism check: identical seed produces identical 1000 wire hashes
  let rng2 = @rng.Rng::new(2026UL)
  for i = 0; i < 1000; i = i + 1 {
    let buf = FixedArray::make(4, b'\x00')
    for j = 0; j < 4; j = j + 1 {
      buf[j] = (rng2.next_u64().to_int() & 0xff).to_byte()
    }
    let out2 = @gen.generate_sum_pair_wire(Bytes::from_array(buf))
    assert_eq(out2.wire_sha256, hashes[i])
  }
}

///|
test "M07B: int-expr-v1 1000 generated cases all parse strictly and satisfy limits" {
  let cfg = @gen.ExprGenConfig::new()
  let rng = @rng.Rng::new(20261216UL)
  for i = 0; i < 1000; i = i + 1 {
    let len = 1 + rng.next_int_bound(48)
    let buf = FixedArray::make(len, b'\x00')
    for j = 0; j < len; j = j + 1 {
      buf[j] = (rng.next_u64().to_int() & 0xff).to_byte()
    }
    let choices = Bytes::from_array(buf)
    let expr = match @gen.generate_expr(choices, config=cfg) {
      Ok(e) => e
      Err(r) => fail("unexpected generation failure: \{r.to_string()}")
    }
    assert_true(expr.depth() <= cfg.max_depth)
    assert_true(expr.node_count() <= cfg.max_nodes)
    let wire = expr.to_wire_bytes()
    assert_true(wire.length() <= cfg.max_wire_bytes)
    // Independent parser must accept and round-trip identically
    match @gen.parse_expr(wire) {
      Ok(parsed) => assert_eq(parsed, expr)
      Err(err) => fail("independent parser rejected generated wire: \{err}")
    }
  }
}

///|
test "M07B: int-expr-v1 (255+1) divergence, AST shrinking, and invalid limits" {
  // Fixed example (255+1) guarantees divergence between mod-65536 and buggy 8-bit truncation
  let fixed_wire = b"(255+1)"
  let fixed_expr = match @gen.parse_expr(fixed_wire) {
    Ok(e) => e
    Err(m) => fail("parse failed: \{m}")
  }
  assert_eq(@gen.eval_expr_mod65536(fixed_expr), 256)
  assert_eq(@gen.eval_expr_buggy_u8(fixed_expr), 0)

  // Negative normalization: (0-1) mod 65536 == 65535
  let neg_expr = @gen.parse_expr(b"(0-1)").unwrap()
  assert_eq(@gen.eval_expr_mod65536(neg_expr), 65535)

  // Shrink a larger failing expression ((100+(255+1))+50) -> valid smaller failing expression
  let big_expr = @gen.parse_expr(b"((100+(255+1))+50)").unwrap()
  let diverges = fn(e : @gen.Expr) -> Bool {
    @gen.eval_expr_mod65536(e) != @gen.eval_expr_buggy_u8(e)
  }
  assert_true(diverges(big_expr))
  let (shrunk, evals) = @gen.shrink_expr(big_expr, diverges, budget=256)
  assert_true(evals > 0)
  assert_true(diverges(shrunk))
  assert_true(@gen.expr_strictly_smaller(shrunk, big_expr))
  // Shrunk output remains syntactically valid
  assert_eq(@gen.parse_expr(shrunk.to_wire_bytes()), Ok(shrunk))
  // Should shrink all the way down to a 3-node expression like (0-1) or (1+255) or (255+1)
  assert_eq(shrunk.node_count(), 3)

  // Invalid limits recorded cleanly without infinite retry
  let bad_cfg = @gen.ExprGenConfig::new(max_depth=8, max_nodes=0, max_wire_bytes=4096)
  match @gen.generate_expr(b"\x01\x02", config=bad_cfg) {
    Err(InvalidLimits(_)) => ()
    _ => fail("expected InvalidLimits error")
  }
}
