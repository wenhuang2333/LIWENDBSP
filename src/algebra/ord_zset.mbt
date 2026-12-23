///|
/// Ordered sparse Z-Set backed by `@sorted_map.SortedMap`.
/// Suits range scans, ordered snapshots, and watermark / rolling-window expiration.
struct OrdZSet[K] {
  entries : @sorted_map.SortedMap[K, ZWeight]
}

///|
/// Create an empty OrdZSet.
pub fn[K] OrdZSet::empty() -> OrdZSet[K] {
  { entries: Default::default(), }
}

///|
/// Build an OrdZSet from key-weight pairs.
pub fn[K : Compare] OrdZSet::from_array(
  items : ArrayView[(K, ZWeight)],
) -> OrdZSet[K] {
  let z = OrdZSet::empty()
  for item in items {
    z.add_weight(item.0, item.1)
  }
  z
}

///|
/// Accumulate `w` for `key`, removing the key when its weight becomes 0L.
pub fn[K : Compare] OrdZSet::add_weight(
  self : OrdZSet[K],
  key : K,
  w : ZWeight,
) -> Unit {
  if w == 0L {
    return
  }
  self.entries.update(key, fn(existing) {
    match existing {
      None => Some(w)
      Some(old) => {
        let next = old + w
        if next == 0L {
          None
        } else {
          Some(next)
        }
      }
    }
  })
}

///|
/// Add another OrdZSet in place.
pub fn[K : Compare] OrdZSet::add_in_place(
  self : OrdZSet[K],
  other : OrdZSet[K],
) -> Unit {
  other.entries.each(fn(k, w) { self.add_weight(k, w) })
}

///|
/// Return the weight of `key`, or 0L if absent.
pub fn[K : Compare] OrdZSet::weight(self : OrdZSet[K], key : K) -> ZWeight {
  self.entries.get(key).unwrap_or(0L)
}

///|
/// Return the smallest key-weight entry if non-empty.
pub fn[K] OrdZSet::first(self : OrdZSet[K]) -> (K, ZWeight)? {
  self.entries.first()
}

///|
/// Return the largest key-weight entry if non-empty.
pub fn[K] OrdZSet::last(self : OrdZSet[K]) -> (K, ZWeight)? {
  self.entries.last()
}

///|
/// Remove and return the smallest key-weight entry if non-empty.
pub fn[K] OrdZSet::pop_first(self : OrdZSet[K]) -> (K, ZWeight)? {
  self.entries.pop_first()
}

///|
/// Iterate entries within the given key bounds in ascending order.
pub fn[K : Compare] OrdZSet::range_bounds(
  self : OrdZSet[K],
  low : @cmp.Bound[K],
  high : @cmp.Bound[K],
) -> Iter2[K, ZWeight] {
  self.entries.range_bounds(low, high)
}

///|
/// Number of distinct non-zero keys.
pub fn[K] OrdZSet::length(self : OrdZSet[K]) -> Int32 {
  self.entries.length()
}

///|
/// Return true if empty.
pub fn[K] OrdZSet::is_empty(self : OrdZSet[K]) -> Bool {
  self.entries.is_empty()
}

///|
/// Iterate over all entries in ascending key order.
pub fn[K] OrdZSet::each(
  self : OrdZSet[K],
  f : (K, ZWeight) -> Unit raise?,
) -> Unit raise? {
  self.entries.each(f)
}

///|
/// Copy this OrdZSet.
pub fn[K] OrdZSet::copy(self : OrdZSet[K]) -> OrdZSet[K] {
  { entries: self.entries.copy(), }
}

///|
/// Pure additive inverse.
pub fn[K : Compare] OrdZSet::neg(self : OrdZSet[K]) -> OrdZSet[K] {
  let out = OrdZSet::empty()
  self.entries.each(fn(k, w) { out.entries.set(k, -w) })
  out
}

///|
/// Export entries in ascending key order.
pub fn[K] OrdZSet::to_sorted_array(self : OrdZSet[K]) -> Array[(K, ZWeight)] {
  self.entries.to_array()
}

