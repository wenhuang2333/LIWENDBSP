# LIWENDBSP

Pure MoonBit **DBSP** (VLDB 2023 Best Paper) automatic incremental view maintenance (IVM) and retractable recursive computation engine — **zero external dependencies, zero FFI, Native / Wasm-GC / JS consistent**.

## Highlights

- **Algebraic Kernel (`src/algebra`)**: `Semigroup`, `Monoid`, `AddGroup`, `Weight`, canonical sparse `ZSet[K]` (`Int64` default weight), generic `ZSetW[K, W]` (supports `@bigint.BigInt`), double-level `IndexedZSet[K, V]`, `OrdZSet[K]`, `OrdIndexedZSet[K, V]`, single-probe `HashMap::update`, and 4× hysteresis compaction.
- **Enhanced Storage (`src/collections`)**: Deterministic augmented AVL `AggTree[K, M]` (O(log N) `Min`/`Max`/`Median`/`Quantile`, O(k + log N) `TopK`/`BottomK`, O(1) arbitrary semigroup `total_agg`, signed negative-overflow safety) + Key-First `Trace2D` / `IndexedTrace2D` + event-driven `WakeupMap`.
- **Two-Stage Circuit Engine (`src/circuit`)**: Inspectable `CircuitGraph` IR (DOT/JSON export, cycle checker, `SharedIndex` arrangement cache) + zero-boxed `RootCircuit` / `ChildCircuit` closure schedule + `TraceObserver`.
- **1D & 2D Operators (`src/operators`)**: `I`/`D`/`z⁻¹`, linear ops, 1D `distinct` (H), `join`, `semi_join`, `antijoin`, `left_join`, `full_outer_join`, presence-separated `group_by_sum`/`count`/`avg` (zero-sum safe), `AggTree`-backed `min`/`max`/`semigroup`/`median`/`quantile`/`count_distinct`/`top_k`, `rolling_window_gc`, and 2D double-difference `nested_distinct` (D₂D₁), `nested_join_linear` (2-term), `nested_join_bilinear` (4-term), `transitive_closure`, `reachability`, `even_odd_reachability`.
- **Declarative Frontends (`src/datalog` & `src/sql`)**: Retractable stratified Datalog with Tarjan SCC checking + zero-dependency streaming SQL IVM compiler (`CREATE TABLE/VIEW`, `INNER/LEFT/FULL/CROSS JOIN`, `WHERE` pushdown, multi-aggregate fusion, `GROUP BY/HAVING`, `ORDER BY ... LIMIT k`, `UNION/EXCEPT/INTERSECT`, `-- @window(Ns)`, `WITH RECURSIVE`, structured `SQL-E101..E408` diagnostics).
- **Formal Specs (`src/algebra_proof`)**: `proof-enabled = true` package specifying P1–P4 core transition kernels (`distinct_h_verified`, `nested_distinct_step_verified`, `group_presence_emit_verified`, `sparse_norm_add_verified`) for `moon prove`.
- **Wasm-GC Playground & CLI (`src/web_bridge`, `playground/`, `cmd/cli`)**: Zero-copy `use-js-builtin-string` Wasm-GC module (**380 KB** release) with JS ES Module fallback and 3 interactive scenarios.

## Quick Verification Results (Measured Locally on 2026-12-23)

- **Native (`moon test --target native`)**: 50 / 50 passed (including QuickCheck Q01–Q20, `README.mbt.md` `mbt check`, `algebra_proof`, B4 `SharedIndex`, B5 100K Churn, & B5b 2D TC Churn).
- **Wasm-GC (`moon test --target wasm-gc`)**: 47 / 47 passed.
- **JS (`moon test --target js`)**: 47 / 47 passed.
- **CLI Verify (`moon run cmd/cli -- verify`)**: passed (2D cyclic TC zero leak + SQL zero-sum active group preservation).
- **`moon bench --target native tests/churn_bench` (release)**:
  - `dbsp_50k_delta1`: **43.10 µs ± 411.64 ns** vs `batch_group_by_sum` **16.93 ms ± 1.19 ms** (**~393× faster**)
  - `aggtree_retract_min_20k` (delete + reinsert min): **23.04 µs ± 260.56 ns**
  - `dbsp_cyclic_tc_toggle` (40-node strongly-connected rings): **1.57 ms ± 12.05 µs** vs `batch_cyclic_tc_bfs` **1.84 ms ± 8.50 µs**
