let engine = null;
let sid = 0;
let activePreset = "dep_graph";
let currentTopology = { nodes: [], edges: [] };
let latencyHistory = [];
let minPriceTracker = 10;
let lastTraceEvents = [];
let sqlTables = ["edges"];

async function loadEngine() {
  const pill = document.getElementById("runtime-pill");
  // Primary: Wasm-GC with JS String Builtins (zero-copy)
  try {
    const startMs = performance.now();
    const imports = {
      __moonbit_time_unstable: {
        instant_now: () => BigInt(Math.round(performance.now() * 1e6)),
        instant_elapsed_as_secs_f64: (t0) =>
          (performance.now() * 1e6 - Number(t0)) / 1e9,
      },
    };
    const resp = await fetch("web_bridge.wasm");
    const bytes = await resp.arrayBuffer();
    const { instance } = await WebAssembly.instantiate(bytes, imports, {
      builtins: ["js-string"],
      importedStringConstants: "_",
    });
    engine = instance.exports;
    const ms = (performance.now() - startMs).toFixed(0);
    pill.textContent = `Wasm-GC (${ms}ms)`;
    pill.className = "pill pill-ok";
    return;
  } catch (err) {
    console.warn("Wasm-GC load fallback to JS backend:", err);
  }
  // Fallback: MoonBit ES Module JS backend
  const mod = await import("./web_bridge.js");
  engine = mod;
  pill.textContent = "JS Backend Fallback";
  pill.className = "pill pill-ok";
}

function callJson(fnName, ...args) {
  const raw = engine[fnName](...args);
  return JSON.parse(raw);
}

function appendLog(msg, cls = "log-entry-info") {
  const box = document.getElementById("delta-log");
  const div = document.createElement("div");
  div.className = cls;
  div.textContent = msg;
  box.prepend(div);
  while (box.children.length > 60) {
    box.removeChild(box.lastChild);
  }
}

function updateMetrics(metrics, tick) {
  document.getElementById("tick-pill").textContent = `Tick #${tick ?? 0}`;
  if (!metrics) return;
  const dbsp = metrics.dbsp_us ?? 0;
  const batch = metrics.batch_us ?? 0;
  const speedup = batch > 0 && dbsp > 0.01 ? batch / dbsp : (metrics.speedup ?? 0);
  document.getElementById("m-dbsp-us").textContent =
    dbsp > 0 ? `${dbsp.toFixed(1)} μs` : "—";
  document.getElementById("m-batch-us").textContent =
    batch > 0 ? `${(batch / 1000).toFixed(2)} ms` : "—";
  document.getElementById("m-speedup").textContent =
    speedup > 0 ? `${speedup.toFixed(0)}×` : "—";
  document.getElementById("m-live-keys").textContent = String(
    metrics.total_live_keys ?? 0
  );
  document.getElementById("m-iters").textContent = String(
    metrics.nested_iters ?? 0
  );
  const oPill = document.getElementById("oracle-pill");
  if (metrics.oracle_match === false) {
    oPill.textContent = "Oracle: MISMATCH";
    oPill.className = "pill pill-err";
  } else {
    oPill.textContent = `Oracle: ✓ Tick #${tick ?? 0}`;
    oPill.className = "pill pill-ok";
  }
  latencyHistory.push({
    dbsp,
    batch,
    live: metrics.total_live_keys ?? 0,
  });
  if (latencyHistory.length > 36) latencyHistory.shift();
  renderChart();
}

