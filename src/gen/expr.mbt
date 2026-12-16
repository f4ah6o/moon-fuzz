///|
/// Binary operator for the `int-expr-v1` integer expression grammar.
/// Grammar:
///   Expr = Int | "(" Expr Op Expr ")"
///   Op   = "+" | "-" | "*"
///   Int  = 0..255
#derive(Eq, Debug)
pub(all) enum ExprOp {
  Add
  Sub
  Mul
}

///|
/// Returns the single-character symbol for `ExprOp`.
pub fn ExprOp::to_char(self : ExprOp) -> Char {
  match self {
    Add => '+'
    Sub => '-'
    Mul => '*'
  }
}

///|
/// Typed AST for `int-expr-v1`.
#derive(Eq, Debug)
pub(all) enum Expr {
  IntLit(Int)
  Bin(Expr, ExprOp, Expr)
}

///|
/// Configuration limits for `int-expr-v1` generation.
/// Defaults: `max_depth = 8`, `max_nodes = 127`, `max_wire_bytes = 4096`.
#derive(Eq, Debug)
pub struct ExprGenConfig {
  max_depth : Int
  max_nodes : Int
  max_wire_bytes : Int
}

///|
/// Creates an `ExprGenConfig` with M07B defaults.
pub fn ExprGenConfig::new(
  max_depth~ : Int = 8,
  max_nodes~ : Int = 127,
  max_wire_bytes~ : Int = 4096,
) -> ExprGenConfig {
  { max_depth, max_nodes, max_wire_bytes }
}

///|
/// Canonical grammar digest for `int-expr-v1` including limits.
pub fn ExprGenConfig::grammar_digest(self : ExprGenConfig) -> String {
  let desc = "{\"codec\":\"ascii-expr-v1\",\"grammar\":\"Expr=Int|(Expr Op Expr);Op=+|-|*;Int=0..255\",\"id\":\"int-expr-v1\",\"max_depth\":\{self.max_depth},\"max_nodes\":\{self.max_nodes},\"max_wire_bytes\":\{self.max_wire_bytes},\"version\":1}"
  @hash.sha256_hex(ascii_bytes(desc))
}

///|
/// Counts total AST nodes in `self`.
pub fn Expr::node_count(self : Expr) -> Int {
  match self {
    IntLit(_) => 1
    Bin(l, _, r) => 1 + l.node_count() + r.node_count()
  }
}

///|
/// Computes AST nesting depth (leaf `IntLit` has depth 0).
pub fn Expr::depth(self : Expr) -> Int {
  match self {
    IntLit(_) => 0
    Bin(l, _, r) => {
      let ld = l.depth()
      let rd = r.depth()
      1 + (if ld >= rd { ld } else { rd })
    }
  }
}

///|
fn write_expr(buf : StringBuilder, e : Expr) -> Unit {
  match e {
    IntLit(n) => buf.write_string(n.to_string())
    Bin(l, op, r) => {
      buf.write_char('(')
      write_expr(buf, l)
      buf.write_char(op.to_char())
      write_expr(buf, r)
      buf.write_char(')')
    }
  }
}

///|
/// Serializes `Expr` to its canonical ASCII string representation.
pub fn Expr::to_wire_string(self : Expr) -> String {
  let buf = StringBuilder()
  write_expr(buf, self)
  buf.to_string()
}

///|
/// Serializes `Expr` to canonical UTF-8/ASCII wire `Bytes`.
pub fn Expr::to_wire_bytes(self : Expr) -> Bytes {
  ascii_bytes(self.to_wire_string())
}

///|
/// Evaluates `Expr` modulo 65536 at every operation, normalizing negative
/// values into `0..65535`.
pub fn eval_expr_mod65536(e : Expr) -> Int {
  match e {
    IntLit(n) => ((n % 65536) + 65536) % 65536
    Bin(l, op, r) => {
      let lv = eval_expr_mod65536(l)
      let rv = eval_expr_mod65536(r)
      let raw = match op {
        Add => lv + rv
        Sub => lv - rv
        Mul => lv * rv
      }
      ((raw % 65536) + 65536) % 65536
    }
  }
}

///|
/// Buggy 8-bit truncating evaluator used for differential testing examples.
/// Guaranteed to diverge from `eval_expr_mod65536` on `(255+1)` (256 vs 0).
pub fn eval_expr_buggy_u8(e : Expr) -> Int {
  match e {
    IntLit(n) => n & 0xff
    Bin(l, op, r) => {
      let lv = eval_expr_buggy_u8(l)
      let rv = eval_expr_buggy_u8(r)
      let raw = match op {
        Add => lv + rv
        Sub => lv - rv
        Mul => lv * rv
      }
      raw & 0xff
    }
  }
}

