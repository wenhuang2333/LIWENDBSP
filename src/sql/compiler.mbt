///|
/// Schema metadata for a SQL table or materialized view.
pub struct TableSchema {
  name : String
  col_names : Array[String]
  col_types : Array[SqlType]
}

///|
/// Return the list of column names in ordinal order.
pub fn TableSchema::col_names(self : TableSchema) -> Array[String] {
  self.col_names
}

///|
/// Return the number of columns in this schema.
pub fn TableSchema::width(self : TableSchema) -> Int32 {
  self.col_names.length()
}

///|
/// Scope entry mapping table alias and column name to a Row ordinal index.
priv struct ColBinding {
  table_alias : String
  col_name : String
  ordinal : Int32
}

///|
/// Resolve a column reference against the current scope bindings.
fn resolve_col(
  bindings : Array[ColBinding],
  tbl_opt : String?,
  col_name : String,
  span : SourceSpan,
) -> Int32 raise SqlError {
  let matches : Array[Int32] = []
  let matched_tbls : Array[String] = []
  for b in bindings {
    if b.col_name == col_name {
      match tbl_opt {
        Some(t) => if b.table_alias == t { return b.ordinal }
        None => {
          matches.push(b.ordinal)
          matched_tbls.push(b.table_alias)
        }
      }
    }
  }
  if matches.length() == 1 {
    matches[0]
  } else if matches.length() > 1 {
    raise AmbiguousColumn(span, col_name, matched_tbls)
  } else {
    raise UnknownColumn(span, tbl_opt, col_name)
  }
}

///|
/// Evaluate a scalar SQL expression against a Row using SQL three-valued logic.
fn eval_expr_val(
  expr : SqlExpr,
  row : Row,
  bindings : Array[ColBinding],
) -> SqlValue raise SqlError {
  match expr {
    Lit(v) => v
    Col(tbl, col, sp) => row.get(resolve_col(bindings, tbl, col, sp))
    Un(op, inner, _) => {
      let v = eval_expr_val(inner, row, bindings)
      match op {
        IsNull => Bool(v.is_null())
        IsNotNull => Bool(!v.is_null())
        Not => TriBool::from_value(v).tri_not().to_value()
        Neg =>
          match v {
            Null => Null
            Int(i) => Int(-i)
            Float(f) => Float(TotalFloat64::from_double(-f.to_double()))
            _ => Null
          }
      }
    }
    Bin(op, l_expr, r_expr, _) => {
      match op {
        And => {
          let lb = TriBool::from_value(eval_expr_val(l_expr, row, bindings))
          let rb = TriBool::from_value(eval_expr_val(r_expr, row, bindings))
          return lb.tri_and(rb).to_value()
        }
        Or => {
          let lb = TriBool::from_value(eval_expr_val(l_expr, row, bindings))
          let rb = TriBool::from_value(eval_expr_val(r_expr, row, bindings))
          return lb.tri_or(rb).to_value()
        }
        _ => ()
      }
      let lv = eval_expr_val(l_expr, row, bindings)
      let rv = eval_expr_val(r_expr, row, bindings)
      if lv.is_null() || rv.is_null() {
        return Null
      }
      match op {
        Eq => Bool(lv == rv)
        Neq => Bool(lv != rv)
        Lt => Bool(Compare::compare(lv, rv) < 0)
        Le => Bool(Compare::compare(lv, rv) <= 0)
        Gt => Bool(Compare::compare(lv, rv) > 0)
        Ge => Bool(Compare::compare(lv, rv) >= 0)
        Add =>
          match (lv, rv) {
            (Int(a), Int(b)) => Int(a + b)
            (Timestamp(a), Int(b)) => Timestamp(a + b)
            (Float(a), Float(b)) =>
              Float(TotalFloat64::from_double(a.to_double() + b.to_double()))
            (Int(a), Float(b)) =>
              Float(TotalFloat64::from_double(a.to_double() + b.to_double()))
            (Float(a), Int(b)) =>
              Float(TotalFloat64::from_double(a.to_double() + b.to_double()))
            (Str(a), Str(b)) => Str(a + b)
            _ => Null
          }
        Sub =>
          match (lv, rv) {
            (Int(a), Int(b)) => Int(a - b)
            (Timestamp(a), Int(b)) => Timestamp(a - b)
            (Float(a), Float(b)) =>
              Float(TotalFloat64::from_double(a.to_double() - b.to_double()))
            (Int(a), Float(b)) =>
              Float(TotalFloat64::from_double(a.to_double() - b.to_double()))
            (Float(a), Int(b)) =>
              Float(TotalFloat64::from_double(a.to_double() - b.to_double()))
            _ => Null
          }
        Mul =>
          match (lv, rv) {
            (Int(a), Int(b)) => Int(a * b)
            (Float(a), Float(b)) =>
              Float(TotalFloat64::from_double(a.to_double() * b.to_double()))
            (Int(a), Float(b)) =>
              Float(TotalFloat64::from_double(a.to_double() * b.to_double()))
            (Float(a), Int(b)) =>
              Float(TotalFloat64::from_double(a.to_double() * b.to_double()))
            _ => Null
          }
        Div =>
          match (lv, rv) {
            (Int(_), Int(0L)) => Null
            (Int(a), Int(b)) => Int(a / b)
            (Float(a), Float(b)) =>
              if b.to_double() == 0.0 {
                Null
              } else {
                Float(TotalFloat64::from_double(a.to_double() / b.to_double()))
              }
            _ => Null
          }
        Mod =>
          match (lv, rv) {
            (Int(_), Int(0L)) => Null
            (Int(a), Int(b)) => Int(a % b)
            _ => Null
          }
        And | Or => Null
      }
    }
    CaseWhen(branches, else_expr, _) => {
      for br in branches {
        if TriBool::from_value(eval_expr_val(br.0, row, bindings)).is_true() {
          return eval_expr_val(br.1, row, bindings)
        }
      }
      match else_expr {
        Some(e) => eval_expr_val(e, row, bindings)
        None => Null
      }
    }
    Call(name, _, args, _) =>
      match name {
        "abs" if args.length() == 1 =>
          match eval_expr_val(args[0], row, bindings) {
            Int(i) => Int(if i < 0L { -i } else { i })
            Float(f) =>
              Float(
                TotalFloat64::from_double(
                  if f.to_double() < 0.0 {
                    -f.to_double()
                  } else {
                    f.to_double()
                  },
                ),
              )
            _ => Null
          }
        "coalesce" => {
          for arg in args {
            let v = eval_expr_val(arg, row, bindings)
            if !v.is_null() {
              return v
            }
          }
          Null
        }
        "lower" if args.length() == 1 =>
          match eval_expr_val(args[0], row, bindings) {
            Str(s) => Str(ascii_lower(s))
            v => v
          }
        "upper" if args.length() == 1 =>
          match eval_expr_val(args[0], row, bindings) {
            Str(s) => Str(ascii_upper(s))
            v => v
          }
        _ => Null
      }
    CountStar(_) => Null
  }
}

