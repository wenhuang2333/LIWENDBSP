///|
/// Column definition in a CREATE TABLE statement.
#derive(Eq, @debug.Debug)
pub(all) struct ColDef {
  name : String
  col_type : SqlType
}

///|
/// CREATE TABLE DDL node.
#derive(Eq, @debug.Debug)
pub(all) struct CreateTableDef {
  name : String
  columns : Array[ColDef]
}

///|
/// CREATE [MATERIALIZED] VIEW DDL node.
#derive(Eq, @debug.Debug)
pub(all) struct CreateViewDef {
  name : String
  query : SqlQuery
  window_seconds : Int64?
}

///|
/// Top-level SQL statement in a script.
#derive(Eq, @debug.Debug)
pub(all) enum SqlStmt {
  CreateTable(CreateTableDef)
  CreateView(CreateViewDef)
}

///|
/// Complete SQL query with optional WITH [RECURSIVE], set expression, ORDER BY, and LIMIT.
#derive(Eq, @debug.Debug)
pub(all) struct SqlQuery {
  with_clause : WithClause?
  body : SetExpr
  order_by : Array[OrderByItem]
  limit : Int32?
  span : SourceSpan
}

///|
/// WITH [RECURSIVE] common table expression clause.
#derive(Eq, @debug.Debug)
pub(all) struct WithClause {
  recursive : Bool
  ctes : Array[CteDef]
}

///|
/// Single CTE definition.
#derive(Eq, @debug.Debug)
pub(all) struct CteDef {
  name : String
  columns : Array[String]?
  query : SetExpr
  span : SourceSpan
}

///|
/// Set operation kind connecting two SELECT cores.
#derive(Eq, @debug.Debug)
pub(all) enum SetOp {
  UnionAll
  Union
  Except
  Intersect
}

///|
/// Set expression tree.
#derive(Eq, @debug.Debug)
pub(all) enum SetExpr {
  Select(SelectCore)
  SetOpExpr(SetOp, SetExpr, SetExpr, SourceSpan)
}

///|
/// Core SELECT block.
#derive(Eq, @debug.Debug)
pub(all) struct SelectCore {
  distinct : Bool
  items : Array[SelectItem]
  from : TableRef?
  joins : Array[JoinClause]
  where_clause : SqlExpr?
  group_by : Array[SqlExpr]
  having : SqlExpr?
  span : SourceSpan
}

///|
/// Projection item inside SELECT.
#derive(Eq, @debug.Debug)
pub(all) enum SelectItem {
  Wildcard
  TableWildcard(String)
  ExprItem(SqlExpr, String?)
}

///|
/// FROM / JOIN table reference.
#derive(Eq, @debug.Debug)
pub(all) enum TableRef {
  Table(String, String?, SourceSpan)
  Subquery(SqlQuery, String, SourceSpan)
}

///|
/// Join type.
#derive(Eq, @debug.Debug)
pub(all) enum JoinKind {
  Inner
  Left
  Full
  Cross
}

///|
/// JOIN clause attached to a FROM table reference.
#derive(Eq, @debug.Debug)
pub(all) struct JoinClause {
  kind : JoinKind
  table : TableRef
  on_expr : SqlExpr?
  span : SourceSpan
}

///|
/// ORDER BY item.
#derive(Eq, @debug.Debug)
pub(all) struct OrderByItem {
  expr : SqlExpr
  desc : Bool
  nulls_first : Bool?
}

///|
/// Binary operator kind.
#derive(Eq, @debug.Debug)
pub(all) enum BinOp {
  Add
  Sub
  Mul
  Div
  Mod
  Eq
  Neq
  Lt
  Le
  Gt
  Ge
  And
  Or
}

///|
/// Unary operator kind.
#derive(Eq, @debug.Debug)
pub(all) enum UnOp {
  Neg
  Not
  IsNull
  IsNotNull
}

///|
/// Decoupled internal SQL expression AST.
#derive(Eq, @debug.Debug)
pub(all) enum SqlExpr {
  Lit(SqlValue)
  Col(String?, String, SourceSpan)
  Bin(BinOp, SqlExpr, SqlExpr, SourceSpan)
  Un(UnOp, SqlExpr, SourceSpan)
  Call(String, Bool, Array[SqlExpr], SourceSpan) // (lower_name, is_distinct, args, span)
  CountStar(SourceSpan)
  CaseWhen(Array[(SqlExpr, SqlExpr)], SqlExpr?, SourceSpan)
}
