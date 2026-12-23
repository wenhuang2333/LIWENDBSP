///|
fn run_demo() -> Unit raise {
  println("=== LIWENDBSP Live Demo: Cyclic Module Dependency Graph ===")
  let prog : @datalog.Program[String] = @datalog.Program::new()
  prog.input_rel("node")
  prog.input_rel("root")
  prog.edge_rel("edge")
  prog.derived_rel("reach")
  prog.derived_rel("dead_module")
  prog.add_copy("reach", "root")
  prog.add_step("reach", "reach", "edge")
  prog.add_antijoin("dead_module", "node", "reach")
  let compiled = prog.compile()
  let reach_acc : @algebra.ZSet[String] = @algebra.ZSet::empty()
  let dead_acc : @algebra.ZSet[String] = @algebra.ZSet::empty()

  compiled.push_rel(
    "node",
    @algebra.ZSet::from_array([
      ("app", 1L),
      ("utils", 1L),
      ("core", 1L),
      ("plugin_a", 1L),
      ("plugin_b", 1L),
    ]),
  )
  compiled.push_rel("root", @algebra.ZSet::from_array([("app", 1L)]))
  compiled.push_edge(
    "edge",
    @algebra.ZSet::from_array([
      (("app", "utils"), 1L),
      (("utils", "core"), 1L),
      (("app", "core"), 1L),
      (("app", "plugin_a"), 1L),
      (("plugin_a", "plugin_b"), 1L),
      (("plugin_b", "plugin_a"), 1L),
    ]),
  )
  compiled.step()
  reach_acc.add_in_place(compiled.read_delta("reach"))
  dead_acc.add_in_place(compiled.read_delta("dead_module"))
  println("Tick 0 | reach=\{reach_acc.length()} dead=\{dead_acc.length()}")

  compiled.push_edge(
    "edge",
    @algebra.ZSet::from_array([(("app", "core"), -1L)]),
  )
  compiled.step()
  println(
    "Tick 1 (delete shortcut app->core) | reach_delta=\{compiled.read_delta("reach").length()} (alt path preserved!)",
  )

  compiled.push_edge(
    "edge",
    @algebra.ZSet::from_array([(("app", "plugin_a"), -1L)]),
  )
  compiled.step()
  reach_acc.add_in_place(compiled.read_delta("reach"))
  dead_acc.add_in_place(compiled.read_delta("dead_module"))
  println(
    "Tick 2 (cut cycle entry app->plugin_a) | reach=\{reach_acc.length()} dead=\{dead_acc.length()} iters=\{compiled.circuit().last_nested_iters()}",
  )
  println(compiled.circuit().graph().explain_summary())
}

///|
fn run_bench() -> Unit raise {
  println("=== LIWENDBSP Native Benchmark (B1 / B2 / B3 / B5) ===")
  // B1+B2: 100k order book join/groupby sum+min+max+top10
  let n = 100000
  let circuit = @circuit.RootCircuit::new()
  let (order_in, orders) : (
    @circuit.InputHandle[@algebra.ZSet[(String, Int64)]],
    @circuit.Stream[@algebra.ZSet[(String, Int64)]],
  ) = @operators.input_zset(circuit)
  let by_cat = @operators.map_index(circuit, orders, fn(r) { r.0 }, fn(r) {
    r.1
  })
  let _ = @operators.group_by_sum(circuit, by_cat)
  let _ = @operators.group_by_min(circuit, by_cat)
  let _ = @operators.group_by_max(circuit, by_cat)
  let prices = @operators.map(circuit, orders, fn(r) { r.1 })
  let _ = @operators.top_k_distinct(circuit, prices, 10)
  let cats : Array[String] = ["books", "tech", "home", "music", "games"]
  let full : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::with_capacity(n)
  let mut seed = 42L
  for i = 0; i < n; i = i + 1 {
    seed = (seed * 1103515245L + 12345L) & 0x7FFFFFFFL
    full.add_weight((cats[i % 5], 10L + seed % 50000L), 1L)
  }
  order_in.set(full.copy())
  circuit.step()

  let t0 = @bench.monotonic_clock_start()
  for k = 0; k < 100; k = k + 1 {
    order_in.set(
      @algebra.ZSet::from_array([(("tech", 99999L + k.to_int64()), 1L)]),
    )
    circuit.step()
  }
  let inc_us = @bench.monotonic_clock_end(t0) / 100.0
  let b0 = @bench.monotonic_clock_start()
  let _ = @oracle.batch_group_by_sum(full)
  let _ = @oracle.batch_group_by_min(full)
  let _ = @oracle.batch_group_by_max(full)
  let batch_us = @bench.monotonic_clock_end(b0)
  let speedup = if inc_us > 0.001 { batch_us / inc_us } else { 0.0 }
  println(
    "B1/B2 100K OrderBook (delta=1) | dbsp=\{inc_us} us | batch=\{batch_us} us | speedup=\{speedup}x",
  )

  // B5: 100K churn steady-state test
  let churn_c = @circuit.RootCircuit::new()
  let (ch_in, ch_s) : (
    @circuit.InputHandle[@algebra.ZSet[Int32]],
    @circuit.Stream[@algebra.ZSet[Int32]],
  ) = @operators.input_zset(churn_c)
  let _ = @operators.distinct(churn_c, ch_s)
  let base : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
  for i = 0; i < 1000; i = i + 1 {
    base.add_weight(i, 1L)
  }
  ch_in.set(base)
  churn_c.step()
  for r = 0; r < 100000; r = r + 1 {
    let k = 1000 + r % 2000
    ch_in.set(@algebra.ZSet::from_array([(k, 1L)]))
    churn_c.step()
    ch_in.set(@algebra.ZSet::from_array([(k, -1L)]))
    churn_c.step()
  }
  churn_c.compact()
  println(
    "B5 100K Churn (baseline=1000) | final_live_keys=\{churn_c.total_live_state_entries()}",
  )
}

///|
fn run_explain() -> Unit raise {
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
  engine.exec_ddl(ddl)
  println(engine.circuit().graph().to_dot())
}

///|
fn main {
  let cmd = @argparse.Command(
    "liwendbsp",
    about="LIWENDBSP streaming IVM and retractable recursive DBSP engine CLI",
    subcommands=[
      Command("demo", about="Run live cyclic dependency graph demo"),
      Command("bench", about="Run Native 100K benchmarks"),
      Command("explain", about="Print Graphviz DOT for recursive SQL view"),
    ],
  )
  let argv = @env.args()
  let slice : ArrayView[String] = if argv.length() > 1 { argv[1:] } else { [] }
  match cmd.parse_outcome(argv=slice) {
    Help(text) => println(text)
    Version(text) => println(text)
    Failed(e) => {
      println("error: \{e}")
      @env.exit(1)
    }
    Parsed(matches) =>
      match matches.subcommand {
        Some(("bench", _)) =>
          run_bench() catch {
            e => {
              println("bench error: \{e}")
              @env.exit(1)
            }
          }
        Some(("explain", _)) =>
          run_explain() catch {
            e => {
              println("explain error: \{e}")
              @env.exit(1)
            }
          }
        _ =>
          run_demo() catch {
            e => {
              println("demo error: \{e}")
              @env.exit(1)
            }
          }
      }
  }
}