///|
/// Compile a scalar SQL expression against fixed bindings into a fast runtime evaluator closure.
fn compile_expr(
  expr : SqlExpr,
  bindings : Array[ColBinding],
) -> ((Row) -> SqlValue) raise SqlError {
  // Validate all column references eagerly at compile time!
  match expr {
    Lit(v) => fn(_) { v }
    Col(tbl, col, sp) => {
      let ord = resolve_col(bindings, tbl, col, sp)
      fn(row) { row.get(ord) }
    }
    Un(op, inner, _) => {
      let inner_fn = compile_expr(inner, bindings)
      fn(row) {
        let v = inner_fn(row)
        match op {
          IsNull => Bool(v.is_null())
          IsNotNull => Bool(!v.is_null())
          Not => TriBool::from_value(v).tri_not().to_value()
          Neg =>
            match v {
              Null => Null
              Int(i) => Int(-i)
              Float(f) => Float(TotalFloat64::from_double(-f.to_double()))
              _ => Null
            }
        }
      }
    }
    Bin(op, l_e, r_e, _) => {
      let lf = compile_expr(l_e, bindings)
      let rf = compile_expr(r_e, bindings)
      fn(row) {
        match op {
          And =>
            return TriBool::from_value(lf(row))
              .tri_and(TriBool::from_value(rf(row)))
              .to_value()
          Or =>
            return TriBool::from_value(lf(row))
              .tri_or(TriBool::from_value(rf(row)))
              .to_value()
          _ => ()
        }
        let lv = lf(row)
        let rv = rf(row)
        if lv.is_null() || rv.is_null() {
          return Null
        }
        match op {
          Eq => Bool(lv == rv)
          Neq => Bool(lv != rv)
          Lt => Bool(Compare::compare(lv, rv) < 0)
          Le => Bool(Compare::compare(lv, rv) <= 0)
          Gt => Bool(Compare::compare(lv, rv) > 0)
          Ge => Bool(Compare::compare(lv, rv) >= 0)
          Add =>
            match (lv, rv) {
              (Int(a), Int(b)) => Int(a + b)
              (Timestamp(a), Int(b)) => Timestamp(a + b)
              (Float(a), Float(b)) =>
                Float(TotalFloat64::from_double(a.to_double() + b.to_double()))
              (Int(a), Float(b)) =>
                Float(TotalFloat64::from_double(a.to_double() + b.to_double()))
              (Float(a), Int(b)) =>
                Float(TotalFloat64::from_double(a.to_double() + b.to_double()))
              (Str(a), Str(b)) => Str(a + b)
              _ => Null
            }
          Sub =>
            match (lv, rv) {
              (Int(a), Int(b)) => Int(a - b)
              (Timestamp(a), Int(b)) => Timestamp(a - b)
              (Float(a), Float(b)) =>
                Float(TotalFloat64::from_double(a.to_double() - b.to_double()))
              (Int(a), Float(b)) =>
                Float(TotalFloat64::from_double(a.to_double() - b.to_double()))
              (Float(a), Int(b)) =>
                Float(TotalFloat64::from_double(a.to_double() - b.to_double()))
              _ => Null
            }
          Mul =>
            match (lv, rv) {
              (Int(a), Int(b)) => Int(a * b)
              (Float(a), Float(b)) =>
                Float(TotalFloat64::from_double(a.to_double() * b.to_double()))
              (Int(a), Float(b)) =>
                Float(TotalFloat64::from_double(a.to_double() * b.to_double()))
              (Float(a), Int(b)) =>
                Float(TotalFloat64::from_double(a.to_double() * b.to_double()))
              _ => Null
            }
          Div =>
            match (lv, rv) {
              (Int(_), Int(0L)) => Null
              (Int(a), Int(b)) => Int(a / b)
              (Float(a), Float(b)) =>
                if b.to_double() == 0.0 {
                  Null
                } else {
                  Float(
                    TotalFloat64::from_double(a.to_double() / b.to_double()),
                  )
                }
              _ => Null
            }
          Mod =>
            match (lv, rv) {
              (Int(_), Int(0L)) => Null
              (Int(a), Int(b)) => Int(a % b)
              _ => Null
            }
          And | Or => Null
        }
      }
    }
    CaseWhen(branches, else_e, _) => {
      let cbs : Array[((Row) -> SqlValue, (Row) -> SqlValue)] = []
      for br in branches {
        cbs.push((compile_expr(br.0, bindings), compile_expr(br.1, bindings)))
      }
      let ef : ((Row) -> SqlValue)? = match else_e {
        Some(e) => Some(compile_expr(e, bindings))
        None => None
      }
      fn(row) {
        for br in cbs {
          if TriBool::from_value((br.0)(row)).is_true() {
            return (br.1)(row)
          }
        }
        match ef {
          Some(f) => f(row)
          None => Null
        }
      }
    }
    Call(name, _, args, _) => {
      let afs : Array[(Row) -> SqlValue] = []
      for a in args {
        afs.push(compile_expr(a, bindings))
      }
      fn(row) {
        match name {
          "abs" if afs.length() == 1 =>
            match afs[0](row) {
              Int(i) => Int(if i < 0L { -i } else { i })
              Float(f) =>
                Float(
                  TotalFloat64::from_double(
                    if f.to_double() < 0.0 {
                      -f.to_double()
                    } else {
                      f.to_double()
                    },
                  ),
                )
              _ => Null
            }
          "coalesce" => {
            for f in afs {
              let v = f(row)
              if !v.is_null() {
                return v
              }
            }
            Null
          }
          "lower" if afs.length() == 1 =>
            match afs[0](row) {
              Str(s) => Str(ascii_lower(s))
              v => v
            }
          "upper" if afs.length() == 1 =>
            match afs[0](row) {
              Str(s) => Str(ascii_upper(s))
              v => v
            }
          _ => Null
        }
      }
    }
    CountStar(_) => {
      let _ = eval_expr_val
      fn(_) { Null }
    }
  }
}

///|
fn is_agg_name(name : String) -> Bool {
  match name {
    "count" | "sum" | "avg" | "min" | "max" | "median" => true
    _ => false
  }
}

///|
fn expr_contains_agg(expr : SqlExpr) -> Bool {
  match expr {
    CountStar(_) => true
    Call(name, _, args, _) =>
      if is_agg_name(name) {
        true
      } else {
        for a in args {
          if expr_contains_agg(a) {
            return true
          }
        }
        false
      }
    Bin(_, l, r, _) => expr_contains_agg(l) || expr_contains_agg(r)
    Un(_, inner, _) => expr_contains_agg(inner)
    CaseWhen(brs, el, _) => {
      for br in brs {
        if expr_contains_agg(br.0) || expr_contains_agg(br.1) {
          return true
        }
      }
      match el {
        Some(e) => expr_contains_agg(e)
        None => false
      }
    }
    _ => false
  }
}

///|
fn split_conjuncts(expr : SqlExpr, out : Array[SqlExpr]) -> Unit {
  match expr {
    Bin(And, l, r, _) => {
      split_conjuncts(l, out)
      split_conjuncts(r, out)
    }
    _ => out.push(expr)
  }
}

///|
fn referenced_tables(expr : SqlExpr, out : @hashset.HashSet[String]) -> Unit {
  match expr {
    Col(Some(t), _, _) => out.insert(t)
    Col(None, _, _) => out.insert("") // unqualified
    Bin(_, l, r, _) => {
      referenced_tables(l, out)
      referenced_tables(r, out)
    }
    Un(_, inner, _) => referenced_tables(inner, out)
    Call(_, _, args, _) =>
      for a in args {
        referenced_tables(a, out)
      }
    CaseWhen(brs, el, _) => {
      for br in brs {
        referenced_tables(br.0, out)
        referenced_tables(br.1, out)
      }
      if el is Some(e) {
        referenced_tables(e, out)
      }
    }
    _ => ()
  }
}

///|
priv enum AggKind {
  CountStar
  CountCol
  CountDistinct
  Sum
  Avg
  Min
  Max
  Median
}

///|
priv struct AggSpec {
  kind : AggKind
  arg_fn : (Row) -> SqlValue
}

///|
/// Per-group fused multi-aggregate state maintaining presence independently of sums (ADR-006).
priv struct FusedAggState {
  mut presence : Int64
  non_null : FixedArray[Int64]
  sum_int : FixedArray[Int64]
  sum_flt : FixedArray[Double]
  has_flt : FixedArray[Bool]
  trees : FixedArray[
    @collections.AggTree[SqlValue, @collections.UnitSemigroup]?,
  ]
}

