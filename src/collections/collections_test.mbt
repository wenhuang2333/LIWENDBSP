///|
test "agg_tree min, max, argmin, median, top_k, and signed overflow safety" {
  let tree : @collections.AggTree[
    Int32,
    @collections.ArgMinSemigroup[Int32, Int32],
  ] = @collections.AggTree::new(fn(k, w) {
    ArgMinSemigroup((k, k * 10 + w.to_int()))
  })
  tree.add_weight(30, 1L)
  tree.add_weight(10, 2L)
  tree.add_weight(20, 1L)
  tree.add_weight(5, -1L) // negative overflow map
  assert_true(tree.check_invariants())
  assert_eq(tree.min_entry(), Some((10, 2L)))
  assert_eq(tree.max_entry(), Some((30, 1L)))
  assert_eq(tree.distinct_count(), 3)
  assert_eq(tree.neg_count(), 1)
  assert_eq(tree.total_positive_weight(), 4L)
  assert_eq(tree.kth_by_weight(0L), Some(10))
  assert_eq(tree.kth_by_weight(1L), Some(10))
  assert_eq(tree.kth_by_weight(2L), Some(20))
  assert_eq(tree.kth_by_weight(3L), Some(30))
  assert_eq(tree.top_k(2), [(30, 1L), (20, 1L)])
  assert_eq(tree.bottom_k(2), [(10, 2L), (20, 1L)])
  // Cross negative -> positive
  tree.add_weight(5, 3L)
  assert_true(tree.check_invariants())
  assert_eq(tree.neg_count(), 0)
  assert_eq(tree.min_entry(), Some((5, 2L)))
  // Retract minimum completely
  tree.add_weight(5, -2L)
  assert_eq(tree.min_entry(), Some((10, 2L)))
  assert_true(tree.check_invariants())
  // Drain to empty
  tree.add_weight(10, -2L)
  tree.add_weight(20, -1L)
  tree.add_weight(30, -1L)
  assert_true(tree.is_completely_empty())
}

///|
test "trace2d, indexed_trace2d, and wakeup_map sparsity" {
  let t : @collections.Trace2D[String] = @collections.Trace2D::empty()
  t.add_delta("b", 1, 1L)
  t.add_delta("b", 3, 1L)
  assert_true(t.check_sparse_invariant())
  assert_eq(t.prefix_sum_le("b", 0), 0L)
  assert_eq(t.prefix_sum_le("b", 2), 1L)
  assert_eq(t.prefix_sum_le("b", 3), 2L)
  assert_eq(t.future_iters_after("b", 1), [3])
  t.add_delta("b", 1, -1L)
  t.add_delta("b", 3, -1L)
  assert_true(t.is_empty())
  assert_eq(t.key_count(), 0)
  assert_eq(t.total_points(), 0)
  assert_true(t.check_sparse_invariant())

  let it : @collections.IndexedTrace2D[Int32, String] = @collections.IndexedTrace2D::empty()
  it.add_delta(1, 0, "x", 1L)
  it.add_delta(1, 2, "y", 2L)
  assert_true(it.check_sparse_invariant())
  assert_eq(it.prefix_sum_le(1, 2).to_sorted_array(), [("x", 1L), ("y", 2L)])
  it.add_delta(1, 0, "x", -1L)
  it.add_delta(1, 2, "y", -2L)
  assert_true(it.is_empty())
  assert_true(it.check_sparse_invariant())

  let w : @collections.WakeupMap[String] = @collections.WakeupMap::empty()
  w.schedule(3, "c")
  w.schedule(1, "a")
  w.schedule(1, "a")
  assert_eq(w.next_pending_iter(), Some(1))
  assert_true(w.pop_at(0) is None)
  assert_eq(w.pop_at(1).unwrap().length(), 1)
  assert_eq(w.next_pending_iter(), Some(3))
  assert_eq(w.pop_at(3).unwrap().length(), 1)
  assert_true(w.is_empty())
}

///|
test "quickcheck Q04: AggTree matches sorted linear scan under signed deltas" {
  @quickcheck.check(
    fn(ops : Array[(Int32, Int64)]) {
      let tree : @collections.AggTree[Int32, @collections.BitOrSemigroup] = @collections.AggTree::new(fn(
          k,
          _,
        ) {
          BitOrSemigroup((k & 0xFF).to_int64())
        },
      )
      let model : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      for op in ops {
        let k = (op.0 % 12 + 12) % 12
        let dw = op.1 % 4L - 1L
        tree.add_weight(k, dw)
        model.add_weight(k, dw)
        if !tree.check_invariants() {
          return false
        }
        let pos = model.positive().to_sorted_array()
        let exp_min = if pos.is_empty() { None } else { Some(pos[0]) }
        let exp_max = if pos.is_empty() {
          None
        } else {
          Some(pos[pos.length() - 1])
        }
        if tree.min_entry() != exp_min || tree.max_entry() != exp_max {
          return false
        }
        if tree.distinct_count() != pos.length() {
          return false
        }
        let mut exp_total = 0L
        let mut exp_or = 0L
        for item in pos {
          exp_total += item.1
          exp_or = exp_or | (item.0 & 0xFF).to_int64()
        }
        if tree.total_positive_weight() != exp_total {
          return false
        }
        let exp_agg = if pos.is_empty() {
          None
        } else {
          Some(@collections.BitOrSemigroup(exp_or))
        }
        if tree.total_agg() != exp_agg {
          return false
        }
        if exp_total > 0L {
          let mid_rank = (exp_total - 1L) / 2L
          let mut acc = 0L
          let mut exp_mid = pos[0].0
          for item in pos {
            acc += item.1
            if acc > mid_rank {
              exp_mid = item.0
              break
            }
          }
          if tree.kth_by_weight(mid_rank) != Some(exp_mid) {
            return false
          }
        }
      }
      true
    },
    count=500U,
  )
}
