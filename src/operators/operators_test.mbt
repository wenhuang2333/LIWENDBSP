///|
test "scene 1: transitive closure alternative path preservation (A->B, A->C, C->B)" {
  let circuit = @circuit.RootCircuit::new()
  let (edge_in, edges) = @operators.input_zset(circuit)
  let reach = @operators.transitive_closure(circuit, edges)
  let out = @operators.output_zset(circuit, reach)

  // Tick 0: insert triangle
  edge_in.set(
    @algebra.ZSet::from_array([
      (("A", "B"), 1L),
      (("A", "C"), 1L),
      (("C", "B"), 1L),
    ]),
  )
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [
    (("A", "B"), 1L),
    (("A", "C"), 1L),
    (("C", "B"), 1L),
  ])

  // Tick 1: delete direct shortcut A->B; alternative path A->C->B MUST keep (A, B) alive!
  edge_in.set(@algebra.ZSet::from_array([(("A", "B"), -1L)]))
  circuit.step()
  assert_true(out.read().is_empty())

  // Tick 2: delete remaining edges -> total state MUST drop strictly to 0!
  edge_in.set(@algebra.ZSet::from_array([(("A", "C"), -1L), (("C", "B"), -1L)]))
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [
    (("A", "B"), -1L),
    (("A", "C"), -1L),
    (("C", "B"), -1L),
  ])
  assert_eq(circuit.total_live_state_entries(), 0)
}

///|
test "scene 2: self-supporting cycle retraction (A -> B <-> C, delete A -> B)" {
  let circuit = @circuit.RootCircuit::new()
  let (root_in, roots) = @operators.input_zset(circuit)
  let (edge_in, edges) = @operators.input_zset(circuit)
  let reach = @operators.reachability(circuit, roots, edges)
  let out = @operators.output_zset(circuit, reach)

  root_in.set(@algebra.ZSet::from_array([("A", 1L)]))
  edge_in.set(
    @algebra.ZSet::from_array([
      (("A", "B"), 1L),
      (("B", "C"), 1L),
      (("C", "B"), 1L),
    ]),
  )
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [("A", 1L), ("B", 1L), ("C", 1L)])

  // Delete unique entry edge A->B: cycle B<->C must be completely retracted in finite steps!
  edge_in.set(@algebra.ZSet::from_array([(("A", "B"), -1L)]))
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [("B", -1L), ("C", -1L)])
  // Re-delete edges and root -> zero leak!
  edge_in.set(@algebra.ZSet::from_array([(("B", "C"), -1L), (("C", "B"), -1L)]))
  root_in.set(@algebra.ZSet::from_array([("A", -1L)]))
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [("A", -1L)])
  assert_eq(circuit.total_live_state_entries(), 0)
}

///|
test "bilinear transitive closure matches batch oracle on cyclic deletes" {
  let circuit = @circuit.RootCircuit::new()
  let (edge_in, edges) = @operators.input_zset(circuit)
  let reach = @operators.transitive_closure_bilinear(circuit, edges)
  let out = @operators.output_zset(circuit, reach)
  let full : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
  let inc : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()

  let deltas : Array[@algebra.ZSet[(Int32, Int32)]] = [
    @algebra.ZSet::from_array([
      ((0, 1), 1L),
      ((1, 2), 1L),
      ((2, 1), 1L),
      ((2, 3), 1L),
    ]),
    @algebra.ZSet::from_array([((0, 3), 1L)]),
    @algebra.ZSet::from_array([((0, 1), -1L)]),
    @algebra.ZSet::from_array([((1, 2), -1L), ((2, 1), -1L)]),
    @algebra.ZSet::from_array([((2, 3), -1L), ((0, 3), -1L)]),
  ]
  for d in deltas {
    full.add_in_place(d)
    edge_in.set(d)
    circuit.step()
    assert_true(out.read().check_sparse_invariant())
    inc.add_in_place(out.read())
    assert_true(inc == @oracle.batch_transitive_closure(full))
  }
  assert_true(inc.is_empty())
  assert_eq(circuit.total_live_state_entries(), 0)
}

