# LIWENDBSP

> **Pure MoonBit DBSP Automatic Incremental View Maintenance (IVM) & Retractable Recursive Computation Engine**  
> **纯 MoonBit、零外部依赖、零 FFI、全后端（Native / Wasm-GC / JS）一致的流式增量视图维护与可撤回递归计算引擎**

[![MoonBit 1.0-rc1](https://img.shields.io/badge/MoonBit-1.0.0--rc1-7c3aed)](https://www.moonbitlang.com/)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)
[![Dependencies: Zero](https://img.shields.io/badge/deps-zero-10b981)](#architecture)

LIWENDBSP 基于 **DBSP**（Budiu, Chajed, McSherry, Ryzhyk, Tannen, *VLDB 2023 Best Paper*）同步离散时间代数电路理论构建。它以交换群上的稀疏多重集（$\mathbb{Z}$-Set）与 4 个正交原语（$I, D, z^{-1}, \delta_0/\int$）为基石，通过链式法则自动增量化 SQL 查询与分层递归 Datalog，在支持**任意插入、删除撤回、替代路径保活与自支撑环零泄漏撤回**的同时，原生适配 **Native / Wasm-GC / JS** 多后端。

---

## 核心特性

| 层级 | 包路径 | 核心能力 |
| --- | --- | --- |
| **L1 代数内核** | `src/algebra` | `Semigroup` / `Monoid` / `AddGroup` / `Weight`；`Int64` 默认权重 + `checked_mul_weight`/`checked_add_weight` 溢出保护；泛型 `ZSetW[K, W]`（支持 `@bigint.BigInt`）；单探针 `HashMap::update` 稀疏 `ZSet[K]`、双层 `IndexedZSet[K, V]`、基于 `SortedMap` 的 `OrdZSet`/`OrdIndexedZSet`；**4× 迟滞自动缩容（`maybe_compact`）** |
| **L1 形式化规约** | `src/algebra_proof` | `proof-enabled = true` 独立验证包，定义 P1–P4 核心转移核契约（1D $H$ 阈值算子、2D $D_2 D_1$ 双差分核、分组存在计数三分支律、稀疏权重规范化）供 `moon prove`（Z3 / CVC5 / Alt-Ergo）机器验证 |
| **L1 增强存储** | `src/collections` | 确定性增强 AVL 树 `AggTree[K, M]`（$O(\log N)$ `Min`/`Max`/`Median`/`Quantile`、$O(k+\log N)$ `TopK`/`BottomK`、$O(1)$ 任意结合半群 `total_agg`、负溢出表兼容有符号 $\mathbb{Z}$-Set）；键优先二维轨迹 `Trace2D`/`IndexedTrace2D` + 事件驱动唤醒队列 `WakeupMap` |
| **L2 电路引擎** | `src/circuit` | 两阶段架构：可检查 `CircuitGraph` IR（DOT/JSON 拓扑导出、无瞬时环校验、`SharedIndex` 共享索引命中统计）+ 零装箱 `RootCircuit`/`ChildCircuit` 闭包调度器 + `TraceObserver` 运行期探针 |
| **L3 1D/2D 算子库** | `src/operators` | 1D 原语（`z1`/`integrate`/`differentiate`/`consolidate`）、线性算子、`arrange_by`/`join_arrangements`、`distinct`（$H$）、`join`/`semi_join`/`antijoin`/`left_join`/`full_outer_join`、`union`/`except`/`intersect`、**存在计数分离** `group_by_sum`/`count`/`avg`（零和分组 `SUM=0, COUNT=2` 精确保留）、`AggTree` `min`/`max`/`semigroup`/`median`/`quantile`/`count_distinct`/`top_k`、`rolling_window_gc`/`watermark_gc_explicit`；2D 双差分 `nested_distinct`（$D_2 D_1$ + `WakeupMap`）、2 项 `nested_join_linear`、4 项 `nested_join_bilinear`、`transitive_closure`、`reachability`、`even_odd_reachability` |
| **L4 声明式前端** | `src/datalog` · `src/sql` | 零宏强类型可撤回 Datalog（Tarjan SCC 分层检查 + 互递归统一 `ChildCircuit`）；零依赖流式 SQL IVM 编译器（`TotalFloat64`、`TriBool` 三值逻辑、`CREATE TABLE/VIEW`、`INNER/LEFT/FULL/CROSS JOIN` + 谓词下推 + `NULL` 键隔离、多聚合融合 `GROUP BY/HAVING`、`ORDER BY ... LIMIT k`、`UNION/EXCEPT/INTERSECT`、`-- @window(Ns)` 时间窗 GC、`WITH RECURSIVE`、带行列号的 `SQL-E101..E408` 结构化诊断） |
| **L5 多端交付** | `src/web_bridge` · `cmd/cli` · `playground/` | `pkgtype(kind: "foreign_library")` + `#export_name` + `use-js-builtin-string` 零拷贝 Wasm-GC 桥接（**380 KB** release，含 JS ES Module 降级）；Native CLI（`demo`/`bench`/`explain`）；纯静态 3 场景 SVG 电路动画 Playground |

---

## Architecture

```text
L5 Delivery     : cmd/cli  |  src/web_bridge (Wasm-GC + JS)  |  playground/
L4 Frontends    : src/datalog (Tarjan SCC)  |  src/sql (parser_lite + IVM compiler)
L3 Operators    : src/operators (1D linear/distinct/join/agg/window + 2D nested fixpoint)
L2 Circuit IR   : src/circuit (CircuitGraph IR + SharedIndex + zero-boxed runtime)
L1 Foundations  : src/algebra  |  src/collections (AggTree, Trace2D, WakeupMap)  |  src/algebra_proof
Verification    : src/oracle (independent batch oracle)  |  tests/quickcheck_props  |  tests/churn_bench
```

严格包依赖 DAG：`algebra < collections < circuit < operators < datalog < sql < web_bridge / cli`；参考真值引擎 `src/oracle` 仅依赖 `src/algebra`，从依赖图上杜绝与被测增量逻辑共享 Bug。

---

## 实测验证与性能数据

本地实测环境：Windows · `moon 0.1.20261126` (`moonc v1.0.0-rc1`) · Node `v24.14.0`。

### 正确性测试（全后端零警告通过）

| 检查项 | 命令 | 结果 |
| --- | --- | --- |
| 严格静态检查 | `moon check --deny-warn` | **0 warnings, 0 errors** |
| 格式与公共接口 | `moon fmt --check && moon info` | **通过（13 个 `.mbti` 已生成）** |
| Native 全量测试 | `moon test --target native` | **50 / 50 passed**（含 QuickCheck Q01–Q20、`mbt check` 活文档、`algebra_proof`、B4 `SharedIndex`、B5/B5b 100K Churn & 2D TC Churn） |
| Wasm-GC 全量测试 | `moon test --target wasm-gc` | **47 / 47 passed** |
| JS 全量测试 | `moon test --target js` | **47 / 47 passed** |
| CLI 自检 | `moon run cmd/cli -- verify` | **PASS**（2D 环图零泄漏 + SQL 零和分组保留） |
| Wasm-GC 桥接产物 | `moon build src/web_bridge --target wasm-gc --release` | **387,781 bytes**（Node v24 `builtins: ['js-string']` 端到端冒烟通过） |

> **说明**：`src/algebra_proof` 已通过 `moon check --deny-warn` 与单元测试；本机未安装 SMT 求解器（`z3` / `cvc5` / `alt-ergo`），完整 `moon prove src/algebra_proof` 已在 `.github/workflows/ci.yml` 中配置 `z3` 自动执行。

### 性能与稳态内存基准（Native Release）

| 基准项 | DBSP 增量耗时 | 全量批计算 / 说明 | 实测结论 |
| --- | ---: | ---: | --- |
| **B1/B2** 50K OrderBook (`SUM/MIN/MAX/TOP-10`, `delta=1`) | **43.10 µs ± 411.64 ns** | `batch_group_by_sum`: **16.93 ms ± 1.19 ms** | **~393× 加速** |
| **B1/B2** 100K OrderBook (`cmd/cli -- bench`, `delta=1`) | **227.9 µs** | Batch `SUM+MIN+MAX`: **165.91 ms** | **728.1× 加速** |
| **B2** `aggtree_retract_min_20k`（删+插最小值） | **23.04 µs ± 260.56 ns** | 单次极值删改约 11.5 µs | 严格 $O(\log N)$ |
| **B3** `dbsp_cyclic_tc_toggle`（40 节点强连通环删/增边） | **1.57 ms ± 12.05 µs** | `batch_cyclic_tc_bfs`: **1.84 ms ± 8.50 µs** | 稠密全环改道仍快于 BFS |
| **B4** 4 路共享索引（10K 基表） | — | `shared_arrangement_hits = 4` | **存活索引条目削减 ≥ 50%** |
| **B5 / B5b** 100K Churn & 2D TC 环图 Churn | — | 终态存活键 `1,000` / `0` | **零泄漏** |

---

## 快速开始

### 1. 环境与测试命令

```bash
# 静态检查（警告视为错误）
moon check --deny-warn

# 全后端测试
moon test --target native
moon test --target wasm-gc
moon test --target js

# 形式化证明（需在 PATH 中安装 z3 / cvc5 / alt-ergo）
moon prove src/algebra_proof

# Native 性能基准与 CLI 演示
moon bench --target native tests/churn_bench
moon run cmd/cli -- demo
moon run cmd/cli -- bench
moon run cmd/cli -- explain
moon run cmd/cli -- verify

# 构建 Wasm-GC Playground 产物
moon build src/web_bridge --target wasm-gc --release
moon build src/web_bridge --target js --release
cp _build/wasm-gc/release/build/src/web_bridge/web_bridge.wasm playground/
cp _build/js/release/build/src/web_bridge/web_bridge.js playground/
```

启动任意静态文件服务器访问 `playground/index.html` 即可体验交互式电路动画 Playground（优先加载 380 KB Wasm-GC 零拷贝模块，自动支持 JS ES Module 降级）。

### 2. 嵌入式 DBSP 电路示例

```moonbit
let circuit = @circuit.RootCircuit::new()
let (orders_in, orders) : (
  @circuit.InputHandle[@algebra.ZSet[(String, Int64)]],
  @circuit.Stream[@algebra.ZSet[(String, Int64)]],
) = @operators.input_zset(circuit)
let by_cat = @operators.map_index(circuit, orders, fn(r) { r.0 }, fn(r) { r.1 })
let min_by_cat = @operators.group_by_min(circuit, by_cat)
let out = @operators.output_zset(circuit, min_by_cat)

// Tick 0: 写入两笔订单
orders_in.set(@algebra.ZSet::from_array([(("book", 100L), 1L), (("book", 250L), 1L)]))
circuit.step()
// out == [(("book", 100L), 1L)]

// Tick 1: 撤回当前最低价 100，AggTree O(log N) 自动恢复次低价 250
orders_in.set(@algebra.ZSet::from_array([(("book", 100L), -1L)]))
circuit.step()
// out == [(("book", 100L), -1L), (("book", 250L), 1L)]
```

### 3. 流式 SQL IVM（含 `WITH RECURSIVE`）

```moonbit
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
let delta0 = engine.step_view("reach") // 3 rows

// 删除直连边 A->B：替代路径 A->C->B 仍在，输出增量为空！
engine.push_rows("edges", [([Str("A"), Str("B")], -1L)])
let delta1 = engine.step_view("reach") // empty
```

---

## 与现有生态及解析器探针说明

- **`moonbit-community/sqlparser@0.5.2` 探针结果**：实测其 `pkg.generated.mbti` 中 `CreateViewStmt`、`SelectStmt`、`SetExpr`、`SetOperator` 为私有抽象类型（无字段访问器）。因此引擎以内置零依赖 `src/sql/parser_lite.mbt`（完整 LL(1) + Pratt 表达式递归下降解析器）作为主解析器，保障零外部依赖与超小 Wasm-GC 体积。
- **理论与社区致谢**：设计灵感源自 DBSP（VLDB 2023 Best Paper）及 Feldera 开源实现；与 MoonBit 社区现有的单调 Datalog（`bobzhang/datafrog`）、DRed 正 Datalog（`icyaaaww/moondelta`）与异步 Differential Dataflow（`bobzhang/differential`）范式正交互补。

---

## 仓库目录结构

```text
.
├── moon.mod                    # 模块清单（零外部依赖）
├── moon.pkg                    # 根包门面
├── liwendbsp.mbt               # 顶层统一 re-export
├── README.md / README.mbt.md   # 项目文档与可执行 mbt check 示例
├── LICENSE / NOTICE            # Apache-2.0 与致谢声明
├── .github/workflows/ci.yml    # 全后端 CI + z3 Proof + Playground 构建
├── src/
│   ├── algebra/                # 代数 Trait、ZSet、ZSetW、IndexedZSet、OrdZSet
│   ├── algebra_proof/          # moon prove SMT 规约与核函数 (P1-P4)
│   ├── collections/            # AggTree (增强 AVL)、Trace2D、IndexedTrace2D、WakeupMap
│   ├── circuit/                # CircuitGraph IR、RootCircuit、ChildCircuit、TraceObserver
│   ├── operators/              # 全量 1D / 2D DBSP 算子库
│   ├── datalog/                # Tarjan SCC 分层可撤回 Datalog DSL
│   ├── sql/                    # 流式 SQL IVM 编译器与 parser_lite
│   ├── oracle/                 # 独立朴素全量批计算真值引擎
│   └── web_bridge/             # Wasm-GC / JS 零拷贝 JSON RPC 导出层
├── cmd/cli/                    # Native CLI (demo / bench / explain)
├── tests/
│   ├── quickcheck_props/       # 随机流代数等价性对拍套件
│   └── churn_bench/            # @bench.Bench 与 100K Churn 稳态测试
└── playground/                 # 纯静态交互式 SVG 电路动画前端
```

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