///|
fn gen_leaf_bounded(u : Unstructured, wire_rem : Int) -> Expr {
  let max_val = if wire_rem <= 1 {
    9
  } else if wire_rem == 2 {
    99
  } else {
    255
  }
  IntLit(u.int_in_range(0, max_val))
}

///|
/// Budget-aware recursive AST generator.
/// Reserves minimum budget for both children before expanding a binary node;
/// falls back to a terminal `IntLit` when budget is insufficient.
fn gen_expr_rec(
  u : Unstructured,
  depth_rem : Int,
  nodes_rem : Int,
  wire_rem : Int,
) -> (Expr, Int, Int) {
  // Minimum binary node "(0+0)" requires depth>=1, nodes>=3, wire>=5
  if depth_rem <= 0 || nodes_rem < 3 || wire_rem < 5 || u.is_empty() {
    let leaf = gen_leaf_bounded(u, wire_rem)
    return (leaf, 1, leaf.to_wire_bytes().length())
  }
  let expand = (u.next_byte().to_int() & 3) != 0 // 75% chance to expand when budget permits
  if !expand {
    let leaf = gen_leaf_bounded(u, wire_rem)
    return (leaf, 1, leaf.to_wire_bytes().length())
  }
  let op : ExprOp = match u.choose_index(3) {
    0 => Add
    1 => Sub
    _ => Mul
  }
  // Reserve 1 node for self and at least 1 node for right child
  let avail_child_nodes = nodes_rem - 1
  let max_left_nodes = avail_child_nodes - 1
  let left_node_budget = if max_left_nodes <= 1 {
    1
  } else {
    1 + u.choose_index(max_left_nodes)
  }
  // Reserve 3 wire bytes for '(', op, ')' and at least 1 wire byte for right child
  let left_wire_budget = wire_rem - 4
  let (left, l_nodes, l_wire) = gen_expr_rec(
    u,
    depth_rem - 1,
    left_node_budget,
    left_wire_budget,
  )
  let right_node_budget = avail_child_nodes - l_nodes
  let right_wire_budget = wire_rem - 3 - l_wire
  let (right, r_nodes, r_wire) = gen_expr_rec(
    u,
    depth_rem - 1,
    right_node_budget,
    right_wire_budget,
  )
  (Bin(left, op, right), 1 + l_nodes + r_nodes, 3 + l_wire + r_wire)
}

///|
/// Deterministically generates an `Expr` AST from `choices` within `config` limits.
pub fn generate_expr(
  choices : Bytes,
  config~ : ExprGenConfig = ExprGenConfig::new(),
) -> Result[Expr, GenFailureReason] {
  if config.max_depth < 0 {
    return Err(InvalidLimits("max_depth must be >= 0"))
  }
  if config.max_nodes < 1 {
    return Err(InvalidLimits("max_nodes must be >= 1"))
  }
  if config.max_wire_bytes < 1 {
    return Err(InvalidLimits("max_wire_bytes must be >= 1"))
  }
  let u = Unstructured::new(choices)
  let (expr, nodes, wire_len) = gen_expr_rec(
    u,
    config.max_depth,
    config.max_nodes,
    config.max_wire_bytes,
  )
  if nodes > config.max_nodes ||
    expr.depth() > config.max_depth ||
    wire_len > config.max_wire_bytes {
    return Err(BudgetExhausted("generated expression exceeded configured bounds"))
  }
  Ok(expr)
}

///|
/// Deterministically generates `int-expr-v1` wire output from `choices`.
pub fn generate_expr_wire(
  choices : Bytes,
  config~ : ExprGenConfig = ExprGenConfig::new(),
) -> Result[StructuredOutput, GenFailureReason] {
  match generate_expr(choices, config=config) {
    Err(reason) => Err(reason)
    Ok(expr) => {
      let wire = expr.to_wire_bytes()
      Ok({
        choices_sha256: @hash.sha256_hex(choices),
        wire,
        wire_sha256: @hash.sha256_hex(wire),
        generator_id: "int-expr-v1",
        generator_version: 1,
        codec: "ascii-expr-v1",
        grammar_digest: config.grammar_digest(),
      })
    }
  }
}

///|
priv struct ExprParser {
  data : Bytes
  len : Int
  mut pos : Int
}