///|
test "group_by_sum preserves zero-sum active group and group_by_min recovers extremum" {
  let circuit = @circuit.RootCircuit::new()
  let (in_h, input) : (
    @circuit.InputHandle[@algebra.ZSet[(String, Int64)]],
    @circuit.Stream[@algebra.ZSet[(String, Int64)]],
  ) = @operators.input_zset(circuit)
  let idx = @operators.map_index(circuit, input, fn(r) { r.0 }, fn(r) { r.1 })
  let sum_s = @operators.group_by_sum(circuit, idx)
  let count_s = @operators.group_by_count(circuit, idx)
  let min_s = @operators.group_by_min(circuit, idx)
  let med_s = @operators.group_by_median(circuit, idx)
  let sum_out = @operators.output_zset(circuit, sum_s)
  let cnt_out = @operators.output_zset(circuit, count_s)
  let min_out = @operators.output_zset(circuit, min_s)
  let med_out = @operators.output_zset(circuit, med_s)

  // Insert (+5, -5) in group "g": SUM == 0 but COUNT == 2, group MUST remain!
  in_h.set(@algebra.ZSet::from_array([(("g", 5L), 1L), (("g", -5L), 1L)]))
  circuit.step()
  assert_eq(sum_out.read().to_sorted_array(), [(("g", 0L), 1L)])
  assert_eq(cnt_out.read().to_sorted_array(), [(("g", 2L), 1L)])
  assert_eq(min_out.read().to_sorted_array(), [(("g", -5L), 1L)])
  assert_eq(med_out.read().to_sorted_array(), [(("g", -5L), 1L)])

  // Retract -5: SUM becomes +5, MIN jumps to +5
  in_h.set(@algebra.ZSet::from_array([(("g", -5L), -1L)]))
  circuit.step()
  assert_eq(sum_out.read().to_sorted_array(), [
    (("g", 0L), -1L),
    (("g", 5L), 1L),
  ])
  assert_eq(min_out.read().to_sorted_array(), [
    (("g", -5L), -1L),
    (("g", 5L), 1L),
  ])

  // Retract +5: group becomes completely empty and is physically removed
  in_h.set(@algebra.ZSet::from_array([(("g", 5L), -1L)]))
  circuit.step()
  assert_eq(sum_out.read().to_sorted_array(), [(("g", 5L), -1L)])
  assert_eq(cnt_out.read().to_sorted_array(), [(("g", 1L), -1L)])
  assert_eq(min_out.read().to_sorted_array(), [(("g", 5L), -1L)])
  assert_eq(circuit.total_live_state_entries(), 0)
}

///|
test "left_join and full_outer_join retract and restore NULL rows accurately" {
  let circuit = @circuit.RootCircuit::new()
  let (l_in, l_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, String)]],
    @circuit.Stream[@algebra.ZSet[(Int32, String)]],
  ) = @operators.input_zset(circuit)
  let (r_in, r_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, String)]],
    @circuit.Stream[@algebra.ZSet[(Int32, String)]],
  ) = @operators.input_zset(circuit)
  let l_idx = @operators.map_index(circuit, l_s, fn(p) { p.0 }, fn(p) { p.1 })
  let r_idx = @operators.map_index(circuit, r_s, fn(p) { p.0 }, fn(p) { p.1 })
  let lj = @operators.left_join(
    circuit,
    l_idx,
    r_idx,
    fn(k, a, b) { "\{k}:\{a}:\{b}" },
    fn(k, a) { "\{k}:\{a}:NULL" },
  )
  let out = @operators.output_zset(circuit, lj)
  let acc : @algebra.ZSet[String] = @algebra.ZSet::empty()

  // Insert left (1, "L1") with no right match -> emits NULL row
  l_in.set(@algebra.ZSet::from_array([((1, "L1"), 1L)]))
  circuit.step()
  acc.add_in_place(out.read())
  assert_eq(acc.to_sorted_array(), [("1:L1:NULL", 1L)])

  // Insert right (1, "R1") -> retracts NULL row and inserts matched row
  r_in.set(@algebra.ZSet::from_array([((1, "R1"), 1L)]))
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [("1:L1:R1", 1L), ("1:L1:NULL", -1L)])
  acc.add_in_place(out.read())
  assert_eq(acc.to_sorted_array(), [("1:L1:R1", 1L)])

  // Delete right (1, "R1") -> retracts matched row and restores NULL row
  r_in.set(@algebra.ZSet::from_array([((1, "R1"), -1L)]))
  circuit.step()
  acc.add_in_place(out.read())
  assert_eq(acc.to_sorted_array(), [("1:L1:NULL", 1L)])
}

