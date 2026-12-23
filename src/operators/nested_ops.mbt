///|
/// Boundary operator δ₀: injects an outer stream delta at inner iteration `j == 0` and zero for `j > 0`.
pub fn[K] delta0(
  child : @circuit.ChildCircuit,
  outer_stream : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = child.register_nested_node(
    "Delta0",
    [outer_stream.node_id],
    fn(j) {
      if j == 0 {
        out_slot.val = outer_stream.slot.val
      } else {
        out_slot.val = @algebra.ZSet::empty()
      }
    },
    metrics_hook=Some(fn() {
      (outer_stream.slot.val.length(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
/// Boundary operator ∫: sums inner double-difference outputs across all iterations j = 0..J
/// into the outer tick's Δ₁R*[t].
pub fn[K : Eq + Hash] integrate_inner(
  child : @circuit.ChildCircuit,
  nested_stream : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let acc : @algebra.ZSet[K] = @algebra.ZSet::empty()
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  child.register_outer_start_hook(fn() {
    acc.clear()
    out_slot.val = @algebra.ZSet::empty()
  })
  let node_id = child.register_nested_node(
    "IntegrateInner",
    [nested_stream.node_id],
    fn(_) {
      let d = nested_stream.slot.val
      if !d.is_empty() {
        acc.add_in_place(d)
        out_slot.val = acc.copy()
      }
    },
    metrics_hook=Some(fn() {
      (nested_stream.slot.val.length(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Inner-axis feedback delay handle representing z₂⁻¹ inside a ChildCircuit.
pub struct NestedFeedback[K] {
  output : @circuit.Stream[@algebra.ZSet[K]]
  prev_slot : @ref.Ref[@algebra.ZSet[K]]
  node_id : Int32
  child : @circuit.ChildCircuit
}

///|
/// Allocate an inner-axis feedback delay z₂⁻¹. Wire its source stream later with `connect`.
pub fn[K] z1_nested(child : @circuit.ChildCircuit) -> NestedFeedback[K] {
  let prev_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  child.register_outer_start_hook(fn() {
    prev_slot.val = @algebra.ZSet::empty()
    out_slot.val = @algebra.ZSet::empty()
  })
  let node_id = child.register_nested_node(
    "Z1Nested",
    [],
    fn(_) { out_slot.val = prev_slot.val },
    metrics_hook=Some(fn() { (prev_slot.val.length(), out_slot.val.length()) }),
  )
  {
    output: { slot: out_slot, node_id, scope_id: child.scope_id(), },
    prev_slot,
    node_id,
    child,
  }
}

///|
/// Connect the producer stream feeding a z₂⁻¹ feedback slot.
pub fn[K] NestedFeedback::connect(
  self : NestedFeedback[K],
  source : @circuit.Stream[@algebra.ZSet[K]],
) -> Unit {
  self.child.record_feedback_edge(source.node_id, self.node_id)
  self.child.register_feedback_commit(
    fn() { self.prev_slot.val = source.slot.val },
    fn() { self.prev_slot.val.is_empty() },
  )
}

///|
/// Stateless linear addition inside a nested ChildCircuit.
pub fn[K : Eq + Hash] nested_add(
  child : @circuit.ChildCircuit,
  left : @circuit.Stream[@algebra.ZSet[K]],
  right : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = child.register_nested_node(
    "NestedAdd",
    [left.node_id, right.node_id],
    fn(_) {
      let a = left.slot.val
      let b = right.slot.val
      if a.is_empty() && b.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else if a.is_empty() {
        out_slot.val = b
      } else if b.is_empty() {
        out_slot.val = a
      } else {
        out_slot.val = a.add(b)
      }
    },
    metrics_hook=Some(fn() {
      (left.slot.val.length() + right.slot.val.length(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
/// Stateless linear map inside a nested ChildCircuit.
pub fn[K, K2 : Eq + Hash] nested_map(
  child : @circuit.ChildCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
  f : (K) -> K2,
) -> @circuit.Stream[@algebra.ZSet[K2]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K2]] = Ref(@algebra.ZSet::empty())
  let node_id = child.register_nested_node(
    "NestedMap",
    [input.node_id],
    fn(_) {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = d.map(f)
      }
    },
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
/// Stateless linear filter inside a nested ChildCircuit.
pub fn[K : Eq + Hash] nested_filter(
  child : @circuit.ChildCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
  pred : (K) -> Bool,
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = child.register_nested_node("NestedFilter", [input.node_id], fn(
    _,
  ) {
    let d = input.slot.val
    if d.is_empty() {
      out_slot.val = @algebra.ZSet::empty()
    } else {
      out_slot.val = d.filter(pred)
    }
  })
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
/// Stateless indexing inside a nested ChildCircuit.
pub fn[T, K : Eq + Hash, V : Eq + Hash] nested_map_index(
  child : @circuit.ChildCircuit,
  input : @circuit.Stream[@algebra.ZSet[T]],
  key_fn : (T) -> K,
  val_fn : (T) -> V,
) -> @circuit.Stream[@algebra.IndexedZSet[K, V]] {
  let out_slot : @ref.Ref[@algebra.IndexedZSet[K, V]] = Ref(
    @algebra.IndexedZSet::empty(),
  )
  let node_id = child.register_nested_node("NestedMapIndex", [input.node_id], fn(
    _,
  ) {
    let d = input.slot.val
    if d.is_empty() {
      out_slot.val = @algebra.IndexedZSet::empty()
      return
    }
    let out : @algebra.IndexedZSet[K, V] = @algebra.IndexedZSet::empty()
    d.each(fn(item, w) { out.add_kv(key_fn(item), val_fn(item), w) })
    out_slot.val = out
  })
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}

///|
priv struct DirtyDistinctState {
  mut u_old_prev : @algebra.ZWeight
  mut d1_acc : @algebra.ZWeight
  mut d1_y_prev : @algebra.ZWeight
}

///|
/// 2D Nested Distinct operator implementing exact double-difference D₂D₁(distinct(U))[t][j]
/// with Key-First `Trace2D` and event-driven `WakeupMap` (Theorems 4.3 & 4.4).
pub fn[K : Eq + Hash] nested_distinct(
  child : @circuit.ChildCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let trace : @collections.Trace2D[K] = @collections.Trace2D::empty()
  let dirty : @hashmap.HashMap[K, DirtyDistinctState] = Default::default()
  let wakeups : @collections.WakeupMap[K] = @collections.WakeupMap::empty()
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())

  child.register_outer_start_hook(fn() {
    dirty.clear()
    wakeups.clear()
  })

  child.register_pending_check(fn(j) {
    match wakeups.next_pending_iter() {
      Some(next_iter) => next_iter > j
      None => false
    }
  })

  let node_id = child.register_nested_node(
    "NestedDistinct",
    [input.node_id],
    fn(j) {
      let d12_in = input.slot.val
      let active : @hashset.HashSet[K] = Default::default()
      if wakeups.pop_at(j) is Some(woken) {
        woken.each(fn(k) { active.insert(k) })
      }
      d12_in.each(fn(k, _) { active.insert(k) })
      if active.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[K] = @algebra.ZSet::empty()
      active.each(fn(k) {
        let d12_w = d12_in.weight(k)
        let st = match dirty.get(k) {
          Some(existing) => existing
          None => {
            let u_old_before = if j == 0 {
              0L
            } else {
              trace.prefix_sum_le(k, j - 1)
            }
            for future_j in trace.future_iters_after(k, j) {
              wakeups.schedule(future_j, k)
            }
            let init : DirtyDistinctState = {
              u_old_prev: u_old_before,
              d1_acc: 0L,
              d1_y_prev: 0L,
            }
            dirty.set(k, init)
            init
          }
        }
        let d2_old = trace.weight_at(k, j)
        let u_old = st.u_old_prev + d2_old
        let d1_acc_new = st.d1_acc + d12_w
        let u_new = u_old + d1_acc_new
        let y_old = if u_old > 0L { 1L } else { 0L }
        let y_new = if u_new > 0L { 1L } else { 0L }
        let d1_y = y_new - y_old
        let d12_y = d1_y - st.d1_y_prev
        if d12_y != 0L {
          out.add_weight(k, d12_y)
        }
        st.u_old_prev = u_old
        st.d1_acc = d1_acc_new
        st.d1_y_prev = d1_y
        if d12_w != 0L {
          trace.add_delta(k, j, d12_w)
        }
      })
      out_slot.val = out
    },
    compact_hook=Some(fn() { ignore(trace.maybe_compact()) }),
    live_keys_hook=Some(fn() { trace.total_points() }),
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: child.scope_id(), }
}
