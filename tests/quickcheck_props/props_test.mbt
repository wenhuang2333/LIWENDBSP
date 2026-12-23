///|
/// High-collision small-key delta sequence generator (forces frequent cancellations & retractions).
fn make_dense_steps(
  raw : Array[(Int32, Int64)],
  key_mod : Int32,
  positive_only : Bool,
) -> Array[@algebra.ZSet[Int32]] {
  let steps : Array[@algebra.ZSet[Int32]] = []
  let full : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
  let mut cur : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
  for i, item in raw {
    let k = (item.0 % key_mod + key_mod) % key_mod
    let mut dw = item.1 % 4L - 1L
    if dw == 0L {
      dw = 1L
    }
    if positive_only && full.weight(k) + cur.weight(k) + dw < 0L {
      dw = -dw
    }
    cur.add_weight(k, dw)
    if (i + 1) % 3 == 0 {
      full.add_in_place(cur)
      steps.push(cur)
      cur = @algebra.ZSet::empty()
    }
  }
  if !cur.is_empty() {
    steps.push(cur)
  }
  steps
}

///|
fn make_pair_steps(
  raw : Array[(Int32, Int32, Int64)],
  k_mod : Int32,
  v_mod : Int32,
  positive_only : Bool,
) -> Array[@algebra.ZSet[(Int32, Int32)]] {
  let steps : Array[@algebra.ZSet[(Int32, Int32)]] = []
  let full : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
  let mut cur : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
  for i, item in raw {
    let k = (item.0 % k_mod + k_mod) % k_mod
    let v = (item.1 % v_mod + v_mod) % v_mod
    let mut dw = item.2 % 3L - 1L
    if dw == 0L {
      dw = 1L
    }
    if positive_only && full.weight((k, v)) + cur.weight((k, v)) + dw < 0L {
      dw = -dw
    }
    cur.add_weight((k, v), dw)
    if (i + 1) % 3 == 0 {
      full.add_in_place(cur)
      steps.push(cur)
      cur = @algebra.ZSet::empty()
    }
  }
  if !cur.is_empty() {
    steps.push(cur)
  }
  steps
}

