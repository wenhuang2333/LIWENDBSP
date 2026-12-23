///|
/// 2D Linear Nested Join (Theorem 4.1):
///   D₁(Δ₂A[t][j] ⋈ B_t) = Δ₁₂A[t][j] ⋈ B_t + Δ₂A[t-1][j] ⋈ Δ₁B[t]
/// Uses Key-First `IndexedTrace2D` so outer base-table deltas Δ₁B[t] touch ONLY matching keys.
pub fn[K : Eq + Hash, VA : Eq + Hash, VB : Eq + Hash, R : Eq + Hash] nested_join_linear(
  child : @circuit.ChildCircuit,
  rec_idx : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  outer_base_idx : @circuit.Stream[@algebra.IndexedZSet[K, VB]],
  combine : (K, VA, VB) -> R,
) -> @circuit.Stream[@algebra.ZSet[R]] {
  let acc_b : @algebra.IndexedZSet[K, VB] = @algebra.IndexedZSet::empty()
  let trace_a : @collections.IndexedTrace2D[K, VA] = @collections.IndexedTrace2D::empty()
  let term2_schedule : @sorted_map.SortedMap[Int32, @algebra.ZSet[R]] = Default::default()
  let out_slot : @ref.Ref[@algebra.ZSet[R]] = Ref(@algebra.ZSet::empty())

  child.register_outer_start_hook(fn() {
    term2_schedule.clear()
    let db = outer_base_idx.slot.val
    if !db.is_empty() {
      // Precompute Term 2 strictly for affected join keys in Δ₁B[t]
      db.each_bucket(fn(k, b_db) {
        trace_a.each_iter_for_key(k, fn(hist_j, b_a_hist) {
          let sched = term2_schedule.get_or_init(hist_j, fn() {
            @algebra.ZSet::empty()
          })
          b_a_hist.each(fn(va, wa) {
            b_db.each(fn(vb, wb) {
              sched.add_weight(combine(k, va, vb), wa * wb)
            })
          })
          if sched.is_empty() {
            term2_schedule.remove(hist_j)
          }
        })
      })
      // Advance acc_b to B_t
      acc_b.add_in_place(db)
    }
  })

  child.register_pending_check(fn(j) {
    match term2_schedule.first() {
      Some((next_j, _)) => next_j > j
      None => false
    }
  })

  let node_id = child.register_nested_node(
    "NestedJoinLinear",
    [rec_idx.node_id, outer_base_idx.node_id],
    fn(j) {
      let da = rec_idx.slot.val
      let out : @algebra.ZSet[R] = @algebra.ZSet::empty()
      // Term 1: Δ₁₂A[t][j] ⋈ B_t
      if !da.is_empty() {
        da.each_bucket(fn(k, b_da) {
          if acc_b.get_bucket(k) is Some(b_b) {
            b_da.each(fn(va, wa) {
              b_b.each(fn(vb, wb) {
                out.add_weight(combine(k, va, vb), wa * wb)
              })
            })
          }
        })
      }
      // Term 2: Δ₂A[t-1][j] ⋈ Δ₁B[t]
      match term2_schedule.first() {
        Some((first_j, _)) if first_j == j =>
          if term2_schedule.pop_first() is Some((_, precomputed)) {
            out.add_in_place(precomputed)
          }
        _ => ()
      }
      // Archive Δ₁₂A[t][j] into Key-First IndexedTrace2D (3-level sparse pruning)
      if !da.is_empty() {
        da.each_entry(fn(k, va, wa) { trace_a.add_delta(k, j, va, wa) })
      }
      out_slot.val = out
    },
    compact_hook=Some(fn() {
      acc_b.maybe_compact()
      ignore(trace_a.maybe_compact())
    }),
    live_keys_hook=Some(fn() { acc_b.total_entries() + trace_a.total_entries() }),
    metrics_hook=Some(fn() {
      (rec_idx.slot.val.total_entries(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
priv struct DirtyBilinearState[VA, VB] {
  mut a_old_prev : @algebra.ZSet[VA]
  mut d1_a_prev : @algebra.ZSet[VA]
  mut b_old_prev : @algebra.ZSet[VB]
  mut d1_b_prev : @algebra.ZSet[VB]
}

///|
/// 2D General Bilinear Nested Join (Theorem 4.2, exact 4-term formula):
///   D₁D₂(A ⋈ B)[t][j] =
///       Δ₁₂A[t][j] ⋈ B[t][j]
///     + Δ₂A[t-1][j] ⋈ Δ₁B[t][j]
///     + Δ₁A[t][j-1] ⋈ Δ₂B[t][j]
///     + A[t-1][j-1] ⋈ Δ₁₂B[t][j]
/// Supports nonlinear recursion (R = E ∪ R ⋈ R) and mutual recursion (P ⋈ Q) with O(|affected|).
pub fn[K : Eq + Hash, VA : Eq + Hash, VB : Eq + Hash, R : Eq + Hash] nested_join_bilinear(
  child : @circuit.ChildCircuit,
  left_idx : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  right_idx : @circuit.Stream[@algebra.IndexedZSet[K, VB]],
  combine : (K, VA, VB) -> R,
) -> @circuit.Stream[@algebra.ZSet[R]] {
  let trace_a : @collections.IndexedTrace2D[K, VA] = @collections.IndexedTrace2D::empty()
  let trace_b : @collections.IndexedTrace2D[K, VB] = @collections.IndexedTrace2D::empty()
  let dirty : @hashmap.HashMap[K, DirtyBilinearState[VA, VB]] = Default::default()
  let wakeups : @collections.WakeupMap[K] = @collections.WakeupMap::empty()
  let out_slot : @ref.Ref[@algebra.ZSet[R]] = Ref(@algebra.ZSet::empty())

  child.register_outer_start_hook(fn() {
    dirty.clear()
    wakeups.clear()
  })

  child.register_pending_check(fn(j) {
    match wakeups.next_pending_iter() {
      Some(next_j) => next_j > j
      None => false
    }
  })

  let node_id = child.register_nested_node(
    "NestedJoinBilinear",
    [left_idx.node_id, right_idx.node_id],
    fn(j) {
      let da_in = left_idx.slot.val
      let db_in = right_idx.slot.val
      let active : @hashset.HashSet[K] = Default::default()
      if wakeups.pop_at(j) is Some(woken) {
        woken.each(fn(k) { active.insert(k) })
      }
      da_in.each_bucket(fn(k, _) { active.insert(k) })
      db_in.each_bucket(fn(k, _) { active.insert(k) })
      if active.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[R] = @algebra.ZSet::empty()
      active.each(fn(k) {
        let st = match dirty.get(k) {
          Some(existing) => existing
          None => {
            let a_old_before = if j == 0 {
              @algebra.ZSet::empty()
            } else {
              trace_a.prefix_sum_le(k, j - 1)
            }
            let b_old_before = if j == 0 {
              @algebra.ZSet::empty()
            } else {
              trace_b.prefix_sum_le(k, j - 1)
            }
            for fj in trace_a.future_iters_after(k, j) {
              wakeups.schedule(fj, k)
            }
            for fj in trace_b.future_iters_after(k, j) {
              wakeups.schedule(fj, k)
            }
            let init : DirtyBilinearState[VA, VB] = {
              a_old_prev: a_old_before,
              d1_a_prev: @algebra.ZSet::empty(),
              b_old_prev: b_old_before,
              d1_b_prev: @algebra.ZSet::empty(),
            }
            dirty.set(k, init)
            init
          }
        }
        let d2_a_old = match trace_a.get_bucket_at(k, j) {
          Some(b) => b
          None => @algebra.ZSet::empty()
        }
        let d2_b_old = match trace_b.get_bucket_at(k, j) {
          Some(b) => b
          None => @algebra.ZSet::empty()
        }
        let d12_a = match da_in.get_bucket(k) {
          Some(b) => b
          None => @algebra.ZSet::empty()
        }
        let d12_b = match db_in.get_bucket(k) {
          Some(b) => b
          None => @algebra.ZSet::empty()
        }
        let a_old_curr = st.a_old_prev.add(d2_a_old)
        let d1_a_curr = st.d1_a_prev.add(d12_a)
        let b_old_curr = st.b_old_prev.add(d2_b_old)
        let d1_b_curr = st.d1_b_prev.add(d12_b)
        let b_curr = b_old_curr.add(d1_b_curr)

        // Term 1: Δ₁₂A[t][j] ⋈ B[t][j]
        if !d12_a.is_empty() && !b_curr.is_empty() {
          d12_a.each(fn(va, wa) {
            b_curr.each(fn(vb, wb) {
              out.add_weight(combine(k, va, vb), wa * wb)
            })
          })
        }
        // Term 2: Δ₂A[t-1][j] ⋈ Δ₁B[t][j]
        if !d2_a_old.is_empty() && !d1_b_curr.is_empty() {
          d2_a_old.each(fn(va, wa) {
            d1_b_curr.each(fn(vb, wb) {
              out.add_weight(combine(k, va, vb), wa * wb)
            })
          })
        }
        let d2_b_curr = d2_b_old.add(d12_b)
        // Term 3: Δ₁A[t][j-1] ⋈ Δ₂B[t][j]
        if !st.d1_a_prev.is_empty() && !d2_b_curr.is_empty() {
          st.d1_a_prev.each(fn(va, wa) {
            d2_b_curr.each(fn(vb, wb) {
              out.add_weight(combine(k, va, vb), wa * wb)
            })
          })
        }
        // Term 4: A[t-1][j-1] ⋈ Δ₁₂B[t][j]
        if !st.a_old_prev.is_empty() && !d12_b.is_empty() {
          st.a_old_prev.each(fn(va, wa) {
            d12_b.each(fn(vb, wb) {
              out.add_weight(combine(k, va, vb), wa * wb)
            })
          })
        }

        // Advance per-key state and archive into both traces
        st.a_old_prev = a_old_curr
        st.d1_a_prev = d1_a_curr
        st.b_old_prev = b_old_curr
        st.d1_b_prev = d1_b_curr
        d12_a.each(fn(va, wa) { trace_a.add_delta(k, j, va, wa) })
        d12_b.each(fn(vb, wb) { trace_b.add_delta(k, j, vb, wb) })
      })
      out_slot.val = out
    },
    compact_hook=Some(fn() {
      ignore(trace_a.maybe_compact())
      ignore(trace_b.maybe_compact())
    }),
    live_keys_hook=Some(fn() {
      trace_a.total_entries() + trace_b.total_entries()
    }),
  )
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
/// High-level incremental linear transitive closure: R = distinct(E + π(R ⋈ E)).
/// Supports arbitrary edge insertions, deletions, alternative paths, and self-supporting cycles.
pub fn[V : Eq + Hash] transitive_closure(
  circuit : @circuit.RootCircuit,
  edges : @circuit.Stream[@algebra.ZSet[(V, V)]],
  max_iterations~ : Int32 = 10000,
) -> @circuit.Stream[@algebra.ZSet[(V, V)]] {
  let edges_by_src = map_index(circuit, edges, fn(e) { e.0 }, fn(e) { e.1 })
  let child = circuit.new_child_circuit(max_iterations~)
  let base_e = delta0(child, edges)
  let fb : NestedFeedback[(V, V)] = z1_nested(child)
  let fb_by_dst = nested_map_index(child, fb.output, fn(r) { r.1 }, fn(r) {
    r.0
  })
  let joined = nested_join_linear(child, fb_by_dst, edges_by_src, fn(
    _,
    src,
    dst,
  ) {
    (src, dst)
  })
  let unioned = nested_add(child, base_e, joined)
  let next_r = nested_distinct(child, unioned)
  fb.connect(next_r)
  let out = integrate_inner(child, next_r)
  ignore(child.finalize(label="TransitiveClosure", inputs=[edges.node_id]))
  out
}

///|
/// High-level incremental nonlinear (bilinear) transitive closure: R = distinct(E + π(R ⋈ R)).
/// Directly exercises the 4-term 2D bilinear nested join (Theorem 4.2).
pub fn[V : Eq + Hash] transitive_closure_bilinear(
  circuit : @circuit.RootCircuit,
  edges : @circuit.Stream[@algebra.ZSet[(V, V)]],
  max_iterations~ : Int32 = 10000,
) -> @circuit.Stream[@algebra.ZSet[(V, V)]] {
  let child = circuit.new_child_circuit(max_iterations~)
  let base_e = delta0(child, edges)
  let fb : NestedFeedback[(V, V)] = z1_nested(child)
  let fb_by_dst = nested_map_index(child, fb.output, fn(r) { r.1 }, fn(r) {
    r.0
  })
  let fb_by_src = nested_map_index(child, fb.output, fn(r) { r.0 }, fn(r) {
    r.1
  })
  let joined = nested_join_bilinear(child, fb_by_dst, fb_by_src, fn(
    _,
    src,
    dst,
  ) {
    (src, dst)
  })
  let unioned = nested_add(child, base_e, joined)
  let next_r = nested_distinct(child, unioned)
  fb.connect(next_r)
  let out = integrate_inner(child, next_r)
  ignore(
    child.finalize(label="TransitiveClosureBilinear", inputs=[edges.node_id]),
  )
  out
}

///|
/// High-level incremental multi-source reachability: R = distinct(roots + π₂(R ⋈ E)).
pub fn[V : Eq + Hash] reachability(
  circuit : @circuit.RootCircuit,
  roots : @circuit.Stream[@algebra.ZSet[V]],
  edges : @circuit.Stream[@algebra.ZSet[(V, V)]],
  max_iterations~ : Int32 = 10000,
) -> @circuit.Stream[@algebra.ZSet[V]] {
  let edges_by_src = map_index(circuit, edges, fn(e) { e.0 }, fn(e) { e.1 })
  let child = circuit.new_child_circuit(max_iterations~)
  let base_r = delta0(child, roots)
  let fb : NestedFeedback[V] = z1_nested(child)
  let fb_idx = nested_map_index(child, fb.output, fn(v) { v }, fn(_) { () })
  let step_r = nested_join_linear(child, fb_idx, edges_by_src, fn(_, _, dst) {
    dst
  })
  let unioned = nested_add(child, base_r, step_r)
  let next_r = nested_distinct(child, unioned)
  fb.connect(next_r)
  let out = integrate_inner(child, next_r)
  ignore(
    child.finalize(label="Reachability", inputs=[roots.node_id, edges.node_id]),
  )
  out
}

///|
/// High-level mutual recursion SCC:
///   even(x) :- roots(x) | odd(y), edges(y, x)
///   odd(x)  :- even(y), edges(y, x)
/// Shares a single ChildCircuit clock and unified convergence predicate.
pub fn[V : Eq + Hash] even_odd_reachability(
  circuit : @circuit.RootCircuit,
  roots : @circuit.Stream[@algebra.ZSet[V]],
  edges : @circuit.Stream[@algebra.ZSet[(V, V)]],
  max_iterations~ : Int32 = 10000,
) -> (@circuit.Stream[@algebra.ZSet[V]], @circuit.Stream[@algebra.ZSet[V]]) {
  let edges_by_src = map_index(circuit, edges, fn(e) { e.0 }, fn(e) { e.1 })
  let child = circuit.new_child_circuit(max_iterations~)
  let base_r = delta0(child, roots)
  let fb_even : NestedFeedback[V] = z1_nested(child)
  let fb_odd : NestedFeedback[V] = z1_nested(child)
  let even_idx = nested_map_index(child, fb_even.output, fn(v) { v }, fn(_) {
    ()
  })
  let odd_idx = nested_map_index(child, fb_odd.output, fn(v) { v }, fn(_) { () })
  let from_odd = nested_join_linear(child, odd_idx, edges_by_src, fn(
    _,
    _,
    dst,
  ) {
    dst
  })
  let from_even = nested_join_linear(child, even_idx, edges_by_src, fn(
    _,
    _,
    dst,
  ) {
    dst
  })
  let next_even = nested_distinct(child, nested_add(child, base_r, from_odd))
  let next_odd = nested_distinct(child, from_even)
  fb_even.connect(next_even)
  fb_odd.connect(next_odd)
  let out_even = integrate_inner(child, next_even)
  let out_odd = integrate_inner(child, next_odd)
  ignore(
    child.finalize(label="MutualEvenOdd", inputs=[roots.node_id, edges.node_id]),
  )
  (out_even, out_odd)
}
