///|
/// Strongly typed stream handle referencing a zero-boxed `Ref[T]` slot.
pub(all) struct Stream[T] {
  slot : @ref.Ref[T]
  node_id : Int32
  scope_id : Int32
}

///|
/// Input handle holding pending delta values pushed before `RootCircuit::step()`.
pub(all) struct InputHandle[T] {
  pending : @ref.Ref[T]
  node_id : Int32
}

///|
/// Output handle exposing the latest single-tick delta produced by a stream.
pub(all) struct OutputHandle[T] {
  slot : @ref.Ref[T]
  node_id : Int32
}

///|
/// Observable execution event emitted per node when a TraceObserver is attached.
pub struct StepNodeEvent {
  tick : Int64
  scope_id : Int32
  iter : Int32
  node_id : Int32
  op_name : String
  in_delta_len : Int32
  out_delta_len : Int32
  live_state_keys : Int32
  elapsed_us : Double
}

///|
/// Top-level synchronous DBSP circuit runtime.
/// Combines a Stage-1 inspectable CircuitGraph IR with a Stage-2 zero-boxed closure schedule.
struct RootCircuit {
  mut tick : Int64
  mut next_node_id : Int32
  mut next_scope_id : Int32
  graph : CircuitGraph
  nodes : Array[() -> Unit raise CircuitError]
  post_step_clears : Array[() -> Unit]
  compact_hooks : Array[() -> Unit]
  live_keys_hooks : Array[() -> Int32]
  arrangement_cache : @hashmap.HashMap[(Int32, String), Int32]
  mut observer : ((StepNodeEvent) -> Unit)?
  mut auto_compact_interval : Int64
  mut last_nested_iters : Int32
}

///|
/// Create a new empty RootCircuit.
pub fn RootCircuit::new() -> RootCircuit {
  {
    tick: 0L,
    next_node_id: 0,
    next_scope_id: 1,
    graph: CircuitGraph::new(),
    nodes: [],
    post_step_clears: [],
    compact_hooks: [],
    live_keys_hooks: [],
    arrangement_cache: Default::default(),
    observer: None,
    auto_compact_interval: 256L,
    last_nested_iters: 0,
  }
}

///|
/// Allocate a fresh unique node ID.
pub fn RootCircuit::alloc_node_id(self : RootCircuit) -> Int32 {
  let id = self.next_node_id
  self.next_node_id += 1
  id
}

///|
/// Allocate a fresh unique child scope ID.
pub fn RootCircuit::alloc_scope_id(self : RootCircuit) -> Int32 {
  let id = self.next_scope_id
  self.next_scope_id += 1
  id
}

///|
/// Current outer logical clock tick.
pub fn RootCircuit::tick(self : RootCircuit) -> Int64 {
  self.tick
}

///|
/// Total inner iterations executed by the most recent nested fixed-point step.
pub fn RootCircuit::last_nested_iters(self : RootCircuit) -> Int32 {
  self.last_nested_iters
}

///|
/// Record inner iterations executed by a nested ChildCircuit.
pub fn RootCircuit::set_last_nested_iters(
  self : RootCircuit,
  iters : Int32,
) -> Unit {
  self.last_nested_iters = iters
}

///|
/// Access the inspectable Stage-1 CircuitGraph IR.
pub fn RootCircuit::graph(self : RootCircuit) -> CircuitGraph {
  self.graph
}

///|
/// Attach an execution observer for Playground animations and profiling.
pub fn RootCircuit::set_observer(
  self : RootCircuit,
  obs : (StepNodeEvent) -> Unit,
) -> Unit {
  self.observer = Some(obs)
}

///|
/// Detach the execution observer to eliminate timing overhead on hot paths.
pub fn RootCircuit::clear_observer(self : RootCircuit) -> Unit {
  self.observer = None
}

///|
/// Configure periodic 4x hysteresis compaction interval (0 disables auto compaction).
pub fn RootCircuit::set_auto_compact_interval(
  self : RootCircuit,
  interval : Int64,
) -> Unit {
  self.auto_compact_interval = interval
}

///|
/// Register a post-step cleanup closure (e.g., resetting an InputHandle buffer).
pub fn RootCircuit::register_post_step_clear(
  self : RootCircuit,
  f : () -> Unit,
) -> Unit {
  self.post_step_clears.push(f)
}

///|
/// Register a compaction hook invoked during `compact()`.
pub fn RootCircuit::register_compact_hook(
  self : RootCircuit,
  f : () -> Unit,
) -> Unit {
  self.compact_hooks.push(f)
}

///|
/// Register a hook reporting live persistent state entries owned by a node.
pub fn RootCircuit::register_live_keys_hook(
  self : RootCircuit,
  f : () -> Int32,
) -> Unit {
  self.live_keys_hooks.push(f)
}