///|
test "Q03: fundamental theorem of stream calculus I(D(s)) == s and D(I(s)) == s" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int64)]) {
      let steps = make_dense_steps(raw, 6, false)
      let c1 = @circuit.RootCircuit::new()
      let (in1, s1) = @operators.input_zset(c1)
      let id1 = @operators.output_zset(
        c1,
        @operators.integrate(c1, @operators.differentiate(c1, s1)),
      )
      let c2 = @circuit.RootCircuit::new()
      let (in2, s2) = @operators.input_zset(c2)
      let id2 = @operators.output_zset(
        c2,
        @operators.differentiate(c2, @operators.integrate(c2, s2)),
      )
      for d in steps {
        in1.set(d)
        in2.set(d)
        try {
          c1.step()
          c2.step()
        } catch {
          _ => return false
        }
        if id1.read() != d || id2.read() != d {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q05 & Q06: linear operators and 1D Distinct H under signed streams" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int64)]) {
      let steps = make_dense_steps(raw, 7, false)
      let c = @circuit.RootCircuit::new()
      let (in_h, s) = @operators.input_zset(c)
      let filt = @operators.filter(c, s, fn(k) { k % 2 == 0 })
      let mapped = @operators.map(c, s, fn(k) { k % 3 })
      let dist = @operators.distinct(c, s)
      let fo = @operators.output_zset(c, filt)
      let mo = @operators.output_zset(c, mapped)
      let do_ = @operators.output_zset(c, dist)
      let full : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      let f_acc : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      let m_acc : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      let d_acc : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      for d in steps {
        full.add_in_place(d)
        in_h.set(d)
        c.step() catch {
          _ => return false
        }
        f_acc.add_in_place(fo.read())
        m_acc.add_in_place(mo.read())
        d_acc.add_in_place(do_.read())
        if f_acc != full.filter(fn(k) { k % 2 == 0 }) {
          return false
        }
        if m_acc != full.map(fn(k) { k % 3 }) {
          return false
        }
        if d_acc != @oracle.batch_distinct(full) {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q07-Q09: Join, SemiJoin, Antijoin, LeftJoin, FullOuterJoin vs brute oracle" {
  @quickcheck.check(
    fn(pair : (Array[(Int32, Int32, Int64)], Array[(Int32, Int32, Int64)])) {
      let (raw_a, raw_b) = pair
      let sa = make_pair_steps(raw_a, 4, 3, true)
      let sb = make_pair_steps(raw_b, 4, 3, true)
      let n = if sa.length() > sb.length() { sa.length() } else { sb.length() }
      let c = @circuit.RootCircuit::new()
      let (ai, a_s) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c)
      let (bi, b_s) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c)
      let a_idx = @operators.map_index(c, a_s, fn(p) { p.0 }, fn(p) { p.1 })
      let b_idx = @operators.map_index(c, b_s, fn(p) { p.0 }, fn(p) { p.1 })
      let b_keys = @operators.map(c, b_s, fn(p) { p.0 })
      let j_out = @operators.output_zset(
        c,
        @operators.join(c, a_idx, b_idx, fn(k, va, vb) { (k, va, vb) }),
      )
      let s_out = @operators.output_zset(
        c,
        @operators.semi_join(c, a_idx, b_keys),
      )
      let an_out = @operators.output_zset(
        c,
        @operators.antijoin(c, a_idx, b_keys),
      )
      let lj_out = @operators.output_zset(
        c,
        @operators.left_join(c, a_idx, b_idx, fn(k, va, vb) { (k, va, vb) }, fn(
          k,
          va,
        ) {
          (k, va, -1)
        }),
      )
      let fj_out = @operators.output_zset(
        c,
        @operators.full_outer_join(
          c,
          a_idx,
          b_idx,
          fn(k, va, vb) { (k, va, vb) },
          fn(k, va) { (k, va, -1) },
          fn(k, vb) { (k, -1, vb) },
        ),
      )
      let fa : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let fb : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let ja : @algebra.ZSet[(Int32, Int32, Int32)] = @algebra.ZSet::empty()
      let sem : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let ant : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let lja : @algebra.ZSet[(Int32, Int32, Int32)] = @algebra.ZSet::empty()
      let fja : @algebra.ZSet[(Int32, Int32, Int32)] = @algebra.ZSet::empty()
      for i = 0; i < n; i = i + 1 {
        let da = if i < sa.length() { sa[i] } else { @algebra.ZSet::empty() }
        let db = if i < sb.length() { sb[i] } else { @algebra.ZSet::empty() }
        fa.add_in_place(da)
        fb.add_in_place(db)
        ai.set(da)
        bi.set(db)
        c.step() catch {
          _ => return false
        }
        ja.add_in_place(j_out.read())
        sem.add_in_place(s_out.read())
        ant.add_in_place(an_out.read())
        lja.add_in_place(lj_out.read())
        fja.add_in_place(fj_out.read())
        if ja != @oracle.batch_join(fa, fb, fn(k, va, vb) { (k, va, vb) }) {
          return false
        }
        if sem != @oracle.batch_semi_join(fa, fb) {
          return false
        }
        if ant != @oracle.batch_antijoin(fa, fb) {
          return false
        }
        if lja !=
          @oracle.batch_left_join(fa, fb, fn(k, va, vb) { (k, va, vb) }, fn(
            k,
            va,
          ) {
            (k, va, -1)
          }) {
          return false
        }
        if fja !=
          @oracle.batch_full_outer_join(
            fa,
            fb,
            fn(k, va, vb) { (k, va, vb) },
            fn(k, va) { (k, va, -1) },
            fn(k, vb) { (k, -1, vb) },
          ) {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q11-Q14: GroupBy Sum/Count/Min/Max/Median/CountDistinct and TopK vs oracle" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int32, Int64)]) {
      let c = @circuit.RootCircuit::new()
      let (in_h, s) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int64)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int64)]],
      ) = @operators.input_zset(c)
      let idx = @operators.map_index(c, s, fn(p) { p.0 }, fn(p) { p.1 })
      let vals = @operators.map(c, s, fn(p) { p.1 })
      let sum_o = @operators.output_zset(c, @operators.group_by_sum(c, idx))
      let cnt_o = @operators.output_zset(c, @operators.group_by_count(c, idx))
      let min_o = @operators.output_zset(c, @operators.group_by_min(c, idx))
      let max_o = @operators.output_zset(c, @operators.group_by_max(c, idx))
      let med_o = @operators.output_zset(c, @operators.group_by_median(c, idx))
      let cd_o = @operators.output_zset(
        c,
        @operators.group_by_count_distinct(c, idx),
      )
      let top_o = @operators.output_zset(
        c,
        @operators.top_k_distinct(c, vals, 3),
      )
      let sym_vals : FixedArray[Int64] = [-5L, -2L, 0L, 2L, 5L]
      let full : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let sa : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let ca : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let mia : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let maa : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let mea : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let cda : @algebra.ZSet[(Int32, Int64)] = @algebra.ZSet::empty()
      let tka : @algebra.ZSet[Int64] = @algebra.ZSet::empty()
      for item in raw {
        let g = (item.0 % 3 + 3) % 3
        let v = sym_vals[(item.1 % 5 + 5) % 5]
        let mut dw = if item.2 % 2L == 0L { 1L } else { -1L }
        if full.weight((g, v)) + dw < 0L {
          dw = 1L
        }
        let d = @algebra.ZSet::from_array([((g, v), dw)])
        full.add_in_place(d)
        in_h.set(d)
        c.step() catch {
          _ => return false
        }
        sa.add_in_place(sum_o.read())
        ca.add_in_place(cnt_o.read())
        mia.add_in_place(min_o.read())
        maa.add_in_place(max_o.read())
        mea.add_in_place(med_o.read())
        cda.add_in_place(cd_o.read())
        tka.add_in_place(top_o.read())
        if sa != @oracle.batch_group_by_sum(full) {
          return false
        }
        if ca != @oracle.batch_group_by_count(full) {
          return false
        }
        if mia != @oracle.batch_group_by_min(full) {
          return false
        }
        if maa != @oracle.batch_group_by_max(full) {
          return false
        }
        if mea != @oracle.batch_group_by_median(full) {
          return false
        }
        if cda != @oracle.batch_group_by_count_distinct(full) {
          return false
        }
        if tka != @oracle.batch_top_k_distinct(full.map(fn(p) { p.1 }), 3) {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q16: 2D linear transitive closure on adversarial cyclic graphs + zero leak" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int32, Int64)]) {
      let c = @circuit.RootCircuit::new()
      let (edge_in, edges) = @operators.input_zset(c)
      let reach = @operators.transitive_closure(c, edges)
      let out = @operators.output_zset(c, reach)
      let full : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let inc : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let steps = make_pair_steps(raw, 5, 5, true)
      for d in steps {
        // Keep edge weights in {0, 1} to model graph edges
        let graph_d : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
        d.each(fn(e, dw) {
          let cur_w = full.weight(e)
          let target = if cur_w == 0L && dw > 0L {
            1L
          } else if cur_w > 0L && dw < 0L {
            0L
          } else {
            cur_w
          }
          graph_d.add_weight(e, target - cur_w)
        })
        if graph_d.is_empty() {
          continue
        }
        full.add_in_place(graph_d)
        edge_in.set(graph_d)
        c.step() catch {
          _ => return false
        }
        if !out.read().check_sparse_invariant() {
          return false
        }
        inc.add_in_place(out.read())
        if inc != @oracle.batch_transitive_closure(full) {
          return false
        }
      }
      // Drain entire graph and assert ZERO residual trace entries!
      if !full.is_empty() {
        edge_in.set(full.neg())
        c.step() catch {
          _ => return false
        }
        inc.add_in_place(out.read())
      }
      inc.is_empty() && c.total_live_state_entries() == 0
    },
    count=500U,
  )
}

///|
test "Q17: 2D bilinear transitive closure (R = E U R join R) + zero leak" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int32, Int64)]) {
      let c = @circuit.RootCircuit::new()
      let (edge_in, edges) = @operators.input_zset(c)
      let reach = @operators.transitive_closure_bilinear(c, edges)
      let out = @operators.output_zset(c, reach)
      let full : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let inc : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let steps = make_pair_steps(raw, 4, 4, true)
      for d in steps {
        let graph_d : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
        d.each(fn(e, dw) {
          let cur_w = full.weight(e)
          let target = if cur_w == 0L && dw > 0L {
            1L
          } else if cur_w > 0L && dw < 0L {
            0L
          } else {
            cur_w
          }
          graph_d.add_weight(e, target - cur_w)
        })
        if graph_d.is_empty() {
          continue
        }
        full.add_in_place(graph_d)
        edge_in.set(graph_d)
        c.step() catch {
          _ => return false
        }
        inc.add_in_place(out.read())
        if inc != @oracle.batch_transitive_closure(full) {
          return false
        }
      }
      if !full.is_empty() {
        edge_in.set(full.neg())
        c.step() catch {
          _ => return false
        }
        inc.add_in_place(out.read())
      }
      inc.is_empty() && c.total_live_state_entries() == 0
    },
    count=300U,
  )
}

