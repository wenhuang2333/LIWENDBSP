///|
test "B1/B2 bench: 50k join+groupby sum/min/max/top10 delta=1 vs batch" (
  it : @bench.T,
) {
  let n = 50000
  let circuit = @circuit.RootCircuit::new()
  let (in_h, orders) : (
    @circuit.InputHandle[@algebra.ZSet[(String, Int64)]],
    @circuit.Stream[@algebra.ZSet[(String, Int64)]],
  ) = @operators.input_zset(circuit)
  let by_cat = @operators.map_index(circuit, orders, fn(r) { r.0 }, fn(r) {
    r.1
  })
  let _ = @operators.group_by_sum(circuit, by_cat)
  let _ = @operators.group_by_min(circuit, by_cat)
  let _ = @operators.group_by_max(circuit, by_cat)
  let _ = @operators.top_k_distinct(
    circuit,
    @operators.map(circuit, orders, fn(r) { r.1 }),
    10,
  )
  let cats : Array[String] = ["books", "tech", "home", "music", "games"]
  let full : @algebra.ZSet[(String, Int64)] = @algebra.ZSet::with_capacity(n)
  let mut seed = 1337L
  for i = 0; i < n; i = i + 1 {
    seed = (seed * 1103515245L + 12345L) & 0x7FFFFFFFL
    full.add_weight((cats[i % 5], 10L + seed % 50000L), 1L)
  }
  in_h.set(full.copy())
  try! circuit.step()
  let mut toggle = 0L
  it.bench(name="dbsp_50k_delta1", () => {
    toggle += 1L
    in_h.set(@algebra.ZSet::from_array([(("tech", 100000L + toggle), 1L)]))
    try! circuit.step()
    it.keep(toggle)
  })
  it.bench(name="batch_50k_recompute", () => {
    it.keep(@oracle.batch_group_by_sum(full).length())
  })
}

///|
test "B5 steady-state: 100k churn cycles retain zero leaks" {
  let c = @circuit.RootCircuit::new()
  let (in_h, s) : (
    @circuit.InputHandle[@algebra.ZSet[Int32]],
    @circuit.Stream[@algebra.ZSet[Int32]],
  ) = @operators.input_zset(c)
  let _ = @operators.distinct(c, s)
  let base : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
  for i = 0; i < 1000; i = i + 1 {
    base.add_weight(i, 1L)
  }
  in_h.set(base)
  c.step()
  for r = 0; r < 100000; r = r + 1 {
    let k = 1000 + r % 2000
    in_h.set(@algebra.ZSet::from_array([(k, 1L)]))
    c.step()
    in_h.set(@algebra.ZSet::from_array([(k, -1L)]))
    c.step()
  }
  c.compact()
  assert_eq(c.total_live_state_entries(), 1000)
}

///|
test "B2 bench: repeated minimum extremum deletion on 20k items stays O(log N)" (
  it : @bench.T,
) {
  let c = @circuit.RootCircuit::new()
  let (in_h, s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, Int64)]],
    @circuit.Stream[@algebra.ZSet[(Int32, Int64)]],
  ) = @operators.input_zset(c)
  let _ = @operators.group_by_min(
    c,
    @operators.map_index(c, s, fn(p) { p.0 }, fn(p) { p.1 }),
  )
  let init : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::with_capacity(20000)
  for i = 0; i < 20000; i = i + 1 {
    init.add_weight((0, i.to_int64()), 1L)
  }
  in_h.set(init)
  try! c.step()
  let mut cursor = 0L
  it.bench(name="aggtree_retract_min_20k", () => {
    in_h.set(@algebra.ZSet::from_array([((0, cursor), -1L)]))
    try! c.step()
    in_h.set(@algebra.ZSet::from_array([((0, cursor), 1L)]))
    try! c.step()
    cursor = (cursor + 1L) % 20000L
    it.keep(cursor)
  })
}