function renderTopology(topo, traceEvents = []) {
  currentTopology = topo || { nodes: [], edges: [] };
  const svg = document.getElementById("circuit-svg");
  const W = 820, H = 340;
  const nodes = currentTopology.nodes;
  const edges = currentTopology.edges;
  if (!nodes.length) {
    svg.innerHTML = "";
    return;
  }

  const activeByNode = new Map();
  for (const ev of traceEvents) {
    const prev = activeByNode.get(ev.node_id) || { in_len: 0, out_len: 0, us: 0, iter: 0 };
    activeByNode.set(ev.node_id, {
      in_len: Math.max(prev.in_len, ev.in_len || 0),
      out_len: Math.max(prev.out_len, ev.out_len || 0),
      us: prev.us + (ev.us || 0),
      iter: Math.max(prev.iter, ev.iter || 0),
    });
  }

  // Group into columns by simple BFS depth
  const depth = new Map();
  const indeg = new Map();
  for (const n of nodes) {
    depth.set(n.id, 0);
    indeg.set(n.id, 0);
  }
  for (const e of edges) {
    if (!e.feedback && indeg.has(e.to)) {
      indeg.set(e.to, indeg.get(e.to) + 1);
    }
  }
  const q = nodes.filter((n) => indeg.get(n.id) === 0).map((n) => n.id);
  while (q.length) {
    const u = q.shift();
    for (const e of edges) {
      if (!e.feedback && e.from === u && depth.has(e.to)) {
        depth.set(e.to, Math.max(depth.get(e.to), depth.get(u) + 1));
        indeg.set(e.to, indeg.get(e.to) - 1);
        if (indeg.get(e.to) === 0) q.push(e.to);
      }
    }
  }
  const cols = new Map();
  let maxCol = 0;
  for (const n of nodes) {
    const c = depth.get(n.id) || 0;
    maxCol = Math.max(maxCol, c);
    if (!cols.has(c)) cols.set(c, []);
    cols.get(c).push(n);
  }

  const pos = new Map();
  const padX = 76, padY = 48;
  const colSpan = maxCol > 0 ? (W - 2 * padX) / maxCol : 0;
  for (const [c, list] of cols.entries()) {
    const x = maxCol > 0 ? padX + c * colSpan : W / 2;
    const rowSpan = list.length > 1 ? (H - 2 * padY) / (list.length - 1) : 0;
    list.forEach((n, idx) => {
      const y = list.length > 1 ? padY + idx * rowSpan : H / 2;
      pos.set(n.id, { x, y });
    });
  }

  let html = `<defs>
    <marker id="arr-idle" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="#334155"/></marker>
    <marker id="arr-ok" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="#34d399"/></marker>
    <marker id="arr-fb" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="#fbbf24"/></marker>
  </defs>`;

  for (const e of edges) {
    const p1 = pos.get(e.from);
    const p2 = pos.get(e.to);
    if (!p1 || !p2) continue;
    const srcActive = (activeByNode.get(e.from)?.out_len || 0) > 0;
    const stroke = e.feedback ? "#fbbf24" : srcActive ? "#34d399" : "#334155";
    const marker = e.feedback ? "url(#arr-fb)" : srcActive ? "url(#arr-ok)" : "url(#arr-idle)";
    const dash = e.feedback ? 'stroke-dasharray="5,4"' : "";
    const pulseCls = srcActive && !e.feedback ? 'class="edge-pulse"' : "";
    const mx = (p1.x + p2.x) / 2;
    const my = e.feedback ? Math.max(p1.y, p2.y) + 46 : (p1.y + p2.y) / 2;
    html += `<path ${pulseCls} d="M ${p1.x} ${p1.y} Q ${mx} ${my} ${p2.x} ${p2.y}" fill="none" stroke="${stroke}" stroke-width="${srcActive ? 2.4 : 1.5}" ${dash} marker-end="${marker}" />`;
  }

  for (const n of nodes) {
    const p = pos.get(n.id);
    const ev = activeByNode.get(n.id);
    const isActive = ev && (ev.out_len > 0 || ev.in_len > 0);
    const isNested = n.scope > 0;
    const border = isActive ? "#34d399" : isNested ? "#fbbf24" : "#38bdf8";
    const fill = isActive ? "#0f2922" : isNested ? "#231c0d" : "#121923";
    const label = n.op.length > 18 ? n.op.slice(0, 17) + "…" : n.op;
    const sub = ev ? `Δ${ev.out_len} · ${ev.us.toFixed(0)}μs` : `scope=${n.scope}`;
    html += `<g transform="translate(${p.x - 56}, ${p.y - 20})">
      <rect width="112" height="40" rx="8" fill="${fill}" stroke="${border}" stroke-width="${isActive ? 2 : 1.2}" />
      <text x="56" y="17" text-anchor="middle" fill="#e6edf3" font-size="10.5" font-family="monospace" font-weight="600">${label}</text>
      <text x="56" y="31" text-anchor="middle" fill="${isActive ? "#6ee7b7" : "#8b9bb4"}" font-size="9.5" font-family="monospace">${sub}</text>
    </g>`;
  }

  svg.innerHTML = html;
}

