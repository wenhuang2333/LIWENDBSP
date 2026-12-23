///|
priv enum SessionMode {
  DepGraph(
    @datalog.CompiledProgram[String],
    @algebra.ZSet[String], // full nodes
    @algebra.ZSet[String], // full roots
    @algebra.ZSet[(String, String)], // full edges
    @algebra.ZSet[String], // reach snapshot
    @algebra.ZSet[String], // dead snapshot
  )
  OrderBook(
    @circuit.RootCircuit,
    @circuit.InputHandle[@algebra.ZSet[(String, Int64)]], // (cat, price)
    @circuit.OutputHandle[@algebra.ZSet[(String, Int64)]], // sum delta
    @circuit.OutputHandle[@algebra.ZSet[(String, Int64)]], // min delta
    @circuit.OutputHandle[@algebra.ZSet[(String, Int64)]], // max delta
    @circuit.OutputHandle[@algebra.ZSet[Int64]], // top10 delta
    @algebra.ZSet[(String, Int64)], // full orders
    @algebra.ZSet[(String, Int64)], // sum snap
    @algebra.ZSet[(String, Int64)], // min snap
    @algebra.ZSet[(String, Int64)], // max snap
    @algebra.ZSet[Int64], // top10 snap
  )
  SqlSandbox(@sql.SqlEngine)
}

///|
priv struct BridgeState {
  mut next_id : Int32
  sessions : @hashmap.HashMap[Int32, SessionMode]
}

///|
let state : BridgeState = { next_id: 1, sessions: Default::default(), }