///|
/// Verify sparse canonical invariant.
pub fn[K] OrdZSet::check_sparse_invariant(self : OrdZSet[K]) -> Bool {
  let mut ok = true
  self.entries.each(fn(_, w) { if w == 0L { ok = false } })
  ok
}

///|
pub impl[K : Eq] Eq for OrdZSet[K] with fn equal(self, other) {
  self.entries == other.entries
}

///|
/// Ordered double-level sparse indexed Z-Set mapping K (ordered) -> ZSet[V].
/// Ideal for time-ordered windows and watermark eviction.
struct OrdIndexedZSet[K, V] {
  buckets : @sorted_map.SortedMap[K, ZSet[V]]
  mut total_entries : Int32
}

///|
/// Create an empty OrdIndexedZSet.
pub fn[K, V] OrdIndexedZSet::empty() -> OrdIndexedZSet[K, V] {
  { buckets: Default::default(), total_entries: 0, }
}

///|
/// Accumulate weight `w` for `(key, val)`, deleting empty inner buckets immediately.
pub fn[K : Compare, V : Eq + Hash] OrdIndexedZSet::add_kv(
  self : OrdIndexedZSet[K, V],
  key : K,
  val : V,
  w : ZWeight,
) -> Unit {
  if w == 0L {
    return
  }
  match self.buckets.get(key) {
    None => {
      let b = ZSet::with_capacity(2)
      b.add_weight(val, w)
      self.buckets.set(key, b)
      self.total_entries += 1
    }
    Some(b) => {
      let before = b.length()
      b.add_weight(val, w)
      let after = b.length()
      self.total_entries += after - before
      if after == 0 {
        self.buckets.remove(key)
      }
    }
  }
}

///|
/// Return the smallest `(key, bucket)` pair if non-empty.
pub fn[K, V] OrdIndexedZSet::first(
  self : OrdIndexedZSet[K, V],
) -> (K, ZSet[V])? {
  self.buckets.first()
}

///|
/// Return the largest `(key, bucket)` pair if non-empty.
pub fn[K, V] OrdIndexedZSet::last(self : OrdIndexedZSet[K, V]) -> (K, ZSet[V])? {
  self.buckets.last()
}

///|
/// Pop and return all `(key, bucket)` pairs strictly less than `cutoff`.
pub fn[K : Compare, V] OrdIndexedZSet::pop_before(
  self : OrdIndexedZSet[K, V],
  cutoff : K,
) -> Array[(K, ZSet[V])] {
  let expired : Array[(K, ZSet[V])] = []
  while self.buckets.first() is Some((k, _)) && k < cutoff {
    if self.buckets.pop_first() is Some((ek, bucket)) {
      self.total_entries -= bucket.length()
      expired.push((ek, bucket))
    }
  }
  expired
}

///|
/// Number of non-empty outer key buckets.
pub fn[K, V] OrdIndexedZSet::bucket_count(self : OrdIndexedZSet[K, V]) -> Int32 {
  self.buckets.length()
}

///|
/// Total number of non-zero `(key, val)` entries.
pub fn[K, V] OrdIndexedZSet::total_entries(
  self : OrdIndexedZSet[K, V],
) -> Int32 {
  self.total_entries
}

///|
/// Return true if empty.
pub fn[K, V] OrdIndexedZSet::is_empty(self : OrdIndexedZSet[K, V]) -> Bool {
  self.buckets.is_empty()
}

///|
/// Verify double-level sparse invariant and entry count consistency.
pub fn[K, V] OrdIndexedZSet::check_sparse_invariant(
  self : OrdIndexedZSet[K, V],
) -> Bool {
  let mut ok = true
  let mut count = 0
  self.buckets.each(fn(_, b) {
    if b.is_empty() || !b.check_sparse_invariant() {
      ok = false
    }
    count += b.length()
  })
  ok && count == self.total_entries
}