///|
/// Register a metadata-only node (such as InputHandle) without an execution closure.
pub fn RootCircuit::register_source_node(
  self : RootCircuit,
  op_name : String,
) -> Int32 {
  let id = self.alloc_node_id()
  self.graph.add_node(id, op_name, 0, [])
  id
}

///|
/// Register an executable operator node in topological order.
pub fn RootCircuit::register_node(
  self : RootCircuit,
  op_name : String,
  inputs : Array[Int32],
  step_fn : () -> Unit raise CircuitError,
  compact_hook~ : (() -> Unit)? = None,
  live_keys_hook~ : (() -> Int32)? = None,
  metrics_hook~ : (() -> (Int32, Int32))? = None,
) -> Int32 {
  let id = self.alloc_node_id()
  self.graph.add_node(id, op_name, 0, inputs)
  if compact_hook is Some(h) {
    self.compact_hooks.push(h)
  }
  if live_keys_hook is Some(lh) {
    self.live_keys_hooks.push(lh)
  }
  let wrapped = () => {
    match self.observer {
      None => step_fn()
      Some(obs) => {
        let t0 = @bench.monotonic_clock_start()
        step_fn()
        let elapsed = @bench.monotonic_clock_end(t0)
        let (in_len, out_len) = match metrics_hook {
          Some(mf) => mf()
          None => (0, 0)
        }
        let live_keys = match live_keys_hook {
          Some(lf) => lf()
          None => 0
        }
        obs({
          tick: self.tick,
          scope_id: 0,
          iter: 0,
          node_id: id,
          op_name,
          in_delta_len: in_len,
          out_delta_len: out_len,
          live_state_keys: live_keys,
          elapsed_us: elapsed,
        })
      }
    }
  }
  self.nodes.push(wrapped)
  id
}

///|
/// Check whether a shared arrangement node exists for `(source_node_id, key_tag)`.
pub fn RootCircuit::lookup_arrangement(
  self : RootCircuit,
  source_node_id : Int32,
  key_tag : String,
) -> Int32? {
  self.arrangement_cache.get((source_node_id, key_tag))
}

///|
/// Register a newly constructed arrangement node for reuse by downstream joins.
pub fn RootCircuit::register_arrangement(
  self : RootCircuit,
  source_node_id : Int32,
  key_tag : String,
  arr_node_id : Int32,
) -> Unit {
  self.arrangement_cache.set((source_node_id, key_tag), arr_node_id)
}

///|
/// Record a cache hit when reusing an existing shared arrangement.
pub fn RootCircuit::record_shared_hit(self : RootCircuit) -> Unit {
  self.graph.record_shared_hit()
}

///|
/// Emit an observer event (used by ChildCircuit to report inner iterations).
pub fn RootCircuit::emit_observer_event(
  self : RootCircuit,
  ev : StepNodeEvent,
) -> Unit {
  if self.observer is Some(obs) {
    obs(ev)
  }
}

///|
/// Check if an observer is currently attached.
pub fn RootCircuit::has_observer(self : RootCircuit) -> Bool {
  self.observer is Some(_)
}

///|
/// Advance the circuit by one synchronous discrete outer tick.
pub fn RootCircuit::step(self : RootCircuit) -> Unit raise CircuitError {
  for i = 0; i < self.nodes.length(); i = i + 1 {
    self.nodes[i]()
  }
  for clear in self.post_step_clears {
    clear()
  }
  self.tick += 1L
  if self.auto_compact_interval > 0L &&
    self.tick % self.auto_compact_interval == 0L {
    self.compact()
  }
}

///|
/// Trigger 4x hysteresis compaction across all registered stateful operators.
pub fn RootCircuit::compact(self : RootCircuit) -> Unit {
  for hook in self.compact_hooks {
    hook()
  }
}

///|
/// Sum of all live persistent state entries reported across stateful operators.
pub fn RootCircuit::total_live_state_entries(self : RootCircuit) -> Int32 {
  let mut total = 0
  for hook in self.live_keys_hooks {
    total += hook()
  }
  total
}

///|
/// Read the latest delta stored inside an OutputHandle.
pub fn[T] OutputHandle::read(self : OutputHandle[T]) -> T {
  self.slot.val
}

///|
/// Push a delta into an InputHandle (replacing any unstepped value).
pub fn[T] InputHandle::set(self : InputHandle[T], value : T) -> Unit {
  self.pending.val = value
}

///|
/// Access the underlying pending reference slot of an InputHandle.
pub fn[T] InputHandle::pending_ref(self : InputHandle[T]) -> @ref.Ref[T] {
  self.pending
}
