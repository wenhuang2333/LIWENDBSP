///|
/// Zero-cost unit semigroup used when AggTree only serves Min/Max/Median/TopK.
#derive(Eq, @debug.Debug)
pub(all) struct UnitSemigroup(Unit)

///|
pub impl @algebra.Semigroup for UnitSemigroup with fn combine(_, _) {
  UnitSemigroup(())
}

///|
pub impl @algebra.Monoid for UnitSemigroup with fn empty() {
  UnitSemigroup(())
}

///|
/// Minimum semigroup wrapper for ordered values.
#derive(Eq, @debug.Debug)
pub(all) struct MinSemigroup[V](V)

///|
pub impl[V : Compare] @algebra.Semigroup for MinSemigroup[V] with fn combine(
  a,
  b,
) {
  if a.0 <= b.0 {
    a
  } else {
    b
  }
}

///|
/// Maximum semigroup wrapper for ordered values.
#derive(Eq, @debug.Debug)
pub(all) struct MaxSemigroup[V](V)

///|
pub impl[V : Compare] @algebra.Semigroup for MaxSemigroup[V] with fn combine(
  a,
  b,
) {
  if a.0 >= b.0 {
    a
  } else {
    b
  }
}

///|
/// ArgMin semigroup selecting the key carrying the smallest value (tie-breaking on smaller key).
#derive(Eq, @debug.Debug)
pub(all) struct ArgMinSemigroup[K, V]((K, V))

///|
pub impl[K : Compare, V : Compare] @algebra.Semigroup for ArgMinSemigroup[K, V] with fn combine(
  a,
  b,
) {
  let c = a.0.1.compare(b.0.1)
  if c < 0 || (c == 0 && a.0.0 <= b.0.0) {
    a
  } else {
    b
  }
}

///|
/// ArgMax semigroup selecting the key carrying the largest value (tie-breaking on smaller key).
#derive(Eq, @debug.Debug)
pub(all) struct ArgMaxSemigroup[K, V]((K, V))

///|
pub impl[K : Compare, V : Compare] @algebra.Semigroup for ArgMaxSemigroup[K, V] with fn combine(
  a,
  b,
) {
  let c = a.0.1.compare(b.0.1)
  if c > 0 || (c == 0 && a.0.0 <= b.0.0) {
    a
  } else {
    b
  }
}

///|
/// Bitwise AND semigroup over 64-bit integers.
#derive(Eq, @debug.Debug)
pub(all) struct BitAndSemigroup(Int64)

///|
pub impl @algebra.Semigroup for BitAndSemigroup with fn combine(a, b) {
  BitAndSemigroup(a.0 & b.0)
}

///|
/// Bitwise OR semigroup over 64-bit integers.
#derive(Eq, @debug.Debug)
pub(all) struct BitOrSemigroup(Int64)

///|
pub impl @algebra.Semigroup for BitOrSemigroup with fn combine(a, b) {
  BitOrSemigroup(a.0 | b.0)
}