///|
test "Q18: Datalog mutual recursion even/odd + stratified dead vs oracle" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int32, Int64)]) {
      let prog : @datalog.Program[Int32] = @datalog.Program::new()
      let compiled = try {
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
        prog.compile()
      } catch {
        _ => return false
      }
      let nodes = @algebra.ZSet::from_array([
        (0, 1L),
        (1, 1L),
        (2, 1L),
        (3, 1L),
        (4, 1L),
      ])
      let roots = @algebra.ZSet::from_array([(0, 1L)])
      let full_e : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let inc_e : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      let inc_o : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      let inc_d : @algebra.ZSet[Int32] = @algebra.ZSet::empty()
      try {
        compiled.push_rel("node", nodes)
        compiled.push_rel("root", roots)
        compiled.step()
        inc_e.add_in_place(compiled.read_delta("even"))
        inc_o.add_in_place(compiled.read_delta("odd"))
        inc_d.add_in_place(compiled.read_delta("dead"))
      } catch {
        _ => return false
      }
      let steps = make_pair_steps(raw, 5, 5, true)
      for d in steps {
        let gd : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
        d.each(fn(e, dw) {
          let cw = full_e.weight(e)
          let tw = if cw == 0L && dw > 0L {
            1L
          } else if cw > 0L && dw < 0L {
            0L
          } else {
            cw
          }
          gd.add_weight(e, tw - cw)
        })
        if gd.is_empty() {
          continue
        }
        full_e.add_in_place(gd)
        try {
          compiled.push_edge("edge", gd)
          compiled.step()
          inc_e.add_in_place(compiled.read_delta("even"))
          inc_o.add_in_place(compiled.read_delta("odd"))
          inc_d.add_in_place(compiled.read_delta("dead"))
        } catch {
          _ => return false
        }
        let (ee, eo, ed) = @oracle.batch_even_odd_reach(nodes, roots, full_e)
        if inc_e != ee || inc_o != eo || inc_d != ed {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q20: end-to-end SQL WITH RECURSIVE matches batch TC oracle" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int32, Int64)]) {
      let engine = @sql.SqlEngine::new()
      let ddl =
        #| CREATE TABLE edges (src INT, dst INT);
        #| CREATE VIEW reach AS
        #|   WITH RECURSIVE r(src, dst) AS (
        #|     SELECT src, dst FROM edges
        #|     UNION
        #|     SELECT r.src, e.dst FROM r INNER JOIN edges e ON r.dst = e.src
        #|   )
        #|   SELECT src, dst FROM r;
      engine.exec_ddl(ddl) catch {
        _ => return false
      }
      let full : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      for item in raw {
        let u = (item.0 % 4 + 4) % 4
        let v = (item.1 % 4 + 4) % 4
        let cw = full.weight((u, v))
        let dw = if cw == 0L { 1L } else { -1L }
        full.add_weight((u, v), dw)
        try {
          engine.push_rows("edges", [
            ([Int(u.to_int64()), Int(v.to_int64())], dw),
          ])
          ignore(engine.step_view("reach"))
        } catch {
          _ => return false
        }
        let exp = @oracle.batch_transitive_closure(full)
        let exp_rows : @algebra.ZSet[@sql.Row] = @algebra.ZSet::empty()
        exp.each(fn(p, w) {
          exp_rows.add_weight(
            @sql.Row::from_array([Int(p.0.to_int64()), Int(p.1.to_int64())]),
            w,
          )
        })
        let got = engine.get_view_snapshot("reach") catch { _ => return false }
        if got != exp_rows {
          return false
        }
      }
      true
    },
    count=150U,
  )
}

