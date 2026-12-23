///|
/// Naive full-batch distinct reference oracle.
pub fn[K : Eq + Hash] batch_distinct(
  input : @algebra.ZSet[K],
) -> @algebra.ZSet[K] {
  input.distinct_batch()
}

///|
/// Naive full-batch inner equi-join reference oracle (O(|A| * |B|)).
pub fn[K : Eq, VA, VB, R : Eq + Hash] batch_join(
  left : @algebra.ZSet[(K, VA)],
  right : @algebra.ZSet[(K, VB)],
  combine : (K, VA, VB) -> R,
) -> @algebra.ZSet[R] {
  let out : @algebra.ZSet[R] = @algebra.ZSet::empty()
  left.each(fn(l, wl) {
    right.each(fn(r, wr) {
      if l.0 == r.0 {
        out.add_weight(combine(l.0, l.1, r.1), wl * wr)
      }
    })
  })
  out
}

///|
/// Naive full-batch semi-join reference oracle: retains left rows whose key exists positively in right.
pub fn[K : Eq + Hash, VA : Eq + Hash, VB] batch_semi_join(
  left : @algebra.ZSet[(K, VA)],
  right : @algebra.ZSet[(K, VB)],
) -> @algebra.ZSet[(K, VA)] {
  let rkeys = right.map(fn(p) { p.0 }).distinct_batch()
  let out : @algebra.ZSet[(K, VA)] = @algebra.ZSet::empty()
  left.each(fn(l, wl) { if rkeys.weight(l.0) > 0L { out.add_weight(l, wl) } })
  out
}

///|
/// Naive full-batch antijoin reference oracle: A - (A semi-join B).
pub fn[K : Eq + Hash, VA : Eq + Hash, VB] batch_antijoin(
  left : @algebra.ZSet[(K, VA)],
  right : @algebra.ZSet[(K, VB)],
) -> @algebra.ZSet[(K, VA)] {
  let semi = batch_semi_join(left, right)
  left.sub(semi)
}

///|
/// Naive full-batch left outer join reference oracle.
pub fn[K : Eq + Hash, VA : Eq + Hash, VB, R : Eq + Hash] batch_left_join(
  left : @algebra.ZSet[(K, VA)],
  right : @algebra.ZSet[(K, VB)],
  combine_match : (K, VA, VB) -> R,
  combine_null : (K, VA) -> R,
) -> @algebra.ZSet[R] {
  let matched = batch_join(left, right, combine_match)
  let unmatched = batch_antijoin(left, right).map(fn(p) {
    combine_null(p.0, p.1)
  })
  matched.add(unmatched)
}

///|
/// Naive full-batch full outer join reference oracle.
pub fn[K : Eq + Hash, VA : Eq + Hash, VB : Eq + Hash, R : Eq + Hash] batch_full_outer_join(
  left : @algebra.ZSet[(K, VA)],
  right : @algebra.ZSet[(K, VB)],
  combine_match : (K, VA, VB) -> R,
  combine_left_only : (K, VA) -> R,
  combine_right_only : (K, VB) -> R,
) -> @algebra.ZSet[R] {
  let lj = batch_left_join(left, right, combine_match, combine_left_only)
  let right_only = batch_antijoin(right, left).map(fn(p) {
    combine_right_only(p.0, p.1)
  })
  lj.add(right_only)
}

///|
/// Naive full-batch GROUP BY SUM oracle preserving zero-sum active groups (presence > 0L).
pub fn[K : Eq + Hash] batch_group_by_sum(
  input : @algebra.ZSet[(K, Int64)],
) -> @algebra.ZSet[(K, Int64)] {
  let groups : @hashmap.HashMap[K, (Int64, Int64)] = Default::default()
  input.each(fn(kv, w) {
    let (k, v) = kv
    let (p, s) = groups.get_or_default(k, (0L, 0L))
    groups.set(k, (p + w, s + v * w))
  })
  let out : @algebra.ZSet[(K, Int64)] = @algebra.ZSet::empty()
  groups.each(fn(k, ps) { if ps.0 > 0L { out.add_weight((k, ps.1), 1L) } })
  out
}

///|
/// Naive full-batch GROUP BY COUNT oracle (presence > 0L).
pub fn[K : Eq + Hash, V] batch_group_by_count(
  input : @algebra.ZSet[(K, V)],
) -> @algebra.ZSet[(K, Int64)] {
  let groups : @hashmap.HashMap[K, Int64] = Default::default()
  input.each(fn(kv, w) { groups.set(kv.0, groups.get_or_default(kv.0, 0L) + w) })
  let out : @algebra.ZSet[(K, Int64)] = @algebra.ZSet::empty()
  groups.each(fn(k, p) { if p > 0L { out.add_weight((k, p), 1L) } })
  out
}

