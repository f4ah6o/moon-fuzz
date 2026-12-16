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
priv enum ShrinkStage {
  TryEmpty
  ChunkDelete(Int, Int, Bool) // chunk, pos, made_progress
  ByteZero(Int) // idx
  ByteBisect(Int, Int, Int) // idx, lo, hi
  Finished
}

///|
priv struct StepShrinker {
  mut best : Bytes
  mut steps : Int
  max_steps : Int
  mut stage : ShrinkStage
  mut last_candidate : Bytes?
}

///|
fn StepShrinker::new(input : Bytes, max_steps : Int) -> StepShrinker {
  let initial_stage = if max_steps <= 0 || input.length() == 0 {
    Finished
  } else {
    TryEmpty
  }
  {
    best: input,
    steps: 0,
    max_steps,
    stage: initial_stage,
    last_candidate: None,
  }
}

///|
fn StepShrinker::advance_to_byte_phase(self : StepShrinker, start_idx : Int) -> Unit {
  let mut idx = start_idx
  while idx < self.best.length() && self.best[idx].to_int() == 0 {
    idx = idx + 1
  }
  if idx < self.best.length() {
    self.stage = ByteZero(idx)
  } else {
    self.stage = Finished
  }
}

///|
fn StepShrinker::next_candidate(self : StepShrinker) -> Bytes? {
  if self.steps >= self.max_steps {
    self.stage = Finished
    return None
  }
  while true {
    match self.stage {
      Finished => return None
      TryEmpty => {
        self.last_candidate = Some(b"")
        return Some(b"")
      }
      ChunkDelete(chunk, pos, made_progress) =>
        if chunk < 1 || self.best.length() == 0 {
          self.advance_to_byte_phase(0)
        } else if pos >= self.best.length() {
          if !made_progress {
            let next_chunk = chunk / 2
            if next_chunk < 1 {
              self.advance_to_byte_phase(0)
            } else {
              self.stage = ChunkDelete(next_chunk, 0, false)
            }
          } else {
            let next_chunk = if chunk > self.best.length() / 2 {
              self.best.length() / 2
            } else {
              chunk
            }
            if next_chunk < 1 {
              self.advance_to_byte_phase(0)
            } else {
              self.stage = ChunkDelete(next_chunk, 0, false)
            }
          }
        } else {
          let end = if pos + chunk < self.best.length() {
            pos + chunk
          } else {
            self.best.length()
          }
          let cand = remove_range(self.best, pos, end)
          self.last_candidate = Some(cand)
          return Some(cand)
        }
      ByteZero(idx) =>
        if idx >= self.best.length() {
          self.stage = Finished
        } else if self.best[idx].to_int() == 0 {
          self.advance_to_byte_phase(idx + 1)
        } else {
          let cand = set_byte(self.best, idx, b'\x00')
          self.last_candidate = Some(cand)
          return Some(cand)
        }
      ByteBisect(idx, lo, hi) =>
        if lo + 1 >= hi {
          self.advance_to_byte_phase(idx + 1)
        } else {
          let mid = (lo + hi) / 2
          let cand = set_byte(self.best, idx, mid.to_byte())
          self.last_candidate = Some(cand)
          return Some(cand)
        }
    }
  }
  None
}

///|
fn StepShrinker::report(self : StepShrinker, accepted : Bool) -> Unit {
  let cand = match self.last_candidate {
    Some(c) => c
    None => return
  }
  self.last_candidate = None
  self.steps = self.steps + 1
  match self.stage {
    TryEmpty =>
      if accepted {
        self.best = b""
        self.stage = Finished
      } else {
        let initial_chunk = self.best.length() / 2
        if initial_chunk >= 1 {
          self.stage = ChunkDelete(initial_chunk, 0, false)
        } else {
          self.advance_to_byte_phase(0)
        }
      }
    ChunkDelete(chunk, pos, made_progress) =>
      if accepted {
        self.best = cand
        self.stage = ChunkDelete(chunk, pos, true)
      } else {
        self.stage = ChunkDelete(chunk, pos + chunk, made_progress)
      }
    ByteZero(idx) =>
      if accepted {
        self.best = cand
        self.advance_to_byte_phase(idx + 1)
      } else {
        let cur = self.best[idx].to_int()
        if cur > 1 {
          self.stage = ByteBisect(idx, 0, cur)
        } else {
          self.advance_to_byte_phase(idx + 1)
        }
      }
    ByteBisect(idx, lo, hi) => {
      let mid = (lo + hi) / 2
      if accepted {
        self.best = cand
        self.stage = ByteBisect(idx, lo, mid)
      } else {
        self.stage = ByteBisect(idx, mid, hi)
      }
    }
    Finished => ()
  }
}
