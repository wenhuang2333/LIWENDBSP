///|
/// Minimum peak cardinality before 4x hysteresis compaction can trigger.
const MIN_COMPACT_PEAK : Int32 = 64

///|
/// Sparse canonical Z-Set over Int64 weights.
/// Invariant: every stored entry (k, w) satisfies w != 0L.
struct ZSet[K] {
  mut entries : @hashmap.HashMap[K, ZWeight]
  mut peak_len : Int32
}

///|
/// Create an empty Z-Set.
pub fn[K] ZSet::empty() -> ZSet[K] {
  { entries: Default::default(), peak_len: 0, }
}

///|
/// Create an empty Z-Set pre-sized for `cap` entries.
pub fn[K : Eq + Hash] ZSet::with_capacity(cap : Int32) -> ZSet[K] {
  let c = if cap < 0 { 0 } else { cap }
  { entries: @hashmap.HashMap::from_array([], capacity=c), peak_len: 0, }
}

///|
/// Build a canonical sparse Z-Set from key-weight pairs.
pub fn[K : Eq + Hash] ZSet::from_array(
  items : ArrayView[(K, ZWeight)],
) -> ZSet[K] {
  let z = ZSet::with_capacity(items.length())
  for item in items {
    let (k, w) = item
    z.add_weight(k, w)
  }
  z
}

///|
/// Build a canonical sparse Z-Set from an iterator of key-weight pairs.
pub fn[K : Eq + Hash] ZSet::from_iter(iter : Iter[(K, ZWeight)]) -> ZSet[K] {
  let z = ZSet::empty()
  iter.each(fn(item) { z.add_weight(item.0, item.1) })
  z
}

///|
/// Single-probe sparse weight accumulation; keys reaching weight 0 are immediately removed.
pub fn[K : Eq + Hash] ZSet::add_weight(
  self : ZSet[K],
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
  let curr = self.entries.length()
  if curr > self.peak_len {
    self.peak_len = curr
  }
}

///|
/// Add another Z-Set into `self` in place in O(|other|) time.
pub fn[K : Eq + Hash] ZSet::add_in_place(
  self : ZSet[K],
  other : ZSet[K],
) -> Unit {
  other.entries.each(fn(k, w) { self.add_weight(k, w) })
}

///|
/// Subtract another Z-Set from `self` in place in O(|other|) time.
pub fn[K : Eq + Hash] ZSet::sub_in_place(
  self : ZSet[K],
  other : ZSet[K],
) -> Unit {
  other.entries.each(fn(k, w) { self.add_weight(k, -w) })
}

///|
/// Query the multiplicity of `key`, returning 0L if absent.
pub fn[K : Eq + Hash] ZSet::weight(self : ZSet[K], key : K) -> ZWeight {
  self.entries.get(key).unwrap_or(0L)
}

///|
/// Return true if `key` has a non-zero weight in this Z-Set.
pub fn[K : Eq + Hash] ZSet::contains(self : ZSet[K], key : K) -> Bool {
  self.entries.contains(key)
}

///|
/// Number of distinct keys with non-zero weight.
pub fn[K] ZSet::length(self : ZSet[K]) -> Int32 {
  self.entries.length()
}

///|
/// Return true if this Z-Set has no non-zero entries.
pub fn[K] ZSet::is_empty(self : ZSet[K]) -> Bool {
  self.entries.is_empty()
}

///|
/// Remove all entries from this Z-Set (retaining peak_len until compacted).
pub fn[K] ZSet::clear(self : ZSet[K]) -> Unit {
  self.entries.clear()
}

///|
/// Iterate over all non-zero (key, weight) pairs.
pub fn[K] ZSet::each(
  self : ZSet[K],
  f : (K, ZWeight) -> Unit raise?,
) -> Unit raise? {
  self.entries.each(f)
}

///|
/// Return an iterator over all non-zero (key, weight) pairs.
pub fn[K] ZSet::iter(self : ZSet[K]) -> Iter[(K, ZWeight)] {
  self.entries.iter()
}

///|
/// Return a shallow copy with an independent backing table.
pub fn[K : Eq + Hash] ZSet::copy(self : ZSet[K]) -> ZSet[K] {
  let fresh = @hashmap.HashMap::from_array([], capacity=self.length())
  self.entries.each(fn(k, w) { fresh.set(k, w) })
  { entries: fresh, peak_len: fresh.length(), }
}

