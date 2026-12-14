///|
/// Result of shrinking a failing byte input.
/// Preserves `original` unchanged alongside the `minimized` witness.
#derive(Eq, Debug)
pub struct ShrinkResult {
  original : Bytes
  minimized : Bytes
  steps : Int
  improved : Bool
}

///|
fn remove_range(input : Bytes, start : Int, end : Int) -> Bytes {
  let len = input.length()
  let removed = end - start
  let out = FixedArray::make(len - removed, b'\x00')
  for i = 0; i < start; i = i + 1 {
    out[i] = input[i]
  }
  for i = end; i < len; i = i + 1 {
    out[i - removed] = input[i]
  }
  Bytes::from_array(out)
}

///|
fn set_byte(input : Bytes, idx : Int, value : Byte) -> Bytes {
  let len = input.length()
  let out = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    out[i] = input[i]
  }
  out[idx] = value
  Bytes::from_array(out)
}

///|
/// Deterministically shrinks `input` while keeping `reproduces(candidate) == true`.
/// Always terminates within `max_steps` predicate evaluations and preserves `input`.
pub fn shrink(
  input : Bytes,
  reproduces : (Bytes) -> Bool,
  max_steps~ : Int = 512,
) -> ShrinkResult {
  let mut best = input
  let mut steps = 0
  let mut improved = false
  if max_steps <= 0 || best.length() == 0 {
    return { original: input, minimized: best, steps, improved }
  }
  // Quick check: does empty input already reproduce?
  if steps < max_steps {
    steps = steps + 1
    if reproduces(b"") {
      return { original: input, minimized: b"", steps, improved: true }
    }
  }
  // Phase 1: Delta-debugging chunk deletion (halving chunk sizes down to 1)
  let mut chunk = best.length() / 2
  while chunk >= 1 && steps < max_steps {
    let mut i = 0
    let mut made_progress = false
    while i < best.length() && steps < max_steps {
      let end = if i + chunk < best.length() { i + chunk } else { best.length() }
      let candidate = remove_range(best, i, end)
      steps = steps + 1
      if reproduces(candidate) {
        best = candidate
        improved = true
        made_progress = true
      } else {
        i = i + chunk
      }
    }
    if !made_progress {
      chunk = chunk / 2
    } else if chunk > best.length() / 2 {
      chunk = best.length() / 2
    }
  }
  // Phase 2: Byte value simplification toward 0x00
  let mut idx = 0
  while idx < best.length() && steps < max_steps {
    let cur = best[idx].to_int()
    if cur == 0 {
      idx = idx + 1
      continue
    }
    // Try 0x00 first
    steps = steps + 1
    let zeroed = set_byte(best, idx, b'\x00')
    if reproduces(zeroed) {
      best = zeroed
      improved = true
      idx = idx + 1
      continue
    }
    // Binary reduction toward 0
    let mut lo = 0
    let mut hi = cur
    while lo + 1 < hi && steps < max_steps {
      let mid = (lo + hi) / 2
      steps = steps + 1
      let cand = set_byte(best, idx, mid.to_byte())
      if reproduces(cand) {
        best = cand
        hi = mid
        improved = true
      } else {
        lo = mid
      }
    }
    idx = idx + 1
  }
  { original: input, minimized: best, steps, improved }
}
