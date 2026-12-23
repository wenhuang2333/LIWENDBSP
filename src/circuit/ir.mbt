///|
/// Metadata describing a single operator node in the logical CircuitGraph IR.
pub struct CircuitNodeMeta {
  id : Int32
  op_name : String
  scope_id : Int32
  inputs : Array[Int32]
}

///|
/// Directed edge connecting producer node `from_node` to consumer node `to_node`.
pub struct CircuitEdge {
  from_node : Int32
  to_node : Int32
  is_feedback : Bool
}

///|
/// Inspectable Stage-1 Circuit IR capturing operator topology and optimization counters.
struct CircuitGraph {
  nodes : Array[CircuitNodeMeta]
  edges : Array[CircuitEdge]
  mut shared_arrangement_hits : Int32
}

///|
/// Create an empty CircuitGraph IR.
pub fn CircuitGraph::new() -> CircuitGraph {
  { nodes: [], edges: [], shared_arrangement_hits: 0, }
}

///|
/// Register a logical node and its input edges in the graph.
pub fn CircuitGraph::add_node(
  self : CircuitGraph,
  id : Int32,
  op_name : String,
  scope_id : Int32,
  inputs : Array[Int32],
) -> Unit {
  self.nodes.push({ id, op_name, scope_id, inputs, })
  for src in inputs {
    self.edges.push({ from_node: src, to_node: id, is_feedback: false, })
  }
}

///|
/// Record a feedback (delayed z⁻¹ / z₂⁻¹) edge between two nodes.
pub fn CircuitGraph::add_feedback_edge(
  self : CircuitGraph,
  from_node : Int32,
  to_node : Int32,
) -> Unit {
  self.edges.push({ from_node, to_node, is_feedback: true, })
}

///|
/// Increment the count of reused shared IndexedZSet arrangements.
pub fn CircuitGraph::record_shared_hit(self : CircuitGraph) -> Unit {
  self.shared_arrangement_hits += 1
}

///|
/// Total number of registered nodes.
pub fn CircuitGraph::node_count(self : CircuitGraph) -> Int32 {
  self.nodes.length()
}

///|
/// Total number of registered edges (including feedback edges).
pub fn CircuitGraph::edge_count(self : CircuitGraph) -> Int32 {
  self.edges.length()
}

///|
/// Number of times a SharedIndex arrangement was reused instead of duplicated.
pub fn CircuitGraph::shared_arrangement_hits(self : CircuitGraph) -> Int32 {
  self.shared_arrangement_hits
}

///|
/// Read-only view of registered node metadata.
pub fn CircuitGraph::nodes(self : CircuitGraph) -> Array[CircuitNodeMeta] {
  self.nodes
}

///|
/// Read-only view of registered graph edges.
pub fn CircuitGraph::edges(self : CircuitGraph) -> Array[CircuitEdge] {
  self.edges
}

///|
/// Export the circuit IR in Graphviz DOT format.
pub fn CircuitGraph::to_dot(self : CircuitGraph) -> String {
  let sb = StringBuilder()
  sb.write_string("digraph LIWENDBSP {\n  rankdir=LR;\n")
  for n in self.nodes {
    sb.write_string(
      "  n\{n.id} [label=\"#\{n.id} \{n.op_name}\\nscope=\{n.scope_id}\"];\n",
    )
  }
  for e in self.edges {
    if e.is_feedback {
      sb.write_string(
        "  n\{e.from_node} -> n\{e.to_node} [style=dashed, label=\"z-1\"];\n",
      )
    } else {
      sb.write_string("  n\{e.from_node} -> n\{e.to_node};\n")
    }
  }
  sb.write_string("}\n")
  sb.to_string()
}

///|
fn json_escape(s : String) -> String {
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
/// Export the circuit topology as a JSON string for Playground SVG rendering.
pub fn CircuitGraph::to_json_string(self : CircuitGraph) -> String {
  let sb = StringBuilder()
  sb.write_string("{\"nodes\":[")
  for i, n in self.nodes {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(
      "{\"id\":\{n.id},\"op\":\"\{json_escape(n.op_name)}\",\"scope\":\{n.scope_id}}",
    )
  }
  sb.write_string("],\"edges\":[")
  for i, e in self.edges {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(
      "{\"from\":\{e.from_node},\"to\":\{e.to_node},\"feedback\":\{e.is_feedback}}",
    )
  }
  sb.write_string("],\"shared_hits\":\{self.shared_arrangement_hits}}")
  sb.to_string()
}

///|
/// Human-readable summary of circuit nodes and edges.
pub fn CircuitGraph::explain_summary(self : CircuitGraph) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "CircuitGraph: \{self.nodes.length()} nodes, \{self.edges.length()} edges, \{self.shared_arrangement_hits} shared index hits\n",
  )
  for n in self.nodes {
    sb.write_string(
      "  [#\{n.id} scope=\{n.scope_id}] \{n.op_name} <- \{format_int_array(n.inputs)}\n",
    )
  }
  sb.to_string()
}

///|
/// Verify that non-feedback edges form a strict DAG with no instantaneous algebraic cycle.
pub fn CircuitGraph::validate_no_algebraic_cycles(
  self : CircuitGraph,
) -> Unit raise CircuitError {
  let in_deg : @hashmap.HashMap[Int32, Int32] = Default::default()
  let adj : @hashmap.HashMap[Int32, Array[Int32]] = Default::default()
  for n in self.nodes {
    in_deg.set(n.id, 0)
    adj.set(n.id, [])
  }
  for e in self.edges {
    if !e.is_feedback {
      if adj.get(e.from_node) is Some(list) {
        list.push(e.to_node)
      }
      in_deg.set(e.to_node, in_deg.get_or_default(e.to_node, 0) + 1)
    }
  }
  let queue : Array[Int32] = []
  in_deg.each(fn(id, deg) { if deg == 0 { queue.push(id) } })
  let mut visited = 0
  let mut head = 0
  while head < queue.length() {
    let u = queue[head]
    head += 1
    visited += 1
    if adj.get(u) is Some(nbrs) {
      for v in nbrs {
        let next_deg = in_deg.get_or_default(v, 0) - 1
        in_deg.set(v, next_deg)
        if next_deg == 0 {
          queue.push(v)
        }
      }
    }
  }
  if visited < self.nodes.length() {
    let stuck : Array[Int32] = []
    in_deg.each(fn(id, deg) { if deg > 0 { stuck.push(id) } })
    stuck.sort()
    raise AlgebraicCycleWithoutDelay(stuck)
  }
}
