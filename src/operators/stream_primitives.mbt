///|
/// Create a Z-Set input handle and corresponding top-level stream.
/// Pending input deltas are automatically cleared at the end of each `RootCircuit::step()`.
pub fn[K] input_zset(
  circuit : @circuit.RootCircuit,
  name~ : String = "InputZSet",
) -> (@circuit.InputHandle[@algebra.ZSet[K]], @circuit.Stream[@algebra.ZSet[K]]) {
  let pending : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_source_node(name)
  circuit.register_post_step_clear(fn() { pending.val = @algebra.ZSet::empty() })
  ({ pending, node_id, }, { slot: pending, node_id, scope_id: 0, })
}

///|
/// Create an IndexedZSet input handle and stream.
pub fn[K, V] input_indexed_zset(
  circuit : @circuit.RootCircuit,
  name~ : String = "InputIndexedZSet",
) -> (
  @circuit.InputHandle[@algebra.IndexedZSet[K, V]],
  @circuit.Stream[@algebra.IndexedZSet[K, V]],
) {
  let pending : @ref.Ref[@algebra.IndexedZSet[K, V]] = Ref(
    @algebra.IndexedZSet::empty(),
  )
  let node_id = circuit.register_source_node(name)
  circuit.register_post_step_clear(fn() {
    pending.val = @algebra.IndexedZSet::empty()
  })
  ({ pending, node_id, }, { slot: pending, node_id, scope_id: 0, })
}

///|
/// Create an arbitrary scalar input handle and stream (e.g., watermark tick input).
pub fn[T] input_value(
  circuit : @circuit.RootCircuit,
  init : T,
  name~ : String = "InputValue",
) -> (@circuit.InputHandle[T], @circuit.Stream[T]) {
  let pending : @ref.Ref[T] = Ref(init)
  let node_id = circuit.register_source_node(name)
  ({ pending, node_id, }, { slot: pending, node_id, scope_id: 0, })
}

///|
/// Push a delta Z-Set into `handle`, merging with any unstepped delta already queued.
pub fn[K : Eq + Hash] push_zset(
  handle : @circuit.InputHandle[@algebra.ZSet[K]],
  delta : @algebra.ZSet[K],
) -> Unit {
  if delta.is_empty() {
    return
  }
  let cur = handle.pending_ref().val
  if cur.is_empty() {
    handle.pending_ref().val = delta.copy()
  } else {
    cur.add_in_place(delta)
  }
}

///|
/// Attach an output handle reading the latest delta of a Z-Set stream.
pub fn[K] output_zset(
  circuit : @circuit.RootCircuit,
  stream : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.OutputHandle[@algebra.ZSet[K]] {
  let _ = circuit
  { slot: stream.slot, node_id: stream.node_id, }
}

///|
/// Attach an output handle reading the latest delta of any stream.
pub fn[T] output_stream(
  stream : @circuit.Stream[T],
) -> @circuit.OutputHandle[T] {
  { slot: stream.slot, node_id: stream.node_id, }
}

///|
/// Unit delay operator z⁻¹: outputs zero on tick 0 and input[t-1] on tick t > 0.
pub fn[G : @algebra.AddGroup] z1(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[G],
) -> @circuit.Stream[G] {
  let prev : @ref.Ref[G] = Ref(@algebra.AddGroup::zero())
  let out_slot : @ref.Ref[G] = Ref(@algebra.AddGroup::zero())
  let node_id = circuit.register_node("Z1", [input.node_id], fn() {
    out_slot.val = prev.val
    prev.val = input.slot.val
  })
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Integration operator I: accumulates the stream prefix sum I(s)[t] = Σ_{i<=t} s[i].
pub fn[K : Eq + Hash] integrate(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let acc : @algebra.ZSet[K] = @algebra.ZSet::empty()
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Integrate",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if !d.is_empty() {
        acc.add_in_place(d)
      }
      out_slot.val = acc.copy()
    },
    compact_hook=Some(fn() { ignore(acc.maybe_compact()) }),
    live_keys_hook=Some(fn() { acc.length() }),
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Differentiation operator D: emits adjacent-tick difference D(s)[t] = s[t] - s[t-1].
pub fn[K : Eq + Hash] differentiate(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let prev : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Differentiate",
    [input.node_id],
    fn() {
      let cur = input.slot.val
      let diff = cur.sub(prev.val)
      prev.val = cur.copy()
      out_slot.val = diff
    },
    live_keys_hook=Some(fn() { prev.val.length() }),
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Explicit consolidation pass-through (canonical sparsity is already maintained by ZSet).
pub fn[K : Eq + Hash] consolidate(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Consolidate",
    [input.node_id],
    fn() {
      let d = input.slot.val
      ignore(d.maybe_compact())
      out_slot.val = d
    },
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}
