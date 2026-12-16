///|
/// Errors raised by corpus insertion or integrity verification.
#derive(Eq, Debug)
pub(all) suberror CorpusError {
  InvalidConfig(String)
  InputTooLarge(Int, Int)
  CorruptEntry(String, String)
  InvalidEntryId(String)
}

///|
/// A content-addressed raw-byte corpus entry identified by its SHA-256 hex digest.
#derive(Eq, Debug)
pub struct CorpusEntry {
  id : String
  data : Bytes
}

///|
/// Content-addressed byte-level corpus store.
/// Deduplicates inputs by SHA-256 digest, enforces `max_input_len`, and
/// enumerates entries in deterministic lexicographical ID order.
#derive(Debug)
pub struct Corpus {
  max_input_len : Int
  entries : Map[String, Bytes]
}

///|
/// Creates an empty corpus enforcing `max_input_len`.
pub fn Corpus::new(max_input_len~ : Int = 4096) -> Corpus raise CorpusError {
  if max_input_len < 0 {
    raise InvalidConfig("max_input_len must be >= 0")
  }
  { max_input_len, entries: {} }
}

///|
/// Returns the number of unique inputs stored in the corpus.
pub fn Corpus::len(self : Corpus) -> Int {
  self.entries.length()
}

///|
/// Returns `true` if the corpus contains no inputs.
pub fn Corpus::is_empty(self : Corpus) -> Bool {
  self.entries.length() == 0
}

///|
/// Returns the maximum allowed input length in bytes.
pub fn Corpus::max_input_len(self : Corpus) -> Int {
  self.max_input_len
}

///|
/// Inserts raw bytes into the corpus, deduplicating by SHA-256 hex digest.
/// Returns `(entry_id, was_inserted)` where `was_inserted` is `true` for a new entry.
pub fn Corpus::insert(
  self : Corpus,
  data : Bytes,
) -> (String, Bool) raise CorpusError {
  if data.length() > self.max_input_len {
    raise InputTooLarge(data.length(), self.max_input_len)
  }
  let id = @hash.sha256_hex(data)
  match self.entries.get(id) {
    Some(existing) => {
      if existing != data {
        raise CorruptEntry(id, @hash.sha256_hex(existing))
      }
      (id, false)
    }
    None => {
      self.entries.set(id, data)
      (id, true)
    }
  }
}

///|
/// Verifies that `expected_id` is a valid 64-char lowercase hex SHA-256 matching
/// `data`, then inserts it into the corpus. Used when reloading persisted entries.
pub fn Corpus::insert_verified(
  self : Corpus,
  expected_id : String,
  data : Bytes,
) -> Bool raise CorpusError {
  if expected_id.length() != 64 {
    raise InvalidEntryId(expected_id)
  }
  if data.length() > self.max_input_len {
    raise InputTooLarge(data.length(), self.max_input_len)
  }
  let actual_id = @hash.sha256_hex(data)
  if actual_id != expected_id {
    raise CorruptEntry(expected_id, actual_id)
  }
  match self.entries.get(expected_id) {
    Some(_) => false
    None => {
      self.entries.set(expected_id, data)
      true
    }
  }
}

///|
/// Retrieves the raw bytes for `id`, or `None` if not present.
pub fn Corpus::get(self : Corpus, id : String) -> Bytes? {
  self.entries.get(id)
}

///|
/// Returns all entries sorted deterministically by ascending SHA-256 ID.
pub fn Corpus::entries_sorted(self : Corpus) -> Array[CorpusEntry] {
  let ids : Array[String] = []
  self.entries.each(fn(k, _v) { ids.push(k) })
  ids.sort()
  let out : Array[CorpusEntry] = []
  for i = 0; i < ids.length(); i = i + 1 {
    let id = ids[i]
    match self.entries.get(id) {
      Some(data) => out.push({ id, data })
      None => ()
    }
  }
  out
}

///|
/// Tracks observed coverage feature IDs across a fuzzing campaign.
#derive(Debug)
pub struct CoverageTracker {
  seen : Map[Int, Bool]
}

///|
/// Creates an empty coverage feature tracker.
pub fn CoverageTracker::new() -> CoverageTracker {
  { seen: {} }
}

///|
/// Records a list of observed feature IDs and returns `true` if at least one
/// feature was never seen before.
pub fn CoverageTracker::record(
  self : CoverageTracker,
  features : Array[Int],
) -> Bool {
  let mut discovered = false
  for i = 0; i < features.length(); i = i + 1 {
    let f = features[i]
    if !self.seen.contains(f) {
      self.seen.set(f, true)
      discovered = true
    }
  }
  discovered
}

///|
/// Returns the total number of distinct coverage features seen so far.
pub fn CoverageTracker::unique_count(self : CoverageTracker) -> Int {
  self.seen.length()
}

///|
/// Returns all observed coverage feature IDs in ascending order.
pub fn CoverageTracker::features_sorted(self : CoverageTracker) -> Array[Int] {
  let out : Array[Int] = []
  self.seen.each(fn(k, _v) { out.push(k) })
  out.sort()
  out
}

///|
/// Restores a `CoverageTracker` from a saved list of observed feature IDs.
pub fn CoverageTracker::from_features(
  features : Array[Int],
) -> CoverageTracker {
  let tracker = CoverageTracker::new()
  let _ = tracker.record(features)
  tracker
}
