///|
/// Re-exported algebraic primitives and sparse canonical Z-Sets.
pub using @algebra {
  type ZWeight,
  type ZSet,
  type ZSetW,
  type IndexedZSet,
  type OrdZSet,
  type OrdIndexedZSet,
  trait Semigroup,
  trait Monoid,
  trait AddGroup,
  trait Weight,
}

///|
/// Re-exported enhanced AVL aggregation tree and 2D trace structures.
pub using @collections {
  type AggTree,
  type Trace2D,
  type IndexedTrace2D,
  type WakeupMap,
}

///|
/// Re-exported synchronous DBSP circuit runtime and handles.
pub using @circuit {
  type RootCircuit,
  type ChildCircuit,
  type Stream,
  type InputHandle,
  type OutputHandle,
  type CircuitGraph,
}

///|
/// Re-exported stratified retractable Datalog frontend.
pub using @datalog {type Program, type CompiledProgram}

///|
/// Re-exported streaming SQL IVM engine.
pub using @sql {type SqlEngine, type SqlValue, type Row, type TotalFloat64}