///|
/// Naive full-batch GROUP BY MIN oracle (over positive multiplicities).
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] batch_group_by_min(
  input : @algebra.ZSet[(K, V)],
) -> @algebra.ZSet[(K, V)] {
  let by_key : @hashmap.HashMap[K, Array[V]] = Default::default()
  input.each(fn(kv, w) {
    if w > 0L {
      let arr = by_key.get_or_init(kv.0, fn() { [] })
      arr.push(kv.1)
    }
  })
  let out : @algebra.ZSet[(K, V)] = @algebra.ZSet::empty()
  by_key.each(fn(k, arr) {
    if !arr.is_empty() {
      arr.sort()
      out.add_weight((k, arr[0]), 1L)
    }
  })
  out
}

///|
/// Naive full-batch GROUP BY MAX oracle (over positive multiplicities).
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] batch_group_by_max(
  input : @algebra.ZSet[(K, V)],
) -> @algebra.ZSet[(K, V)] {
  let by_key : @hashmap.HashMap[K, Array[V]] = Default::default()
  input.each(fn(kv, w) {
    if w > 0L {
      let arr = by_key.get_or_init(kv.0, fn() { [] })
      arr.push(kv.1)
    }
  })
  let out : @algebra.ZSet[(K, V)] = @algebra.ZSet::empty()
  by_key.each(fn(k, arr) {
    if !arr.is_empty() {
      arr.sort()
      out.add_weight((k, arr[arr.length() - 1]), 1L)
    }
  })
  out
}

///|
/// Naive full-batch GROUP BY lower median oracle (weighted rank `(total - 1) / 2`).
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] batch_group_by_median(
  input : @algebra.ZSet[(K, V)],
) -> @algebra.ZSet[(K, V)] {
  let by_key : @hashmap.HashMap[K, Array[(V, Int64)]] = Default::default()
  input.each(fn(kv, w) {
    if w > 0L {
      let arr = by_key.get_or_init(kv.0, fn() { [] })
      arr.push((kv.1, w))
    }
  })
  let out : @algebra.ZSet[(K, V)] = @algebra.ZSet::empty()
  by_key.each(fn(k, arr) {
    arr.sort_by(fn(a, b) { Compare::compare(a.0, b.0) })
    let mut total = 0L
    for item in arr {
      total += item.1
    }
    if total > 0L {
      let target = (total - 1L) / 2L
      let mut acc = 0L
      for item in arr {
        acc += item.1
        if acc > target {
          out.add_weight((k, item.0), 1L)
          break
        }
      }
    }
  })
  out
}

///|
/// Naive full-batch GROUP BY COUNT(DISTINCT v) oracle.
pub fn[K : Eq + Hash, V : Eq + Hash] batch_group_by_count_distinct(
  input : @algebra.ZSet[(K, V)],
) -> @algebra.ZSet[(K, Int64)] {
  let by_key : @hashmap.HashMap[K, @algebra.ZSet[V]] = Default::default()
  input.each(fn(kv, w) {
    if w > 0L {
      let z = by_key.get_or_init(kv.0, fn() { @algebra.ZSet::empty() })
      z.add_weight(kv.1, 1L)
    }
  })
  let out : @algebra.ZSet[(K, Int64)] = @algebra.ZSet::empty()
  by_key.each(fn(k, z) {
    if !z.is_empty() {
      out.add_weight((k, z.length().to_int64()), 1L)
    }
  })
  out
}

///|
/// Naive full-batch Top-K distinct values (descending) oracle.
pub fn[V : Eq + Hash + Compare] batch_top_k_distinct(
  input : @algebra.ZSet[V],
  k : Int32,
) -> @algebra.ZSet[V] {
  if k <= 0 {
    return @algebra.ZSet::empty()
  }
  let arr : Array[V] = []
  input.each(fn(v, w) { if w > 0L { arr.push(v) } })
  arr.sort_by(fn(a, b) { Compare::compare(b, a) })
  let out : @algebra.ZSet[V] = @algebra.ZSet::empty()
  let n = if arr.length() < k { arr.length() } else { k }
  for i = 0; i < n; i = i + 1 {
    out.add_weight(arr[i], 1L)
  }
  out
}

///|
/// Naive full-batch Top-K weighted multiplicity oracle (descending).
pub fn[V : Eq + Hash + Compare] batch_top_k_weighted(
  input : @algebra.ZSet[V],
  k : Int32,
) -> @algebra.ZSet[V] {
  if k <= 0 {
    return @algebra.ZSet::empty()
  }
  let arr : Array[(V, Int64)] = []
  input.each(fn(v, w) { if w > 0L { arr.push((v, w)) } })
  arr.sort_by(fn(a, b) { Compare::compare(b.0, a.0) })
  let out : @algebra.ZSet[V] = @algebra.ZSet::empty()
  let mut rem = k.to_int64()
  for item in arr {
    if rem <= 0L {
      break
    }
    let take = if item.1 < rem { item.1 } else { rem }
    out.add_weight(item.0, take)
    rem -= take
  }
  out
}

