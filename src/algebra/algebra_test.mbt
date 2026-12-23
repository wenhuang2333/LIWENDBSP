///|
test "zset basic sparse operations and cancellation" {
  let z = @algebra.ZSet::from_array([
    ("a", 2L),
    ("b", -1L),
    ("a", -2L),
    ("c", 0L),
  ])
  assert_true(z.check_sparse_invariant())
  assert_eq(z.length(), 1)
  assert_eq(z.weight("a"), 0L)
  assert_eq(z.weight("b"), -1L)
  assert_eq(z.weight("c"), 0L)
  assert_eq(z.to_sorted_array(), [("b", -1L)])
}

///|
test "zset group axioms and algebraic operations" {
  let a = @algebra.ZSet::from_array([(1, 3L), (2, -2L), (3, 1L)])
  let b = @algebra.ZSet::from_array([(2, 2L), (3, 4L), (4, -5L)])
  let empty : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
  assert_true(a + b == b + a)
  assert_true(a + empty == a)
  assert_true(a + -a == empty)
  assert_true((a - a).is_empty())
  assert_true(a.scale(0L) == empty)
  assert_true(a.scale(2L) == a + a)
  assert_eq(a.filter(fn(k) { k % 2 == 1 }).to_sorted_array(), [(1, 3L), (3, 1L)])
  assert_eq(a.map(fn(k) { k % 2 }).to_sorted_array(), [(0, -2L), (1, 4L)])
  assert_eq(a.distinct_batch().to_sorted_array(), [(1, 1L), (3, 1L)])
}

///|
test "checked_mul_weight and checked_add_weight detect overflow" {
  assert_eq(@algebra.checked_mul_weight(6L, 7L), 42L)
  assert_eq(@algebra.checked_mul_weight(0L, 9223372036854775807L), 0L)
  let mut mul_overflow = false
  let _ = @algebra.checked_mul_weight(9223372036854775807L, 2L) catch {
    Overflow(_, _) => {
      mul_overflow = true
      0L
    }
  }
  assert_true(mul_overflow)
  let mut min_neg_overflow = false
  let _ = @algebra.checked_mul_weight(-9223372036854775808L, -1L) catch {
    Overflow(_, _) => {
      min_neg_overflow = true
      0L
    }
  }
  assert_true(min_neg_overflow)
  let mut add_overflow = false
  let _ = @algebra.checked_add_weight(9223372036854775807L, 1L) catch {
    Overflow(_, _) => {
      add_overflow = true
      0L
    }
  }
  assert_true(add_overflow)
}

///|
test "zset_w supports arbitrary precision BigInt weights" {
  let big = @string.parse_bigint("100000000000000000000")
  let neg_big = -big
  let z = @algebra.ZSetW::from_array([("x", big), ("y", big)])
  assert_true(z.check_sparse_invariant())
  z.add_weight("x", neg_big)
  assert_eq(z.length(), 1)
  assert_eq(z.weight("x"), @bigint.BigInt::from_int(0))
  assert_eq(z.weight("y"), big)
  assert_true(z.distinct_batch().weight("y") == @bigint.BigInt::from_int(1))
}

///|
test "indexed_zset double-level sparse invariant" {
  let idx : @algebra.IndexedZSet[String, Int32] = @algebra.IndexedZSet::empty()
  idx.add_kv("k1", 10, 2L)
  idx.add_kv("k1", 20, 1L)
  idx.add_kv("k2", 30, 1L)
  assert_true(idx.check_sparse_invariant())
  assert_eq(idx.bucket_count(), 2)
  assert_eq(idx.total_entries(), 3)
  idx.add_kv("k2", 30, -1L)
  assert_eq(idx.bucket_count(), 1)
  assert_eq(idx.total_entries(), 2)
  assert_true(idx.get_bucket("k2") is None)
  assert_eq(idx.flatten().to_sorted_array(), [
    (("k1", 10), 2L),
    (("k1", 20), 1L),
  ])
  assert_eq(idx.keys_zset().to_sorted_array(), [("k1", 3L)])
  assert_true(idx.check_sparse_invariant())
}

///|
test "ord_zset and ord_indexed_zset ordering and pop_before" {
  let oz = @algebra.OrdZSet::from_array([
    (30, 1L),
    (10, 2L),
    (20, -1L),
    (20, 1L),
  ])
  assert_true(oz.check_sparse_invariant())
  assert_eq(oz.to_sorted_array(), [(10, 2L), (30, 1L)])
  assert_eq(oz.first(), Some((10, 2L)))
  assert_eq(oz.last(), Some((30, 1L)))
  let oidx : @algebra.OrdIndexedZSet[Int32, String] = @algebra.OrdIndexedZSet::empty()
  oidx.add_kv(1, "a", 1L)
  oidx.add_kv(5, "b", 2L)
  oidx.add_kv(10, "c", 1L)
  let popped = oidx.pop_before(6)
  assert_eq(popped.length(), 2)
  assert_eq(oidx.bucket_count(), 1)
  assert_eq(oidx.total_entries(), 1)
  assert_true(oidx.check_sparse_invariant())
}

///|
test "quickcheck Q01: ZSet abelian group laws and sparse invariant" {
  @quickcheck.check(
    fn(items : Array[(Int32, Int64)]) {
      let a = @algebra.ZSet::empty()
      let b = @algebra.ZSet::empty()
      let c = @algebra.ZSet::empty()
      for i, item in items {
        let k = item.0 % 7
        let w = item.1 % 5L
        if i % 3 == 0 {
          a.add_weight(k, w)
        } else if i % 3 == 1 {
          b.add_weight(k, w)
        } else {
          c.add_weight(k, w)
        }
      }
      let empty : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      a.check_sparse_invariant() &&
      b.check_sparse_invariant() &&
      c.check_sparse_invariant() &&
      a + b == b + a &&
      a + b + c == a + (b + c) &&
      a + empty == a &&
      a + -a == empty
    },
    count=500U,
  )
}

///|
test "quickcheck Q02: IndexedZSet isomorphism with flattened ZSet" {
  @quickcheck.check(
    fn(items : Array[(Int32, Int32, Int64)]) {
      let idx : @algebra.IndexedZSet[Int32, Int32] = @algebra.IndexedZSet::empty()
      let flat : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      for item in items {
        let k = item.0 % 5
        let v = item.1 % 5
        let w = item.2 % 4L
        idx.add_kv(k, v, w)
        flat.add_weight((k, v), w)
      }
      idx.check_sparse_invariant() &&
      flat.check_sparse_invariant() &&
      idx.flatten() == flat
    },
    count=500U,
  )
}