///|
fn make_fused_state(specs : Array[AggSpec]) -> FusedAggState {
  let n = specs.length()
  let trees : FixedArray[
    @collections.AggTree[SqlValue, @collections.UnitSemigroup]?,
  ] = FixedArray::make(n, None)
  for i = 0; i < n; i = i + 1 {
    match specs[i].kind {
      CountDistinct | Min | Max | Median =>
        trees[i] = Some(@collections.AggTree::new_unit())
      _ => ()
    }
  }
  {
    presence: 0L,
    non_null: FixedArray::make(n, 0L),
    sum_int: FixedArray::make(n, 0L),
    sum_flt: FixedArray::make(n, 0.0),
    has_flt: FixedArray::make(n, false),
    trees,
  }
}

///|
fn read_fused_row(
  group_key : Row,
  specs : Array[AggSpec],
  st : FusedAggState,
) -> Row {
  let gn = group_key.length()
  let an = specs.length()
  let cols : FixedArray[SqlValue] = FixedArray::make(gn + an, Null)
  for i = 0; i < gn; i = i + 1 {
    cols[i] = group_key.get(i)
  }
  for i = 0; i < an; i = i + 1 {
    cols[gn + i] = match specs[i].kind {
      CountStar => Int(st.presence)
      CountCol => Int(st.non_null[i])
      CountDistinct =>
        match st.trees[i] {
          Some(t) => Int(t.distinct_count().to_int64())
          None => Int(0L)
        }
      Sum =>
        if st.non_null[i] == 0L {
          Null
        } else if st.has_flt[i] {
          Float(
            TotalFloat64::from_double(st.sum_int[i].to_double() + st.sum_flt[i]),
          )
        } else {
          Int(st.sum_int[i])
        }
      Avg =>
        if st.non_null[i] == 0L {
          Null
        } else {
          let tot = st.sum_int[i].to_double() + st.sum_flt[i]
          Float(TotalFloat64::from_double(tot / st.non_null[i].to_double()))
        }
      Min =>
        match st.trees[i] {
          Some(t) =>
            match t.min_entry() {
              Some((v, _)) => v
              None => Null
            }
          None => Null
        }
      Max =>
        match st.trees[i] {
          Some(t) =>
            match t.max_entry() {
              Some((v, _)) => v
              None => Null
            }
          None => Null
        }
      Median =>
        match st.trees[i] {
          Some(t) => {
            let tw = t.total_positive_weight()
            if tw <= 0L {
              Null
            } else {
              t.kth_by_weight((tw - 1L) / 2L).unwrap_or(Null)
            }
          }
          None => Null
        }
    }
  }
  { cols, }
}

///|
/// Sortable wrapper row for incremental `ORDER BY ... LIMIT k` powered by AggTree.
priv struct SortKey {
  keys : FixedArray[SqlValue]
  descs : FixedArray[Bool]
  nulls_first : FixedArray[Bool]
  row : Row
}

///|
impl Eq for SortKey with fn equal(self, other) {
  self.row == other.row && self.keys == other.keys
}

///|
impl Hash for SortKey with fn hash_combine(self, hasher) {
  Hash::hash_combine(self.row, hasher)
}

///|
impl Compare for SortKey with fn compare(self, other) {
  let n = self.keys.length()
  for i = 0; i < n; i = i + 1 {
    let a = self.keys[i]
    let b = other.keys[i]
    let a_null = a.is_null()
    let b_null = b.is_null()
    if a_null && b_null {
      continue
    }
    if a_null {
      return if self.nulls_first[i] { -1 } else { 1 }
    }
    if b_null {
      return if self.nulls_first[i] { 1 } else { -1 }
    }
    let c = Compare::compare(a, b)
    if c != 0 {
      return if self.descs[i] { -c } else { c }
    }
  }
  Compare::compare(self.row, other.row)
}

///|
fn extract_agg_spec(
  expr : SqlExpr,
  bindings : Array[ColBinding],
  specs : Array[AggSpec],
) -> (SqlExpr, Bool) raise SqlError {
  match expr {
    CountStar(sp) => {
      let idx = specs.length()
      specs.push({ kind: CountStar, arg_fn: fn(_) { Null }, })
      (Col(Some("__agg__"), "a\{idx}", sp), true)
    }
    Call(name, is_dist, args, sp) if is_agg_name(name) => {
      let kind : AggKind = match (name, is_dist) {
        ("count", true) => CountDistinct
        ("count", false) => CountCol
        ("sum", _) => Sum
        ("avg", _) => Avg
        ("min", _) => Min
        ("max", _) => Max
        ("median", _) => Median
        _ => CountCol
      }
      if args.length() != 1 {
        raise SyntaxError(sp, "aggregate '\{name}' expects exactly 1 argument")
      }
      let af = compile_expr(args[0], bindings)
      let idx = specs.length()
      specs.push({ kind, arg_fn: af, })
      (Col(Some("__agg__"), "a\{idx}", sp), true)
    }
    Bin(op, l, r, sp) => {
      let (l2, _) = extract_agg_spec(l, bindings, specs)
      let (r2, _) = extract_agg_spec(r, bindings, specs)
      (Bin(op, l2, r2, sp), false)
    }
    Un(op, inner, sp) => {
      let (i2, _) = extract_agg_spec(inner, bindings, specs)
      (Un(op, i2, sp), false)
    }
    CaseWhen(brs, el, sp) => {
      let new_brs : Array[(SqlExpr, SqlExpr)] = []
      for br in brs {
        let (c2, _) = extract_agg_spec(br.0, bindings, specs)
        let (v2, _) = extract_agg_spec(br.1, bindings, specs)
        new_brs.push((c2, v2))
      }
      let new_el = match el {
        Some(e) => Some(extract_agg_spec(e, bindings, specs).0)
        None => None
      }
      (CaseWhen(new_brs, new_el, sp), false)
    }
    _ => (expr, false)
  }
}

///|
fn infer_expr_name(expr : SqlExpr, idx : Int32) -> String {
  match expr {
    Col(_, name, _) => name
    CountStar(_) => "count"
    Call(name, _, _, _) => name
    _ => "col_\{idx}"
  }
}

///|
/// Compiled relation binding used during SQL query lowering.
priv struct CompiledRel {
  stream : @circuit.Stream[@algebra.ZSet[Row]]
  schema : TableSchema
}

///|
/// Streaming SQL IVM Engine compiling DDL views directly into incremental DBSP circuits.
struct SqlEngine {
  circuit : @circuit.RootCircuit
  schemas : @hashmap.HashMap[String, TableSchema]
  table_inputs : @hashmap.HashMap[
    String,
    @circuit.InputHandle[@algebra.ZSet[Row]],
  ]
  rel_streams : @hashmap.HashMap[String, @circuit.Stream[@algebra.ZSet[Row]]]
  view_outputs : @hashmap.HashMap[
    String,
    @circuit.OutputHandle[@algebra.ZSet[Row]],
  ]
  view_snapshots : @hashmap.HashMap[String, @algebra.ZSet[Row]]
  view_names : Array[String]
  table_names : Array[String]
  arrangements : @hashmap.HashMap[
    (Int32, String),
    @operators.Arrangement[Row, Row],
  ]
  mut pushed_down_predicates : Int32
  mut fused_aggregates : Int32
}

///|
/// Create a new empty streaming SQL IVM engine.
pub fn SqlEngine::new() -> SqlEngine {
  {
    circuit: @circuit.RootCircuit::new(),
    schemas: Default::default(),
    table_inputs: Default::default(),
    rel_streams: Default::default(),
    view_outputs: Default::default(),
    view_snapshots: Default::default(),
    view_names: [],
    table_names: [],
    arrangements: Default::default(),
    pushed_down_predicates: 0,
    fused_aggregates: 0,
  }
}

