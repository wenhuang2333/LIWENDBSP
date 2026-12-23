///|
/// Strongly typed Datalog rule over node domain `K` and binary edge relations `(K, K)`.
priv enum NodeRule[K] {
  Copy(String)
  Filter(String, (K) -> Bool)
  Step(String, String) // target(y) :- src_rel(x), edge_rel(x, y)
  Antijoin(String, String) // target(x) :- pos_rel(x), NOT neg_rel(x)
}

///|
/// Retractable stratified Datalog program builder over node domain `K`.
/// Supports arbitrary insertions, deletions, multi-relation mutual recursion,
/// and statically validated stratified negation.
struct Program[K] {
  input_node_rels : Array[String]
  input_edge_rels : Array[String]
  derived_rels : Array[String]
  declared : @hashset.HashSet[String]
  rules : @hashmap.HashMap[String, Array[NodeRule[K]]]
}

///|
/// Handle to a compiled retractable Datalog program backed by a DBSP circuit.
struct CompiledProgram[K] {
  circuit : @circuit.RootCircuit
  node_inputs : @hashmap.HashMap[String, @circuit.InputHandle[@algebra.ZSet[K]]]
  edge_inputs : @hashmap.HashMap[
    String,
    @circuit.InputHandle[@algebra.ZSet[(K, K)]],
  ]
  rel_outputs : @hashmap.HashMap[
    String,
    @circuit.OutputHandle[@algebra.ZSet[K]],
  ]
  plan : StratumPlan
}

///|
/// Create an empty Datalog program builder.
pub fn[K] Program::new() -> Program[K] {
  {
    input_node_rels: [],
    input_edge_rels: [],
    derived_rels: [],
    declared: Default::default(),
    rules: Default::default(),
  }
}

///|
/// Declare a unary input relation (e.g., `node(x)` or `root(x)`).
pub fn[K] Program::input_rel(
  self : Program[K],
  name : String,
) -> Unit raise DatalogError {
  if self.declared.contains(name) {
    raise DuplicateRelation(name)
  }
  self.declared.insert(name)
  self.input_node_rels.push(name)
}

///|
/// Declare a binary edge input relation (e.g., `edge(src, dst)`).
pub fn[K] Program::edge_rel(
  self : Program[K],
  name : String,
) -> Unit raise DatalogError {
  if self.declared.contains(name) {
    raise DuplicateRelation(name)
  }
  self.declared.insert(name)
  self.input_edge_rels.push(name)
}

///|
/// Declare a derived unary relation defined by one or more rules.
pub fn[K] Program::derived_rel(
  self : Program[K],
  name : String,
) -> Unit raise DatalogError {
  if self.declared.contains(name) {
    raise DuplicateRelation(name)
  }
  self.declared.insert(name)
  self.derived_rels.push(name)
  self.rules.set(name, [])
}

///|
fn[K] Program::push_rule(
  self : Program[K],
  target : String,
  rule : NodeRule[K],
) -> Unit raise DatalogError {
  match self.rules.get(target) {
    None => raise UnknownRelation(target)
    Some(list) => list.push(rule)
  }
}

///|
/// Add rule: `target(x) :- src(x)`.
pub fn[K] Program::add_copy(
  self : Program[K],
  target : String,
  src : String,
) -> Unit raise DatalogError {
  self.push_rule(target, Copy(src))
}

///|
/// Add rule: `target(x) :- src(x), pred(x)`.
pub fn[K] Program::add_filter(
  self : Program[K],
  target : String,
  src : String,
  pred : (K) -> Bool,
) -> Unit raise DatalogError {
  self.push_rule(target, Filter(src, pred))
}

///|
/// Add rule: `target(y) :- src(x), edge(x, y)`.
pub fn[K] Program::add_step(
  self : Program[K],
  target : String,
  src : String,
  edge : String,
) -> Unit raise DatalogError {
  self.push_rule(target, Step(src, edge))
}

///|
/// Add rule with negation: `target(x) :- pos(x), NOT neg(x)`.
pub fn[K] Program::add_antijoin(
  self : Program[K],
  target : String,
  pos : String,
  neg : String,
) -> Unit raise DatalogError {
  self.push_rule(target, Antijoin(pos, neg))
}