///|
test "Q10: SharedIndex multi-join matches independent joins bit-for-bit" {
  @quickcheck.check(
    fn(raw : (Array[(Int32, Int32, Int64)], Array[(Int32, Int32, Int64)])) {
      let sa = make_pair_steps(raw.0, 4, 3, true)
      let sb = make_pair_steps(raw.1, 4, 3, true)
      let n = if sa.length() > sb.length() { sa.length() } else { sb.length() }
      let c_shared = @circuit.RootCircuit::new()
      let c_indep = @circuit.RootCircuit::new()
      let (ai1, as1) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c_shared)
      let (bi1, bs1) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c_shared)
      let reg : @hashmap.HashMap[
        (Int32, String),
        @operators.Arrangement[Int32, Int32],
      ] = Default::default()
      let a_arr1 = @operators.arrange_by(
        c_shared,
        as1,
        "k",
        fn(p) { p.0 },
        fn(p) { p.1 },
        reg,
      )
      let a_arr2 = @operators.arrange_by(
        c_shared,
        as1,
        "k",
        fn(p) { p.0 },
        fn(p) { p.1 },
        reg,
      )
      let b_arr = @operators.arrange_by(
        c_shared,
        bs1,
        "k",
        fn(p) { p.0 },
        fn(p) { p.1 },
        reg,
      )
      if c_shared.graph().shared_arrangement_hits() != 1 {
        return false
      }
      let o_s1 = @operators.output_zset(
        c_shared,
        @operators.join_arrangements(c_shared, a_arr1, b_arr, fn(k, va, vb) {
          (k, va, vb)
        }),
      )
      let o_s2 = @operators.output_zset(
        c_shared,
        @operators.join_arrangements(c_shared, a_arr2, b_arr, fn(k, va, vb) {
          (k, va, vb)
        }),
      )

      let (ai2, as2) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c_indep)
      let (bi2, bs2) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c_indep)
      let o_i = @operators.output_zset(
        c_indep,
        @operators.join(
          c_indep,
          @operators.map_index(c_indep, as2, fn(p) { p.0 }, fn(p) { p.1 }),
          @operators.map_index(c_indep, bs2, fn(p) { p.0 }, fn(p) { p.1 }),
          fn(k, va, vb) { (k, va, vb) },
        ),
      )

      for i = 0; i < n; i = i + 1 {
        let da = if i < sa.length() { sa[i] } else { @algebra.ZSet::empty() }
        let db = if i < sb.length() { sb[i] } else { @algebra.ZSet::empty() }
        ai1.set(da)
        bi1.set(db)
        ai2.set(da.copy())
        bi2.set(db.copy())
        try {
          c_shared.step()
          c_indep.step()
        } catch {
          _ => return false
        }
        if o_s1.read() != o_i.read() || o_s2.read() != o_i.read() {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q15: rolling_window_gc matches batch watermark filter across advancing timestamps" {
  @quickcheck.check(
    fn(raw : Array[(Int32, Int32, Int64)]) {
      let win_size = 5L
      let c = @circuit.RootCircuit::new()
      let (in_h, s) : (
        @circuit.InputHandle[@algebra.ZSet[(Int64, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int64, Int32)]],
      ) = @operators.input_zset(c)
      let out = @operators.output_zset(
        c,
        @operators.rolling_window_gc(c, s, win_size),
      )
      let full : @algebra.ZSet[(Int64, Int32)] = @algebra.ZSet::empty()
      let inc : @algebra.ZSet[(Int64, Int32)] = @algebra.ZSet::empty()
      let mut max_ts : Int64? = None
      for item in raw {
        let ts = ((item.0 % 20 + 20) % 20).to_int64()
        let p = (item.1 % 4 + 4) % 4
        let dw = if item.2 % 2L == 0L { 1L } else { -1L }
        if dw < 0L && full.weight((ts, p)) <= 0L {
          continue
        }
        let d = @algebra.ZSet::from_array([((ts, p), dw)])
        if dw > 0L {
          max_ts = match max_ts {
            None => Some(ts)
            Some(m) => Some(if ts > m { ts } else { m })
          }
        }
        let wm = match max_ts {
          Some(m) => m - win_size
          None => 0L
        }
        // Only record non-expired positive arrivals into oracle base table
        if max_ts is None || ts >= wm {
          full.add_in_place(d)
        }
        in_h.set(d)
        c.step() catch {
          _ => return false
        }
        inc.add_in_place(out.read())
        let exp = match max_ts {
          None => full.copy()
          Some(m) => @oracle.batch_watermark_filter(full, m - win_size)
        }
        // Keep oracle pruned identically to window semantics
        if max_ts is Some(m) {
          let next_full = @oracle.batch_watermark_filter(full, m - win_size)
          full.clear()
          full.add_in_place(next_full)
        }
        if inc != exp {
          return false
        }
      }
      true
    },
    count=300U,
  )
}

///|
test "Q19: deep composed pipeline Filter->Join->Distinct->GroupBySum->TopK matches chain oracle" {
  @quickcheck.check(
    fn(raw : (Array[(Int32, Int32, Int64)], Array[(Int32, Int32, Int64)])) {
      let sa = make_pair_steps(raw.0, 4, 4, true)
      let sb = make_pair_steps(raw.1, 4, 4, true)
      let n = if sa.length() > sb.length() { sa.length() } else { sb.length() }
      let c = @circuit.RootCircuit::new()
      let (ai, a_s) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c)
      let (bi, b_s) : (
        @circuit.InputHandle[@algebra.ZSet[(Int32, Int32)]],
        @circuit.Stream[@algebra.ZSet[(Int32, Int32)]],
      ) = @operators.input_zset(c)
      let a_filt = @operators.filter(c, a_s, fn(p) { p.1 >= 0 })
      let joined = @operators.join(
        c,
        @operators.map_index(c, a_filt, fn(p) { p.0 }, fn(p) { p.1 }),
        @operators.map_index(c, b_s, fn(p) { p.0 }, fn(p) { p.1 }),
        fn(k, va, vb) { (k, (va - vb).to_int64()) },
      )
      let dist = @operators.distinct(c, joined)
      let gsum = @operators.group_by_sum(
        c,
        @operators.map_index(c, dist, fn(p) { p.0 }, fn(p) { p.1 }),
      )
      let top2 = @operators.top_k_distinct(
        c,
        @operators.map(c, gsum, fn(p) { p.1 }),
        2,
      )
      let out = @operators.output_zset(c, top2)
      let fa : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let fb : @algebra.ZSet[(Int32, Int32)] = @algebra.ZSet::empty()
      let inc : @algebra.ZSet[Int64] = @algebra.ZSet::empty()
      for i = 0; i < n; i = i + 1 {
        let da = if i < sa.length() { sa[i] } else { @algebra.ZSet::empty() }
        let db = if i < sb.length() { sb[i] } else { @algebra.ZSet::empty() }
        fa.add_in_place(da)
        fb.add_in_place(db)
        ai.set(da)
        bi.set(db)
        c.step() catch {
          _ => return false
        }
        inc.add_in_place(out.read())
        let ej = @oracle.batch_join(fa.filter(fn(p) { p.1 >= 0 }), fb, fn(
          k,
          va,
          vb,
        ) {
          (k, (va - vb).to_int64())
        })
        let ed = @oracle.batch_distinct(ej)
        let es = @oracle.batch_group_by_sum(ed)
        let et = @oracle.batch_top_k_distinct(es.map(fn(p) { p.1 }), 2)
        if inc != et {
          return false
        }
      }
      true
    },
    count=300U,
  )
}