///|
test "B3 bench: cyclic transitive closure single edge delete vs batch BFS" (
  it : @bench.T,
) {
  let c = @circuit.RootCircuit::new()
  let (ein, edges) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
    @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
  ) = @operators.input_zset(c)
  let _ = @operators.transitive_closure(c, edges)
  let full : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
  // Build 40 nodes with 4 local strongly connected rings + bridges
  for i = 0; i < 40; i = i + 1 {
    full.add_weight((i, (i + 1) % 40), 1L)
    if i % 4 == 0 {
      full.add_weight((i, (i + 3) % 40), 1L)
    }
  }
  ein.set(full.copy())
  try! c.step()
  let mut toggle = true
  it.bench(name="dbsp_cyclic_tc_toggle", () => {
    let dw = if toggle { -1L } else { 1L }
    toggle = !toggle
    ein.set(@algebra.ZSet::from_array([((0, 1), dw)]))
    try! c.step()
    it.keep(c.last_nested_iters())
  })
  it.bench(name="batch_cyclic_tc_bfs", () => {
    it.keep(@oracle.batch_transitive_closure(full).length())
  })
}

///|
test "B4 steady-state: SharedIndex cuts live indexed entries by >= 50% across 4 joins" {
  let n = 10000
  let c_shared = @circuit.RootCircuit::new()
  let c_indep = @circuit.RootCircuit::new()
  let (fs_in, fs_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
    @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
  ) = @operators.input_zset(c_shared)
  let (fi_in, fi_s) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
    @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
  ) = @operators.input_zset(c_indep)
  let reg : @hashmap.HashMap[
    (Int32, String),
    @operators.Arrangement[Int32, Int32],
  ] = Default::default()
  let base_arr = @operators.arrange_by(
    c_shared,
    fs_s,
    "k",
    fn(p) { p.0 },
    fn(p) { p.1 },
    reg,
  )
  for v = 0; v < 4; v = v + 1 {
    let (din, ds) : (
      @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
      @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
    ) = @operators.input_zset(c_shared)
    let reuse = @operators.arrange_by(
      c_shared,
      fs_s,
      "k",
      fn(p) { p.0 },
      fn(p) { p.1 },
      reg,
    )
    let d_arr = @operators.arrange_by(
      c_shared,
      ds,
      "k",
      fn(p) { p.0 },
      fn(p) { p.1 },
      reg,
    )
    let _ = @operators.join_arrangements(c_shared, reuse, d_arr, fn(k, va, vb) {
      (k, va, vb)
    })
    din.set(@algebra.ZSet::from_array([((v, v), 1L)]))
  }
  ignore(base_arr)
  for v = 0; v < 4; v = v + 1 {
    let (din, ds) : (
      @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
      @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
    ) = @operators.input_zset(c_indep)
    let _ = @operators.join(
      c_indep,
      @operators.map_index(c_indep, fi_s, fn(p) { p.0 }, fn(p) { p.1 }),
      @operators.map_index(c_indep, ds, fn(p) { p.0 }, fn(p) { p.1 }),
      fn(k, va, vb) { (k, va, vb) },
    )
    din.set(@algebra.ZSet::from_array([((v, v), 1L)]))
  }
  let fact : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::with_capacity(n)
  for i = 0; i < n; i = i + 1 {
    fact.add_weight((i, i), 1L)
  }
  fs_in.set(fact.copy())
  fi_in.set(fact)
  c_shared.step()
  c_indep.step()
  assert_eq(c_shared.graph().shared_arrangement_hits(), 4)
  assert_true(
    c_shared.total_live_state_entries() * 2 <=
    c_indep.total_live_state_entries(),
  )
}

///|
test "B5b steady-state: 2D recursive transitive closure churn drains to zero leak" {
  let c = @circuit.RootCircuit::new()
  let (ein, edges) : (
    @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
    @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
  ) = @operators.input_zset(c)
  let _ = @operators.transitive_closure(c, edges)
  for r = 0; r < 200; r = r + 1 {
    let a = r % 10
    let b = (r + 1) % 10
    let c2 = (r + 2) % 10
    ein.set(
      @algebra.ZSet::from_array([((a, b), 1L), ((b, c2), 1L), ((c2, a), 1L)]),
    )
    c.step()
    ein.set(
      @algebra.ZSet::from_array([((a, b), -1L), ((b, c2), -1L), ((c2, a), -1L)]),
    )
    c.step()
  }
  c.compact()
  assert_eq(c.total_live_state_entries(), 0)
}