///|
/// Statically verify stratification via Tarjan SCC and lower to a hybrid 1D+2D DBSP circuit.
pub fn[K : Eq + Hash] Program::compile(
  self : Program[K],
  max_iterations~ : Int32 = 10000,
) -> CompiledProgram[K] raise DatalogError {
  let all_nodes : Array[String] = []
  for n in self.input_node_rels {
    all_nodes.push(n)
  }
  for n in self.input_edge_rels {
    all_nodes.push(n)
  }
  for n in self.derived_rels {
    all_nodes.push(n)
  }
  let dep_edges : Array[DepEdge] = []
  for target in self.derived_rels {
    if self.rules.get(target) is Some(rlist) {
      for r in rlist {
        match r {
          Copy(src) =>
            dep_edges.push({ from_rel: target, to_rel: src, kind: Positive, })
          Filter(src, _) =>
            dep_edges.push({ from_rel: target, to_rel: src, kind: Positive, })
          Step(src, edge) => {
            dep_edges.push({ from_rel: target, to_rel: src, kind: Positive, })
            dep_edges.push({ from_rel: target, to_rel: edge, kind: Positive, })
          }
          Antijoin(pos, neg) => {
            dep_edges.push({ from_rel: target, to_rel: pos, kind: Positive, })
            dep_edges.push({ from_rel: target, to_rel: neg, kind: Negative, })
          }
        }
      }
    }
  }
  let plan = analyze_strata(all_nodes, dep_edges)

  let circuit = @circuit.RootCircuit::new()
  let node_inputs : @hashmap.HashMap[
    String,
    @circuit.InputHandle[@algebra.ZSet[K]],
  ] = Default::default()
  let edge_inputs : @hashmap.HashMap[
    String,
    @circuit.InputHandle[@algebra.ZSet[(K, K)]],
  ] = Default::default()
  let rel_streams : @hashmap.HashMap[String, @circuit.Stream[@algebra.ZSet[K]]] = Default::default()
  let edge_streams : @hashmap.HashMap[
    String,
    @circuit.Stream[@algebra.IndexedZSet[K, K]],
  ] = Default::default()

  for n in self.input_node_rels {
    let (h, s) = @operators.input_zset(circuit, name="Rel(\{n})")
    node_inputs.set(n, h)
    rel_streams.set(n, s)
  }
  for e in self.input_edge_rels {
    let (h, s) = @operators.input_zset(circuit, name="Edge(\{e})")
    edge_inputs.set(e, h)
    edge_streams.set(
      e,
      @operators.map_index(circuit, s, fn(p) { p.0 }, fn(p) { p.1 }),
    )
  }

  let derived_set : @hashset.HashSet[String] = Default::default()
  for d in self.derived_rels {
    derived_set.insert(d)
  }

  for stratum in plan.strata {
    // Filter out input-only singleton strata
    let mems : Array[String] = []
    for m in stratum.members {
      if derived_set.contains(m) {
        mems.push(m)
      }
    }
    if mems.is_empty() {
      continue
    }
    if !stratum.is_recursive {
      let target = mems[0]
      let rlist = self.rules.get(target).unwrap_or([])
      let mut acc_opt : @circuit.Stream[@algebra.ZSet[K]]? = None
      for r in rlist {
        let term = match r {
          Copy(src) => rel_streams.get(src).unwrap()
          Filter(src, pred) =>
            @operators.filter(circuit, rel_streams.get(src).unwrap(), pred)
          Step(src, edge) => {
            let src_idx = @operators.map_index(
              circuit,
              rel_streams.get(src).unwrap(),
              fn(k) { k },
              fn(_) { () },
            )
            let e_idx = edge_streams.get(edge).unwrap()
            @operators.join(circuit, src_idx, e_idx, fn(_, _, dst) { dst })
          }
          Antijoin(pos, neg) => {
            let pos_idx = @operators.map_index(
              circuit,
              rel_streams.get(pos).unwrap(),
              fn(k) { k },
              fn(_) { () },
            )
            let anti = @operators.antijoin(
              circuit,
              pos_idx,
              rel_streams.get(neg).unwrap(),
            )
            @operators.map(circuit, anti, fn(p) { p.0 })
          }
        }
        acc_opt = match acc_opt {
          None => Some(term)
          Some(prev) => Some(@operators.add(circuit, prev, term))
        }
      }
      let final_s = match acc_opt {
        Some(s) => @operators.distinct(circuit, s)
        None => {
          let (_, empty_s) = @operators.input_zset(
            circuit,
            name="Empty(\{target})",
          )
          empty_s
        }
      }
      rel_streams.set(target, final_s)
    } else {
      // Recursive SCC (single-relation or multi-relation mutual recursion) -> unified ChildCircuit
      let child = circuit.new_child_circuit(max_iterations~)
      let mem_set : @hashset.HashSet[String] = Default::default()
      let fbs : @hashmap.HashMap[String, @operators.NestedFeedback[K]] = Default::default()
      let lifted_ext : @hashmap.HashMap[
        String,
        @circuit.Stream[@algebra.ZSet[K]],
      ] = Default::default()
      let input_ids : Array[Int32] = []

      for m in mems {
        mem_set.insert(m)
        fbs.set(m, @operators.z1_nested(child))
      }

      // Helper: lift external unary relation via delta0 (memoized per ChildCircuit)
      fn lift_rel(name : String) -> @circuit.Stream[@algebra.ZSet[K]] {
        match fbs.get(name) {
          Some(fb) => fb.output
          None =>
            match lifted_ext.get(name) {
              Some(s) => s
              None => {
                let outer_s = rel_streams.get(name).unwrap()
                input_ids.push(outer_s.node_id)
                let d0 = @operators.delta0(child, outer_s)
                lifted_ext.set(name, d0)
                d0
              }
            }
        }
      }

      let next_streams : @hashmap.HashMap[
        String,
        @circuit.Stream[@algebra.ZSet[K]],
      ] = Default::default()
      for target in mems {
        let rlist = self.rules.get(target).unwrap_or([])
        let mut acc_opt : @circuit.Stream[@algebra.ZSet[K]]? = None
        for r in rlist {
          let term_opt : @circuit.Stream[@algebra.ZSet[K]]? = match r {
            Copy(src) => Some(lift_rel(src))
            Filter(src, pred) =>
              Some(@operators.nested_filter(child, lift_rel(src), pred))
            Step(src, edge) => {
              let src_s = lift_rel(src)
              let src_idx = @operators.nested_map_index(
                child,
                src_s,
                fn(k) { k },
                fn(_) { () },
              )
              let e_idx = edge_streams.get(edge).unwrap()
              input_ids.push(e_idx.node_id)
              Some(
                @operators.nested_join_linear(child, src_idx, e_idx, fn(
                  _,
                  _,
                  dst,
                ) {
                  dst
                }),
              )
            }
            Antijoin(_, _) => None // Statically excluded by stratification check
          }
          if term_opt is Some(term) {
            acc_opt = match acc_opt {
              None => Some(term)
              Some(prev) => Some(@operators.nested_add(child, prev, term))
            }
          }
        }
        let next_r = match acc_opt {
          Some(sum_s) => @operators.nested_distinct(child, sum_s)
          None => fbs.get(target).unwrap().output
        }
        next_streams.set(target, next_r)
      }

      for target in mems {
        let ns = next_streams.get(target).unwrap()
        fbs.get(target).unwrap().connect(ns)
        let out_s = @operators.integrate_inner(child, ns)
        rel_streams.set(target, out_s)
      }
      ignore(
        child.finalize(
          label="DatalogSCC(\{fmt_str_array(mems)})",
          inputs=input_ids,
        ),
      )
    }
  }

  let rel_outputs : @hashmap.HashMap[
    String,
    @circuit.OutputHandle[@algebra.ZSet[K]],
  ] = Default::default()
  rel_streams.each(fn(name, stream) {
    rel_outputs.set(name, @operators.output_zset(circuit, stream))
  })
  { circuit, node_inputs, edge_inputs, rel_outputs, plan, }
}