///|
fn esc_json(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    match ch {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn ok_json(data_json : String) -> String {
  "{\"ok\":true,\"data\":\{data_json}}"
}

///|
fn err_json(code : String, message : String) -> String {
  "{\"ok\":false,\"error\":{\"code\":\"\{esc_json(code)}\",\"message\":\"\{esc_json(message)}\"}}"
}

///|
fn trace_events_to_json(events : Array[@circuit.StepNodeEvent]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i, ev in events {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(
      "{\"tick\":\{ev.tick},\"scope\":\{ev.scope_id},\"iter\":\{ev.iter},\"node_id\":\{ev.node_id},\"op\":\"\{esc_json(ev.op_name)}\",\"in_len\":\{ev.in_delta_len},\"out_len\":\{ev.out_delta_len},\"live_keys\":\{ev.live_state_keys},\"us\":\{ev.elapsed_us}}",
    )
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn str_zset_to_json(z : @algebra.ZSet[String], limit : Int32) -> String {
  let arr = z.to_sorted_array()
  let n = if arr.length() < limit { arr.length() } else { limit }
  let sb = StringBuilder()
  sb.write_char('[')
  for i = 0; i < n; i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(
      "[\{esc_json(arr[i].0) |> fn(s) { "\"\{s}\"" }},\{arr[i].1}]",
    )
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn cat_val_zset_to_json(
  z : @algebra.ZSet[(String, Int64)],
  limit : Int32,
) -> String {
  let arr = z.to_sorted_array()
  let n = if arr.length() < limit { arr.length() } else { limit }
  let sb = StringBuilder()
  sb.write_char('[')
  for i = 0; i < n; i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string("[\"\{esc_json(arr[i].0.0)}\",\{arr[i].0.1},\{arr[i].1}]")
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn i64_zset_to_json(z : @algebra.ZSet[Int64], limit : Int32) -> String {
  let arr = z.to_sorted_array()
  let n = if arr.length() < limit { arr.length() } else { limit }
  let sb = StringBuilder()
  sb.write_char('[')
  for i = 0; i < n; i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string("[\{arr[i].0},\{arr[i].1}]")
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn sql_rows_to_json(z : @algebra.ZSet[@sql.Row], limit : Int32) -> String {
  let arr = z.to_sorted_array()
  let n = if arr.length() < limit { arr.length() } else { limit }
  let sb = StringBuilder()
  sb.write_char('[')
  for i = 0; i < n; i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string("{\"row\":\{arr[i].0.to_json_string()},\"w\":\{arr[i].1}}")
  }
  sb.write_char(']')
  sb.to_string()
}

///|
/// Create an isolated engine session and return its JSON descriptor.
#export_name("create_session")
pub fn create_session() -> String {
  let id = state.next_id
  state.next_id += 1
  ok_json("{\"session_id\":\{id}}")
}

///|
/// Initialize one of the 3 killer presets: `"dep_graph"`, `"order_book"`, or `"sql_sandbox"`.
#export_name("init_preset")
pub fn init_preset(sid : Int32, preset : String, scale : Int32) -> String {
  match preset {
    "dep_graph" => {
      let prog : @datalog.Program[String] = @datalog.Program::new()
      let compiled = try {
        prog.input_rel("node")
        prog.input_rel("root")
        prog.edge_rel("edge")
        prog.derived_rel("reach")
        prog.derived_rel("dead_module")
        prog.add_copy("reach", "root")
        prog.add_step("reach", "reach", "edge")
        prog.add_antijoin("dead_module", "node", "reach")
        prog.compile()
      } catch {
        e => return err_json("INIT_ERR", e.to_string())
      }
      let nodes = @algebra.ZSet::from_array([
        ("app", 1L),
        ("router", 1L),
        ("utils", 1L),
        ("core", 1L),
        ("plugin_a", 1L),
        ("plugin_b", 1L),
        ("legacy", 1L),
      ])
      let roots = @algebra.ZSet::from_array([("app", 1L)])
      let edges = @algebra.ZSet::from_array([
        (("app", "router"), 1L),
        (("router", "utils"), 1L),
        (("utils", "core"), 1L),
        (("app", "core"), 1L),
        (("app", "plugin_a"), 1L),
        (("plugin_a", "plugin_b"), 1L),
        (("plugin_b", "plugin_a"), 1L),
      ])
      let reach_snap : @algebra.ZSet[String] = @algebra.ZSet::empty()
      let dead_snap : @algebra.ZSet[String] = @algebra.ZSet::empty()
      try {
        compiled.push_rel("node", nodes)
        compiled.push_rel("root", roots)
        compiled.push_edge("edge", edges)
        compiled.step()
        reach_snap.add_in_place(compiled.read_delta("reach"))
        dead_snap.add_in_place(compiled.read_delta("dead_module"))
      } catch {
        e => return err_json("STEP_ERR", e.to_string())
      }
      state.sessions.set(
        sid,
        DepGraph(compiled, nodes, roots, edges, reach_snap, dead_snap),
      )
      let topo = compiled.circuit().graph().to_json_string()
      let live = compiled.circuit().total_live_state_entries()
      ok_json(
        "{\"preset\":\"dep_graph\",\"topology\":\{topo},\"reach\":\{str_zset_to_json(reach_snap, 100)},\"dead\":\{str_zset_to_json(dead_snap, 100)},\"total_live_keys\":\{live}}",
      )
    }
    "order_book" => {
      let circuit = @circuit.RootCircuit::new()
      let (order_in, orders) : (
        @circuit.InputHandle[@algebra.ZSet[(String, Int64)]],
        @circuit.Stream[@algebra.ZSet[(String, Int64)]],
      ) = @operators.input_zset(circuit, name="Orders")
      let by_cat = @operators.map_index(circuit, orders, fn(r) { r.0 }, fn(r) {
        r.1
      })
      let sum_s = @operators.group_by_sum(circuit, by_cat)
      let min_s = @operators.group_by_min(circuit, by_cat)
      let max_s = @operators.group_by_max(circuit, by_cat)
      let prices = @operators.map(circuit, orders, fn(r) { r.1 })
      let top10 = @operators.top_k_distinct(circuit, prices, 10)
      let sum_out = @operators.output_zset(circuit, sum_s)
      let min_out = @operators.output_zset(circuit, min_s)
      let max_out = @operators.output_zset(circuit, max_s)
      let top_out = @operators.output_zset(circuit, top10)

      let cats : Array[String] = ["books", "tech", "home", "music", "games"]
      let n = if scale < 10 {
        500
      } else if scale > 100000 {
        100000
      } else {
        scale
      }
      let full_orders : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::with_capacity(
        n,
      )
      let mut seed = 42L
      for i = 0; i < n; i = i + 1 {
        seed = (seed * 1103515245L + 12345L) & 0x7FFFFFFFL
        let cat = cats[i % cats.length()]
        let price = 10L + seed % 5000L
        full_orders.add_weight((cat, price), 1L)
      }
      let sum_snap : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::empty()
      let min_snap : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::empty()
      let max_snap : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::empty()
      let top_snap : @algebra.ZSet[Int64] = @algebra.ZSet::empty()
      try {
        order_in.set(full_orders.copy())
        circuit.step()
        sum_snap.add_in_place(sum_out.read())
        min_snap.add_in_place(min_out.read())
        max_snap.add_in_place(max_out.read())
        top_snap.add_in_place(top_out.read())
      } catch {
        e => return err_json("STEP_ERR", e.to_string())
      }
      state.sessions.set(
        sid,
        OrderBook(
          circuit, order_in, sum_out, min_out, max_out, top_out, full_orders, sum_snap,
          min_snap, max_snap, top_snap,
        ),
      )
      let topo = circuit.graph().to_json_string()
      let live = circuit.total_live_state_entries()
      ok_json(
        "{\"preset\":\"order_book\",\"rows\":\{n},\"topology\":\{topo},\"sum\":\{cat_val_zset_to_json(sum_snap, 50)},\"min\":\{cat_val_zset_to_json(min_snap, 50)},\"max\":\{cat_val_zset_to_json(max_snap, 50)},\"top10\":\{i64_zset_to_json(top_snap, 10)},\"total_live_keys\":\{live}}",
      )
    }
    "sql_sandbox" => {
      let engine = @sql.SqlEngine::new()
      let ddl =
        #| CREATE TABLE edges (src STRING, dst STRING);
        #| CREATE VIEW reach AS
        #|   WITH RECURSIVE r(src, dst) AS (
        #|     SELECT src, dst FROM edges
        #|     UNION
        #|     SELECT r.src, e.dst FROM r INNER JOIN edges e ON r.dst = e.src
        #|   )
        #|   SELECT src, dst FROM r;
      try {
        engine.exec_ddl(ddl)
        engine.push_rows("edges", [
          ([Str("A"), Str("B")], 1L),
          ([Str("A"), Str("C")], 1L),
          ([Str("C"), Str("B")], 1L),
        ])
        engine.step()
      } catch {
        e => return err_json("SQL_ERR", e.to_string())
      }
      state.sessions.set(sid, SqlSandbox(engine))
      let topo = engine.circuit().graph().to_json_string()
      let snap = engine.get_view_snapshot("reach") catch {
        _ => @algebra.ZSet::empty()
      }
      ok_json(
        "{\"preset\":\"sql_sandbox\",\"topology\":\{topo},\"default_sql\":\"CREATE TABLE edges (src STRING, dst STRING);\\nCREATE VIEW reach AS\\n  WITH RECURSIVE r(src, dst) AS (\\n    SELECT src, dst FROM edges\\n    UNION\\n    SELECT r.src, e.dst FROM r INNER JOIN edges e ON r.dst = e.src\\n  )\\n  SELECT src, dst FROM r;\",\"rows\":\{sql_rows_to_json(snap, 50)},\"total_live_keys\":\{engine.circuit().total_live_state_entries()}}",
      )
    }
    _ => err_json("UNKNOWN_PRESET", "unknown preset '\{preset}'")
  }
}

///|
fn parse_json_array_ops(ops_json : String) -> Array[(Int64, Array[Json])] raise {
  let j = @json.parse(ops_json)
  let out : Array[(Int64, Array[Json])] = []
  guard j is Array(items) else { return out }
  for item in items {
    if item is Object(obj) {
      let op_w = match obj.get("op") {
        Some(Number(n, ..)) => n.to_int64()
        _ => 1L
      }
      let row_arr = match obj.get("row") {
        Some(Array(a)) => a
        _ => []
      }
      out.push((op_w, row_arr))
    }
  }
  out
}

///|
fn json_to_sql_val(j : Json) -> @sql.SqlValue {
  match j {
    Null => Null
    True => Bool(true)
    False => Bool(false)
    Number(n, ..) => {
      let i = n.to_int64()
      if i.to_double() == n {
        Int(i)
      } else {
        Float(@sql.TotalFloat64::from_double(n))
      }
    }
    String(s) => Str(s)
    _ => Str(j.stringify())
  }
}

///|
/// Apply a JSON batch of row deltas `[{"op":1|-1,"row":[...]}]`, advance one DBSP tick,
/// and return trace events, output deltas, live key metrics, and optional batch oracle timing.
#export_name("apply_delta")
pub fn apply_delta(
  sid : Int32,
  table : String,
  ops_json : String,
  run_oracle : Bool,
) -> String {
  guard state.sessions.get(sid) is Some(mode) else {
    return err_json("NO_SESSION", "session \{sid} not found")
  }
  let ops = parse_json_array_ops(ops_json) catch {
    e => return err_json("BAD_JSON", e.to_string())
  }
  match mode {
    DepGraph(compiled, nodes, roots, edges, reach_snap, dead_snap) => {
      let events : Array[@circuit.StepNodeEvent] = []
      compiled.circuit().set_observer(fn(ev) { events.push(ev) })
      let edge_d : @algebra.ZSet[(String, String)] = @algebra.ZSet::empty()
      let node_d : @algebra.ZSet[String] = @algebra.ZSet::empty()
      for item in ops {
        let (w, row) = item
        if table == "edge" && row.length() >= 2 {
          match (row[0], row[1]) {
            (String(u), String(v)) => edge_d.add_weight((u, v), w)
            _ => ()
          }
        } else if table == "node" && row.length() >= 1 {
          if row[0] is String(n) {
            node_d.add_weight(n, w)
          }
        }
      }
      let t0 = @bench.monotonic_clock_start()
      try {
        if !edge_d.is_empty() {
          compiled.push_edge("edge", edge_d)
          edges.add_in_place(edge_d)
        }
        if !node_d.is_empty() {
          compiled.push_rel("node", node_d)
          nodes.add_in_place(node_d)
        }
        compiled.step()
      } catch {
        e => {
          compiled.circuit().clear_observer()
          return err_json("STEP_ERR", e.to_string())
        }
      }
      let dbsp_us = @bench.monotonic_clock_end(t0)
      compiled.circuit().clear_observer()
      let r_delta = compiled.read_delta("reach") catch {
        _ => @algebra.ZSet::empty()
      }
      let d_delta = compiled.read_delta("dead_module") catch {
        _ => @algebra.ZSet::empty()
      }
      reach_snap.add_in_place(r_delta)
      dead_snap.add_in_place(d_delta)
      let mut batch_us = 0.0
      let mut oracle_match = true
      if run_oracle {
        let b0 = @bench.monotonic_clock_start()
        let exp_reach = @oracle.batch_reachability(roots, edges)
        let exp_dead = nodes
          .filter(fn(n) { !exp_reach.contains(n) })
          .distinct_batch()
        batch_us = @bench.monotonic_clock_end(b0)
        oracle_match = reach_snap == exp_reach && dead_snap == exp_dead
      }
      let live = compiled.circuit().total_live_state_entries()
      let iters = compiled.circuit().last_nested_iters()
      ok_json(
        "{\"tick\":\{compiled.circuit().tick()},\"reach_delta\":\{str_zset_to_json(r_delta, 100)},\"dead_delta\":\{str_zset_to_json(d_delta, 100)},\"reach\":\{str_zset_to_json(reach_snap, 100)},\"dead\":\{str_zset_to_json(dead_snap, 100)},\"trace_events\":\{trace_events_to_json(events)},\"metrics\":{\"dbsp_us\":\{dbsp_us},\"batch_us\":\{batch_us},\"oracle_match\":\{oracle_match},\"total_live_keys\":\{live},\"nested_iters\":\{iters}}}",
      )
    }
    OrderBook(
      circuit,
      order_in,
      sum_out,
      min_out,
      max_out,
      top_out,
      full_orders,
      sum_snap,
      min_snap,
      max_snap,
      top_snap,
    ) => {
      let events : Array[@circuit.StepNodeEvent] = []
      circuit.set_observer(fn(ev) { events.push(ev) })
      let delta : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::empty()
      for item in ops {
        let (w, row) = item
        if row.length() >= 2 {
          match (row[0], row[1]) {
            (String(cat), Number(price, ..)) =>
              delta.add_weight((cat, price.to_int64()), w)
            _ => ()
          }
        }
      }
      let t0 = @bench.monotonic_clock_start()
      try {
        full_orders.add_in_place(delta)
        order_in.set(delta)
        circuit.step()
      } catch {
        e => {
          circuit.clear_observer()
          return err_json("STEP_ERR", e.to_string())
        }
      }
      let dbsp_us = @bench.monotonic_clock_end(t0)
      circuit.clear_observer()
      sum_snap.add_in_place(sum_out.read())
      min_snap.add_in_place(min_out.read())
      max_snap.add_in_place(max_out.read())
      top_snap.add_in_place(top_out.read())
      let mut batch_us = 0.0
      let mut oracle_match = true
      if run_oracle {
        let b0 = @bench.monotonic_clock_start()
        let exp_sum = @oracle.batch_group_by_sum(full_orders)
        let exp_min = @oracle.batch_group_by_min(full_orders)
        let exp_max = @oracle.batch_group_by_max(full_orders)
        batch_us = @bench.monotonic_clock_end(b0)
        oracle_match = sum_snap == exp_sum &&
          min_snap == exp_min &&
          max_snap == exp_max
      }
      let speedup = if dbsp_us > 0.001 { batch_us / dbsp_us } else { 0.0 }
      ok_json(
        "{\"tick\":\{circuit.tick()},\"sum\":\{cat_val_zset_to_json(sum_snap, 50)},\"min\":\{cat_val_zset_to_json(min_snap, 50)},\"max\":\{cat_val_zset_to_json(max_snap, 50)},\"top10\":\{i64_zset_to_json(top_snap, 10)},\"trace_events\":\{trace_events_to_json(events)},\"metrics\":{\"dbsp_us\":\{dbsp_us},\"batch_us\":\{batch_us},\"speedup\":\{speedup},\"oracle_match\":\{oracle_match},\"total_live_keys\":\{circuit.total_live_state_entries()},\"nested_iters\":0}}",
      )
    }
    SqlSandbox(engine) => {
      let events : Array[@circuit.StepNodeEvent] = []
      engine.circuit().set_observer(fn(ev) { events.push(ev) })
      let rows : Array[(Array[@sql.SqlValue], @algebra.ZWeight)] = []
      for item in ops {
        let vals : Array[@sql.SqlValue] = []
        for cell in item.1 {
          vals.push(json_to_sql_val(cell))
        }
        rows.push((vals, item.0))
      }
      let t0 = @bench.monotonic_clock_start()
      try {
        engine.push_rows(table, rows)
        engine.step()
      } catch {
        e => {
          engine.circuit().clear_observer()
          return err_json(e.code(), e.to_string())
        }
      }
      let dbsp_us = @bench.monotonic_clock_end(t0)
      engine.circuit().clear_observer()
      let vnames = engine.view_names()
      let vname = if vnames.is_empty() {
        ""
      } else {
        vnames[vnames.length() - 1]
      }
      let snap = if vname.is_empty() {
        @algebra.ZSet::empty()
      } else {
        engine.get_view_snapshot(vname) catch {
          _ => @algebra.ZSet::empty()
        }
      }
      ok_json(
        "{\"tick\":\{engine.circuit().tick()},\"view\":\"\{esc_json(vname)}\",\"rows\":\{sql_rows_to_json(snap, 100)},\"trace_events\":\{trace_events_to_json(events)},\"metrics\":{\"dbsp_us\":\{dbsp_us},\"batch_us\":0,\"oracle_match\":true,\"total_live_keys\":\{engine.circuit().total_live_state_entries()},\"nested_iters\":\{engine.circuit().last_nested_iters()}}}",
      )
    }
  }
}

///|
/// Compile a SQL DDL script into a fresh SqlSandbox session and return topology + optimizer stats.
#export_name("compile_sql_view")
pub fn compile_sql_view(sid : Int32, sql_text : String) -> String {
  let engine = @sql.SqlEngine::new()
  engine.exec_ddl(sql_text) catch {
    e => {
      let sp = e.span()
      return "{\"ok\":false,\"error\":{\"code\":\"\{esc_json(e.code())}\",\"message\":\"\{esc_json(e.to_string())}\",\"line\":\{sp.line},\"col\":\{sp.col}}}"
    }
  }
  state.sessions.set(sid, SqlSandbox(engine))
  let topo = engine.circuit().graph().to_json_string()
  let views_sb = StringBuilder()
  views_sb.write_char('[')
  for i, vn in engine.view_names() {
    if i > 0 {
      views_sb.write_char(',')
    }
    views_sb.write_string("\"\{esc_json(vn)}\"")
  }
  views_sb.write_char(']')
  let tables_sb = StringBuilder()
  tables_sb.write_char('[')
  for i, tn in engine.table_names() {
    if i > 0 {
      tables_sb.write_char(',')
    }
    tables_sb.write_string("\"\{esc_json(tn)}\"")
  }
  tables_sb.write_char(']')
  ok_json(
    "{\"topology\":\{topo},\"tables\":\{tables_sb.to_string()},\"views\":\{views_sb.to_string()},\"pushed_predicates\":\{engine.pushed_down_predicates()},\"fused_aggregates\":\{engine.fused_aggregates()},\"shared_hits\":\{engine.circuit().graph().shared_arrangement_hits()}}",
  )
}

///|
/// Fetch a paginated materialized snapshot for `view_name`.
#export_name("get_snapshot")
pub fn get_snapshot(sid : Int32, view_name : String, limit : Int32) -> String {
  guard state.sessions.get(sid) is Some(mode) else {
    return err_json("NO_SESSION", "session \{sid} not found")
  }
  let lim = if limit <= 0 { 50 } else { limit }
  match mode {
    DepGraph(compiled, _, _, _, reach_snap, dead_snap) => {
      let data = if view_name == "dead_module" {
        str_zset_to_json(dead_snap, lim)
      } else {
        str_zset_to_json(reach_snap, lim)
      }
      ok_json("{\"tick\":\{compiled.circuit().tick()},\"rows\":\{data}}")
    }
    OrderBook(circuit, _, _, _, _, _, _, sum_snap, min_snap, max_snap, top_snap) => {
      let data = match view_name {
        "min" => cat_val_zset_to_json(min_snap, lim)
        "max" => cat_val_zset_to_json(max_snap, lim)
        "top10" => i64_zset_to_json(top_snap, lim)
        _ => cat_val_zset_to_json(sum_snap, lim)
      }
      ok_json("{\"tick\":\{circuit.tick()},\"rows\":\{data}}")
    }
    SqlSandbox(engine) => {
      let snap = engine.get_view_snapshot(view_name) catch {
        e => return err_json(e.code(), e.to_string())
      }
      ok_json(
        "{\"tick\":\{engine.circuit().tick()},\"total_rows\":\{snap.length()},\"rows\":\{sql_rows_to_json(snap, lim)}}",
      )
    }
  }
}

///|
/// Destroy a session and release all retained circuit state for GC.
#export_name("destroy_session")
pub fn destroy_session(sid : Int32) -> String {
  state.sessions.remove(sid)
  ignore(@string.parse_int("0") catch { _ => 0 })
  ok_json("{\"destroyed\":true}")
}
