///|
/// Selected SQL parser backend (ADR-007).
/// Day-1 Probe A verified that `moonbit-community/sqlparser@0.5.2` declares `CreateViewStmt`,
/// `SelectStmt`, `SetExpr`, and `SetOperator` as opaque abstract types without field accessors,
/// so `Lite` (zero-dependency EBNF recursive-descent + Pratt parser) serves as the primary parser.
#derive(Eq, @debug.Debug)
pub(all) enum ParserBackend {
  Lite
}

///|
/// Parse a SQL DDL script using the selected parser backend.
pub fn parse_sql_script(
  sql : String,
  backend~ : ParserBackend = Lite,
) -> Array[SqlStmt] raise SqlError {
  match backend {
    Lite => parse_script_lite(sql)
  }
}
