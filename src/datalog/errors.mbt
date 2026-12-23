///|
/// Errors raised while analyzing or compiling a stratified Datalog program.
#derive(Eq, @debug.Debug)
pub suberror DatalogError {
  /// A cycle in the rule dependency graph contains a non-monotonic negation or aggregate edge.
  StratificationViolation(Array[String], (String, String), String)
  /// Reference to an undeclared relation name.
  UnknownRelation(String)
  /// Attempted to declare two relations with the same name.
  DuplicateRelation(String)
  /// Underlying DBSP circuit build error.
  CircuitBuildError(@circuit.CircuitError)
}

///|
fn fmt_str_array(arr : Array[String]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i, s in arr {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(s)
  }
  sb.write_char(']')
  sb.to_string()
}

///|
pub impl Show for DatalogError with fn output(self, logger) {
  match self {
    StratificationViolation(cycle, edge, reason) =>
      logger.write_string(
        "StratificationViolation: cycle=\{fmt_str_array(cycle)}, offending_edge=(\{edge.0} -> \{edge.1}), reason=\{reason}",
      )
    UnknownRelation(name) => logger.write_string("UnknownRelation: \{name}")
    DuplicateRelation(name) => logger.write_string("DuplicateRelation: \{name}")
    CircuitBuildError(e) =>
      logger.write_string("CircuitBuildError: \{e.to_string()}")
  }
}
