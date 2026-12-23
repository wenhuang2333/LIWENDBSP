///|
/// Double-level sparse indexed Z-Set mapping K -> ZSet[V].
/// Invariant 1: every outer bucket is non-empty.
/// Invariant 2: every inner ZSet[V] satisfies the 1D sparse invariant (w != 0L).
struct IndexedZSet[K, V] {
  mut buckets : @hashmap.HashMap[K, ZSet[V]]
  mut total_entries : Int32
  mut peak_buckets : Int32
}

///|
/// Create an empty IndexedZSet.
pub fn[K, V] IndexedZSet::empty() -> IndexedZSet[K, V] {
  { buckets: Default::default(), total_entries: 0, peak_buckets: 0, }
}

///|
/// Build an IndexedZSet from `(key, value, weight)` triples.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::from_array(
  items : ArrayView[(K, V, ZWeight)],
) -> IndexedZSet[K, V] {
  let idx = IndexedZSet::empty()
  for item in items {
    idx.add_kv(item.0, item.1, item.2)
  }
  idx
}

///|
/// Accumulate weight `w` for `(key, val)`, removing inner entries and outer buckets when emptied.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::add_kv(
  self : IndexedZSet[K, V],
  key : K,
  val : V,
  w : ZWeight,
) -> Unit {
  if w == 0L {
    return
  }
  match self.buckets.get(key) {
    None => {
      let bucket = ZSet::with_capacity(2)
      bucket.add_weight(val, w)
      self.buckets.set(key, bucket)
      self.total_entries += 1
      let blen = self.buckets.length()
      if blen > self.peak_buckets {
        self.peak_buckets = blen
      }
    }
    Some(bucket) => {
      let before = bucket.length()
      bucket.add_weight(val, w)
      let after = bucket.length()
      self.total_entries += after - before
      if after == 0 {
        self.buckets.remove(key)
      }
    }
  }
}

///|
/// Add another IndexedZSet into `self` in place.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::add_in_place(
  self : IndexedZSet[K, V],
  other : IndexedZSet[K, V],
) -> Unit {
  other.buckets.each(fn(k, other_bucket) {
    other_bucket.each(fn(v, w) { self.add_kv(k, v, w) })
  })
}

///|
/// Subtract another IndexedZSet from `self` in place.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::sub_in_place(
  self : IndexedZSet[K, V],
  other : IndexedZSet[K, V],
) -> Unit {
  other.buckets.each(fn(k, other_bucket) {
    other_bucket.each(fn(v, w) { self.add_kv(k, v, -w) })
  })
}

///|
/// Return the bucket ZSet[V] for `key` if non-empty.
pub fn[K : Eq + Hash, V] IndexedZSet::get_bucket(
  self : IndexedZSet[K, V],
  key : K,
) -> ZSet[V]? {
  self.buckets.get(key)
}

///|
/// Return the weight of `(key, val)`, or 0L if absent.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::weight(
  self : IndexedZSet[K, V],
  key : K,
  val : V,
) -> ZWeight {
  match self.buckets.get(key) {
    None => 0L
    Some(b) => b.weight(val)
  }
}

///|
/// Iterate over each non-empty `(key, bucket)` pair.
pub fn[K, V] IndexedZSet::each_bucket(
  self : IndexedZSet[K, V],
  f : (K, ZSet[V]) -> Unit raise?,
) -> Unit raise? {
  self.buckets.each(f)
}

///|
/// Iterate over every non-zero `(key, val, weight)` triple.
pub fn[K, V] IndexedZSet::each_entry(
  self : IndexedZSet[K, V],
  f : (K, V, ZWeight) -> Unit raise?,
) -> Unit raise? {
  self.buckets.each((k, b) => b.each((v, w) => f(k, v, w)))
}

///|
/// Number of distinct non-empty outer key buckets.
pub fn[K, V] IndexedZSet::bucket_count(self : IndexedZSet[K, V]) -> Int32 {
  self.buckets.length()
}

///|
/// Total number of non-zero `(key, val)` pairs across all buckets.
pub fn[K, V] IndexedZSet::total_entries(self : IndexedZSet[K, V]) -> Int32 {
  self.total_entries
}

