///|
test "wbtest: ZSet 4x hysteresis compaction resets peak_len" {
  let z : ZSet[Int32] = ZSet::empty()
  for i = 0; i < 100; i = i + 1 {
    z.add_weight(i, 1L)
  }
  assert_eq(z.peak_len, 100)
  // Deleting down to 50 should NOT trigger 4x compaction
  for i = 0; i < 50; i = i + 1 {
    z.add_weight(i, -1L)
  }
  assert_false(z.maybe_compact())
  assert_eq(z.peak_len, 100)
  // Deleting down to 25 (<= 100/4) MUST trigger compaction
  for i = 50; i < 75; i = i + 1 {
    z.add_weight(i, -1L)
  }
  assert_true(z.maybe_compact())
  assert_eq(z.peak_len, 25)
  assert_eq(z.length(), 25)
  assert_true(z.check_sparse_invariant())
}

///|
test "wbtest: IndexedZSet double-level 4x compaction" {
  let idx : IndexedZSet[Int32, Int32] = IndexedZSet::empty()
  for k = 0; k < 80; k = k + 1 {
    idx.add_kv(k, 1, 1L)
  }
  assert_eq(idx.peak_buckets, 80)
  for k = 0; k < 70; k = k + 1 {
    idx.add_kv(k, 1, -1L)
  }
  idx.maybe_compact()
  assert_eq(idx.peak_buckets, 10)
  assert_eq(idx.bucket_count(), 10)
  assert_true(idx.check_sparse_invariant())
}
