///|
/// Monotonicity classification of a dependency edge between two Datalog relations.
#derive(Eq, @debug.Debug)
pub(all) enum EdgeKind {
  Positive
  Negative
  Aggregate
}

///|
/// Directed dependency edge: `from_rel` depends on `to_rel` with monotonicity `kind`.
pub(all) struct DepEdge {
  from_rel : String
  to_rel : String
  kind : EdgeKind
}

///|
/// A single strongly connected component in topological dependency order.
pub struct Stratum {
  id : Int32
  members : Array[String]
  is_recursive : Bool
}

///|
/// Verified stratification plan produced by Tarjan SCC decomposition.
pub struct StratumPlan {
  strata : Array[Stratum]
  scc_of : @hashmap.HashMap[String, Int32]
}

///|
/// Compute the Tarjan strongly connected components of `(nodes, edges)` in O(|V| + |E|)
/// and validate that no Negative or Aggregate edge lies inside any SCC.
/// Returns strata in evaluation order (dependencies before dependents).
pub fn analyze_strata(
  nodes : Array[String],
  edges : Array[DepEdge],
) -> StratumPlan raise DatalogError {
  let node_set : @hashset.HashSet[String] = Default::default()
  let adj : @hashmap.HashMap[String, Array[String]] = Default::default()
  for n in nodes {
    node_set.insert(n)
    adj.set(n, [])
  }
  for e in edges {
    if !node_set.contains(e.from_rel) {
      raise UnknownRelation(e.from_rel)
    }
    if !node_set.contains(e.to_rel) {
      raise UnknownRelation(e.to_rel)
    }
    if adj.get(e.from_rel) is Some(list) {
      list.push(e.to_rel)
    }
  }

  let mut next_index = 0
  let indices : @hashmap.HashMap[String, Int32] = Default::default()
  let lowlink : @hashmap.HashMap[String, Int32] = Default::default()
  let on_stack : @hashset.HashSet[String] = Default::default()
  let stack : Array[String] = []
  let raw_sccs : Array[Array[String]] = []

  fn strong_connect(v : String) -> Unit {
    let idx = next_index
    next_index += 1
    indices.set(v, idx)
    lowlink.set(v, idx)
    stack.push(v)
    on_stack.insert(v)

    if adj.get(v) is Some(nbrs) {
      for w in nbrs {
        match indices.get(w) {
          None => {
            strong_connect(w)
            let lv = lowlink.get_or_default(v, idx)
            let lw = lowlink.get_or_default(w, idx)
            if lw < lv {
              lowlink.set(v, lw)
            }
          }
          Some(wi) =>
            if on_stack.contains(w) {
              let lv = lowlink.get_or_default(v, idx)
              if wi < lv {
                lowlink.set(v, wi)
              }
            }
        }
      }
    }

    if lowlink.get_or_default(v, -1) == indices.get_or_default(v, -2) {
      let comp : Array[String] = []
      while true {
        guard stack.pop() is Some(w) else { break }
        on_stack.remove(w)
        comp.push(w)
        if w == v {
          break
        }
      }
      comp.sort()
      raw_sccs.push(comp)
    }
  }

  for n in nodes {
    if !indices.contains(n) {
      strong_connect(n)
    }
  }

  // Tarjan outputs SCCs in reverse dependency order, which is directly evaluation order
  // (since edge `u -> v` means `u` depends on `v`, so `v`'s SCC completes before `u`'s).
  let scc_of : @hashmap.HashMap[String, Int32] = Default::default()
  let self_loop : @hashset.HashSet[String] = Default::default()
  for i, comp in raw_sccs {
    for m in comp {
      scc_of.set(m, i)
    }
  }
  for e in edges {
    if e.from_rel == e.to_rel {
      self_loop.insert(e.from_rel)
    }
    let su = scc_of.get_or_default(e.from_rel, -1)
    let sv = scc_of.get_or_default(e.to_rel, -2)
    if su == sv && e.kind != Positive {
      let reason = match e.kind {
        Negative => "negation (NOT / antijoin) inside a recursive cycle"
        Aggregate => "non-monotonic aggregate inside a recursive cycle"
        Positive => ""
      }
      raise StratificationViolation(
        raw_sccs[su],
        (e.from_rel, e.to_rel),
        reason,
      )
    }
  }

  let strata : Array[Stratum] = []
  for i, comp in raw_sccs {
    let is_rec = comp.length() > 1 ||
      (comp.length() == 1 && self_loop.contains(comp[0]))
    strata.push({ id: i, members: comp, is_recursive: is_rec, })
  }
  { strata, scc_of, }
}

///|
/// Return the ordered list of strata (dependencies before dependents).
pub fn StratumPlan::strata(self : StratumPlan) -> Array[Stratum] {
  self.strata
}

///|
/// Return the stratum index assigned to `rel_name`, if present.
pub fn StratumPlan::stratum_of(self : StratumPlan, rel_name : String) -> Int32? {
  self.scc_of.get(rel_name)
}

///|
/// Return the member relation names of a stratum.
pub fn Stratum::members(self : Stratum) -> Array[String] {
  self.members
}

///|
/// Return whether a stratum requires a 2D nested ChildCircuit.
pub fn Stratum::is_recursive(self : Stratum) -> Bool {
  self.is_recursive
}

///|
/// Return the zero-based stratum ID.
pub fn Stratum::id(self : Stratum) -> Int32 {
  self.id
}
