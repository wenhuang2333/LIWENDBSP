///|
/// P1: Formally specified 1D distinct threshold transition operator H(old_w, delta_w).
pub fn distinct_h_verified(
  old_w : Int64,
  delta_w : Int64,
) -> Int64 where {
  proof_require: old_w >= -4611686018427387904L &&
  old_w <= 4611686018427387903L &&
  delta_w >= -4611686018427387904L &&
  delta_w <= 4611686018427387903L,
  proof_ensure: res => res == expected_h(old_w, delta_w),
} {
  let new_w = old_w + delta_w
  if old_w <= 0L && new_w > 0L {
    1L
  } else if old_w > 0L && new_w <= 0L {
    -1L
  } else {
    0L
  }
}

///|
/// P2: Formally specified 2D NestedDistinct double-difference D₂D₁ transition kernel.
/// Returns (u_old, d1_new, d1_y, d12_y).
pub fn nested_distinct_step_verified(
  u_old_prev : Int64,
  d2_old : Int64,
  d1_acc : Int64,
  d12_w : Int64,
  d1_y_prev : Int64,
) -> (Int64, Int64, Int64, Int64) where {
  proof_require: u_old_prev >= -1000000000000L &&
  u_old_prev <= 1000000000000L &&
  d2_old >= -1000000000000L &&
  d2_old <= 1000000000000L &&
  d1_acc >= -1000000000000L &&
  d1_acc <= 1000000000000L &&
  d12_w >= -1000000000000L &&
  d12_w <= 1000000000000L &&
  d1_y_prev >= -1L &&
  d1_y_prev <= 1L,
  proof_ensure: res => {
    let (u_old, d1_new, d1_y, d12_y) = res
    u_old == u_old_prev + d2_old &&
    d1_new == d1_acc + d12_w &&
    d1_y == ind_pos(u_old + d1_new) - ind_pos(u_old) &&
    d12_y == d1_y - d1_y_prev
  },
} {
  let u_old = u_old_prev + d2_old
  let d1_new = d1_acc + d12_w
  let u_new = u_old + d1_new
  let y_old = if u_old > 0L { 1L } else { 0L }
  let y_new = if u_new > 0L { 1L } else { 0L }
  let d1_y = y_new - y_old
  let d12_y = d1_y - d1_y_prev
  (u_old, d1_new, d1_y, d12_y)
}

///|
/// P3: Formally specified GroupBy presence-separated three-branch emission law.
/// Returns (retract_old_weight, emit_new_weight) where zero-sum active groups remain present.
pub fn group_presence_emit_verified(
  old_presence : Int64,
  new_presence : Int64,
  old_agg : Int64,
  new_agg : Int64,
) -> (Int64, Int64) where {
  proof_ensure: res => {
    let (ret_old, ins_new) = res
    let old_act = expected_group_active(old_presence)
    let new_act = expected_group_active(new_presence)
    if old_agg == new_agg {
      ret_old + ins_new == new_act - old_act
    } else {
      ret_old == -old_act && ins_new == new_act
    }
  },
} {
  let old_active = old_presence > 0L
  let new_active = new_presence > 0L
  if old_active && !new_active {
    (-1L, 0L)
  } else if !old_active && new_active {
    (0L, 1L)
  } else if old_active && new_active && old_agg != new_agg {
    (-1L, 1L)
  } else {
    (0L, 0L)
  }
}

///|
/// P4: Sparse weight normalization kernel enforcing the canonical non-zero invariant.
pub fn sparse_norm_add_verified(
  old_w : Int64,
  delta_w : Int64,
) -> Int64? where {
  proof_require: old_w >= -4611686018427387904L &&
  old_w <= 4611686018427387903L &&
  delta_w >= -4611686018427387904L &&
  delta_w <= 4611686018427387903L,
  proof_ensure: res => {
    match res {
      None => old_w + delta_w == 0L
      Some(v) => v == old_w + delta_w && v != 0L
    }
  },
} {
  let next = old_w + delta_w
  if next == 0L {
    None
  } else {
    Some(next)
  }
}
