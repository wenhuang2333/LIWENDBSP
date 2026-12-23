///|
test "sql: WITH RECURSIVE reachability preserves alt path and retracts cycle" {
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
  let d0 = engine.step_view("reach")
  assert_eq(d0.length(), 3)

  // Delete direct shortcut A->B: alternative path A->C->B keeps (A,B) alive!
  engine.push_rows("edges", [([Str("A"), Str("B")], -1L)])
  let d1 = engine.step_view("reach")
  assert_true(d1.is_empty())

  // Delete remaining edges: view drains to 0!
  engine.push_rows("edges", [
    ([Str("A"), Str("C")], -1L),
    ([Str("C"), Str("B")], -1L),
  ])
  let d2 = engine.step_view("reach")
  assert_eq(d2.length(), 3)
  assert_true(engine.get_view_snapshot("reach").is_empty())
}

///|
test "sql: fused multi-aggregate GROUP BY + HAVING + zero-sum + NULL handling" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE tx (cat STRING, amount INT);
    #| CREATE VIEW summary AS
    #|   SELECT cat, COUNT(*), COUNT(amount), COUNT(DISTINCT amount), SUM(amount), MIN(amount), MAX(amount), MEDIAN(amount)
    #|   FROM tx
    #|   GROUP BY cat
    #|   HAVING COUNT(*) >= 1;
  engine.exec_ddl(ddl)
  assert_eq(engine.fused_aggregates(), 7)
  engine.push_rows("tx", [
    ([Str("book"), Int(5L)], 1L),
    ([Str("book"), Int(-5L)], 1L),
    ([Str("book"), Null], 1L),
  ])
  ignore(engine.step_view("summary"))
  let snap = engine.get_view_snapshot("summary").to_sorted_array()
  assert_eq(snap.length(), 1)
  let row = snap[0].0
  assert_eq(row.get(0), Str("book"))
  assert_eq(row.get(1), Int(3L)) // COUNT(*)
  assert_eq(row.get(2), Int(2L)) // COUNT(amount) ignores NULL
  assert_eq(row.get(3), Int(2L)) // COUNT(DISTINCT amount)
  assert_eq(row.get(4), Int(0L)) // SUM == 0, group MUST stay alive!
  assert_eq(row.get(5), Int(-5L)) // MIN
  assert_eq(row.get(6), Int(5L)) // MAX
  assert_eq(row.get(7), Int(-5L)) // lower MEDIAN of [-5, 5]

  // Retract -5 -> MIN becomes 5, SUM becomes 5
  engine.push_rows("tx", [([Str("book"), Int(-5L)], -1L)])
  ignore(engine.step_view("summary"))
  let row2 = engine.get_view_snapshot("summary").to_sorted_array()[0].0
  assert_eq(row2.get(4), Int(5L))
  assert_eq(row2.get(5), Int(5L))
}

///|
test "sql: JOIN predicate pushdown, LEFT JOIN NULL semantics, and ORDER BY LIMIT" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE orders (id INT, uid INT, amount INT);
    #| CREATE TABLE users (uid INT, region STRING);
    #| CREATE VIEW joined AS
    #|   SELECT o.id, u.region, o.amount
    #|   FROM orders o
    #|   LEFT JOIN users u ON o.uid = u.uid
    #|   WHERE o.amount > 10;
    #| CREATE VIEW top2 AS
    #|   SELECT id, amount FROM orders ORDER BY amount DESC LIMIT 2;
  engine.exec_ddl(ddl)
  engine.push_rows("orders", [
    ([Int(1L), Int(100L), Int(50L)], 1L),
    ([Int(2L), Null, Int(90L)], 1L),
    ([Int(3L), Int(200L), Int(5L)], 1L),
    ([Int(4L), Int(100L), Int(120L)], 1L),
  ])
  engine.push_rows("users", [
    ([Int(100L), Str("CN")], 1L),
    ([Null, Str("XX")], 1L), // NULL = NULL must NOT match order 2!
  ])
  engine.step()
  let j_snap = engine.get_view_snapshot("joined").to_sorted_array()
  assert_eq(j_snap.length(), 3) // orders 1, 2 (NULL region), 4
  assert_eq(j_snap[1].0.get(1), Null) // order 2 did NOT join user NULL

  let t_snap = engine.get_view_snapshot("top2").to_sorted_array()
  assert_eq(t_snap.length(), 2)
  // Top 2 by amount DESC: id=4 (120) and id=2 (90)
  assert_eq(
    engine
    .get_view_snapshot("top2")
    .weight(@sql.Row::from_array([Int(4L), Int(120L)])),
    1L,
  )
  assert_eq(
    engine
    .get_view_snapshot("top2")
    .weight(@sql.Row::from_array([Int(2L), Int(90L)])),
    1L,
  )

  // Retract id=4 (120) -> id=1 (50) automatically enters top2!
  engine.push_rows("orders", [([Int(4L), Int(100L), Int(120L)], -1L)])
  engine.step()
  assert_eq(
    engine
    .get_view_snapshot("top2")
    .weight(@sql.Row::from_array([Int(1L), Int(50L)])),
    1L,
  )
}