///|
fn ExprParser::parse_expr_node(self : ExprParser) -> Result[Expr, String] {
  if self.pos >= self.len {
    return Err("unexpected end of input")
  }
  let b = self.data[self.pos].to_int()
  if b == 0x28 {
    // '(' Expr Op Expr ')'
    self.pos = self.pos + 1
    let left = match self.parse_expr_node() {
      Ok(e) => e
      Err(m) => return Err(m)
    }
    if self.pos >= self.len {
      return Err("expected operator")
    }
    let op_b = self.data[self.pos].to_int()
    let op : ExprOp = match op_b {
      0x2b => Add
      0x2d => Sub
      0x2a => Mul
      _ => return Err("invalid operator byte \{op_b}")
    }
    self.pos = self.pos + 1
    let right = match self.parse_expr_node() {
      Ok(e) => e
      Err(m) => return Err(m)
    }
    if self.pos >= self.len || self.data[self.pos].to_int() != 0x29 {
      return Err("expected ')'")
    }
    self.pos = self.pos + 1
    return Ok(Bin(left, op, right))
  }
  if b >= 0x30 && b <= 0x39 {
    let start = self.pos
    if b == 0x30 {
      self.pos = self.pos + 1
      if self.pos < self.len {
        let next_b = self.data[self.pos].to_int()
        if next_b >= 0x30 && next_b <= 0x39 {
          return Err("leading zero in integer literal")
        }
      }
      return Ok(IntLit(0))
    }
    let mut val = 0
    while self.pos < self.len {
      let c = self.data[self.pos].to_int()
      if c >= 0x30 && c <= 0x39 {
        val = val * 10 + (c - 0x30)
        if val > 255 {
          return Err("integer literal exceeds 255")
        }
        self.pos = self.pos + 1
      } else {
        break
      }
    }
    if self.pos == start {
      return Err("empty integer literal")
    }
    return Ok(IntLit(val))
  }
  Err("unexpected byte \{b} at position \{self.pos}")
}

///|
/// Independent strict recursive-descent parser for `int-expr-v1` wire bytes.
pub fn parse_expr(wire : Bytes) -> Result[Expr, String] {
  let p : ExprParser = { data: wire, len: wire.length(), pos: 0 }
  let expr = match p.parse_expr_node() {
    Ok(e) => e
    Err(m) => return Err(m)
  }
  if p.pos != p.len {
    return Err("trailing bytes at position \{p.pos}")
  }
  Ok(expr)
}

///|
/// Compares two byte slices lexicographically.
fn compare_bytes_lex(a : Bytes, b : Bytes) -> Int {
  let min_len = if a.length() < b.length() { a.length() } else { b.length() }
  for i = 0; i < min_len; i = i + 1 {
    let ai = a[i].to_int()
    let bi = b[i].to_int()
    if ai < bi {
      return -1
    }
    if ai > bi {
      return 1
    }
  }
  if a.length() < b.length() {
    -1
  } else if a.length() > b.length() {
    1
  } else {
    0
  }
}

///|
/// Returns `true` iff `cand` is strictly smaller than `orig` under the
/// lexicographic tuple `(node_count, wire_len, wire_lex)`.
pub fn expr_strictly_smaller(cand : Expr, orig : Expr) -> Bool {
  let cn = cand.node_count()
  let on = orig.node_count()
  if cn != on {
    return cn < on
  }
  let cw = cand.to_wire_bytes()
  let ow = orig.to_wire_bytes()
  if cw.length() != ow.length() {
    return cw.length() < ow.length()
  }
  compare_bytes_lex(cw, ow) < 0
}

///|
fn collect_subtrees(e : Expr, out : Array[Expr]) -> Unit {
  out.push(e)
  match e {
    IntLit(_) => ()
    Bin(l, _, r) => {
      collect_subtrees(l, out)
      collect_subtrees(r, out)
    }
  }
}

///|
fn replace_node_at(e : Expr, target_idx : Int, replacement : Expr) -> (Expr, Int) {
  if target_idx == 0 {
    return (replacement, 0)
  }
  match e {
    IntLit(_) => (e, target_idx - 1)
    Bin(l, op, r) => {
      let (new_l, rem1) = replace_node_at(l, target_idx - 1, replacement)
      if rem1 == 0 {
        return (Bin(new_l, op, r), 0)
      }
      let (new_r, rem2) = replace_node_at(r, rem1, replacement)
      (Bin(l, op, new_r), rem2)
    }
  }
}