///|
/// Execute one or more `CREATE TABLE` / `CREATE [MATERIALIZED] VIEW` statements.
pub fn SqlEngine::exec_ddl(
  self : SqlEngine,
  sql : String,
  backend~ : ParserBackend = Lite,
) -> Unit raise SqlError {
  let stmts = parse_sql_script(sql, backend~)
  for stmt in stmts {
    match stmt {
      CreateTable(def) => {
        let col_names : Array[String] = []
        let col_types : Array[SqlType] = []
        for c in def.columns {
          col_names.push(c.name)
          col_types.push(c.col_type)
        }
        let schema : TableSchema = { name: def.name, col_names, col_types, }
        let (in_h, stream) = @operators.input_zset(
          self.circuit,
          name="Table(\{def.name})",
        )
        self.schemas.set(def.name, schema)
        self.table_inputs.set(def.name, in_h)
        self.rel_streams.set(def.name, stream)
        self.table_names.push(def.name)
      }
      CreateView(vdef) => {
        let compiled = self.compile_query(
          vdef.name,
          vdef.query,
          vdef.window_seconds,
          Map::from_array([]),
        )
        let out_h = @operators.output_zset(self.circuit, compiled.stream)
        self.schemas.set(vdef.name, compiled.schema)
        self.rel_streams.set(vdef.name, compiled.stream)
        self.view_outputs.set(vdef.name, out_h)
        self.view_snapshots.set(vdef.name, @algebra.ZSet::empty())
        self.view_names.push(vdef.name)
      }
    }
  }
}

///|
fn make_bindings(
  alias_name : String,
  schema : TableSchema,
  offset : Int32,
) -> Array[ColBinding] {
  let out : Array[ColBinding] = []
  for i, col in schema.col_names {
    out.push({ table_alias: alias_name, col_name: col, ordinal: offset + i, })
  }
  out
}

///|
fn SqlEngine::compile_table_ref(
  self : SqlEngine,
  tref : TableRef,
  ctes : Map[String, CompiledRel],
) -> (CompiledRel, String) raise SqlError {
  match tref {
    Table(name, alias_opt, sp) => {
      let alias_name = alias_opt.unwrap_or(name)
      match ctes.get(name) {
        Some(rel) => (rel, alias_name)
        None =>
          match (self.rel_streams.get(name), self.schemas.get(name)) {
            (Some(stream), Some(schema)) => ({ stream, schema, }, alias_name)
            _ => raise UnknownTableOrView(sp, name)
          }
      }
    }
    Subquery(subq, alias_name, _) => {
      let rel = self.compile_query(alias_name, subq, None, ctes)
      (rel, alias_name)
    }
  }
}

///|
fn extract_equi_join_keys(
  on_expr : SqlExpr,
  left_bindings : Array[ColBinding],
  right_bindings : Array[ColBinding],
) -> (Array[SqlExpr], Array[SqlExpr], Array[SqlExpr]) {
  let conjuncts : Array[SqlExpr] = []
  split_conjuncts(on_expr, conjuncts)
  let l_keys : Array[SqlExpr] = []
  let r_keys : Array[SqlExpr] = []
  let residual : Array[SqlExpr] = []
  let l_aliases : @hashset.HashSet[String] = Default::default()
  let r_aliases : @hashset.HashSet[String] = Default::default()
  for b in left_bindings {
    l_aliases.insert(b.table_alias)
  }
  for b in right_bindings {
    r_aliases.insert(b.table_alias)
  }
  for c in conjuncts {
    match c {
      Bin(Eq, le, re, _) => {
        let lt : @hashset.HashSet[String] = Default::default()
        let rt : @hashset.HashSet[String] = Default::default()
        referenced_tables(le, lt)
        referenced_tables(re, rt)
        let l_in_left = lt.length() == 1 && l_aliases.contains(lt.to_array()[0])
        let r_in_right = rt.length() == 1 &&
          r_aliases.contains(rt.to_array()[0])
        let l_in_right = lt.length() == 1 &&
          r_aliases.contains(lt.to_array()[0])
        let r_in_left = rt.length() == 1 && l_aliases.contains(rt.to_array()[0])
        if l_in_left && r_in_right {
          l_keys.push(le)
          r_keys.push(re)
        } else if l_in_right && r_in_left {
          l_keys.push(re)
          r_keys.push(le)
        } else {
          // Try unqualified resolution
          let mut matched = false
          match (le, re) {
            (Col(None, lc, lsp), Col(None, rc, rsp)) => {
              let l_on_l = try {
                ignore(resolve_col(left_bindings, None, lc, lsp))
                true
              } catch {
                _ => false
              }
              let r_on_r = try {
                ignore(resolve_col(right_bindings, None, rc, rsp))
                true
              } catch {
                _ => false
              }
              if l_on_l && r_on_r {
                l_keys.push(le)
                r_keys.push(re)
                matched = true
              }
            }
            _ => ()
          }
          if !matched {
            residual.push(c)
          }
        }
      }
      _ => residual.push(c)
    }
  }
  (l_keys, r_keys, residual)
}