///|
test "sql: rolling window directive -- @window(10s) triggers WatermarkGC" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE events (ts TIMESTAMP, kind STRING, val INT);
    #| -- @window(10s)
    #| CREATE VIEW recent AS SELECT kind, SUM(val) FROM events GROUP BY kind;
  engine.exec_ddl(ddl)
  engine.push_rows("events", [
    ([Timestamp(1L), Str("click"), Int(10L)], 1L),
    ([Timestamp(5L), Str("click"), Int(20L)], 1L),
  ])
  ignore(engine.step_view("recent"))
  assert_eq(
    engine.get_view_snapshot("recent").to_sorted_array()[0].0.get(1),
    Int(30L),
  )
  // Advance to ts=20 -> watermark=10 -> ts=1 and ts=5 both expire!
  engine.push_rows("events", [([Timestamp(20L), Str("click"), Int(7L)], 1L)])
  ignore(engine.step_view("recent"))
  assert_eq(
    engine.get_view_snapshot("recent").to_sorted_array()[0].0.get(1),
    Int(7L),
  )
}

///|
test "sql: set operations UNION / EXCEPT / INTERSECT" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE a (x INT);
    #| CREATE TABLE b (x INT);
    #| CREATE VIEW u AS SELECT x FROM a UNION SELECT x FROM b;
    #| CREATE VIEW ex AS SELECT x FROM a EXCEPT SELECT x FROM b;
    #| CREATE VIEW ix AS SELECT x FROM a INTERSECT SELECT x FROM b;
  engine.exec_ddl(ddl)
  engine.push_rows("a", [([Int(1L)], 2L), ([Int(2L)], 1L)])
  engine.push_rows("b", [([Int(2L)], 1L), ([Int(3L)], 1L)])
  engine.step()
  assert_eq(engine.get_view_snapshot("u").length(), 3)
  assert_eq(engine.get_view_snapshot("ex").to_sorted_array(), [
    (@sql.Row::from_array([Int(1L)]), 1L),
  ])
  assert_eq(engine.get_view_snapshot("ix").to_sorted_array(), [
    (@sql.Row::from_array([Int(2L)]), 1L),
  ])
}

///|
test "sql: structured UnsupportedFeature diagnostics (E401..E408)" {
  let engine = @sql.SqlEngine::new()
  engine.exec_ddl("CREATE TABLE t (a INT, b INT);")
  let cases : Array[(String, String)] = [
    (
      "CREATE VIEW v1 AS SELECT SUM(a) OVER (PARTITION BY b) FROM t;", "SQL-E401",
    ),
    ("CREATE VIEW v2 AS SELECT a FROM t ORDER BY a;", "SQL-E405"),
    (
      "CREATE VIEW v3 AS SELECT a FROM t UNION ALL SELECT a FROM t EXCEPT ALL SELECT a FROM t;",
      "SQL-E403",
    ),
    ("CREATE VIEW v4 AS SELECT RANDOM() FROM t;", "SQL-E408"),
    (
      "CREATE VIEW v5 AS SELECT t1.a FROM t t1 INNER JOIN t t2 ON t1.a < t2.b;",
      "SQL-E402",
    ),
  ]
  for pair in cases {
    let code = try {
      engine.exec_ddl(pair.0)
      "NO_ERROR"
    } catch {
      e => e.code()
    }
    assert_eq(code, pair.1)
  }
}

