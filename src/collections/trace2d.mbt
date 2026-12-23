///|
const TRACE_MIN_COMPACT_PEAK : Int32 = 64

///|
/// Key-first 2D sparse trace storing historical double-differences Δ₂U[t-1][iter][key].
/// Invariant 1: every stored timeline point (iter, w) has w != 0L.
/// Invariant 2: every outer key maps to a non-empty SortedMap.
struct Trace2D[K] {
  mut by_key : @hashmap.HashMap[
    K,
    @sorted_map.SortedMap[Int32, @algebra.ZWeight],
  ]
  mut total_points : Int32
  mut peak_keys : Int32
}

///|
/// Create an empty Trace2D.
pub fn[K] Trace2D::empty() -> Trace2D[K] {
  { by_key: Default::default(), total_points: 0, peak_keys: 0, }
}

///|
/// Accumulate `d12_w` at `(key, iter)`, physically pruning zero points and empty key timelines.
pub fn[K : Eq + Hash] Trace2D::add_delta(
  self : Trace2D[K],
  key : K,
  iter : Int32,
  d12_w : @algebra.ZWeight,
) -> Unit {
  if d12_w == 0L {
    return
  }
  match self.by_key.get(key) {
    None => {
      let timeline : @sorted_map.SortedMap[Int32, @algebra.ZWeight] = @sorted_map.SortedMap::from_array([
          (iter, d12_w),
        ],
      )
      self.by_key.set(key, timeline)
      self.total_points += 1
      let curr = self.by_key.length()
      if curr > self.peak_keys {
        self.peak_keys = curr
      }
    }
    Some(timeline) => {
      let before = timeline.length()
      timeline.update(iter, fn(existing) {
        match existing {
          None => Some(d12_w)
          Some(old) => {
            let next = old + d12_w
            if next == 0L {
              None
            } else {
              Some(next)
            }
          }
        }
      })
      let after = timeline.length()
      self.total_points += after - before
      if after == 0 {
        self.by_key.remove(key)
      }
    }
  }
}

///|
/// Read the exact historical delta at `(key, iter)`, returning 0L if absent.
pub fn[K : Eq + Hash] Trace2D::weight_at(
  self : Trace2D[K],
  key : K,
  iter : Int32,
) -> @algebra.ZWeight {
  match self.by_key.get(key) {
    None => 0L
    Some(timeline) => timeline.get(iter).unwrap_or(0L)
  }
}

///|
/// Sum all stored historical deltas for `key` at iterations `<= iter`.
pub fn[K : Eq + Hash] Trace2D::prefix_sum_le(
  self : Trace2D[K],
  key : K,
  iter : Int32,
) -> @algebra.ZWeight {
  match self.by_key.get(key) {
    None => 0L
    Some(timeline) => {
      let mut acc = 0L
      for _, w in timeline.range_bounds(Unbounded, Included(iter)) {
        acc += w
      }
      acc
    }
  }
}

///|
/// Return all historical non-zero iteration indices strictly greater than `iter` for `key`.
pub fn[K : Eq + Hash] Trace2D::future_iters_after(
  self : Trace2D[K],
  key : K,
  iter : Int32,
) -> Array[Int32] {
  let res : Array[Int32] = []
  match self.by_key.get(key) {
    None => ()
    Some(timeline) =>
      for j, _ in timeline.range_bounds(Excluded(iter), Unbounded) {
        res.push(j)
      }
  }
  res
}

///|
/// Apply 4x hysteresis compaction on the outer key map.
pub fn[K : Eq + Hash] Trace2D::maybe_compact(self : Trace2D[K]) -> Bool {
  let curr = self.by_key.length()
  if self.peak_keys >= TRACE_MIN_COMPACT_PEAK && curr * 4 <= self.peak_keys {
    let next_cap = if curr < 8 { 8 } else { curr * 2 }
    let fresh = @hashmap.HashMap::from_array([], capacity=next_cap)
    self.by_key.each(fn(k, tl) { fresh.set(k, tl) })
    self.by_key = fresh
    self.peak_keys = curr
    true
  } else {
    false
  }
}

///|
/// Total number of stored non-zero `(key, iter)` points.
pub fn[K] Trace2D::total_points(self : Trace2D[K]) -> Int32 {
  self.total_points
}