///|
fn SqlEngine::compile_select(
  self : SqlEngine,
  name_hint : String,
  sel : SelectCore,
  window_seconds : Int64?,
  ctes : Map[String, CompiledRel],
) -> CompiledRel raise SqlError {
  // Handle scalar SELECT without FROM
  guard sel.from is Some(from_ref) else {
    let vals : Array[SqlValue] = []
    let cols : Array[String] = []
    let types : Array[SqlType] = []
    for i, item in sel.items {
      match item {
        ExprItem(e, al) => {
          vals.push(eval_expr_val(e, Row::nulls(0), []))
          cols.push(al.unwrap_or(infer_expr_name(e, i)))
          types.push(TStr)
        }
        _ => raise SyntaxError(sel.span, "SELECT * requires a FROM clause")
      }
    }
    let (h, s) = @operators.input_zset(self.circuit, name="Const(\{name_hint})")
    h.set(@algebra.ZSet::from_array([(Row::from_array(vals), 1L)]))
    return {
      stream: s,
      schema: { name: name_hint, col_names: cols, col_types: types, },
    }
  }

  let (base_rel, base_alias) = self.compile_table_ref(from_ref, ctes)
  let mut cur_stream = base_rel.stream

  // Apply `-- @window(Ns)` rolling watermark GC on the first timestamp column if requested
  if window_seconds is Some(win_secs) {
    let mut ts_col = -1
    for i, ct in base_rel.schema.col_types {
      if ct == TTimestamp {
        ts_col = i
        break
      }
    }
    if ts_col >= 0 {
      let col_idx = ts_col
      let keyed = @operators.map(self.circuit, cur_stream, fn(r) {
        let ts = match r.get(col_idx) {
          Timestamp(t) => t
          Int(t) => t
          _ => 0L
        }
        (ts, r)
      })
      let gc_out = @operators.rolling_window_gc(self.circuit, keyed, win_secs)
      cur_stream = @operators.map(self.circuit, gc_out, fn(p) { p.1 })
    }
  }

  // Split WHERE conjuncts for predicate pushdown!
  let pushed_filters : Map[String, Array[SqlExpr]] = Map::from_array([])
  let post_where : Array[SqlExpr] = []
  if sel.where_clause is Some(wexpr) {
    let conjuncts : Array[SqlExpr] = []
    split_conjuncts(wexpr, conjuncts)
    for c in conjuncts {
      let refs : @hashset.HashSet[String] = Default::default()
      referenced_tables(c, refs)
      if sel.joins.is_empty() {
        post_where.push(c)
      } else if refs.length() == 1 && !refs.contains("") {
        let tbl = refs.to_array()[0]
        let list = pushed_filters.get_or_init(tbl, fn() { [] })
        list.push(c)
        self.pushed_down_predicates += 1
      } else {
        post_where.push(c)
      }
    }
  }

  let cur_bindings = make_bindings(base_alias, base_rel.schema, 0)
  let mut cur_width = base_rel.schema.width()
  let cur_col_names = base_rel.schema.col_names.copy()
  let cur_col_types = base_rel.schema.col_types.copy()

  // Apply pushed predicates belonging to the base table
  if pushed_filters.get(base_alias) is Some(preds) {
    for p in preds {
      let pf = compile_expr(p, cur_bindings)
      cur_stream = @operators.filter(self.circuit, cur_stream, fn(r) {
        TriBool::from_value(pf(r)).is_true()
      })
    }
  }

  // Compile JOINs
  for jc in sel.joins {
    let (r_rel, r_alias) = self.compile_table_ref(jc.table, ctes)
    let r_bindings = make_bindings(r_alias, r_rel.schema, 0)
    let mut r_stream = r_rel.stream
    if jc.kind == Inner {
      if pushed_filters.get(r_alias) is Some(preds) {
        for p in preds {
          let pf = compile_expr(p, r_bindings)
          r_stream = @operators.filter(self.circuit, r_stream, fn(r) {
            TriBool::from_value(pf(r)).is_true()
          })
        }
      }
    }
    let r_width = r_rel.schema.width()
    let l_width = cur_width
    match jc.kind {
      Cross => {
        let l_idx = @operators.map_index(
          self.circuit,
          cur_stream,
          fn(_) { 0 },
          fn(r) { r },
        )
        let r_idx = @operators.map_index(self.circuit, r_stream, fn(_) { 0 }, fn(
          r,
        ) {
          r
        })
        cur_stream = @operators.join(self.circuit, l_idx, r_idx, fn(_, lr, rr) {
          lr.concat(rr)
        })
      }
      Inner | Left | Full => {
        guard jc.on_expr is Some(on_e) else {
          raise SyntaxError(jc.span, "JOIN requires an ON condition")
        }
        let (lk_exprs, rk_exprs, residual) = extract_equi_join_keys(
          on_e, cur_bindings, r_bindings,
        )
        if lk_exprs.is_empty() {
          raise UnsupportedFeature(
            jc.span,
            "SQL-E402",
            "non-equi theta JOIN",
            "use equality conditions (a.key = b.key) or explicit CROSS JOIN + WHERE",
          )
        }
        if jc.kind == Inner && !residual.is_empty() {
          for rem in residual {
            post_where.push(rem)
          }
        } else if !residual.is_empty() {
          raise UnsupportedFeature(
            jc.span,
            "SQL-E402",
            "non-equi predicate in OUTER JOIN ON clause",
            "move extra non-equi filters to WHERE or use equi-join keys",
          )
        }
        let l_key_fns : Array[(Row) -> SqlValue] = []
        let r_key_fns : Array[(Row) -> SqlValue] = []
        for e in lk_exprs {
          l_key_fns.push(compile_expr(e, cur_bindings))
        }
        for e in rk_exprs {
          r_key_fns.push(compile_expr(e, r_bindings))
        }
        fn build_key(r : Row, fns : Array[(Row) -> SqlValue]) -> Row? {
          let vals : FixedArray[SqlValue] = FixedArray::make(fns.length(), Null)
          for i = 0; i < fns.length(); i = i + 1 {
            let v = fns[i](r)
            if v.is_null() {
              return None
            }
            vals[i] = v
          }
          Some({ cols: vals, })
        }
        // Filter out NULL join keys on inner join; for outer joins keep unmatched NULL-key rows separately
        let l_tag_sb = StringBuilder()
        for idx_k, ke in lk_exprs {
          if idx_k > 0 {
            l_tag_sb.write_char(',')
          }
          match ke {
            Col(_, cn, _) => l_tag_sb.write_string(cn)
            _ => l_tag_sb.write_string("expr_\{idx_k}")
          }
        }
        let r_tag_sb = StringBuilder()
        for idx_k, ke in rk_exprs {
          if idx_k > 0 {
            r_tag_sb.write_char(',')
          }
          match ke {
            Col(_, cn, _) => r_tag_sb.write_string(cn)
            _ => r_tag_sb.write_string("expr_\{idx_k}")
          }
        }
        let l_tag = l_tag_sb.to_string()
        let r_tag = r_tag_sb.to_string()
        match jc.kind {
          Inner => {
            // Reuse shared arrangements across views/joins on identical (source_node_id, key_cols)!
            let l_arr = match
              self.arrangements.get((cur_stream.node_id, l_tag)) {
              Some(existing) => {
                self.circuit.record_shared_hit()
                existing
              }
              None => {
                let l_non_null = @operators.filter(self.circuit, cur_stream, fn(
                  r,
                ) {
                  build_key(r, l_key_fns) is Some(_)
                })
                let arr = @operators.arrange_by(
                  self.circuit,
                  l_non_null,
                  l_tag,
                  fn(r) { build_key(r, l_key_fns).unwrap() },
                  fn(r) { r },
                  self.arrangements,
                )
                self.arrangements.set((cur_stream.node_id, l_tag), arr)
                arr
              }
            }
            let r_arr = match self.arrangements.get((r_stream.node_id, r_tag)) {
              Some(existing) => {
                self.circuit.record_shared_hit()
                existing
              }
              None => {
                let r_non_null = @operators.filter(self.circuit, r_stream, fn(
                  r,
                ) {
                  build_key(r, r_key_fns) is Some(_)
                })
                let arr = @operators.arrange_by(
                  self.circuit,
                  r_non_null,
                  r_tag,
                  fn(r) { build_key(r, r_key_fns).unwrap() },
                  fn(r) { r },
                  self.arrangements,
                )
                self.arrangements.set((r_stream.node_id, r_tag), arr)
                arr
              }
            }
            cur_stream = @operators.join_arrangements(
              self.circuit,
              l_arr,
              r_arr,
              fn(_, lr, rr) { lr.concat(rr) },
            )
          }
          Left | Full => {
            let l_non_null = @operators.filter(self.circuit, cur_stream, fn(r) {
              build_key(r, l_key_fns) is Some(_)
            })
            let r_non_null = @operators.filter(self.circuit, r_stream, fn(r) {
              build_key(r, r_key_fns) is Some(_)
            })
            let l_idx = @operators.map_index(
              self.circuit,
              l_non_null,
              fn(r) { build_key(r, l_key_fns).unwrap() },
              fn(r) { r },
            )
            let r_idx = @operators.map_index(
              self.circuit,
              r_non_null,
              fn(r) { build_key(r, r_key_fns).unwrap() },
              fn(r) { r },
            )
            if jc.kind == Left {
              let matched_or_unmatched = @operators.left_join(
                self.circuit,
                l_idx,
                r_idx,
                fn(_, lr, rr) { lr.concat(rr) },
                fn(_, lr) { lr.concat(Row::nulls(r_width)) },
              )
              let l_null_rows = @operators.filter(self.circuit, cur_stream, fn(
                r,
              ) {
                build_key(r, l_key_fns) is None
              })
              let l_null_padded = @operators.map(self.circuit, l_null_rows, fn(
                lr,
              ) {
                lr.concat(Row::nulls(r_width))
              })
              cur_stream = @operators.add(
                self.circuit,
                matched_or_unmatched,
                l_null_padded,
              )
            } else {
              let foj = @operators.full_outer_join(
                self.circuit,
                l_idx,
                r_idx,
                fn(_, lr, rr) { lr.concat(rr) },
                fn(_, lr) { lr.concat(Row::nulls(r_width)) },
                fn(_, rr) { Row::nulls(l_width).concat(rr) },
              )
              let l_null_rows = @operators.map(
                self.circuit,
                @operators.filter(self.circuit, cur_stream, fn(r) {
                  build_key(r, l_key_fns) is None
                }),
                fn(lr) { lr.concat(Row::nulls(r_width)) },
              )
              let r_null_rows = @operators.map(
                self.circuit,
                @operators.filter(self.circuit, r_stream, fn(r) {
                  build_key(r, r_key_fns) is None
                }),
                fn(rr) { Row::nulls(l_width).concat(rr) },
              )
              cur_stream = @operators.add(
                self.circuit,
                @operators.add(self.circuit, foj, l_null_rows),
                r_null_rows,
              )
            }
          }
          Cross => ()
        }
      }
    }
    let rb = make_bindings(r_alias, r_rel.schema, cur_width)
    for b in rb {
      cur_bindings.push(b)
    }
    for cn in r_rel.schema.col_names {
      cur_col_names.push(cn)
    }
    for ct in r_rel.schema.col_types {
      cur_col_types.push(ct)
    }
    cur_width += r_width
  }

  // Apply remaining WHERE predicates
  for p in post_where {
    let pf = compile_expr(p, cur_bindings)
    cur_stream = @operators.filter(self.circuit, cur_stream, fn(r) {
      TriBool::from_value(pf(r)).is_true()
    })
  }

  // Detect whether query uses GROUP BY or aggregate calls in SELECT/HAVING
  let mut has_agg = !sel.group_by.is_empty()
  if !has_agg {
    for item in sel.items {
      if item is ExprItem(e, _) && expr_contains_agg(e) {
        has_agg = true
        break
      }
    }
  }
  if !has_agg && sel.having is Some(h) && expr_contains_agg(h) {
    has_agg = true
  }

  if !has_agg {
    // Plain SELECT projection
    let proj_fns : Array[(Row) -> SqlValue] = []
    let out_cols : Array[String] = []
    let out_types : Array[SqlType] = []
    for i, item in sel.items {
      match item {
        Wildcard =>
          for j = 0; j < cur_width; j = j + 1 {
            let ord = j
            proj_fns.push(fn(r) { r.get(ord) })
            out_cols.push(cur_col_names[j])
            out_types.push(cur_col_types[j])
          }
        TableWildcard(t) =>
          for b in cur_bindings {
            if b.table_alias == t {
              let ord = b.ordinal
              proj_fns.push(fn(r) { r.get(ord) })
              out_cols.push(b.col_name)
              out_types.push(cur_col_types[ord])
            }
          }
        ExprItem(e, al) => {
          proj_fns.push(compile_expr(e, cur_bindings))
          out_cols.push(al.unwrap_or(infer_expr_name(e, i)))
          out_types.push(TStr)
        }
      }
    }
    cur_stream = @operators.map(self.circuit, cur_stream, fn(r) {
      let arr : FixedArray[SqlValue] = FixedArray::make(proj_fns.length(), Null)
      for i = 0; i < proj_fns.length(); i = i + 1 {
        arr[i] = proj_fns[i](r)
      }
      { cols: arr, }
    })
    if sel.distinct {
      cur_stream = @operators.distinct(self.circuit, cur_stream)
    }
    return {
      stream: cur_stream,
      schema: { name: name_hint, col_names: out_cols, col_types: out_types, },
    }
  }

  // Fused incremental GROUP BY / global aggregation (ADR-006 presence separation!)
  let key_fns : Array[(Row) -> SqlValue] = []
  let agg_bindings : Array[ColBinding] = []
  for i, gexpr in sel.group_by {
    key_fns.push(compile_expr(gexpr, cur_bindings))
    match gexpr {
      Col(tbl, cname, _) =>
        agg_bindings.push({
          table_alias: tbl.unwrap_or(""),
          col_name: cname,
          ordinal: i,
        })
      _ => ()
    }
  }
  let agg_specs : Array[AggSpec] = []
  let rewritten_items : Array[(SqlExpr, String)] = []
  for i, item in sel.items {
    match item {
      ExprItem(e, al) => {
        let (re, _) = extract_agg_spec(e, cur_bindings, agg_specs)
        rewritten_items.push((re, al.unwrap_or(infer_expr_name(e, i))))
      }
      _ =>
        raise NonGroupByColumn(
          sel.span,
          "* cannot appear alongside aggregates without GROUP BY",
        )
    }
  }
  let rewritten_having : SqlExpr? = match sel.having {
    Some(he) => Some(extract_agg_spec(he, cur_bindings, agg_specs).0)
    None => None
  }
  if agg_specs.length() > 1 {
    self.fused_aggregates += agg_specs.length() - 1
  }
  let gn = key_fns.length()
  let an = agg_specs.length()
  // Build bindings over the fused aggregate row: [group_keys..., agg_0, agg_1, ...]
  let fused_bindings : Array[ColBinding] = []
  for b in agg_bindings {
    fused_bindings.push(b)
    if !b.table_alias.is_empty() {
      fused_bindings.push({
        table_alias: "",
        col_name: b.col_name,
        ordinal: b.ordinal,
      })
    }
  }
  for i = 0; i < an; i = i + 1 {
    fused_bindings.push({
      table_alias: "__agg__",
      col_name: "a\{i}",
      ordinal: gn + i,
    })
  }
  // Eagerly validate HAVING and SELECT expressions against fused_bindings
  let having_fn : ((Row) -> SqlValue)? = match rewritten_having {
    Some(he) => Some(compile_expr(he, fused_bindings))
    None => None
  }
  let out_proj_fns : Array[(Row) -> SqlValue] = []
  let out_cols : Array[String] = []
  let out_types : Array[SqlType] = []
  for pair in rewritten_items {
    out_proj_fns.push(compile_expr(pair.0, fused_bindings))
    out_cols.push(pair.1)
    out_types.push(TStr)
  }

  // Register the single fused incremental GroupBy node
  let indexed = @operators.map_index(
    self.circuit,
    cur_stream,
    fn(r) {
      let arr : FixedArray[SqlValue] = FixedArray::make(gn, Null)
      for i = 0; i < gn; i = i + 1 {
        arr[i] = key_fns[i](r)
      }
      { cols: arr, }
    },
    fn(r) { r },
  )
  let groups : @hashmap.HashMap[Row, FusedAggState] = Default::default()
  let agg_slot : @ref.Ref[@algebra.ZSet[Row]] = Ref(@algebra.ZSet::empty())
  let agg_node_id = self.circuit.register_node(
    "GroupByFused(\{an}aggs)",
    [indexed.node_id],
    fn() {
      let delta = indexed.slot.val
      if delta.is_empty() {
        agg_slot.val = @algebra.ZSet::empty()
        return
      }
      let out : @algebra.ZSet[Row] = @algebra.ZSet::empty()
      delta.each_bucket(fn(gk, bucket) {
        let st = match groups.get(gk) {
          Some(s) => s
          None => {
            let s = make_fused_state(agg_specs)
            groups.set(gk, s)
            s
          }
        }
        let was_active = st.presence > 0L
        let old_row = if was_active {
          Some(read_fused_row(gk, agg_specs, st))
        } else {
          None
        }
        bucket.each(fn(row, w) {
          st.presence += w
          for i = 0; i < an; i = i + 1 {
            match agg_specs[i].kind {
              CountStar => ()
              CountCol => {
                let v = (agg_specs[i].arg_fn)(row)
                if !v.is_null() {
                  st.non_null[i] += w
                }
              }
              Sum | Avg => {
                let v = (agg_specs[i].arg_fn)(row)
                match v {
                  Null => ()
                  Int(iv) => {
                    st.non_null[i] += w
                    st.sum_int[i] += iv * w
                  }
                  Timestamp(iv) => {
                    st.non_null[i] += w
                    st.sum_int[i] += iv * w
                  }
                  Float(fv) => {
                    st.non_null[i] += w
                    st.has_flt[i] = true
                    st.sum_flt[i] += fv.to_double() * w.to_double()
                  }
                  _ => ()
                }
              }
              CountDistinct | Min | Max | Median => {
                let v = (agg_specs[i].arg_fn)(row)
                if !v.is_null() {
                  st.non_null[i] += w
                  if st.trees[i] is Some(t) {
                    t.add_weight(v, w)
                  }
                }
              }
            }
          }
        })
        let is_active = st.presence > 0L
        let new_row = if is_active {
          Some(read_fused_row(gk, agg_specs, st))
        } else {
          None
        }
        match (old_row, new_row) {
          (Some(o), Some(n)) =>
            if o != n {
              out.add_weight(o, -1L)
              out.add_weight(n, 1L)
            }
          (Some(o), None) => out.add_weight(o, -1L)
          (None, Some(n)) => out.add_weight(n, 1L)
          (None, None) => ()
        }
        if st.presence == 0L {
          let mut all_empty = true
          for i = 0; i < an; i = i + 1 {
            if st.trees[i] is Some(t) && !t.is_completely_empty() {
              all_empty = false
              break
            }
          }
          if all_empty {
            groups.remove(gk)
          }
        }
      })
      agg_slot.val = out
    },
    live_keys_hook=Some(fn() { groups.length() }),
    metrics_hook=Some(fn() {
      (indexed.slot.val.total_entries(), agg_slot.val.length())
    }),
  )
  let mut result_stream : @circuit.Stream[@algebra.ZSet[Row]] = {
    slot: agg_slot,
    node_id: agg_node_id,
    scope_id: 0,
  }
  if having_fn is Some(hf) {
    result_stream = @operators.filter(self.circuit, result_stream, fn(r) {
      TriBool::from_value(hf(r)).is_true()
    })
  }
  result_stream = @operators.map(self.circuit, result_stream, fn(r) {
    let arr : FixedArray[SqlValue] = FixedArray::make(
      out_proj_fns.length(),
      Null,
    )
    for i = 0; i < out_proj_fns.length(); i = i + 1 {
      arr[i] = out_proj_fns[i](r)
    }
    { cols: arr, }
  })
  if sel.distinct {
    result_stream = @operators.distinct(self.circuit, result_stream)
  }
  {
    stream: result_stream,
    schema: { name: name_hint, col_names: out_cols, col_types: out_types, },
  }
}

