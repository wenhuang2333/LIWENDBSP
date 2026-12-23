///|
test "verified kernels P1-P4 sanity checks" {
  assert_eq(@algebra_proof.distinct_h_verified(0L, 2L), 1L)
  assert_eq(@algebra_proof.distinct_h_verified(2L, -1L), 0L)
  assert_eq(@algebra_proof.distinct_h_verified(1L, -1L), -1L)
  assert_eq(@algebra_proof.distinct_h_verified(-1L, 2L), 1L)

  // Scene 1 step j=1: u_old=2, d1_new=-1, d1_y_prev=-1 -> d12_y=+1!
  let (u_old, d1_new, d1_y, d12_y) = @algebra_proof.nested_distinct_step_verified(
    1L, 1L, -1L, 0L, -1L,
  )
  assert_eq((u_old, d1_new, d1_y, d12_y), (2L, -1L, 0L, 1L))

  // Zero-sum group stays active: presence 2 -> 2, agg 0 -> 0 => (0, 0)
  assert_eq(
    @algebra_proof.group_presence_emit_verified(2L, 2L, 0L, 0L),
    (0L, 0L),
  )
  // Group becomes active with SUM == 0: presence 0 -> 2 => (0, 1)
  assert_eq(
    @algebra_proof.group_presence_emit_verified(0L, 2L, 0L, 0L),
    (0L, 1L),
  )
  // Group changes agg 5 -> 0 while active => (-1, 1)
  assert_eq(
    @algebra_proof.group_presence_emit_verified(2L, 2L, 5L, 0L),
    (-1L, 1L),
  )

  assert_eq(@algebra_proof.sparse_norm_add_verified(5L, -5L), None)
  assert_eq(@algebra_proof.sparse_norm_add_verified(5L, -2L), Some(3L))
}
