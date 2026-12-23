///|
/// 1D incremental Distinct operator implementing the exact threshold transition H(i, d):
///   +1 if old <= 0 and new > 0
///   -1 if old > 0  and new <= 0
///    0 otherwise
pub fn[K : Eq + Hash] distinct(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let acc : @algebra.ZSet[K] = @algebra.ZSet::empty()
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Distinct",
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[K] = @algebra.ZSet::with_capacity(delta.length())
      delta.each(fn(k, dw) {
        let old_w = acc.weight(k)
        let new_w = old_w + dw
        if old_w <= 0L && new_w > 0L {
          out.add_weight(k, 1L)
        } else if old_w > 0L && new_w <= 0L {
          out.add_weight(k, -1L)
        }
        acc.add_weight(k, dw)
      })
      out_slot.val = out
    },
    compact_hook=Some(fn() { ignore(acc.maybe_compact()) }),
    live_keys_hook=Some(fn() { acc.length() }),
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}