///|
fn SqlEngine::compile_set_expr(
  self : SqlEngine,
  name_hint : String,
  expr : SetExpr,
  window_seconds : Int64?,
  ctes : Map[String, CompiledRel],
) -> CompiledRel raise SqlError {
  match expr {
    Select(sel) => self.compile_select(name_hint, sel, window_seconds, ctes)
    SetOpExpr(op, l, r, _) => {
      let lr = self.compile_set_expr(name_hint, l, window_seconds, ctes)
      let rr = self.compile_set_expr(name_hint, r, None, ctes)
      let s = match op {
        UnionAll => @operators.add(self.circuit, lr.stream, rr.stream)
        Union => @operators.union_distinct(self.circuit, lr.stream, rr.stream)
        Except => @operators.except_distinct(self.circuit, lr.stream, rr.stream)
        Intersect =>
          @operators.intersect_distinct(self.circuit, lr.stream, rr.stream)
      }
      { stream: s, schema: lr.schema, }
    }
  }
}

///|
fn SqlEngine::compile_recursive_cte(
  self : SqlEngine,
  cte : CteDef,
  ctes : Map[String, CompiledRel],
) -> CompiledRel raise SqlError {
  guard cte.query is SetOpExpr(op, base_expr, rec_expr, sp) &&
    (op == Union || op == UnionAll) else {
    raise NonStratifiableRecursion(cte.span, [cte.name])
  }
  guard rec_expr is Select(rec_sel) else {
    raise NonStratifiableRecursion(sp, [cte.name])
  }
  if !rec_sel.group_by.is_empty() || rec_sel.having is Some(_) {
    raise NonStratifiableRecursion(rec_sel.span, [cte.name])
  }
  // Base query runs in outer RootCircuit
  let base_rel = self.compile_set_expr(cte.name, base_expr, None, ctes)
  let cte_col_names = match cte.columns {
    Some(cs) => cs
    None => base_rel.schema.col_names
  }
  let cte_schema : TableSchema = {
    name: cte.name,
    col_names: cte_col_names,
    col_types: base_rel.schema.col_types,
  }
  // Identify recursive table vs outer base table in `FROM ... JOIN ...`
  guard rec_sel.from is Some(from_ref) && rec_sel.joins.length() == 1 else {
    raise UnsupportedFeature(
      rec_sel.span,
      "SQL-E406",
      "multi-way or missing JOIN in WITH RECURSIVE step",
      "use `SELECT ... FROM <cte> INNER JOIN <base_table> ON ...`",
    )
  }
  let j0 = rec_sel.joins[0]
  if j0.kind != Inner {
    raise NonStratifiableRecursion(j0.span, [cte.name])
  }
  guard j0.on_expr is Some(on_e) else {
    raise SyntaxError(j0.span, "recursive JOIN requires an ON condition")
  }
  let (from_name, from_alias) = match from_ref {
    Table(n, a, _) => (n, a.unwrap_or(n))
    Subquery(_, _, ssp) =>
      raise UnsupportedFeature(
        ssp, "SQL-E406", "subquery in WITH RECURSIVE", "reference CTE and base table directly",
      )
  }
  let (join_name, join_alias) = match j0.table {
    Table(n, a, _) => (n, a.unwrap_or(n))
    Subquery(_, _, ssp) =>
      raise UnsupportedFeature(
        ssp, "SQL-E406", "subquery in WITH RECURSIVE", "reference CTE and base table directly",
      )
  }
  let (rec_alias, base_tbl_name, base_tbl_alias, rec_is_left) = if from_name ==
    cte.name {
    (from_alias, join_name, join_alias, true)
  } else if join_name == cte.name {
    (join_alias, from_name, from_alias, false)
  } else {
    raise NonStratifiableRecursion(rec_sel.span, [cte.name])
  }
  let (outer_base_stream, outer_base_schema) = match
    (self.rel_streams.get(base_tbl_name), self.schemas.get(base_tbl_name)) {
    (Some(s), Some(sc)) => (s, sc)
    _ => raise UnknownTableOrView(rec_sel.span, base_tbl_name)
  }
  let rec_bindings = make_bindings(rec_alias, cte_schema, 0)
  let outer_bindings = make_bindings(base_tbl_alias, outer_base_schema, 0)
  let (lk, rk, residual) = if rec_is_left {
    extract_equi_join_keys(on_e, rec_bindings, outer_bindings)
  } else {
    let (a, b, rem) = extract_equi_join_keys(on_e, outer_bindings, rec_bindings)
    (b, a, rem)
  }
  if lk.is_empty() {
    raise UnsupportedFeature(
      j0.span,
      "SQL-E402",
      "non-equi recursive JOIN",
      "use an equality condition like `r.dst = e.src`",
    )
  }
  let rec_key_fns : Array[(Row) -> SqlValue] = []
  let base_key_fns : Array[(Row) -> SqlValue] = []
  for e in lk {
    rec_key_fns.push(compile_expr(e, rec_bindings))
  }
  for e in rk {
    base_key_fns.push(compile_expr(e, outer_bindings))
  }
  let combined_bindings : Array[ColBinding] = []
  let rec_w = cte_schema.width()
  for b in rec_bindings {
    combined_bindings.push(b)
  }
  for b in make_bindings(base_tbl_alias, outer_base_schema, rec_w) {
    combined_bindings.push(b)
  }
  let proj_fns : Array[(Row) -> SqlValue] = []
  for item in rec_sel.items {
    match item {
      ExprItem(e, _) => proj_fns.push(compile_expr(e, combined_bindings))
      Wildcard =>
        for j = 0; j < cte_schema.width(); j = j + 1 {
          let ord = j
          proj_fns.push(fn(r) { r.get(ord) })
        }
      TableWildcard(t) =>
        for b in combined_bindings {
          if b.table_alias == t {
            let ord = b.ordinal
            proj_fns.push(fn(r) { r.get(ord) })
          }
        }
    }
  }
  let filter_fns : Array[(Row) -> SqlValue] = []
  for rem in residual {
    filter_fns.push(compile_expr(rem, combined_bindings))
  }
  if rec_sel.where_clause is Some(we) {
    filter_fns.push(compile_expr(we, combined_bindings))
  }
  fn mk_key(r : Row, fns : Array[(Row) -> SqlValue]) -> Row {
    let arr : FixedArray[SqlValue] = FixedArray::make(fns.length(), Null)
    for i = 0; i < fns.length(); i = i + 1 {
      arr[i] = fns[i](r)
    }
    { cols: arr, }
  }
  let outer_base_idx = @operators.map_index(
    self.circuit,
    outer_base_stream,
    fn(r) { mk_key(r, base_key_fns) },
    fn(r) { r },
  )
  // Build the 2D ChildCircuit for exact retractable recursion!
  let child = self.circuit.new_child_circuit()
  let d0_base = @operators.delta0(child, base_rel.stream)
  let fb : @operators.NestedFeedback[Row] = @operators.z1_nested(child)
  let fb_idx = @operators.nested_map_index(
    child,
    fb.output,
    fn(r) { mk_key(r, rec_key_fns) },
    fn(r) { r },
  )
  let joined = @operators.nested_join_linear(child, fb_idx, outer_base_idx, fn(
    _,
    rr,
    br,
  ) {
    rr.concat(br)
  })
  let filtered = if filter_fns.is_empty() {
    joined
  } else {
    @operators.nested_filter(child, joined, fn(r) {
      for ff in filter_fns {
        if !TriBool::from_value(ff(r)).is_true() {
          return false
        }
      }
      true
    })
  }
  let projected = @operators.nested_map(child, filtered, fn(r) {
    let arr : FixedArray[SqlValue] = FixedArray::make(proj_fns.length(), Null)
    for i = 0; i < proj_fns.length(); i = i + 1 {
      arr[i] = proj_fns[i](r)
    }
    { cols: arr, }
  })
  let unioned = @operators.nested_add(child, d0_base, projected)
  let next_r = if op == Union {
    @operators.nested_distinct(child, unioned)
  } else {
    unioned
  }
  fb.connect(next_r)
  let out_stream = @operators.integrate_inner(child, next_r)
  ignore(
    child.finalize(label="WithRecursive(\{cte.name})", inputs=[
      base_rel.stream.node_id,
      outer_base_idx.node_id,
    ]),
  )
  { stream: out_stream, schema: cte_schema, }
}

