///|
/// Errors raised during circuit validation or execution.
#derive(Eq, @debug.Debug)
pub suberror CircuitError {
  /// Nested fixed-point loop exceeded its configured safety iteration cap.
  MaxIterationsExceeded(Int32, Int32)
  /// Circuit graph contains an instantaneous cycle without a causal z⁻¹ delay.
  AlgebraicCycleWithoutDelay(Array[Int32])
  /// Attempted to wire a stream across scopes without delta0 / integrate_inner.
  CrossScopeStreamViolation(Int32, Int32)
  /// Checked weight multiplication or addition overflowed Int64 bounds.
  WeightOverflow(Int32, Int64, Int64)
}

///|
fn format_int_array(arr : Array[Int32]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i, v in arr {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string("\{v}")
  }
  sb.write_char(']')
  sb.to_string()
}

///|
pub impl Show for CircuitError with fn output(self, logger) {
  match self {
    MaxIterationsExceeded(scope_id, limit) =>
      logger.write_string(
        "MaxIterationsExceeded(scope=\{scope_id}, limit=\{limit})",
      )
    AlgebraicCycleWithoutDelay(nodes) =>
      logger.write_string(
        "AlgebraicCycleWithoutDelay(nodes=\{format_int_array(nodes)})",
      )
    CrossScopeStreamViolation(from_s, to_s) =>
      logger.write_string(
        "CrossScopeStreamViolation(from=\{from_s}, to=\{to_s})",
      )
    WeightOverflow(node_id, l, r) =>
      logger.write_string("WeightOverflow(node=\{node_id}, \{l} * \{r})")
  }
}

///|
/// Raise a WeightOverflow error associated with `node_id`.
pub fn raise_weight_overflow(
  node_id : Int32,
  left : Int64,
  right : Int64,
) -> Unit raise CircuitError {
  raise WeightOverflow(node_id, left, right)
}

///|
/// Ensure two streams belong to the same circuit scope.
pub fn assert_same_scope(
  from_scope : Int32,
  to_scope : Int32,
) -> Unit raise CircuitError {
  if from_scope != to_scope {
    raise CrossScopeStreamViolation(from_scope, to_scope)
  }
}