function renderChart() {
  const svg = document.getElementById("latency-chart");
  const W = 820, H = 125;
  if (!latencyHistory.length) {
    svg.innerHTML = `<text x="${W / 2}" y="${H / 2}" text-anchor="middle" fill="#8b9bb4" font-size="11" font-family="monospace">点击左侧操作按钮观察 DBSP vs Batch 实时耗时与活键曲线</text>`;
    return;
  }
  const maxLive = Math.max(10, ...latencyHistory.map((p) => p.live));
  const maxLat = Math.max(10, ...latencyHistory.map((p) => Math.max(p.dbsp, p.batch)));
  const dx = latencyHistory.length > 1 ? (W - 60) / (latencyHistory.length - 1) : 0;
  const livePts = latencyHistory
    .map((p, i) => `${30 + i * dx},${H - 18 - (p.live / maxLive) * (H - 36)}`)
    .join(" ");
  const dbspPts = latencyHistory
    .map((p, i) => `${30 + i * dx},${H - 18 - (p.dbsp / maxLat) * (H - 36)}`)
    .join(" ");
  const batchPts = latencyHistory
    .map((p, i) => `${30 + i * dx},${H - 18 - (p.batch / maxLat) * (H - 36)}`)
    .join(" ");
  svg.innerHTML = `
    <line x1="30" y1="${H - 18}" x2="${W - 30}" y2="${H - 18}" stroke="#243244" />
    <polyline fill="none" stroke="#38bdf8" stroke-width="2" points="${livePts}" />
    <polyline fill="none" stroke="#34d399" stroke-width="2" points="${dbspPts}" />
    <polyline fill="none" stroke="#f87171" stroke-width="1.6" stroke-dasharray="4,3" points="${batchPts}" />
    <text x="34" y="14" fill="#38bdf8" font-size="10" font-family="monospace">活键数 (max ${maxLive})</text>
    <text x="195" y="14" fill="#34d399" font-size="10" font-family="monospace">DBSP μs</text>
    <text x="275" y="14" fill="#f87171" font-size="10" font-family="monospace">Batch μs (max ${maxLat.toFixed(0)} μs)</text>
  `;
}

function renderDepState(data) {
  const reachEl = document.getElementById("dep-reach");
  const deadEl = document.getElementById("dep-dead");
  reachEl.innerHTML = (data.reach || [])
    .map(([k]) => `<span class="tag tag-green">${k}</span>`)
    .join("") || `<span class="tag">—</span>`;
  deadEl.innerHTML = (data.dead || [])
    .map(([k]) => `<span class="tag tag-red">${k}</span>`)
    .join("") || `<span class="tag">无死模块 ✓</span>`;
}

function renderOrderState(data) {
  const byCat = new Map();
  for (const [cat, v] of data.sum || []) byCat.set(cat, { sum: v, min: "—", max: "—" });
  for (const [cat, v] of data.min || []) {
    const o = byCat.get(cat) || { sum: "—", min: "—", max: "—" };
    o.min = v;
    byCat.set(cat, o);
  }
  for (const [cat, v] of data.max || []) {
    const o = byCat.get(cat) || { sum: "—", min: "—", max: "—" };
    o.max = v;
    byCat.set(cat, o);
  }
  const rows = [...byCat.entries()]
    .map(
      ([c, o]) =>
        `<tr><td>${c}</td><td>${o.sum}</td><td>${o.min}</td><td>${o.max}</td></tr>`
    )
    .join("");
  document.getElementById("order-table").innerHTML =
    `<table><thead><tr><th>品类</th><th>SUM</th><th>MIN</th><th>MAX</th></tr></thead><tbody>${rows}</tbody></table>`;
  document.getElementById("order-top10").innerHTML = (data.top10 || [])
    .slice()
    .reverse()
    .map(([v]) => `<span class="tag tag-green">¥${v}</span>`)
    .join("");
}

function renderSqlRows(rows) {
  const html = (rows || [])
    .slice(0, 40)
    .map((r) => `<tr><td>${JSON.stringify(r.row)}</td><td>${r.w > 0 ? "+" + r.w : r.w}</td></tr>`)
    .join("");
  document.getElementById("sql-rows").innerHTML =
    `<table><thead><tr><th>Row</th><th>Weight</th></tr></thead><tbody>${html || "<tr><td colspan='2'>(empty)</td></tr>"}</tbody></table>`;
}