///|
/// Number of active keys with at least one non-zero timeline point.
pub fn[K] Trace2D::key_count(self : Trace2D[K]) -> Int32 {
  self.by_key.length()
}

///|
/// Return true if no timeline points remain.
pub fn[K] Trace2D::is_empty(self : Trace2D[K]) -> Bool {
  self.by_key.is_empty()
}

///|
/// Verify the double-level sparse invariant and cached `total_points`.
pub fn[K] Trace2D::check_sparse_invariant(self : Trace2D[K]) -> Bool {
  let mut ok = true
  let mut count = 0
  self.by_key.each(fn(_, tl) {
    if tl.is_empty() {
      ok = false
    }
    tl.each(fn(_, w) {
      if w == 0L {
        ok = false
      }
      count += 1
    })
  })
  ok && count == self.total_points
}

///|
/// Key-first 2D indexed sparse trace mapping join key K -> iter -> ZSet[V].
/// Enforces a 3-level sparse invariant: non-zero weights -> non-empty ZSets -> non-empty timelines.
struct IndexedTrace2D[K, V] {
  mut by_key : @hashmap.HashMap[
    K,
    @sorted_map.SortedMap[Int32, @algebra.ZSet[V]],
  ]
  mut total_entries : Int32
  mut peak_keys : Int32
}

///|
/// Create an empty IndexedTrace2D.
pub fn[K, V] IndexedTrace2D::empty() -> IndexedTrace2D[K, V] {
  { by_key: Default::default(), total_entries: 0, peak_keys: 0, }
}

///|
/// Accumulate weight `w` for `(key, iter, val)`, enforcing all three sparsity levels.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedTrace2D::add_delta(
  self : IndexedTrace2D[K, V],
  key : K,
  iter : Int32,
  val : V,
  w : @algebra.ZWeight,
) -> Unit {
  if w == 0L {
    return
  }
  match self.by_key.get(key) {
    None => {
      let bucket : @algebra.ZSet[V] = @algebra.ZSet::with_capacity(2)
      bucket.add_weight(val, w)
      let timeline : @sorted_map.SortedMap[Int32, @algebra.ZSet[V]] = @sorted_map.SortedMap::from_array([
          (iter, bucket),
        ],
      )
      self.by_key.set(key, timeline)
      self.total_entries += 1
      let curr = self.by_key.length()
      if curr > self.peak_keys {
        self.peak_keys = curr
      }
    }
    Some(timeline) =>
      match timeline.get(iter) {
        None => {
          let bucket : @algebra.ZSet[V] = @algebra.ZSet::with_capacity(2)
          bucket.add_weight(val, w)
          timeline.set(iter, bucket)
          self.total_entries += 1
        }
        Some(bucket) => {
          let before = bucket.length()
          bucket.add_weight(val, w)
          let after = bucket.length()
          self.total_entries += after - before
          if after == 0 {
            timeline.remove(iter)
            if timeline.is_empty() {
              self.by_key.remove(key)
            }
          }
        }
      }
  }
}

///|
/// Iterate over all `(iter, bucket)` entries recorded for `key` in ascending iteration order.
pub fn[K : Eq + Hash, V] IndexedTrace2D::each_iter_for_key(
  self : IndexedTrace2D[K, V],
  key : K,
  f : (Int32, @algebra.ZSet[V]) -> Unit raise?,
) -> Unit raise? {
  if self.by_key.get(key) is Some(timeline) {
    timeline.each(f)
  }
}

///|
/// Return all historical non-zero iteration indices strictly greater than `iter` for `key`.
pub fn[K : Eq + Hash, V] IndexedTrace2D::future_iters_after(
  self : IndexedTrace2D[K, V],
  key : K,
  iter : Int32,
) -> Array[Int32] {
  let res : Array[Int32] = []
  if self.by_key.get(key) is Some(timeline) {
    for j, _ in timeline.range_bounds(Excluded(iter), Unbounded) {
      res.push(j)
    }
  }
  res
}

///|
/// Return the bucket for `(key, iter)` if present and non-empty.
pub fn[K : Eq + Hash, V] IndexedTrace2D::get_bucket_at(
  self : IndexedTrace2D[K, V],
  key : K,
  iter : Int32,
) -> @algebra.ZSet[V]? {
  match self.by_key.get(key) {
    None => None
    Some(timeline) => timeline.get(iter)
  }
}