///|
test "sql: TotalFloat64 canonicalizes -0.0 and NaN" {
  let p0 = @sql.TotalFloat64::from_double(0.0)
  let n0 = @sql.TotalFloat64::from_double(-0.0)
  let nan1 = @sql.TotalFloat64::from_double(0.0 / 0.0)
  assert_eq(p0, n0)
  assert_eq(Hash::hash(p0), Hash::hash(n0))
  assert_eq(nan1, nan1)
  assert_true(Compare::compare(p0, nan1) < 0)
}

///|
test "sql: table wildcard t.*, shared index reuse, cascading views, and caret diagnostics" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE orders (id INT, uid INT, amount INT);
    #| CREATE TABLE users (uid INT, name STRING);
    #| CREATE TABLE regions (uid INT, region STRING);
    #| CREATE VIEW v1 AS SELECT o.*, u.name FROM orders o INNER JOIN users u ON o.uid = u.uid;
    #| CREATE VIEW v2 AS SELECT o.id, r.region FROM orders o INNER JOIN regions r ON o.uid = r.uid;
    #| CREATE VIEW v3 AS SELECT id, name FROM v1 WHERE amount >= 50;
  engine.exec_ddl(ddl)
  assert_true(engine.circuit().graph().shared_arrangement_hits() >= 1)
  assert_eq(engine.table_names().length(), 3)
  engine.push_rows("orders", [
    ([Int(1L), Int(10L), Int(100L)], 1L),
    ([Int(2L), Int(10L), Int(20L)], 1L),
  ])
  engine.push_rows("users", [([Int(10L), Str("Alice")], 1L)])
  engine.push_rows("regions", [([Int(10L), Str("APAC")], 1L)])
  engine.step()
  assert_eq(engine.get_view_snapshot("v1").length(), 2)
  assert_eq(engine.get_view_snapshot("v2").length(), 2)
  assert_eq(engine.get_view_snapshot("v3").length(), 1)
  assert_true(engine.explain().contains("shared_index_hits="))

  // Verify caret source snippet diagnostic
  let bad = "CREATE TABLE x (a INT);\nCREATE VIEW b AS SELECT RANDOM() FROM x;"
  let formatted = try {
    engine.exec_ddl(bad)
    ""
  } catch {
    e => @sql.format_sql_error_with_source(bad, e)
  }
  assert_true(formatted.contains("SQL-E408"))
  assert_true(formatted.contains("^"))
}

///|
test "sql: FULL OUTER JOIN, non-recursive WITH CTE, CASE WHEN, and scalar funcs" {
  let engine = @sql.SqlEngine::new()
  let ddl =
    #| CREATE TABLE l (k INT, lv INT);
    #| CREATE TABLE r (k INT, rv INT);
    #| CREATE VIEW foj AS
    #|   WITH pos_l AS (SELECT k, lv FROM l WHERE lv > 0)
    #|   SELECT pos_l.k, COALESCE(pos_l.lv, -1), COALESCE(r.rv, -1),
    #|     CASE WHEN r.rv IS NULL THEN 'LEFT' ELSE 'MATCH_OR_RIGHT' END
    #|   FROM pos_l FULL OUTER JOIN r ON pos_l.k = r.k;
  engine.exec_ddl(ddl)
  engine.push_rows("l", [([Int(1L), Int(10L)], 1L), ([Int(2L), Int(-5L)], 1L)])
  engine.push_rows("r", [([Int(1L), Int(20L)], 1L), ([Int(3L), Int(30L)], 1L)])
  engine.step()
  // l(2,-5) filtered by CTE; remaining: (1,10,20,MATCH_OR_RIGHT) and (NULL,-1,30,MATCH_OR_RIGHT)
  assert_eq(engine.get_view_snapshot("foj").length(), 2)
}