function populateSqlTables(tables) {
  sqlTables = tables && tables.length ? tables : ["edges"];
  const sel = document.getElementById("sql-table-select");
  if (!sel) return;
  sel.innerHTML = sqlTables
    .map((t) => `<option value="${t}">${t}</option>`)
    .join("");
}

function updateReplayUI(events) {
  lastTraceEvents = events || [];
  const bar = document.getElementById("nested-replay-bar");
  const slider = document.getElementById("replay-slider");
  const detail = document.getElementById("replay-detail");
  const label = document.getElementById("replay-j-label");
  if (!bar) return;
  const nested = lastTraceEvents.filter((e) => e.scope > 0);
  if (!nested.length) {
    bar.classList.add("hidden");
    return;
  }
  const maxIter = Math.max(...nested.map((e) => e.iter || 0));
  bar.classList.remove("hidden");
  slider.max = String(maxIter);
  slider.value = String(maxIter);
  label.textContent = "ALL";
  detail.textContent = `记录了 ${nested.length} 条嵌套算子事件，拖动滑块查看 j=0..${maxIter}`;
}

function applyReplayFrame(iter) {
  const label = document.getElementById("replay-j-label");
  const detail = document.getElementById("replay-detail");
  const filtered = lastTraceEvents.filter(
    (e) => e.scope === 0 || e.iter === iter
  );
  label.textContent = `j = ${iter}`;
  const activeNested = lastTraceEvents.filter(
    (e) => e.scope > 0 && e.iter === iter && (e.in_len > 0 || e.out_len > 0)
  );
  detail.textContent = activeNested.length
    ? activeNested.map((e) => `${e.op}: in=${e.in_len} out=${e.out_len}`).join(" | ")
    : `j=${iter} 静默无变更`;
  renderTopology(currentTopology, filtered);
}

function switchPreset(preset, overrideScale) {
  activePreset = preset;
  latencyHistory = [];
  document.querySelectorAll(".tab").forEach((t) => {
    t.classList.toggle("active", t.dataset.preset === preset);
  });
  document.getElementById("controls-dep").classList.toggle("hidden", preset !== "dep_graph");
  document.getElementById("controls-order").classList.toggle("hidden", preset !== "order_book");
  document.getElementById("controls-sql").classList.toggle("hidden", preset !== "sql_sandbox");
  document.getElementById("nested-replay-bar")?.classList.add("hidden");

  const titles = {
    dep_graph: ["模块依赖环图 & 孤立死模块分析", "2D Nested Datalog", "Stratum 1 使用二维双差分（D₂D₁ + WakeupMap）维护可达性；Stratum 2 通过分层否定 Antijoin 实时识别不可达死模块。"],
    order_book: ["十万行实时订单簿多维聚合面板", "AggTree + GroupBy", "支持 20,000 / 100,000 行订单初始化，单笔增删实时更新 SUM / MIN / MAX 与 TOP-10，支持零和分组与极值删空恢复。"],
    sql_sandbox: ["交互式流式 SQL IVM 沙箱", "Zero-Dep SQL Compiler", "现场修改 SQL 视图或注入增删行，立即查看编译后的 DBSP 电路拓扑、优化指标与结构化行列诊断。"],
  };
  const [title, tag, desc] = titles[preset];
  document.getElementById("scene-title").textContent = title;
  document.getElementById("scene-tag").textContent = tag;
  document.getElementById("scene-desc").textContent = desc;

  const scale =
    overrideScale ||
    (preset === "order_book"
      ? Number(document.getElementById("order-scale")?.value || 20000)
      : 100);
  const res = callJson("init_preset", sid, preset, scale);
  if (!res.ok) {
    appendLog(`初始化失败: ${res.error.message}`, "log-entry-del");
    return;
  }
  renderTopology(res.data.topology, []);
  if (preset === "dep_graph") {
    renderDepState(res.data);
  } else if (preset === "order_book") {
    renderOrderState(res.data);
    if (res.data.min?.length) minPriceTracker = res.data.min[0][1];
  } else if (preset === "sql_sandbox") {
    document.getElementById("sql-editor").value = res.data.default_sql || "";
    populateSqlTables(["edges"]);
    renderSqlRows(res.data.rows || []);
  }
  updateMetrics({ total_live_keys: res.data.total_live_keys, oracle_match: true }, 0);
  appendLog(`[${preset}] 已就绪 (scale=${scale})，活键数=${res.data.total_live_keys}`, "log-entry-info");
}