///|
/// Return true if there are no entries.
pub fn[K, V] IndexedZSet::is_empty(self : IndexedZSet[K, V]) -> Bool {
  self.buckets.is_empty()
}

///|
/// Return a shallow copy with independent outer and inner tables.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::copy(
  self : IndexedZSet[K, V],
) -> IndexedZSet[K, V] {
  let fresh = @hashmap.HashMap::from_array([], capacity=self.buckets.length())
  self.buckets.each(fn(k, b) { fresh.set(k, b.copy()) })
  {
    buckets: fresh,
    total_entries: self.total_entries,
    peak_buckets: fresh.length(),
  }
}

///|
/// Pure addition of two IndexedZSets.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::add(
  self : IndexedZSet[K, V],
  other : IndexedZSet[K, V],
) -> IndexedZSet[K, V] {
  let out = self.copy()
  out.add_in_place(other)
  out
}

///|
/// Pure subtraction of two IndexedZSets.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::sub(
  self : IndexedZSet[K, V],
  other : IndexedZSet[K, V],
) -> IndexedZSet[K, V] {
  let out = self.copy()
  out.sub_in_place(other)
  out
}

///|
/// Additive inverse of an IndexedZSet.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::neg(
  self : IndexedZSet[K, V],
) -> IndexedZSet[K, V] {
  let fresh = @hashmap.HashMap::from_array([], capacity=self.buckets.length())
  self.buckets.each(fn(k, b) { fresh.set(k, b.neg()) })
  {
    buckets: fresh,
    total_entries: self.total_entries,
    peak_buckets: fresh.length(),
  }
}

///|
/// Flatten into an isomorphic `ZSet[(K, V)]`.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::flatten(
  self : IndexedZSet[K, V],
) -> ZSet[(K, V)] {
  let out = ZSet::with_capacity(self.total_entries)
  self.each_entry(fn(k, v, w) { out.add_weight((k, v), w) })
  out
}

///|
/// Project all entries down to a key multiplicity `ZSet[K]`.
pub fn[K : Eq + Hash, V] IndexedZSet::keys_zset(
  self : IndexedZSet[K, V],
) -> ZSet[K] {
  let out = ZSet::with_capacity(self.buckets.length())
  self.buckets.each(fn(k, b) {
    let tw = b.total_weight()
    if tw != 0L {
      out.add_weight(k, tw)
    }
  })
  out
}

///|
/// Apply 4x hysteresis compaction to both inner buckets and outer map.
pub fn[K : Eq + Hash, V : Eq + Hash] IndexedZSet::maybe_compact(
  self : IndexedZSet[K, V],
) -> Unit {
  self.buckets.each(fn(_, bucket) { ignore(bucket.maybe_compact()) })
  let curr = self.buckets.length()
  if self.peak_buckets >= MIN_COMPACT_PEAK && curr * 4 <= self.peak_buckets {
    let next_cap = if curr < 8 { 8 } else { curr * 2 }
    let fresh = @hashmap.HashMap::from_array([], capacity=next_cap)
    self.buckets.each(fn(k, b) { fresh.set(k, b) })
    self.buckets = fresh
    self.peak_buckets = curr
  }
}

///|
/// Verify double-level sparse invariant and cached `total_entries` consistency.
pub fn[K, V] IndexedZSet::check_sparse_invariant(
  self : IndexedZSet[K, V],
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

///|
pub impl[K : Eq + Hash, V : Eq + Hash] Eq for IndexedZSet[K, V] with fn equal(
  self,
  other,
) {
  self.total_entries == other.total_entries && self.buckets == other.buckets
}

///|
pub impl[K : Eq + Hash, V : Eq + Hash] AddGroup for IndexedZSet[K, V] with fn zero() {
  IndexedZSet::empty()
}

///|
pub impl[K : Eq + Hash, V : Eq + Hash] AddGroup for IndexedZSet[K, V] with fn add_group(
  a,
  b,
) {
  a.add(b)
}

///|
pub impl[K : Eq + Hash, V : Eq + Hash] AddGroup for IndexedZSet[K, V] with fn neg_group(
  a,
) {
  a.neg()
}

///|
pub impl[K : Eq + Hash, V : Eq + Hash] AddGroup for IndexedZSet[K, V] with fn is_zero(
  a,
) {
  a.is_empty()
}
