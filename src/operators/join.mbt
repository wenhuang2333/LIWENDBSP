///|
/// Two-probe bilinear incremental equi-join:
///   Δ(A ⋈ B) = ΔA ⋈ I(B)[t] + z⁻¹I(A)[t] ⋈ ΔB
/// Protects against 64-bit multiplicity overflow via `checked_mul_weight`.
pub fn[K : Eq + Hash, VA : Eq + Hash, VB : Eq + Hash, R : Eq + Hash] join(
  circuit : @circuit.RootCircuit,
  left : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  right : @circuit.Stream[@algebra.IndexedZSet[K, VB]],
  combine : (K, VA, VB) -> R,
) -> @circuit.Stream[@algebra.ZSet[R]] {
  let acc_a : @algebra.IndexedZSet[K, VA] = @algebra.IndexedZSet::empty()
  let acc_b : @algebra.IndexedZSet[K, VB] = @algebra.IndexedZSet::empty()
  let out_slot : @ref.Ref[@algebra.ZSet[R]] = Ref(@algebra.ZSet::empty())
  let mut my_node_id = -1
  my_node_id = circuit.register_node(
    "Join",
    [left.node_id, right.node_id],
    () => {
      let da = left.slot.val
      let db = right.slot.val
      if da.is_empty() && db.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[R] = @algebra.ZSet::empty()
      let mut ovf : (Int64, Int64)? = None
      // Step 1: advance acc_b to I(B)[t]
      if !db.is_empty() {
        acc_b.add_in_place(db)
      }
      // Step 2: probe ΔA ⋈ I(B)[t]
      if !da.is_empty() {
        da.each_bucket(fn(k, b_da) {
          if acc_b.get_bucket(k) is Some(b_b) {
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
      // Step 3: probe z⁻¹I(A)[t] ⋈ ΔB (acc_a still holds I(A)[t-1])
      if !db.is_empty() {
        db.each_bucket(fn(k, b_db) {
          if acc_a.get_bucket(k) is Some(b_a) {
            b_db.each(fn(vb, wb) {
              b_a.each(fn(va, wa) {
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
      // Step 4: advance acc_a to I(A)[t]
      if !da.is_empty() {
        acc_a.add_in_place(da)
      }
      out_slot.val = out
    },
    compact_hook=Some(fn() {
      acc_a.maybe_compact()
      acc_b.maybe_compact()
    }),
    live_keys_hook=Some(fn() { acc_a.total_entries() + acc_b.total_entries() }),
    metrics_hook=Some(fn() {
      (
        left.slot.val.total_entries() + right.slot.val.total_entries(),
        out_slot.val.length(),
      )
    }),
  )
  { slot: out_slot, node_id: my_node_id, scope_id: 0, }
}

///|
/// Algebraic incremental semi-join: A ⋉ B = A ⋈ distinct(π_K(B)).
/// Preserves left multiplicities while checking only presence of keys in right.
pub fn[K : Eq + Hash, VA : Eq + Hash] semi_join(
  circuit : @circuit.RootCircuit,
  left_idx : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  right_keys : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[(K, VA)]] {
  let r_distinct = distinct(circuit, right_keys)
  let r_unit = map_index(circuit, r_distinct, fn(k) { k }, fn(_) { () })
  join(circuit, left_idx, r_unit, fn(k, va, _) { (k, va) })
}

///|
/// Algebraic incremental antijoin: A ▷ B = A - (A ⋉ B).
pub fn[K : Eq + Hash, VA : Eq + Hash] antijoin(
  circuit : @circuit.RootCircuit,
  left_idx : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  right_keys : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[(K, VA)]] {
  let left_flat = flatten(circuit, left_idx)
  let semi = semi_join(circuit, left_idx, right_keys)
  sub(circuit, left_flat, semi)
}

///|
/// Algebraic incremental LEFT OUTER JOIN:
///   (A ⋈ B) + ((A ▷ π_K(B)) × {NULL_B})
pub fn[K : Eq + Hash, VA : Eq + Hash, VB : Eq + Hash, R : Eq + Hash] left_join(
  circuit : @circuit.RootCircuit,
  left_idx : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  right_idx : @circuit.Stream[@algebra.IndexedZSet[K, VB]],
  combine_match : (K, VA, VB) -> R,
  combine_null : (K, VA) -> R,
) -> @circuit.Stream[@algebra.ZSet[R]] {
  let matched = join(circuit, left_idx, right_idx, combine_match)
  let right_keys = project_keys(circuit, right_idx)
  let unmatched = map(circuit, antijoin(circuit, left_idx, right_keys), fn(p) {
    combine_null(p.0, p.1)
  })
  add(circuit, matched, unmatched)
}

///|
/// Algebraic incremental FULL OUTER JOIN:
///   (A ⋈ B) + (A ▷ B)×{NULL_B} + {NULL_A}×(B ▷ A)
pub fn[K : Eq + Hash, VA : Eq + Hash, VB : Eq + Hash, R : Eq + Hash] full_outer_join(
  circuit : @circuit.RootCircuit,
  left_idx : @circuit.Stream[@algebra.IndexedZSet[K, VA]],
  right_idx : @circuit.Stream[@algebra.IndexedZSet[K, VB]],
  combine_match : (K, VA, VB) -> R,
  combine_left_only : (K, VA) -> R,
  combine_right_only : (K, VB) -> R,
) -> @circuit.Stream[@algebra.ZSet[R]] {
  let lj = left_join(
    circuit, left_idx, right_idx, combine_match, combine_left_only,
  )
  let left_keys = project_keys(circuit, left_idx)
  let right_only = map(circuit, antijoin(circuit, right_idx, left_keys), fn(p) {
    combine_right_only(p.0, p.1)
  })
  add(circuit, lj, right_only)
}

///|
/// Set union: distinct(A + B).
pub fn[K : Eq + Hash] union_distinct(
  circuit : @circuit.RootCircuit,
  left : @circuit.Stream[@algebra.ZSet[K]],
  right : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  distinct(circuit, add(circuit, left, right))
}

///|
/// Set difference (SQL EXCEPT): distinct(A) ▷ distinct(B).
pub fn[K : Eq + Hash] except_distinct(
  circuit : @circuit.RootCircuit,
  left : @circuit.Stream[@algebra.ZSet[K]],
  right : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let da = distinct(circuit, left)
  let da_idx = map_index(circuit, da, fn(k) { k }, fn(_) { () })
  let anti = antijoin(circuit, da_idx, right)
  map(circuit, anti, fn(p) { p.0 })
}

///|
/// Set intersection (SQL INTERSECT): distinct(A) ⋈ distinct(B).
pub fn[K : Eq + Hash] intersect_distinct(
  circuit : @circuit.RootCircuit,
  left : @circuit.Stream[@algebra.ZSet[K]],
  right : @circuit.Stream[@algebra.ZSet[K]],
) -> @circuit.Stream[@algebra.ZSet[K]] {
  let da = distinct(circuit, left)
  let da_idx = map_index(circuit, da, fn(k) { k }, fn(_) { () })
  let semi = semi_join(circuit, da_idx, right)
  map(circuit, semi, fn(p) { p.0 })
}