///|
/// Pure Z-Set addition, cloning the larger operand to minimize allocations.
pub fn[K : Eq + Hash] ZSet::add(self : ZSet[K], other : ZSet[K]) -> ZSet[K] {
  if self.is_empty() {
    return other.copy()
  }
  if other.is_empty() {
    return self.copy()
  }
  let (big, small) = if self.length() >= other.length() {
    (self, other)
  } else {
    (other, self)
  }
  let out = big.copy()
  out.add_in_place(small)
  out
}

///|
/// Pure Z-Set subtraction.
pub fn[K : Eq + Hash] ZSet::sub(self : ZSet[K], other : ZSet[K]) -> ZSet[K] {
  if other.is_empty() {
    return self.copy()
  }
  if self.is_empty() {
    return other.neg()
  }
  let out = self.copy()
  out.sub_in_place(other)
  out
}

///|
/// Additive inverse: negates every non-zero entry's weight.
pub fn[K : Eq + Hash] ZSet::neg(self : ZSet[K]) -> ZSet[K] {
  let out = @hashmap.HashMap::from_array([], capacity=self.length())
  self.entries.each(fn(k, w) { out.set(k, -w) })
  { entries: out, peak_len: out.length(), }
}

///|
/// Scale every weight by `factor`, returning an empty Z-Set when `factor == 0L`.
pub fn[K : Eq + Hash] ZSet::scale(self : ZSet[K], factor : ZWeight) -> ZSet[K] {
  if factor == 0L || self.is_empty() {
    return ZSet::empty()
  }
  let out = @hashmap.HashMap::from_array([], capacity=self.length())
  self.entries.each(fn(k, w) {
    let nw = w * factor
    if nw != 0L {
      out.set(k, nw)
    }
  })
  { entries: out, peak_len: out.length(), }
}

///|
/// Linear filter retaining only keys matching `pred`.
pub fn[K : Eq + Hash] ZSet::filter(
  self : ZSet[K],
  pred : (K) -> Bool raise?,
) -> ZSet[K] raise? {
  let out = ZSet::empty()
  self.entries.each((k, w) => if pred(k) { out.entries.set(k, w) })
  out.peak_len = out.entries.length()
  out
}

///|
/// Linear map projecting keys via `f`, merging and canceling colliding keys.
pub fn[K, K2 : Eq + Hash] ZSet::map(
  self : ZSet[K],
  f : (K) -> K2 raise?,
) -> ZSet[K2] raise? {
  let out = ZSet::with_capacity(self.length())
  self.entries.each((k, w) => out.add_weight(f(k), w))
  out
}

///|
/// Linear flat-map expanding each key into weighted output keys.
pub fn[K, K2 : Eq + Hash] ZSet::flat_map(
  self : ZSet[K],
  f : (K) -> Array[(K2, ZWeight)] raise?,
) -> ZSet[K2] raise? {
  let out = ZSet::empty()
  self.entries.each((k, w) => {
    for item in f(k) {
      let (k2, w2) = item
      let nw = w * w2
      if nw != 0L {
        out.add_weight(k2, nw)
      }
    }
  })
  out
}

///|
/// Non-incremental batch distinct: retains keys with weight > 0L at weight 1L.
pub fn[K : Eq + Hash] ZSet::distinct_batch(self : ZSet[K]) -> ZSet[K] {
  let out = ZSet::empty()
  self.entries.each(fn(k, w) { if w > 0L { out.entries.set(k, 1L) } })
  out.peak_len = out.entries.length()
  out
}

///|
/// Positive projection: retains keys with weight > 0L at their original weight.
pub fn[K : Eq + Hash] ZSet::positive(self : ZSet[K]) -> ZSet[K] {
  let out = ZSet::empty()
  self.entries.each(fn(k, w) { if w > 0L { out.entries.set(k, w) } })
  out.peak_len = out.entries.length()
  out
}

///|
/// 4x hysteresis compaction: rebuilds the backing HashMap when occupancy falls to <= 25% of peak.
/// Returns true if compaction occurred.
pub fn[K : Eq + Hash] ZSet::maybe_compact(self : ZSet[K]) -> Bool {
  let curr = self.entries.length()
  if self.peak_len >= MIN_COMPACT_PEAK && curr * 4 <= self.peak_len {
    let next_cap = if curr < 8 { 8 } else { curr * 2 }
    let fresh = @hashmap.HashMap::from_array([], capacity=next_cap)
    self.entries.each(fn(k, w) { fresh.set(k, w) })
    self.entries = fresh
    self.peak_len = curr
    true
  } else {
    false
  }
}

