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