///|
/// Push a delta Z-Set to a unary input relation.
pub fn[K : Eq + Hash] CompiledProgram::push_rel(
  self : CompiledProgram[K],
  name : String,
  delta : @algebra.ZSet[K],
) -> Unit raise DatalogError {
  match self.node_inputs.get(name) {
    None => raise UnknownRelation(name)
    Some(h) => @operators.push_zset(h, delta)
  }
}

///|
/// Push a delta Z-Set to a binary edge input relation.
pub fn[K : Eq + Hash] CompiledProgram::push_edge(
  self : CompiledProgram[K],
  name : String,
  delta : @algebra.ZSet[(K, K)],
) -> Unit raise DatalogError {
  match self.edge_inputs.get(name) {
    None => raise UnknownRelation(name)
    Some(h) => @operators.push_zset(h, delta)
  }
}

///|
/// Execute one synchronous DBSP tick across all strata.
pub fn[K] CompiledProgram::step(
  self : CompiledProgram[K],
) -> Unit raise DatalogError {
  self.circuit.step() catch {
    e => raise CircuitBuildError(e)
  }
}

///|
/// Read the latest single-tick delta of any input or derived relation.
pub fn[K] CompiledProgram::read_delta(
  self : CompiledProgram[K],
  name : String,
) -> @algebra.ZSet[K] raise DatalogError {
  match self.rel_outputs.get(name) {
    None => raise UnknownRelation(name)
    Some(h) => h.read()
  }
}

///|
/// Access the underlying RootCircuit for topology export, observers, or compaction.
pub fn[K] CompiledProgram::circuit(
  self : CompiledProgram[K],
) -> @circuit.RootCircuit {
  self.circuit
}

///|
/// Access the verified Tarjan SCC stratification plan.
pub fn[K] CompiledProgram::plan(self : CompiledProgram[K]) -> StratumPlan {
  self.plan
}