///|
/// Force immediate compaction regardless of peak threshold.
pub fn[K : Eq + Hash] ZSet::force_compact(self : ZSet[K]) -> Unit {
  let curr = self.entries.length()
  let next_cap = if curr < 8 { 8 } else { curr * 2 }
  let fresh = @hashmap.HashMap::from_array([], capacity=next_cap)
  self.entries.each(fn(k, w) { fresh.set(k, w) })
  self.entries = fresh
  self.peak_len = curr
}

///|
/// Verify the sparse canonical invariant (all stored weights are strictly non-zero).
pub fn[K] ZSet::check_sparse_invariant(self : ZSet[K]) -> Bool {
  let mut ok = true
  self.entries.each(fn(_, w) { if w == 0L { ok = false } })
  ok
}

///|
/// Export entries as an unsorted array.
pub fn[K] ZSet::to_array(self : ZSet[K]) -> Array[(K, ZWeight)] {
  self.entries.to_array()
}

///|
/// Export entries sorted ascending by key for deterministic snapshots and JSON output.
pub fn[K : Compare] ZSet::to_sorted_array(
  self : ZSet[K],
) -> Array[(K, ZWeight)] {
  let arr = self.entries.to_array()
  arr.sort_by(fn(a, b) { a.0.compare(b.0) })
  arr
}

///|
/// Sum of all weights (positive minus negative) in this Z-Set.
pub fn[K] ZSet::total_weight(self : ZSet[K]) -> ZWeight {
  let mut total = 0L
  self.entries.each(fn(_, w) { total += w })
  total
}

///|
pub impl[K : Eq + Hash] Eq for ZSet[K] with fn equal(self, other) {
  self.entries == other.entries
}

///|
pub impl[K : Eq + Hash] Add for ZSet[K] with fn add(self, other) {
  ZSet::add(self, other)
}

///|
pub impl[K : Eq + Hash] Sub for ZSet[K] with fn sub(self, other) {
  ZSet::sub(self, other)
}

///|
pub impl[K : Eq + Hash] Neg for ZSet[K] with fn neg(self) {
  ZSet::neg(self)
}

///|
pub impl[K : Eq + Hash] AddGroup for ZSet[K] with fn zero() {
  ZSet::empty()
}

///|
pub impl[K : Eq + Hash] AddGroup for ZSet[K] with fn add_group(a, b) {
  a.add(b)
}

///|
pub impl[K : Eq + Hash] AddGroup for ZSet[K] with fn neg_group(a) {
  a.neg()
}

///|
pub impl[K : Eq + Hash] AddGroup for ZSet[K] with fn is_zero(a) {
  a.is_empty()
}

///|
/// Generic sparse canonical Z-Set parameterized by any weight ring `W : Weight`.
/// Useful for arbitrary-precision `@bigint.BigInt` weights or custom semiring/ring extensions.
struct ZSetW[K, W] {
  mut entries : @hashmap.HashMap[K, W]
  mut peak_len : Int32
}

///|
/// Create an empty generic ZSetW.
pub fn[K, W] ZSetW::empty() -> ZSetW[K, W] {
  { entries: Default::default(), peak_len: 0, }
}

///|
/// Build a generic ZSetW from key-weight pairs.
pub fn[K : Eq + Hash, W : Weight] ZSetW::from_array(
  items : ArrayView[(K, W)],
) -> ZSetW[K, W] {
  let z = ZSetW::empty()
  for item in items {
    z.add_weight(item.0, item.1)
  }
  z
}

///|
/// Add weight `w` to `key` in this generic ZSetW, removing the key if the result is zero.
pub fn[K : Eq + Hash, W : Weight] ZSetW::add_weight(
  self : ZSetW[K, W],
  key : K,
  w : W,
) -> Unit {
  if AddGroup::is_zero(w) {
    return
  }
  self.entries.update(key, fn(existing) {
    match existing {
      None => Some(w)
      Some(old) => {
        let next = AddGroup::add_group(old, w)
        if AddGroup::is_zero(next) {
          None
        } else {
          Some(next)
        }
      }
    }
  })
  let curr = self.entries.length()
  if curr > self.peak_len {
    self.peak_len = curr
  }
}

///|
/// Query the weight of `key`, returning `AddGroup::zero()` if absent.
pub fn[K : Eq + Hash, W : Weight] ZSetW::weight(
  self : ZSetW[K, W],
  key : K,
) -> W {
  self.entries.get(key).unwrap_or(AddGroup::zero())
}

