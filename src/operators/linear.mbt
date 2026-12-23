///|
/// Stateless linear filter retaining only keys satisfying `pred`.
pub fn[K : Eq + Hash] filter(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
  pred : (K) -> Bool,
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Filter",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = d.filter(pred)
      }
    },
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Stateless linear map projecting each tuple via `f` and canceling colliding weights.
pub fn[K, K2 : Eq + Hash] map(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
  f : (K) -> K2,
) -> @circuit.Stream[@algebra.ZSet[K2]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K2]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Map",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = d.map(f)
      }
    },
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Stateless linear flat-map expanding each tuple into weighted output tuples.
pub fn[K, K2 : Eq + Hash] flat_map(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
  f : (K) -> Array[(K2, @algebra.ZWeight)],
) -> @circuit.Stream[@algebra.ZSet[K2]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K2]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "FlatMap",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = d.flat_map(f)
      }
    },
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Stateless indexing operator transforming `ZSet[T]` into `IndexedZSet[K, V]`.
pub fn[T, K : Eq + Hash, V : Eq + Hash] map_index(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[T]],
  key_fn : (T) -> K,
  val_fn : (T) -> V,
) -> @circuit.Stream[@algebra.IndexedZSet[K, V]] {
  let out_slot : @ref.Ref[@algebra.IndexedZSet[K, V]] = Ref(
    @algebra.IndexedZSet::empty(),
  )
  let node_id = circuit.register_node(
    "MapIndex",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.IndexedZSet::empty()
        return
      }
      let out : @algebra.IndexedZSet[K, V] = @algebra.IndexedZSet::empty()
      d.each(fn(item, w) { out.add_kv(key_fn(item), val_fn(item), w) })
      out_slot.val = out
    },
    metrics_hook=Some(fn() {
      (input.slot.val.length(), out_slot.val.total_entries())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Shared arrangement handle holding both the per-tick IndexedZSet delta stream
/// and a single shared persistent cumulative `IndexedZSet` snapshot reused across joins.
pub struct Arrangement[K, V] {
  delta_stream : @circuit.Stream[@algebra.IndexedZSet[K, V]]
  state : @algebra.IndexedZSet[K, V]
  key_tag : String
}

///|
/// Construct or reuse a cached SharedIndex arrangement keyed by `(source_node_id, key_tag)`.
/// Multiple downstream joins referencing the same source stream and `key_tag` share a single
/// persistent `IndexedZSet` state, avoiding duplicate memory and maintenance work.
pub fn[T, K : Eq + Hash, V : Eq + Hash] arrange_by(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[T]],
  key_tag : String,
  key_fn : (T) -> K,
  val_fn : (T) -> V,
  shared_registry : @hashmap.HashMap[(Int32, String), Arrangement[K, V]],
) -> Arrangement[K, V] {
  let cache_key = (input.node_id, key_tag)
  if shared_registry.get(cache_key) is Some(existing) {
    circuit.record_shared_hit()
    return existing
  }
  let state : @algebra.IndexedZSet[K, V] = @algebra.IndexedZSet::empty()
  let out_slot : @ref.Ref[@algebra.IndexedZSet[K, V]] = Ref(
    @algebra.IndexedZSet::empty(),
  )
  let node_id = circuit.register_node(
    "Arrange(\{key_tag})",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.IndexedZSet::empty()
        return
      }
      let out : @algebra.IndexedZSet[K, V] = @algebra.IndexedZSet::empty()
      d.each(fn(item, w) {
        let k = key_fn(item)
        let v = val_fn(item)
        out.add_kv(k, v, w)
        state.add_kv(k, v, w)
      })
      out_slot.val = out
    },
    compact_hook=Some(fn() { state.maybe_compact() }),
    live_keys_hook=Some(fn() { state.total_entries() }),
    metrics_hook=Some(fn() {
      (input.slot.val.length(), out_slot.val.total_entries())
    }),
  )
  circuit.register_arrangement(input.node_id, key_tag, node_id)
  let arr : Arrangement[K, V] = {
    delta_stream: { slot: out_slot, node_id, scope_id: 0, },
    state,
    key_tag,
  }
  shared_registry.set(cache_key, arr)
  arr
}

