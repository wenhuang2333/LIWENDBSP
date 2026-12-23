///|
/// Source location span (1-based line and column) for structured SQL diagnostics.
#derive(Eq, @debug.Debug)
pub(all) struct SourceSpan {
  line : Int32
  col : Int32
  length : Int32
}

///|
/// Default zero-length span used when location is unavailable.
pub fn SourceSpan::empty() -> SourceSpan {
  { line: 1, col: 1, length: 0, }
}

///|
/// Structured SQL compilation and runtime diagnostic error.
#derive(Eq, @debug.Debug)
pub suberror SqlError {
  /// Lex or parse syntax error (`SQL-E101`).
  SyntaxError(SourceSpan, String)
  /// Reference to an undeclared table or view (`SQL-E201`).
  UnknownTableOrView(SourceSpan, String)
  /// Reference to an undeclared column (`SQL-E202`).
  UnknownColumn(SourceSpan, String?, String)
  /// Unqualified column name matched multiple tables (`SQL-E203`).
  AmbiguousColumn(SourceSpan, String, Array[String])
  /// Incompatible operand or column types (`SQL-E301`).
  TypeMismatch(SourceSpan, String, String)
  /// SELECT expression references a non-grouped column outside an aggregate (`SQL-E302`).
  NonGroupByColumn(SourceSpan, String)
  /// Recursive CTE violates stratification (`SQL-E406`).
  NonStratifiableRecursion(SourceSpan, Array[String])
  /// Valid SQL outside v0.1 IVM whitelist (`SQL-E401`..`SQL-E408`).
  UnsupportedFeature(SourceSpan, String, String, String)
  /// Underlying DBSP circuit error.
  CircuitBuildError(@circuit.CircuitError)
}

///|
/// Return the canonical diagnostic error code (e.g., `SQL-E401`).
pub fn SqlError::code(self : SqlError) -> String {
  match self {
    SyntaxError(_, _) => "SQL-E101"
    UnknownTableOrView(_, _) => "SQL-E201"
    UnknownColumn(_, _, _) => "SQL-E202"
    AmbiguousColumn(_, _, _) => "SQL-E203"
    TypeMismatch(_, _, _) => "SQL-E301"
    NonGroupByColumn(_, _) => "SQL-E302"
    NonStratifiableRecursion(_, _) => "SQL-E406"
    UnsupportedFeature(_, code, _, _) => code
    CircuitBuildError(_) => "SQL-E500"
  }
}

///|
/// Return the source span associated with this error.
pub fn SqlError::span(self : SqlError) -> SourceSpan {
  match self {
    SyntaxError(s, _) => s
    UnknownTableOrView(s, _) => s
    UnknownColumn(s, _, _) => s
    AmbiguousColumn(s, _, _) => s
    TypeMismatch(s, _, _) => s
    NonGroupByColumn(s, _) => s
    NonStratifiableRecursion(s, _) => s
    UnsupportedFeature(s, _, _, _) => s
    CircuitBuildError(_) => SourceSpan::empty()
  }
}

///|
pub impl Show for SqlError with fn output(self, logger) {
  let sp = self.span()
  let code = self.code()
  let msg = match self {
    SyntaxError(_, m) => m
    UnknownTableOrView(_, name) => "unknown table or view '\{name}'"
    UnknownColumn(_, tbl, col) =>
      match tbl {
        Some(t) => "unknown column '\{t}.\{col}'"
        None => "unknown column '\{col}'"
      }
    AmbiguousColumn(_, col, _) => "ambiguous column '\{col}'"
    TypeMismatch(_, exp, act) => "type mismatch: expected \{exp}, got \{act}"
    NonGroupByColumn(_, col) =>
      "column '\{col}' must appear in GROUP BY or inside an aggregate"
    NonStratifiableRecursion(_, _) =>
      "recursive CTE contains non-stratifiable negation or aggregation"
    UnsupportedFeature(_, _, feat, hint) =>
      "unsupported feature '\{feat}'. Hint: \{hint}"
    CircuitBuildError(e) => e.to_string()
  }
  logger.write_string("[\{code}] line \{sp.line}, col \{sp.col}: \{msg}")
}
