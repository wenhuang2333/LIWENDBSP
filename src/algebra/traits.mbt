///|
/// Default weight type for Z-Sets and DBSP streams.
/// Uses signed 64-bit integers to avoid 32-bit overflow in multi-way joins and dense graph closures.
pub type ZWeight = Int64

///|
/// Overflow error raised when checked weight arithmetic exceeds Int64 bounds.
#derive(Eq, @debug.Debug)
pub suberror WeightOverflowError {
  Overflow(Int64, Int64)
}

///|
pub impl Show for WeightOverflowError with fn output(self, logger) {
  match self {
    Overflow(a, b) => logger.write_string("WeightOverflow(\{a}, \{b})")
  }
}

///|
/// Associative semigroup: combine(combine(a, b), c) == combine(a, combine(b, c)).
/// Drives AggTree's O(log N) non-group aggregations (Min, Max, ArgMin, ArgMax, BitAnd, BitOr, etc.).
pub(open) trait Semigroup {
  fn combine(Self, Self) -> Self
}

///|
/// Monoid: semigroup equipped with an identity element empty().
pub(open) trait Monoid: Semigroup {
  fn empty() -> Self
}

///|
/// Abelian group (commutative group): algebraic foundation of DBSP streams and Z-Sets.
pub(open) trait AddGroup {
  fn zero() -> Self
  fn add_group(Self, Self) -> Self
  fn neg_group(Self) -> Self
  fn is_zero(Self) -> Bool
  fn sub_group(Self, Self) -> Self = _
}

///|
impl AddGroup with fn sub_group(a, b) {
  AddGroup::add_group(a, AddGroup::neg_group(b))
}

///|
/// Ordered commutative weight ring supporting multiplication and sign checks.
pub(open) trait Weight: AddGroup + Eq + Compare {
  fn one() -> Self
  fn mul_weight(Self, Self) -> Self
  fn is_positive(Self) -> Bool
  fn is_negative(Self) -> Bool
}

///|
pub impl AddGroup for Int64 with fn zero() {
  0L
}

///|
pub impl AddGroup for Int64 with fn add_group(a, b) {
  a + b
}

///|
pub impl AddGroup for Int64 with fn neg_group(a) {
  -a
}

///|
pub impl AddGroup for Int64 with fn is_zero(a) {
  a == 0L
}

///|
pub impl Weight for Int64 with fn one() {
  1L
}

///|
pub impl Weight for Int64 with fn mul_weight(a, b) {
  a * b
}

///|
pub impl Weight for Int64 with fn is_positive(a) {
  a > 0L
}

///|
pub impl Weight for Int64 with fn is_negative(a) {
  a < 0L
}

///|
pub impl AddGroup for @bigint.BigInt with fn zero() {
  @bigint.BigInt::from_int(0)
}

///|
pub impl AddGroup for @bigint.BigInt with fn add_group(a, b) {
  a + b
}

///|
pub impl AddGroup for @bigint.BigInt with fn neg_group(a) {
  -a
}

///|
pub impl AddGroup for @bigint.BigInt with fn is_zero(a) {
  a.is_zero()
}

///|
pub impl Weight for @bigint.BigInt with fn one() {
  @bigint.BigInt::from_int(1)
}

///|
pub impl Weight for @bigint.BigInt with fn mul_weight(a, b) {
  a * b
}

///|
pub impl Weight for @bigint.BigInt with fn is_positive(a) {
  a > @bigint.BigInt::from_int(0)
}

///|
pub impl Weight for @bigint.BigInt with fn is_negative(a) {
  a < @bigint.BigInt::from_int(0)
}

///|
/// Multiply two Int64 weights while detecting signed 64-bit overflow.
pub fn checked_mul_weight(
  a : ZWeight,
  b : ZWeight,
) -> ZWeight raise WeightOverflowError {
  if a == 0L || b == 0L {
    return 0L
  }
  if (a == -1L && b == -9223372036854775808L) ||
    (b == -1L && a == -9223372036854775808L) {
    raise Overflow(a, b)
  }
  let res = a * b
  if res / a != b {
    raise Overflow(a, b)
  }
  res
}

///|
/// Add two Int64 weights while detecting signed 64-bit overflow.
pub fn checked_add_weight(
  a : ZWeight,
  b : ZWeight,
) -> ZWeight raise WeightOverflowError {
  let res = a + b
  if (b > 0L && res < a) || (b < 0L && res > a) {
    raise Overflow(a, b)
  }
  res
}