///|
/// Naive full-batch transitive closure oracle using least fixed-point iteration.
/// Treats only strictly positive edges as present.
pub fn[V : Eq + Hash] batch_transitive_closure(
  edges : @algebra.ZSet[(V, V)],
) -> @algebra.ZSet[(V, V)] {
  let adj : @hashmap.HashMap[V, Array[V]] = Default::default()
  let active_edges : Array[(V, V)] = []
  edges.each(fn(e, w) {
    if w > 0L {
      active_edges.push(e)
      let nbrs = adj.get_or_init(e.0, fn() { [] })
      nbrs.push(e.1)
    }
  })
  let reach : @algebra.ZSet[(V, V)] = @algebra.ZSet::empty()
  let frontier : Array[(V, V)] = []
  for e in active_edges {
    if !reach.contains(e) {
      reach.add_weight(e, 1L)
      frontier.push(e)
    }
  }
  let mut head = 0
  while head < frontier.length() {
    let (src, mid) = frontier[head]
    head += 1
    if adj.get(mid) is Some(nbrs) {
      for dst in nbrs {
        let pair = (src, dst)
        if !reach.contains(pair) {
          reach.add_weight(pair, 1L)
          frontier.push(pair)
        }
      }
    }
  }
  reach
}

///|
/// Naive full-batch multi-source reachability oracle.
pub fn[V : Eq + Hash] batch_reachability(
  roots : @algebra.ZSet[V],
  edges : @algebra.ZSet[(V, V)],
) -> @algebra.ZSet[V] {
  let adj : @hashmap.HashMap[V, Array[V]] = Default::default()
  edges.each(fn(e, w) {
    if w > 0L {
      let nbrs = adj.get_or_init(e.0, fn() { [] })
      nbrs.push(e.1)
    }
  })
  let visited : @algebra.ZSet[V] = @algebra.ZSet::empty()
  let queue : Array[V] = []
  roots.each(fn(r, w) {
    if w > 0L && !visited.contains(r) {
      visited.add_weight(r, 1L)
      queue.push(r)
    }
  })
  let mut head = 0
  while head < queue.length() {
    let cur = queue[head]
    head += 1
    if adj.get(cur) is Some(nbrs) {
      for nxt in nbrs {
        if !visited.contains(nxt) {
          visited.add_weight(nxt, 1L)
          queue.push(nxt)
        }
      }
    }
  }
  visited
}

///|
/// Naive mutual-recursion parity reachability oracle: returns (even, odd, dead).
/// even(x) :- root(x) | odd(y), edge(y, x)
/// odd(x)  :- even(y), edge(y, x)
/// dead(x) :- node(x), not even(x), not odd(x)
pub fn[V : Eq + Hash] batch_even_odd_reach(
  nodes : @algebra.ZSet[V],
  roots : @algebra.ZSet[V],
  edges : @algebra.ZSet[(V, V)],
) -> (@algebra.ZSet[V], @algebra.ZSet[V], @algebra.ZSet[V]) {
  let adj : @hashmap.HashMap[V, Array[V]] = Default::default()
  edges.each(fn(e, w) {
    if w > 0L {
      let nbrs = adj.get_or_init(e.0, fn() { [] })
      nbrs.push(e.1)
    }
  })
  let even : @algebra.ZSet[V] = @algebra.ZSet::empty()
  let odd : @algebra.ZSet[V] = @algebra.ZSet::empty()
  let queue : Array[(V, Bool)] = []
  roots.each(fn(r, w) {
    if w > 0L && !even.contains(r) {
      even.add_weight(r, 1L)
      queue.push((r, true))
    }
  })
  let mut head = 0
  while head < queue.length() {
    let (cur, is_even) = queue[head]
    head += 1
    if adj.get(cur) is Some(nbrs) {
      for nxt in nbrs {
        if is_even {
          if !odd.contains(nxt) {
            odd.add_weight(nxt, 1L)
            queue.push((nxt, false))
          }
        } else if !even.contains(nxt) {
          even.add_weight(nxt, 1L)
          queue.push((nxt, true))
        }
      }
    }
  }
  let dead : @algebra.ZSet[V] = @algebra.ZSet::empty()
  nodes.each(fn(n, w) {
    if w > 0L && !even.contains(n) && !odd.contains(n) {
      dead.add_weight(n, 1L)
    }
  })
  (even, odd, dead)
}

///|
/// Naive batch watermark filter keeping only entries with `ts >= watermark`.
pub fn[P : Eq + Hash] batch_watermark_filter(
  input : @algebra.ZSet[(Int64, P)],
  watermark : Int64,
) -> @algebra.ZSet[(Int64, P)] {
  input.filter(fn(item) { item.0 >= watermark })
}
