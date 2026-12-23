///|
priv struct LinearGroupState {
  mut presence : @algebra.ZWeight
  mut sum : Int64
}

///|
/// Incremental GROUP BY SUM with strict separation of `presence` and `sum` (ADR-006).
/// Correctly retains active zero-sum groups (e.g., (+5, -5) => presence=2, sum=0).
pub fn[K : Eq + Hash] group_by_sum(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, Int64]],
) -> @circuit.Stream[@algebra.ZSet[(K, Int64)]] {
  let groups : @hashmap.HashMap[K, LinearGroupState] = Default::default()
  let out_slot : @ref.Ref[@algebra.ZSet[(K, Int64)]] = Ref(
    @algebra.ZSet::empty(),
  )
  let node_id = circuit.register_node(
    "GroupBySum",
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[(K, Int64)] = @algebra.ZSet::empty()
      delta.each_bucket(fn(k, bucket) {
        let mut d_presence = 0L
        let mut d_sum = 0L
        bucket.each(fn(v, w) {
          d_presence += w
          d_sum += v * w
        })
        if d_presence == 0L && d_sum == 0L {
          return
        }
        match groups.get(k) {
          None => {
            groups.set(k, { presence: d_presence, sum: d_sum, })
            if d_presence > 0L {
              out.add_weight((k, d_sum), 1L)
            }
          }
          Some(st) => {
            let old_active = st.presence > 0L
            let old_sum = st.sum
            st.presence += d_presence
            st.sum += d_sum
            let new_active = st.presence > 0L
            if old_active && !new_active {
              out.add_weight((k, old_sum), -1L)
            } else if !old_active && new_active {
              out.add_weight((k, st.sum), 1L)
            } else if old_active && new_active && old_sum != st.sum {
              out.add_weight((k, old_sum), -1L)
              out.add_weight((k, st.sum), 1L)
            }
            if st.presence == 0L && st.sum == 0L {
              groups.remove(k)
            }
          }
        }
      })
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { groups.length() }),
    metrics_hook=Some(fn() {
      (input.slot.val.total_entries(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Incremental GROUP BY COUNT(*) outputting `(group_key, count)` for active groups (count > 0L).
pub fn[K : Eq + Hash, V] group_by_count(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[(K, Int64)]] {
  let groups : @hashmap.HashMap[K, Int64] = Default::default()
  let out_slot : @ref.Ref[@algebra.ZSet[(K, Int64)]] = Ref(
    @algebra.ZSet::empty(),
  )
  let node_id = circuit.register_node(
    "GroupByCount",
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[(K, Int64)] = @algebra.ZSet::empty()
      delta.each_bucket(fn(k, bucket) {
        let mut d_count = 0L
        bucket.each(fn(_, w) { d_count += w })
        if d_count == 0L {
          return
        }
        let old_c = groups.get_or_default(k, 0L)
        let new_c = old_c + d_count
        if old_c > 0L {
          out.add_weight((k, old_c), -1L)
        }
        if new_c > 0L {
          out.add_weight((k, new_c), 1L)
        }
        if new_c == 0L {
          groups.remove(k)
        } else {
          groups.set(k, new_c)
        }
      })
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { groups.length() }),
    metrics_hook=Some(fn() {
      (input.slot.val.total_entries(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Incremental GROUP BY AVG returning exact `(group_key, (sum, count))` pairs.
pub fn[K : Eq + Hash] group_by_avg(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, Int64]],
) -> @circuit.Stream[@algebra.ZSet[(K, (Int64, Int64))]] {
  let groups : @hashmap.HashMap[K, LinearGroupState] = Default::default()
  let out_slot : @ref.Ref[@algebra.ZSet[(K, (Int64, Int64))]] = Ref(
    @algebra.ZSet::empty(),
  )
  let node_id = circuit.register_node(
    "GroupByAvg",
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[(K, (Int64, Int64))] = @algebra.ZSet::empty()
      delta.each_bucket(fn(k, bucket) {
        let mut d_presence = 0L
        let mut d_sum = 0L
        bucket.each(fn(v, w) {
          d_presence += w
          d_sum += v * w
        })
        if d_presence == 0L && d_sum == 0L {
          return
        }
        match groups.get(k) {
          None => {
            groups.set(k, { presence: d_presence, sum: d_sum, })
            if d_presence > 0L {
              out.add_weight((k, (d_sum, d_presence)), 1L)
            }
          }
          Some(st) => {
            let old_active = st.presence > 0L
            let old_p = st.presence
            let old_s = st.sum
            st.presence += d_presence
            st.sum += d_sum
            let new_active = st.presence > 0L
            if old_active {
              out.add_weight((k, (old_s, old_p)), -1L)
            }
            if new_active {
              out.add_weight((k, (st.sum, st.presence)), 1L)
            }
            if st.presence == 0L && st.sum == 0L {
              groups.remove(k)
            }
          }
        }
      })
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { groups.length() }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Generic O(log N) incremental GROUP BY powered by AggTree.
fn[
  K : Eq + Hash,
  V : Eq + Hash + Compare,
  M : @algebra.Semigroup,
  R : Eq + Hash,
] group_by_tree(
  circuit : @circuit.RootCircuit,
  op_name : String,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
  leaf_fn : (V, @algebra.ZWeight) -> M,
  read_fn : (@collections.AggTree[V, M]) -> R?,
) -> @circuit.Stream[@algebra.ZSet[(K, R)]] {
  let groups : @hashmap.HashMap[K, @collections.AggTree[V, M]] = Default::default()
  let out_slot : @ref.Ref[@algebra.ZSet[(K, R)]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    op_name,
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[(K, R)] = @algebra.ZSet::empty()
      delta.each_bucket(fn(k, bucket) {
        let tree = match groups.get(k) {
          Some(t) => t
          None => {
            let t = @collections.AggTree::new(leaf_fn)
            groups.set(k, t)
            t
          }
        }
        let old_res = read_fn(tree)
        bucket.each(fn(v, w) { tree.add_weight(v, w) })
        let new_res = read_fn(tree)
        match (old_res, new_res) {
          (Some(o), Some(n)) =>
            if o != n {
              out.add_weight((k, o), -1L)
              out.add_weight((k, n), 1L)
            }
          (Some(o), None) => out.add_weight((k, o), -1L)
          (None, Some(n)) => out.add_weight((k, n), 1L)
          (None, None) => ()
        }
        if tree.is_completely_empty() {
          groups.remove(k)
        }
      })
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { groups.length() }),
    metrics_hook=Some(fn() {
      (input.slot.val.total_entries(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// O(|Δ| log N_k) incremental GROUP BY MIN using AggTree.
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] group_by_min(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[(K, V)]] {
  group_by_tree(
    circuit,
    "GroupByMin",
    input,
    fn(_, _) { @collections.UnitSemigroup(()) },
    fn(tree) { tree.min_entry().map(fn(p) { p.0 }) },
  )
}

///|
/// O(|Δ| log N_k) incremental GROUP BY MAX using AggTree.
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] group_by_max(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[(K, V)]] {
  group_by_tree(
    circuit,
    "GroupByMax",
    input,
    fn(_, _) { @collections.UnitSemigroup(()) },
    fn(tree) { tree.max_entry().map(fn(p) { p.0 }) },
  )
}

///|
/// O(|Δ| log N_k) incremental GROUP BY arbitrary associative Semigroup (e.g., ArgMin, BitAnd, BitOr).
pub fn[
  K : Eq + Hash,
  V : Eq + Hash + Compare,
  M : @algebra.Semigroup + Eq + Hash,
] group_by_semigroup(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
  leaf_fn : (V, @algebra.ZWeight) -> M,
) -> @circuit.Stream[@algebra.ZSet[(K, M)]] {
  group_by_tree(circuit, "GroupBySemigroup", input, leaf_fn, fn(tree) {
    tree.total_agg()
  })
}

///|
/// O(|Δ| log N_k) incremental GROUP BY lower median (`rank = (total - 1) / 2`).
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] group_by_median(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[(K, V)]] {
  group_by_tree(
    circuit,
    "GroupByMedian",
    input,
    fn(_, _) { @collections.UnitSemigroup(()) },
    fn(tree) {
      let total = tree.total_positive_weight()
      if total <= 0L {
        None
      } else {
        tree.kth_by_weight((total - 1L) / 2L)
      }
    },
  )
}

///|
/// O(|Δ| log N_k) incremental GROUP BY exact rational quantile `num / den`.
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] group_by_quantile(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
  num : Int64,
  den : Int64,
) -> @circuit.Stream[@algebra.ZSet[(K, V)]] {
  group_by_tree(
    circuit,
    "GroupByQuantile",
    input,
    fn(_, _) { @collections.UnitSemigroup(()) },
    fn(tree) {
      let total = tree.total_positive_weight()
      if total <= 0L || den <= 0L {
        None
      } else {
        let clamped_num = if num < 0L {
          0L
        } else if num > den {
          den
        } else {
          num
        }
        let rank = (total - 1L) * clamped_num / den
        tree.kth_by_weight(rank)
      }
    },
  )
}

///|
/// O(|Δ| log N_k) incremental GROUP BY COUNT(DISTINCT v).
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] group_by_count_distinct(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[(K, Int64)]] {
  group_by_tree(
    circuit,
    "GroupByCountDistinct",
    input,
    fn(_, _) { @collections.UnitSemigroup(()) },
    fn(tree) {
      let c = tree.distinct_count()
      if c == 0 {
        None
      } else {
        Some(c.to_int64())
      }
    },
  )
}

///|
/// Incremental global Top-K distinct values (descending order) using AggTree.
/// Updates outside the Top-K window emit an empty delta.
pub fn[V : Eq + Hash + Compare] top_k_distinct(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[V]],
  k : Int32,
) -> @circuit.Stream[@algebra.ZSet[V]] {
  let tree : @collections.AggTree[V, @collections.UnitSemigroup] = @collections.AggTree::new_unit()
  let prev_top : @ref.Ref[@algebra.ZSet[V]] = Ref(@algebra.ZSet::empty())
  let out_slot : @ref.Ref[@algebra.ZSet[V]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "TopK(\{k})",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      d.each(fn(v, w) { tree.add_weight(v, w) })
      let next_top : @algebra.ZSet[V] = @algebra.ZSet::empty()
      for item in tree.top_k(k) {
        next_top.add_weight(item.0, 1L)
      }
      let diff = next_top.sub(prev_top.val)
      prev_top.val = next_top
      out_slot.val = diff
    },
    live_keys_hook=Some(fn() { tree.distinct_count() + tree.neg_count() }),
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Incremental global Top-K weighted multiplicity values (descending, SQL `ORDER BY ... DESC LIMIT k`).
pub fn[V : Eq + Hash + Compare] top_k_weighted(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[V]],
  k : Int32,
) -> @circuit.Stream[@algebra.ZSet[V]] {
  let tree : @collections.AggTree[V, @collections.UnitSemigroup] = @collections.AggTree::new_unit()
  let prev_top : @ref.Ref[@algebra.ZSet[V]] = Ref(@algebra.ZSet::empty())
  let out_slot : @ref.Ref[@algebra.ZSet[V]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "TopKWeighted(\{k})",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      d.each(fn(v, w) { tree.add_weight(v, w) })
      let next_top : @algebra.ZSet[V] = @algebra.ZSet::empty()
      for item in tree.top_k_weighted(k) {
        next_top.add_weight(item.0, item.1)
      }
      let diff = next_top.sub(prev_top.val)
      prev_top.val = next_top
      out_slot.val = diff
    },
    live_keys_hook=Some(fn() { tree.distinct_count() + tree.neg_count() }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Incremental global Bottom-K weighted values (ascending, SQL `ORDER BY ... ASC LIMIT k`).
pub fn[V : Eq + Hash + Compare] bottom_k_weighted(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[V]],
  k : Int32,
) -> @circuit.Stream[@algebra.ZSet[V]] {
  let tree : @collections.AggTree[V, @collections.UnitSemigroup] = @collections.AggTree::new_unit()
  let prev_bot : @ref.Ref[@algebra.ZSet[V]] = Ref(@algebra.ZSet::empty())
  let out_slot : @ref.Ref[@algebra.ZSet[V]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "BottomKWeighted(\{k})",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      d.each(fn(v, w) { tree.add_weight(v, w) })
      let next_bot : @algebra.ZSet[V] = @algebra.ZSet::empty()
      for item in tree.bottom_k_weighted(k) {
        next_bot.add_weight(item.0, item.1)
      }
      let diff = next_bot.sub(prev_bot.val)
      prev_bot.val = next_bot
      out_slot.val = diff
    },
    live_keys_hook=Some(fn() { tree.distinct_count() + tree.neg_count() }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Incremental per-group Top-K distinct values (descending).
pub fn[K : Eq + Hash, V : Eq + Hash + Compare] group_by_top_k_distinct(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
  k : Int32,
) -> @circuit.Stream[@algebra.ZSet[(K, V)]] {
  let groups : @hashmap.HashMap[
    K,
    (@collections.AggTree[V, @collections.UnitSemigroup], @algebra.ZSet[V]),
  ] = Default::default()
  let out_slot : @ref.Ref[@algebra.ZSet[(K, V)]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "GroupByTopK(\{k})",
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[(K, V)] = @algebra.ZSet::empty()
      delta.each_bucket(fn(gk, bucket) {
        let (tree, prev) = match groups.get(gk) {
          Some(st) => st
          None => {
            let st = (@collections.AggTree::new_unit(), @algebra.ZSet::empty())
            groups.set(gk, st)
            st
          }
        }
        bucket.each(fn(v, w) { tree.add_weight(v, w) })
        let next : @algebra.ZSet[V] = @algebra.ZSet::empty()
        for item in tree.top_k(k) {
          next.add_weight(item.0, 1L)
        }
        let diff = next.sub(prev)
        diff.each(fn(v, w) { out.add_weight((gk, v), w) })
        if tree.is_completely_empty() {
          groups.remove(gk)
        } else {
          groups.set(gk, (tree, next))
        }
      })
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { groups.length() }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}