///|
fn SqlEngine::compile_query(
  self : SqlEngine,
  name_hint : String,
  query : SqlQuery,
  window_seconds : Int64?,
  outer_ctes : Map[String, CompiledRel],
) -> CompiledRel raise SqlError {
  let ctes : Map[String, CompiledRel] = outer_ctes.copy()
  if query.with_clause is Some(wc) {
    for cte in wc.ctes {
      let rel = if wc.recursive {
        self.compile_recursive_cte(cte, ctes)
      } else {
        self.compile_set_expr(cte.name, cte.query, None, ctes)
      }
      ctes.set(cte.name, rel)
    }
  }
  let mut rel = self.compile_set_expr(
    name_hint,
    query.body,
    window_seconds,
    ctes,
  )
  if !query.order_by.is_empty() && query.limit is Some(lim) {
    let ob_bindings = make_bindings("", rel.schema, 0)
    let ob_fns : Array[(Row) -> SqlValue] = []
    let descs : FixedArray[Bool] = FixedArray::make(
      query.order_by.length(),
      false,
    )
    let nulls_f : FixedArray[Bool] = FixedArray::make(
      query.order_by.length(),
      false,
    )
    for i, item in query.order_by {
      ob_fns.push(compile_expr(item.expr, ob_bindings))
      descs[i] = item.desc
      nulls_f[i] = item.nulls_first.unwrap_or(false)
    }
    let keyed = @operators.map(self.circuit, rel.stream, fn(row) {
      let keys : FixedArray[SqlValue] = FixedArray::make(ob_fns.length(), Null)
      for i = 0; i < ob_fns.length(); i = i + 1 {
        keys[i] = ob_fns[i](row)
      }
      { keys, descs, nulls_first: nulls_f, row, }
    })
    let top = @operators.bottom_k_weighted(self.circuit, keyed, lim)
    let out_s = @operators.map(self.circuit, top, fn(sk) { sk.row })
    rel = { stream: out_s, schema: rel.schema, }
  }
  rel
}