///|
test "shared arrangement cache avoids duplicate state" {
  let circuit = @circuit.RootCircuit::new()
  let (a_in, a_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, String)]],
    @circuit.Stream[@algebra.ZSet[(Int32, String)]],
  ) = @operators.input_zset(circuit)
  let (b_in, b_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, String)]],
    @circuit.Stream[@algebra.ZSet[(Int32, String)]],
  ) = @operators.input_zset(circuit)
  let (c_in, c_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, String)]],
    @circuit.Stream[@algebra.ZSet[(Int32, String)]],
  ) = @operators.input_zset(circuit)
  let reg : @hashmap.HashMap[
    (Int32, String),
    @operators.Arrangement[Int32, String],
  ] = Default::default()
  let a1 = @operators.arrange_by(
    circuit,
    a_s,
    "k",
    fn(p) { p.0 },
    fn(p) { p.1 },
    reg,
  )
  let a2 = @operators.arrange_by(
    circuit,
    a_s,
    "k",
    fn(p) { p.0 },
    fn(p) { p.1 },
    reg,
  )
  let b_arr = @operators.arrange_by(
    circuit,
    b_s,
    "k",
    fn(p) { p.0 },
    fn(p) { p.1 },
    reg,
  )
  let c_arr = @operators.arrange_by(
    circuit,
    c_s,
    "k",
    fn(p) { p.0 },
    fn(p) { p.1 },
    reg,
  )
  assert_eq(circuit.graph().shared_arrangement_hits(), 1)
  let j1 = @operators.join_arrangements(circuit, a1, b_arr, fn(k, va, vb) {
    (k, va, vb)
  })
  let j2 = @operators.join_arrangements(circuit, a2, c_arr, fn(k, va, vc) {
    (k, va, vc)
  })
  let o1 = @operators.output_zset(circuit, j1)
  let o2 = @operators.output_zset(circuit, j2)

  a_in.set(@algebra.ZSet::from_array([((1, "a"), 1L)]))
  b_in.set(@algebra.ZSet::from_array([((1, "b"), 1L)]))
  c_in.set(@algebra.ZSet::from_array([((1, "c"), 1L)]))
  circuit.step()
  assert_eq(o1.read().to_sorted_array(), [((1, "a", "b"), 1L)])
  assert_eq(o2.read().to_sorted_array(), [((1, "a", "c"), 1L)])

  // Delete from A -> verify z⁻¹I(A) deletion path in join_arrangements
  a_in.set(@algebra.ZSet::from_array([((1, "a"), -1L)]))
  b_in.set(@algebra.ZSet::from_array([((1, "b2"), 1L)]))
  circuit.step()
  // ΔA ⋈ I(B) = {(1,a,-1)} ⋈ {(1,b:1),(1,b2:1)} = {(1,a,b):-1, (1,a,b2):-1}
  // z⁻¹I(A) ⋈ ΔB = {(1,a,1)} ⋈ {(1,b2,1)} = {(1,a,b2):+1}
  // Net = {(1,a,b):-1}
  assert_eq(o1.read().to_sorted_array(), [((1, "a", "b"), -1L)])
}

///|
test "rolling_window_gc evicts expired events symmetrically" {
  let circuit = @circuit.RootCircuit::new()
  let (in_h, input) : (
    @circuit.InputHandle[@algebra.ZSet[(Int64, String)]],
    @circuit.Stream[@algebra.ZSet[(Int64, String)]],
  ) = @operators.input_zset(circuit)
  let win = @operators.rolling_window_gc(circuit, input, 10L)
  let out = @operators.output_zset(circuit, win)
  let acc : @algebra.ZSet[(Int64, String)] = @algebra.ZSet::empty()

  in_h.set(@algebra.ZSet::from_array([((1L, "old"), 1L), ((5L, "mid"), 1L)]))
  circuit.step()
  acc.add_in_place(out.read())
  assert_eq(acc.length(), 2)

  // Advance max_ts to 20 -> watermark = 10 -> both 1 and 5 are evicted!
  in_h.set(@algebra.ZSet::from_array([((20L, "new"), 1L)]))
  circuit.step()
  acc.add_in_place(out.read())
  assert_eq(acc.to_sorted_array(), [((20L, "new"), 1L)])
  assert_eq(circuit.total_live_state_entries(), 1)
}

///|
test "mutual recursion even_odd_reachability matches batch oracle" {
  let circuit = @circuit.RootCircuit::new()
  let (r_in, r_s) = @operators.input_zset(circuit)
  let (e_in, e_s) = @operators.input_zset(circuit)
  let (even_s, odd_s) = @operators.even_odd_reachability(circuit, r_s, e_s)
  let even_out = @operators.output_zset(circuit, even_s)
  let odd_out = @operators.output_zset(circuit, odd_s)
  let nodes = @algebra.ZSet::from_array([("A", 1L), ("B", 1L), ("C", 1L)])
  let full_r : @algebra.ZSet[String] = @algebra.ZSet::empty()
  let full_e : @algebra.ZSet[(String, String)] = @algebra.ZSet::empty()
  let inc_even : @algebra.ZSet[String] = @algebra.ZSet::empty()
  let inc_odd : @algebra.ZSet[String] = @algebra.ZSet::empty()

  let r0 = @algebra.ZSet::from_array([("A", 1L)])
  let e0 = @algebra.ZSet::from_array([
    (("A", "B"), 1L),
    (("B", "C"), 1L),
    (("C", "A"), 1L),
  ])
  full_r.add_in_place(r0)
  full_e.add_in_place(e0)
  r_in.set(r0)
  e_in.set(e0)
  circuit.step()
  inc_even.add_in_place(even_out.read())
  inc_odd.add_in_place(odd_out.read())
  let (ee0, eo0, _) = @oracle.batch_even_odd_reach(nodes, full_r, full_e)
  assert_true(inc_even == ee0 && inc_odd == eo0)

  // Break A->B: B and C become unreachable in both even and odd sets!
  let e1 = @algebra.ZSet::from_array([(("A", "B"), -1L)])
  full_e.add_in_place(e1)
  e_in.set(e1)
  circuit.step()
  inc_even.add_in_place(even_out.read())
  inc_odd.add_in_place(odd_out.read())
  let (ee1, eo1, _) = @oracle.batch_even_odd_reach(nodes, full_r, full_e)
  assert_true(inc_even == ee1 && inc_odd == eo1)
}