///|
/// Join two shared arrangements, maintaining zero duplicate join-side index copies.
/// NOTE: Since `arr.state` is already updated during `Arrange` prior to this node,
/// this operator maintains only a tiny per-tick delta subtraction for `z⁻¹I(A)` via `prev`.
pub fn[K : Eq + Hash, VA : Eq + Hash, VB, R : Eq + Hash] join_arrangements(
  circuit : @circuit.RootCircuit,
  left : Arrangement[K, VA],
  right : Arrangement[K, VB],
  combine : (K, VA, VB) -> R,
) -> @circuit.Stream[@algebra.ZSet[R]] {
  let out_slot : @ref.Ref[@algebra.ZSet[R]] = Ref(@algebra.ZSet::empty())
  let mut my_node_id = -1
  my_node_id = circuit.register_node(
    "JoinShared",
    [left.delta_stream.node_id, right.delta_stream.node_id],
    () => {
      let da = left.delta_stream.slot.val
      let db = right.delta_stream.slot.val
      if da.is_empty() && db.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[R] = @algebra.ZSet::empty()
      let mut ovf : (Int64, Int64)? = None
      // ΔA ⋈ I(B)[t]
      if !da.is_empty() {
        da.each_bucket(fn(k, b_da) {
          if right.state.get_bucket(k) is Some(b_b) {
            b_da.each(fn(va, wa) {
              b_b.each(fn(vb, wb) {
                let w = @algebra.checked_mul_weight(wa, wb) catch {
                  Overflow(l, r) => {
                    ovf = Some((l, r))
                    0L
                  }
                }
                if w != 0L {
                  out.add_weight(combine(k, va, vb), w)
                }
              })
            })
          }
        })
      }
      if ovf is Some((l, r)) {
        @circuit.raise_weight_overflow(my_node_id, l, r)
      }
      // (I(A)[t] - ΔA) ⋈ ΔB  = z⁻¹I(A)[t] ⋈ ΔB
      if !db.is_empty() {
        db.each_bucket(fn(k, b_db) {
          if left.state.get_bucket(k) is Some(b_a) {
            let opt_da = da.get_bucket(k)
            b_a.each(fn(va, wa_curr) {
              let wa_prev = match opt_da {
                None => wa_curr
                Some(b_da) => wa_curr - b_da.weight(va)
              }
              if wa_prev != 0L {
                b_db.each(fn(vb, wb) {
                  let w = @algebra.checked_mul_weight(wa_prev, wb) catch {
                    Overflow(l, r) => {
                      ovf = Some((l, r))
                      0L
                    }
                  }
                  if w != 0L {
                    out.add_weight(combine(k, va, vb), w)
                  }
                })
              }
            })
          }
          // Also handle keys that were completely deleted from A in this tick!
          if da.get_bucket(k) is Some(b_da) {
            b_da.each(fn(va, dwa) {
              let curr = left.state.weight(k, va)
              if curr == 0L {
                let wa_prev = -dwa
                b_db.each(fn(vb, wb) {
                  let w = @algebra.checked_mul_weight(wa_prev, wb) catch {
                    Overflow(l, r) => {
                      ovf = Some((l, r))
                      0L
                    }
                  }
                  if w != 0L {
                    out.add_weight(combine(k, va, vb), w)
                  }
                })
              }
            })
          }
        })
      }
      if ovf is Some((l, r)) {
        @circuit.raise_weight_overflow(my_node_id, l, r)
      }
      out_slot.val = out
    },
    metrics_hook=Some(fn() {
      (
        left.delta_stream.slot.val.total_entries() +
        right.delta_stream.slot.val.total_entries(),
        out_slot.val.length(),
      )
    }),
  )
  { slot: out_slot, node_id: my_node_id, scope_id: 0, }
}

///|
/// Flatten an `IndexedZSet[K, V]` stream into a `ZSet[(K, V)]` stream.
pub fn[K : Eq + Hash, V : Eq + Hash] flatten(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[(K, V)]] {
  let out_slot : @ref.Ref[@algebra.ZSet[(K, V)]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Flatten",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = d.flatten()
      }
    },
    metrics_hook=Some(fn() {
      (input.slot.val.total_entries(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Project an `IndexedZSet[K, V]` stream down to a key multiplicity `ZSet[K]` stream.
pub fn[K : Eq + Hash, V] project_keys(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.IndexedZSet[K, V]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "ProjectKeys",
    [input.node_id],
    fn() {
      let d = input.slot.val
      if d.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = d.keys_zset()
      }
    },
    metrics_hook=Some(fn() {
      (input.slot.val.total_entries(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Linear negation operator negating all tuple weights.
pub fn[K : Eq + Hash] neg(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node("Neg", [input.node_id], fn() {
    let d = input.slot.val
    if d.is_empty() {
      out_slot.val = @algebra.ZSet::empty()
    } else {
      out_slot.val = d.neg()
    }
  })
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Linear stream addition (SQL UNION ALL).
pub fn[K : Eq + Hash] add(
  circuit : @circuit.RootCircuit,
  left : @circuit.Stream[@algebra.ZSet[K]],
  right : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Add",
    [left.node_id, right.node_id],
    fn() {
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
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Linear stream subtraction.
pub fn[K : Eq + Hash] sub(
  circuit : @circuit.RootCircuit,
  left : @circuit.Stream[@algebra.ZSet[K]],
  right : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node(
    "Sub",
    [left.node_id, right.node_id],
    fn() {
      let a = left.slot.val
      let b = right.slot.val
      if a.is_empty() && b.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
      } else {
        out_slot.val = a.sub(b)
      }
    },
    metrics_hook=Some(fn() {
      (left.slot.val.length() + right.slot.val.length(), out_slot.val.length())
    }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// Linear scalar weight multiplication.
pub fn[K : Eq + Hash] scale(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[K]],
  factor : @algebra.ZWeight,
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let out_slot : @ref.Ref[@algebra.ZSet[K]] = Ref(@algebra.ZSet::empty())
  let node_id = circuit.register_node("Scale", [input.node_id], fn() {
    out_slot.val = input.slot.val.scale(factor)
  })
  { slot: out_slot, node_id, scope_id: 0, }
}
