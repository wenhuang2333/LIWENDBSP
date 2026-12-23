///|
test "datalog: module dependency reachability + stratified dead_module" {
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
  let nodes = @algebra.ZSet::from_array([
    ("app", 1L),
    ("utils", 1L),
    ("core", 1L),
    ("plugin_a", 1L),
    ("plugin_b", 1L),
  ])
  let roots = @algebra.ZSet::from_array([("app", 1L)])
  let edges = @algebra.ZSet::from_array([
    (("app", "utils"), 1L),
    (("utils", "core"), 1L),
    (("app", "core"), 1L),
    (("app", "plugin_a"), 1L),
    (("plugin_a", "plugin_b"), 1L),
    (("plugin_b", "plugin_a"), 1L),
  ])

  let reach_acc : @algebra.ZSet[String] = @algebra.ZSet::empty()
  let dead_acc : @algebra.ZSet[String] = @algebra.ZSet::empty()

  compiled.push_rel("node", nodes)
  compiled.push_rel("root", roots)
  compiled.push_edge("edge", edges)
  compiled.step()
  reach_acc.add_in_place(compiled.read_delta("reach"))
  dead_acc.add_in_place(compiled.read_delta("dead_module"))
  assert_eq(reach_acc.length(), 5)
  assert_true(dead_acc.is_empty())

  // Button A: delete shortcut app->core (alternative app->utils->core keeps core alive!)
  compiled.push_edge(
    "edge",
    @algebra.ZSet::from_array([(("app", "core"), -1L)]),
  )
  compiled.step()
  assert_true(compiled.read_delta("reach").is_empty())
  assert_true(compiled.read_delta("dead_module").is_empty())

  // Button B: delete entry edge app->plugin_a -> self-supporting cycle retracted & marked dead!
  compiled.push_edge(
    "edge",
    @algebra.ZSet::from_array([(("app", "plugin_a"), -1L)]),
  )
  compiled.step()
  reach_acc.add_in_place(compiled.read_delta("reach"))
  dead_acc.add_in_place(compiled.read_delta("dead_module"))
  assert_eq(dead_acc.to_sorted_array(), [("plugin_a", 1L), ("plugin_b", 1L)])
  assert_eq(reach_acc.to_sorted_array(), [
    ("app", 1L),
    ("core", 1L),
    ("utils", 1L),
  ])
}

///|
test "datalog: non-stratifiable negation cycle is rejected statically" {
  let prog : @datalog.Program[String] = @datalog.Program::new()
  prog.input_rel("node")
  prog.derived_rel("p")
  prog.derived_rel("q")
  prog.add_antijoin("p", "node", "q")
  prog.add_antijoin("q", "node", "p")

  let ok = try {
    let _ = prog.compile()
    false
  } catch {
    StratificationViolation(cycle, _, _) => cycle.length() == 2
    _ => false
  }
  assert_true(ok)
}

///|
test "datalog: mutual recursion even/odd + unreachable matches batch oracle" {
  let prog : @datalog.Program[String] = @datalog.Program::new()
  prog.input_rel("node")
  prog.input_rel("root")
  prog.edge_rel("edge")
  prog.derived_rel("even")
  prog.derived_rel("odd")
  prog.derived_rel("reach")
  prog.derived_rel("dead")

  prog.add_copy("even", "root")
  prog.add_step("even", "odd", "edge")
  prog.add_step("odd", "even", "edge")
  prog.add_copy("reach", "even")
  prog.add_copy("reach", "odd")
  prog.add_antijoin("dead", "node", "reach")

  let compiled = prog.compile()
  let nodes = @algebra.ZSet::from_array([
    ("A", 1L),
    ("B", 1L),
    ("C", 1L),
    ("D", 1L),
  ])
  let full_r = @algebra.ZSet::from_array([("A", 1L)])
  let full_e = @algebra.ZSet::from_array([
    (("A", "B"), 1L),
    (("B", "C"), 1L),
    (("C", "B"), 1L),
  ])
  let inc_even : @algebra.ZSet[String] = @algebra.ZSet::empty()
  let inc_odd : @algebra.ZSet[String] = @algebra.ZSet::empty()
  let inc_dead : @algebra.ZSet[String] = @algebra.ZSet::empty()

  compiled.push_rel("node", nodes)
  compiled.push_rel("root", full_r)
  compiled.push_edge("edge", full_e)
  compiled.step()
  inc_even.add_in_place(compiled.read_delta("even"))
  inc_odd.add_in_place(compiled.read_delta("odd"))
  inc_dead.add_in_place(compiled.read_delta("dead"))
  let (ee, eo, ed) = @oracle.batch_even_odd_reach(nodes, full_r, full_e)
  assert_true(inc_even == ee && inc_odd == eo && inc_dead == ed)

  // Cut A->B
  let cut = @algebra.ZSet::from_array([(("A", "B"), -1L)])
  full_e.add_in_place(cut)
  compiled.push_edge("edge", cut)
  compiled.step()
  inc_even.add_in_place(compiled.read_delta("even"))
  inc_odd.add_in_place(compiled.read_delta("odd"))
  inc_dead.add_in_place(compiled.read_delta("dead"))
  let (ee2, eo2, ed2) = @oracle.batch_even_odd_reach(nodes, full_r, full_e)
  assert_true(inc_even == ee2 && inc_odd == eo2 && inc_dead == ed2)
}