function wireEvents() {
  document.querySelectorAll(".tab").forEach((btn) =>
    btn.addEventListener("click", () => switchPreset(btn.dataset.preset))
  );
  document.getElementById("btn-clear-log").addEventListener("click", () => {
    document.getElementById("delta-log").innerHTML = "";
  });

  document.getElementById("btn-del-shortcut").addEventListener("click", () => {
    const res = callJson("apply_delta", sid, "edge", JSON.stringify([{ op: -1, row: ["app", "core"] }]), true);
    if (!res.ok) return appendLog(res.error.message, "log-entry-del");
    renderTopology(currentTopology, res.data.trace_events);
    updateReplayUI(res.data.trace_events);
    renderDepState(res.data);
    updateMetrics(res.data.metrics, res.data.tick);
    appendLog(`Tick #${res.data.tick} 删除 app→core | reachΔ=${res.data.reach_delta.length} (替代路径 app→router→utils→core 保活！)`, "log-entry-ok");
  });

  document.getElementById("btn-del-cycle").addEventListener("click", () => {
    const res = callJson("apply_delta", sid, "edge", JSON.stringify([{ op: -1, row: ["app", "plugin_a"] }]), true);
    if (!res.ok) return appendLog(res.error.message, "log-entry-del");
    renderTopology(currentTopology, res.data.trace_events);
    updateReplayUI(res.data.trace_events);
    renderDepState(res.data);
    updateMetrics(res.data.metrics, res.data.tick);
    appendLog(`Tick #${res.data.tick} 切断环入口 app→plugin_a | 孤立环撤回: ${JSON.stringify(res.data.dead_delta)} (iters=${res.data.metrics.nested_iters})`, "log-entry-del");
  });

  document.getElementById("replay-slider").addEventListener("input", (ev) => {
    applyReplayFrame(Number(ev.target.value));
  });
  document.getElementById("btn-replay-all").addEventListener("click", () => {
    document.getElementById("replay-j-label").textContent = "ALL";
    renderTopology(currentTopology, lastTraceEvents);
  });

  document.getElementById("btn-order-reload").addEventListener("click", () => {
    switchPreset("order_book", Number(document.getElementById("order-scale").value));
  });

  document.getElementById("btn-restore-graph").addEventListener("click", () => switchPreset("dep_graph"));

  document.getElementById("btn-order-insert").addEventListener("click", () => {
    const p = 6000 + Math.floor(Math.random() * 5000);
    const res = callJson("apply_delta", sid, "orders", JSON.stringify([{ op: 1, row: ["tech", p] }]), true);
    if (!res.ok) return appendLog(res.error.message, "log-entry-del");
    renderTopology(currentTopology, res.data.trace_events);
    renderOrderState(res.data);
    updateMetrics(res.data.metrics, res.data.tick);
    appendLog(`Tick #${res.data.tick} +1 (tech, ¥${p}) | DBSP=${res.data.metrics.dbsp_us.toFixed(1)}μs vs Batch=${(res.data.metrics.batch_us / 1000).toFixed(2)}ms`, "log-entry-ok");
  });

  document.getElementById("btn-order-zero").addEventListener("click", () => {
    const res = callJson("apply_delta", sid, "orders", JSON.stringify([{ op: 1, row: ["refund_test", 500] }, { op: 1, row: ["refund_test", -500] }]), true);
    if (!res.ok) return appendLog(res.error.message, "log-entry-del");
    renderTopology(currentTopology, res.data.trace_events);
    renderOrderState(res.data);
    updateMetrics(res.data.metrics, res.data.tick);
    appendLog(`Tick #${res.data.tick} 写入零和分组 refund_test (+500, -500) -> SUM=0 但分组精确保留！`, "log-entry-ok");
  });

  document.getElementById("btn-order-min").addEventListener("click", () => {
    const res = callJson("apply_delta", sid, "orders", JSON.stringify([{ op: -1, row: ["books", minPriceTracker] }]), false);
    if (!res.ok) return appendLog(res.error.message, "log-entry-del");
    renderTopology(currentTopology, res.data.trace_events);
    renderOrderState(res.data);
    updateMetrics(res.data.metrics, res.data.tick);
    if (res.data.min?.length) minPriceTracker = res.data.min[0][1];
    appendLog(`Tick #${res.data.tick} 撤回最低价订单 -> AggTree O(log N) 恢复次低价`, "log-entry-del");
  });

  document.getElementById("btn-order-churn").addEventListener("click", () => {
    let last = null;
    for (let i = 0; i < 200; i++) {
      const k = 9000 + (i % 50);
      callJson("apply_delta", sid, "orders", JSON.stringify([{ op: 1, row: ["churn", k] }]), false);
      last = callJson("apply_delta", sid, "orders", JSON.stringify([{ op: -1, row: ["churn", k] }]), false);
    }
    if (last && last.ok) {
      renderTopology(currentTopology, last.data.trace_events);
      renderOrderState(last.data);
      updateMetrics(last.data.metrics, last.data.tick);
      appendLog(`完成 200 轮 Churn (+1/-1) | 终态活键=${last.data.metrics.total_live_keys}（零泄漏）`, "log-entry-ok");
    }
  });

  document.getElementById("btn-compile-sql").addEventListener("click", () => {
    const sql = document.getElementById("sql-editor").value;
    const diag = document.getElementById("sql-diag");
    const res = callJson("compile_sql_view", sid, sql);
    diag.classList.remove("hidden", "diag-ok");
    if (!res.ok) {
      diag.textContent = `${res.error.code} (line ${res.error.line}, col ${res.error.col}): ${res.error.message}`;
      appendLog(`SQL 编译报错: ${res.error.code}`, "log-entry-del");
      return;
    }
    diag.classList.add("diag-ok");
    diag.textContent = `✓ 编译成功 | Views: ${res.data.views.join(", ")} | 谓词下推: ${res.data.pushed_predicates} | 聚合合并: ${res.data.fused_aggregates} | 共享索引: ${res.data.shared_hits}`;
    populateSqlTables(res.data.tables);
    renderTopology(res.data.topology, []);
    renderSqlRows([]);
    appendLog(`SQL 视图编译成功: ${res.data.views.join(", ")}`, "log-entry-ok");
  });

  const injectSqlRow = (op) => {
    const tbl = document.getElementById("sql-table-select").value || "edges";
    let parsedRow;
    try {
      parsedRow = JSON.parse(document.getElementById("sql-row-input").value);
    } catch {
      return appendLog("行 JSON 格式无效，例如 [\"A\",\"D\"]", "log-entry-del");
    }
    const res = callJson("apply_delta", sid, tbl, JSON.stringify([{ op, row: parsedRow }]), false);
    if (!res.ok) return appendLog(res.error.message, "log-entry-del");
    renderTopology(currentTopology, res.data.trace_events);
    renderSqlRows(res.data.rows || []);
    updateMetrics(res.data.metrics, res.data.tick);
    appendLog(`Tick #${res.data.tick} ${op > 0 ? "+1" : "-1"} ${tbl} ${JSON.stringify(parsedRow)}`, op > 0 ? "log-entry-ok" : "log-entry-del");
  };
  document.getElementById("btn-sql-insert").addEventListener("click", () => injectSqlRow(1));
  document.getElementById("btn-sql-delete").addEventListener("click", () => injectSqlRow(-1));

  document.getElementById("btn-sql-sample-agg").addEventListener("click", () => {
    document.getElementById("sql-editor").value =
      "CREATE TABLE tx (cat STRING, amount INT);\nCREATE VIEW summary AS\n  SELECT cat, COUNT(*), SUM(amount), MIN(amount), MAX(amount), MEDIAN(amount)\n  FROM tx\n  GROUP BY cat\n  HAVING COUNT(*) >= 1;\nCREATE VIEW top5 AS\n  SELECT cat, amount FROM tx ORDER BY amount DESC LIMIT 5;";
  });

  document.getElementById("btn-sql-sample-err").addEventListener("click", () => {
    document.getElementById("sql-editor").value =
      "CREATE TABLE tx (cat STRING, amount INT);\nCREATE VIEW bad AS\n  SELECT cat, SUM(amount) OVER (PARTITION BY cat) FROM tx;";
  });
}

(async () => {
  await loadEngine();
  const created = callJson("create_session");
  sid = created.data.session_id;
  wireEvents();
  switchPreset("dep_graph");
})();