///|
/// Number of distinct non-zero keys.
pub fn[K, W] ZSetW::length(self : ZSetW[K, W]) -> Int32 {
  self.entries.length()
}

///|
/// Return true if empty.
pub fn[K, W] ZSetW::is_empty(self : ZSetW[K, W]) -> Bool {
  self.entries.is_empty()
}

///|
/// Iterate over all non-zero (key, weight) pairs.
pub fn[K, W] ZSetW::each(
  self : ZSetW[K, W],
  f : (K, W) -> Unit raise?,
) -> Unit raise? {
  self.entries.each(f)
}

///|
/// Copy this generic ZSetW.
pub fn[K : Eq + Hash, W] ZSetW::copy(self : ZSetW[K, W]) -> ZSetW[K, W] {
  let fresh = @hashmap.HashMap::from_array([], capacity=self.length())
  self.entries.each(fn(k, w) { fresh.set(k, w) })
  { entries: fresh, peak_len: fresh.length(), }
}

///|
/// Add another generic ZSetW in place.
pub fn[K : Eq + Hash, W : Weight] ZSetW::add_in_place(
  self : ZSetW[K, W],
  other : ZSetW[K, W],
) -> Unit {
  other.entries.each(fn(k, w) { self.add_weight(k, w) })
}

///|
/// Pure addition of two generic ZSetWs.
pub fn[K : Eq + Hash, W : Weight] ZSetW::add(
  self : ZSetW[K, W],
  other : ZSetW[K, W],
) -> ZSetW[K, W] {
  let out = self.copy()
  out.add_in_place(other)
  out
}

///|
/// Additive inverse of a generic ZSetW.
pub fn[K : Eq + Hash, W : Weight] ZSetW::neg(self : ZSetW[K, W]) -> ZSetW[K, W] {
  let out = @hashmap.HashMap::from_array([], capacity=self.length())
  self.entries.each(fn(k, w) { out.set(k, AddGroup::neg_group(w)) })
  { entries: out, peak_len: out.length(), }
}

///|
/// Non-incremental distinct projection for generic ZSetW.
pub fn[K : Eq + Hash, W : Weight] ZSetW::distinct_batch(
  self : ZSetW[K, W],
) -> ZSetW[K, W] {
  let out = ZSetW::empty()
  self.entries.each(fn(k, w) {
    if W::is_positive(w) {
      out.entries.set(k, W::one())
    }
  })
  out.peak_len = out.entries.length()
  out
}

///|
/// Verify sparse invariant for generic ZSetW.
pub fn[K, W : Weight] ZSetW::check_sparse_invariant(self : ZSetW[K, W]) -> Bool {
  let mut ok = true
  self.entries.each(fn(_, w) { if AddGroup::is_zero(w) { ok = false } })
  ok
}

///|
/// 4x hysteresis compaction for generic ZSetW.
pub fn[K : Eq + Hash, W] ZSetW::maybe_compact(self : ZSetW[K, W]) -> Bool {
  let curr = self.entries.length()
  if self.peak_len >= MIN_COMPACT_PEAK && curr * 4 <= self.peak_len {
    let next_cap = if curr < 8 { 8 } else { curr * 2 }
    let fresh = @hashmap.HashMap::from_array([], capacity=next_cap)
    self.entries.each(fn(k, w) { fresh.set(k, w) })
    self.entries = fresh
    self.peak_len = curr
    true
  } else {
    false
  }
}

///|
/// Export entries sorted ascending by key.
pub fn[K : Compare, W] ZSetW::to_sorted_array(
  self : ZSetW[K, W],
) -> Array[(K, W)] {
  let arr = self.entries.to_array()
  arr.sort_by(fn(a, b) { a.0.compare(b.0) })
  arr
}

///|
pub impl[K : Eq + Hash, W : Eq] Eq for ZSetW[K, W] with fn equal(self, other) {
  self.entries == other.entries
}

///|
pub impl[K : Eq + Hash, W : Weight] AddGroup for ZSetW[K, W] with fn zero() {
  ZSetW::empty()
}

///|
pub impl[K : Eq + Hash, W : Weight] AddGroup for ZSetW[K, W] with fn add_group(
  a,
  b,
) {
  a.add(b)
}

///|
pub impl[K : Eq + Hash, W : Weight] AddGroup for ZSetW[K, W] with fn neg_group(
  a,
) {
  a.neg()
}

///|
pub impl[K : Eq + Hash, W : Weight] AddGroup for ZSetW[K, W] with fn is_zero(a) {
  a.is_empty()
}