- **CLI 100K OrderBook (`cmd/cli -- bench`, `SUM + MIN + MAX + TOP-10`, delta=1)**:
  - DBSP incremental: **227.9 µs** (0.23 ms) vs Batch `SUM+MIN+MAX`: **165.91 ms** — **728.1× faster**
- **Wasm-GC `web_bridge.wasm` release artifact**: **387,781 bytes** (verified end-to-end in Node v24 with `builtins: ['js-string']`).

## Runnable Examples

```mbt check
///|
test "readme example 1: incremental group_by min with extremum retraction" {
  let circuit = @circuit.RootCircuit::new()
  let (orders_in, orders) : (
    @circuit.InputHandle[@algebra.ZSet[(String, Int64)]],
    @circuit.Stream[@algebra.ZSet[(String, Int64)]],
  ) = @operators.input_zset(circuit)
  let by_cat = @operators.map_index(circuit, orders, fn(r) { r.0 }, fn(r) {
    r.1
  })
  let min_by_cat = @operators.group_by_min(circuit, by_cat)
  let out = @operators.output_zset(circuit, min_by_cat)

  orders_in.set(
    @algebra.ZSet::from_array([(("book", 100L), 1L), (("book", 250L), 1L)]),
  )
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [(("book", 100L), 1L)])

  orders_in.set(@algebra.ZSet::from_array([(("book", 100L), -1L)]))
  circuit.step()
  assert_eq(out.read().to_sorted_array(), [
    (("book", 100L), -1L),
    (("book", 250L), 1L),
  ])
}
```

```mbt check
///|
test "readme example 2: streaming SQL IVM with WITH RECURSIVE" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE edges (src STRING, dst STRING);
    #| CREATE VIEW reach AS
    #|   WITH RECURSIVE r(src, dst) AS (
    #|     SELECT src, dst FROM edges
    #|     UNION
    #|     SELECT r.src, e.dst FROM r INNER JOIN edges e ON r.dst = e.src
    #|   )
    #|   SELECT src, dst FROM r;
  engine.exec_ddl(ddl)
  engine.push_rows("edges", [
    ([Str("A"), Str("B")], 1L),
    ([Str("A"), Str("C")], 1L),
    ([Str("C"), Str("B")], 1L),
  ])
  let delta0 = engine.step_view("reach")
  assert_eq(delta0.length(), 3)

  engine.push_rows("edges", [([Str("A"), Str("B")], -1L)])
  let delta1 = engine.step_view("reach")
  assert_true(delta1.is_empty())
}
```

## Notes on Day-1 Probes

1. **`moonbit-community/sqlparser@0.5.2`**: Live probe showed `CreateViewStmt`, `SelectStmt`, `SetExpr`, and `SetOperator` are opaque abstract types without field accessors in `0.5.2`. Per ADR-007 (Risk R-01), `src/sql/parser_lite.mbt` was elevated to the primary parser, making the entire module **zero-external-dependency**.
2. **`moon prove`**: `src/algebra_proof` compiles cleanly with `proof-enabled = true` and `moon check --deny-warn`. Running the SMT discharge locally requires `z3`, `cvc5`, or `alt-ergo` in `PATH` (configured in `.github/workflows/ci.yml`).

## Commands

```bash
moon check --deny-warn
moon test --target native
moon test --target wasm-gc
moon test --target js
moon prove src/algebra_proof   # requires z3 / cvc5 / alt-ergo in PATH
moon bench --target native tests/churn_bench
moon run cmd/cli -- demo
moon run cmd/cli -- bench
moon build src/web_bridge --target wasm-gc --release
```

## License

Apache-2.0. See `LICENSE` and `NOTICE`.