///|
/// Compute the cumulative bucket ZSet[V] for `key` across all iterations `<= iter`.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedTrace2D::prefix_sum_le(
  self : IndexedTrace2D[K, V],
  key : K,
  iter : Int32,
) -> @algebra.ZSet[V] {
  let acc : @algebra.ZSet[V] = @algebra.ZSet::empty()
  if self.by_key.get(key) is Some(timeline) {
    for _, b in timeline.range_bounds(Unbounded, Included(iter)) {
      acc.add_in_place(b)
    }
  }
  acc
}

///|
/// Apply 4x hysteresis compaction to the outer map and surviving inner buckets.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedTrace2D::maybe_compact(
  self : IndexedTrace2D[K, V],
) -> Bool {
  self.by_key.each(fn(_, tl) { tl.each(fn(_, b) { ignore(b.maybe_compact()) }) })
  let curr = self.by_key.length()
  if self.peak_keys >= TRACE_MIN_COMPACT_PEAK && curr * 4 <= self.peak_keys {
    let next_cap = if curr < 8 { 8 } else { curr * 2 }
    let fresh = @hashmap.HashMap::from_array([], capacity=next_cap)
    self.by_key.each(fn(k, tl) { fresh.set(k, tl) })
    self.by_key = fresh
    self.peak_keys = curr
    true
  } else {
    false
  }
}

///|
/// Total number of non-zero `(key, iter, val)` entries.
pub fn[K, V] IndexedTrace2D::total_entries(
  self : IndexedTrace2D[K, V],
) -> Int32 {
  self.total_entries
}

///|
/// Number of active outer keys.
pub fn[K, V] IndexedTrace2D::key_count(self : IndexedTrace2D[K, V]) -> Int32 {
  self.by_key.length()
}

///|
/// Return true if completely empty.
pub fn[K, V] IndexedTrace2D::is_empty(self : IndexedTrace2D[K, V]) -> Bool {
  self.by_key.is_empty()
}

///|
/// Verify 3-level sparsity and cached `total_entries`.
pub fn[K, V] IndexedTrace2D::check_sparse_invariant(
  self : IndexedTrace2D[K, V],
) -> Bool {
  let mut ok = true
  let mut count = 0
  self.by_key.each(fn(_, tl) {
    if tl.is_empty() {
      ok = false
    }
    tl.each(fn(_, b) {
      if b.is_empty() || !b.check_sparse_invariant() {
        ok = false
      }
      count += b.length()
    })
  })
  ok && count == self.total_entries
}

///|
/// Event-driven wakeup priority queue mapping iteration index `iter` -> deduplicated dirty keys.
struct WakeupMap[K] {
  map : @sorted_map.SortedMap[Int32, @hashset.HashSet[K]]
}

///|
/// Create an empty WakeupMap.
pub fn[K] WakeupMap::empty() -> WakeupMap[K] {
  { map: Default::default(), }
}

///|
/// Schedule `key` to be woken up at iteration `iter`.
pub fn[K : Eq + Hash] WakeupMap::schedule(
  self : WakeupMap[K],
  iter : Int32,
  key : K,
) -> Unit {
  match self.map.get(iter) {
    Some(s) => s.insert(key)
    None => {
      let s : @hashset.HashSet[K] = @hashset.HashSet::from_array([key])
      self.map.set(iter, s)
    }
  }
}

///|
/// Pop and return the key set scheduled exactly at `iter`, if any.
pub fn[K] WakeupMap::pop_at(
  self : WakeupMap[K],
  iter : Int32,
) -> @hashset.HashSet[K]? {
  match self.map.first() {
    Some((first_iter, _)) if first_iter == iter =>
      match self.map.pop_first() {
        Some((_, s)) => Some(s)
        None => None
      }
    _ => None
  }
}

///|
/// Return the smallest pending iteration index, if any.
pub fn[K] WakeupMap::next_pending_iter(self : WakeupMap[K]) -> Int32? {
  match self.map.first() {
    Some((j, _)) => Some(j)
    None => None
  }
}

///|
/// Return true if no wakeups are pending.
pub fn[K] WakeupMap::is_empty(self : WakeupMap[K]) -> Bool {
  self.map.is_empty()
}

///|
/// Remove all pending wakeups.
pub fn[K] WakeupMap::clear(self : WakeupMap[K]) -> Unit {
  self.map.clear()
}