///|
/// Mutates an `Expr` using:
/// 1. Type-preserving subtree replacement
/// 2. Integer boundary values (0, 1, 127, 128, 254, 255)
/// 3. Operator change (+, -, *)
pub fn mutate_expr(
  expr : Expr,
  rng : @rng.Rng,
  config~ : ExprGenConfig = ExprGenConfig::new(),
) -> Expr {
  let nodes = expr.node_count()
  let target_idx = rng.next_int_bound(nodes)
  let subtrees : Array[Expr] = []
  collect_subtrees(expr, subtrees)
  let chosen = subtrees[target_idx]
  let kind = rng.next_int_bound(3)
  let boundaries = [0, 1, 127, 128, 254, 255]
  let replacement = match (kind, chosen) {
    (1, IntLit(_)) => IntLit(boundaries[rng.next_int_bound(boundaries.length())])
    (2, Bin(l, op, r)) => {
      let new_op : ExprOp = match (op, rng.next_int_bound(2)) {
        (Add, 0) => Sub
        (Add, _) => Mul
        (Sub, 0) => Add
        (Sub, _) => Mul
        (Mul, 0) => Add
        (Mul, _) => Sub
      }
      Bin(l, new_op, r)
    }
    _ => {
      // Subtree replacement with small fresh random subtree
      let buf = FixedArray::make(8, b'\x00')
      for i = 0; i < 8; i = i + 1 {
        buf[i] = (rng.next_u64().to_int() & 0xff).to_byte()
      }
      let small_cfg = ExprGenConfig::new(max_depth=2, max_nodes=7, max_wire_bytes=64)
      match generate_expr(Bytes::from_array(buf), config=small_cfg) {
        Ok(sub) => sub
        Err(_) => IntLit(boundaries[rng.next_int_bound(boundaries.length())])
      }
    }
  }
  let (mutated, _) = replace_node_at(expr, target_idx, replacement)
  if mutated.depth() <= config.max_depth &&
    mutated.node_count() <= config.max_nodes &&
    mutated.to_wire_bytes().length() <= config.max_wire_bytes {
    mutated
  } else {
    expr
  }
}

///|
fn collect_shrink_raw(e : Expr, out : Array[Expr]) -> Unit {
  match e {
    IntLit(n) => {
      if n > 0 {
        out.push(IntLit(0))
      }
      if n > 1 {
        out.push(IntLit(1))
        out.push(IntLit(n / 2))
        out.push(IntLit(n - 1))
      }
    }
    Bin(l, op, r) => {
      // 1. Replace with direct child
      out.push(l)
      out.push(r)
      // 2. Simplify leaves / recurse into children
      let l_cands : Array[Expr] = []
      collect_shrink_raw(l, l_cands)
      for i = 0; i < l_cands.length(); i = i + 1 {
        out.push(Bin(l_cands[i], op, r))
      }
      let r_cands : Array[Expr] = []
      collect_shrink_raw(r, r_cands)
      for i = 0; i < r_cands.length(); i = i + 1 {
        out.push(Bin(l, op, r_cands[i]))
      }
      // 3. Replace with smaller same-typed subtree (terminal IntLit(0), IntLit(1))
      out.push(IntLit(0))
      out.push(IntLit(1))
    }
  }
}

///|
/// Generates ordered AST shrink candidates for `expr`:
/// 1. Replace with child
/// 2. Simplify leaf integer
/// 3. Replace with smaller same-typed subtree
/// Keeps only candidates strictly smaller in `(node_count, wire_len, wire_lex)`,
/// deduplicated by wire SHA-256.
pub fn shrink_expr_candidates(expr : Expr) -> Array[Expr] {
  let raw : Array[Expr] = []
  collect_shrink_raw(expr, raw)
  let out : Array[Expr] = []
  let seen : Map[String, Bool] = Map([])
  for i = 0; i < raw.length(); i = i + 1 {
    let cand = raw[i]
    if expr_strictly_smaller(cand, expr) {
      let sha = @hash.sha256_hex(cand.to_wire_bytes())
      if seen.get(sha) is None {
        seen.set(sha, true)
        out.push(cand)
      }
    }
  }
  out
}

///|
/// Greedily shrinks `expr` while `predicate` returns `true`, up to `budget` evaluations.
pub fn shrink_expr(
  expr : Expr,
  predicate : (Expr) -> Bool,
  budget~ : Int = 256,
) -> (Expr, Int) {
  let mut best = expr
  let mut evals = 0
  while evals < budget {
    let cands = shrink_expr_candidates(best)
    let mut improved = false
    for i = 0; i < cands.length(); i = i + 1 {
      if evals >= budget {
        break
      }
      evals = evals + 1
      if predicate(cands[i]) {
        best = cands[i]
        improved = true
        break
      }
    }
    if !improved {
      break
    }
  }
  (best, evals)
}
