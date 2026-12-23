///|
/// Nested 2D fixed-point child circuit scope embedded inside a parent RootCircuit.
/// Runs inner iterations `j = 0, 1, ...` until every feedback edge is empty AND
/// every stateful nested operator reports no pending future wakeup events after `j`.
struct ChildCircuit {
  parent : RootCircuit
  scope_id : Int32
  mut max_iterations : Int32
  mut last_iterations : Int32
  outer_start_hooks : Array[() -> Unit]
  nested_nodes : Array[(Int32) -> Unit raise CircuitError]
  feedback_commits : Array[() -> Unit]
  feedback_empty_checks : Array[() -> Bool]
  pending_checks : Array[(Int32) -> Bool]
  live_keys_hooks : Array[() -> Int32]
  compact_hooks : Array[() -> Unit]
  mut finalized : Bool
}

///|
/// Create a new ChildCircuit attached to `parent`.
pub fn RootCircuit::new_child_circuit(
  self : RootCircuit,
  max_iterations~ : Int32 = 10000,
) -> ChildCircuit {
  {
    parent: self,
    scope_id: self.alloc_scope_id(),
    max_iterations,
    last_iterations: 0,
    outer_start_hooks: [],
    nested_nodes: [],
    feedback_commits: [],
    feedback_empty_checks: [],
    pending_checks: [],
    live_keys_hooks: [],
    compact_hooks: [],
    finalized: false,
  }
}

///|
/// Unique scope identifier of this ChildCircuit.
pub fn ChildCircuit::scope_id(self : ChildCircuit) -> Int32 {
  self.scope_id
}

///|
/// Parent RootCircuit owning this child scope.
pub fn ChildCircuit::parent(self : ChildCircuit) -> RootCircuit {
  self.parent
}

///|
/// Update the safety iteration cap for nested fixed-point evaluation.
pub fn ChildCircuit::set_max_iterations(
  self : ChildCircuit,
  limit : Int32,
) -> Unit {
  self.max_iterations = limit
}

///|
/// Number of inner iterations executed during the most recent outer tick.
pub fn ChildCircuit::last_iterations(self : ChildCircuit) -> Int32 {
  self.last_iterations
}

///|
/// Register a hook run before iteration `j = 0` of every outer tick.
pub fn ChildCircuit::register_outer_start_hook(
  self : ChildCircuit,
  f : () -> Unit,
) -> Unit {
  self.outer_start_hooks.push(f)
}

///|
/// Register a probe indicating whether an operator has scheduled events strictly after `j`.
pub fn ChildCircuit::register_pending_check(
  self : ChildCircuit,
  f : (Int32) -> Bool,
) -> Unit {
  self.pending_checks.push(f)
}

///|
/// Register a feedback slot's end-of-iteration commit closure.
pub fn ChildCircuit::register_feedback_commit(
  self : ChildCircuit,
  commit : () -> Unit,
  is_empty : () -> Bool,
) -> Unit {
  self.feedback_commits.push(commit)
  self.feedback_empty_checks.push(is_empty)
}

///|
/// Register a feedback edge in the parent CircuitGraph IR.
pub fn ChildCircuit::record_feedback_edge(
  self : ChildCircuit,
  from_node : Int32,
  to_node : Int32,
) -> Unit {
  self.parent.graph.add_feedback_edge(from_node, to_node)
}

///|
/// Register a nested operator node whose closure receives the inner iteration index `j`.
pub fn ChildCircuit::register_nested_node(
  self : ChildCircuit,
  op_name : String,
  inputs : Array[Int32],
  step_fn : (Int32) -> Unit raise CircuitError,
  compact_hook~ : (() -> Unit)? = None,
  live_keys_hook~ : (() -> Int32)? = None,
  metrics_hook~ : (() -> (Int32, Int32))? = None,
) -> Int32 {
  let id = self.parent.alloc_node_id()
  self.parent.graph.add_node(id, op_name, self.scope_id, inputs)
  if compact_hook is Some(h) {
    self.compact_hooks.push(h)
  }
  if live_keys_hook is Some(lh) {
    self.live_keys_hooks.push(lh)
  }
  let wrapped = (iter : Int32) => {
    if !self.parent.has_observer() {
      step_fn(iter)
    } else {
      let t0 = @bench.monotonic_clock_start()
      step_fn(iter)
      let elapsed = @bench.monotonic_clock_end(t0)
      let (in_len, out_len) = match metrics_hook {
        Some(mf) => mf()
        None => (0, 0)
      }
      let live_keys = match live_keys_hook {
        Some(lf) => lf()
        None => 0
      }
      self.parent.emit_observer_event({
        tick: self.parent.tick,
        scope_id: self.scope_id,
        iter,
        node_id: id,
        op_name,
        in_delta_len: in_len,
        out_delta_len: out_len,
        live_state_keys: live_keys,
        elapsed_us: elapsed,
      })
    }
  }
  self.nested_nodes.push(wrapped)
  id
}

///|
/// Finalize this ChildCircuit and register its fixed-point loop as one atomic node in `parent`.
pub fn ChildCircuit::finalize(
  self : ChildCircuit,
  label~ : String = "ChildCircuit",
  inputs~ : Array[Int32] = [],
) -> Int32 {
  if self.finalized {
    return -1
  }
  self.finalized = true
  let scope_id = self.scope_id
  self.parent.register_node(
    label,
    inputs,
    () => {
      for hook in self.outer_start_hooks {
        hook()
      }
      let mut iter = 0
      while true {
        if iter >= self.max_iterations {
          raise MaxIterationsExceeded(scope_id, self.max_iterations)
        }
        for i = 0; i < self.nested_nodes.length(); i = i + 1 {
          self.nested_nodes[i](iter)
        }
        for commit in self.feedback_commits {
          commit()
        }
        let mut all_fb_empty = true
        for check in self.feedback_empty_checks {
          if !check() {
            all_fb_empty = false
            break
          }
        }
        let mut has_pending = false
        for pcheck in self.pending_checks {
          if pcheck(iter) {
            has_pending = true
            break
          }
        }
        iter += 1
        if all_fb_empty && !has_pending {
          break
        }
      }
      self.last_iterations = iter
      self.parent.set_last_nested_iters(iter)
    },
    compact_hook=Some(fn() {
      for hook in self.compact_hooks {
        hook()
      }
    }),
    live_keys_hook=Some(fn() {
      let mut sum = 0
      for lh in self.live_keys_hooks {
        sum += lh()
      }
      sum
    }),
  )
}