///|
/// Push a batch of weighted rows (`(row_values, +1L | -1L)`) into a table input handle.
pub fn SqlEngine::push_rows(
  self : SqlEngine,
  table_name : String,
  rows : Array[(Array[SqlValue], @algebra.ZWeight)],
) -> Unit raise SqlError {
  guard self.table_inputs.get(table_name) is Some(h) else {
    raise UnknownTableOrView(SourceSpan::empty(), table_name)
  }
  let delta : @algebra.ZSet[Row] = @algebra.ZSet::with_capacity(rows.length())
  if self.schemas.get(table_name) is Some(schema) {
    for item in rows {
      if item.0.length() != schema.col_names.length() {
        raise TypeMismatch(
          SourceSpan::empty(),
          "\{schema.col_names.length()} columns",
          "\{item.0.length()} columns",
        )
      }
      delta.add_weight(Row::from_array(item.0), item.1)
    }
  } else {
    for item in rows {
      delta.add_weight(Row::from_array(item.0), item.1)
    }
  }
  @operators.push_zset(h, delta)
}

///|
/// Advance the underlying DBSP circuit by one tick and integrate all view snapshots.
pub fn SqlEngine::step(self : SqlEngine) -> Unit raise SqlError {
  self.circuit.step() catch {
    e => raise CircuitBuildError(e)
  }
  for vn in self.view_names {
    if (self.view_outputs.get(vn), self.view_snapshots.get(vn))
      is (Some(out_h), Some(snap)) {
      snap.add_in_place(out_h.read())
    }
  }
}

///|
/// Advance one tick and return the single-tick delta ZSet for `view_name`.
pub fn SqlEngine::step_view(
  self : SqlEngine,
  view_name : String,
) -> @algebra.ZSet[Row] raise SqlError {
  self.step()
  self.read_view_delta(view_name)
}

///|
/// Read the latest single-tick delta ZSet for `view_name`.
pub fn SqlEngine::read_view_delta(
  self : SqlEngine,
  view_name : String,
) -> @algebra.ZSet[Row] raise SqlError {
  match self.view_outputs.get(view_name) {
    Some(h) => h.read()
    None => raise UnknownTableOrView(SourceSpan::empty(), view_name)
  }
}

///|
/// Return the materialized cumulative snapshot ZSet for `view_name`.
pub fn SqlEngine::get_view_snapshot(
  self : SqlEngine,
  view_name : String,
) -> @algebra.ZSet[Row] raise SqlError {
  match self.view_snapshots.get(view_name) {
    Some(s) => s
    None => raise UnknownTableOrView(SourceSpan::empty(), view_name)
  }
}

///|
/// Access the schema of a declared table or view.
pub fn SqlEngine::get_schema(self : SqlEngine, name : String) -> TableSchema? {
  self.schemas.get(name)
}

///|
/// Access the underlying RootCircuit for inspection, observers, or compaction.
pub fn SqlEngine::circuit(self : SqlEngine) -> @circuit.RootCircuit {
  self.circuit
}

///|
/// Number of single-table predicates pushed down below joins.
pub fn SqlEngine::pushed_down_predicates(self : SqlEngine) -> Int32 {
  self.pushed_down_predicates
}

///|
/// Number of aggregates merged by multi-aggregate fusion.
pub fn SqlEngine::fused_aggregates(self : SqlEngine) -> Int32 {
  self.fused_aggregates
}

///|
/// List all registered materialized view names.
pub fn SqlEngine::view_names(self : SqlEngine) -> Array[String] {
  self.view_names
}

///|
/// List all registered base table names.
pub fn SqlEngine::table_names(self : SqlEngine) -> Array[String] {
  self.table_names
}

///|
/// Return a human-readable EXPLAIN summary including optimizer statistics and circuit IR.
pub fn SqlEngine::explain(self : SqlEngine) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "SqlEngine Optimizer: pushed_predicates=\{self.pushed_down_predicates}, fused_aggregates=\{self.fused_aggregates}, shared_index_hits=\{self.circuit.graph().shared_arrangement_hits()}\n",
  )
  sb.write_string(self.circuit.graph().explain_summary())
  sb.to_string()
}
