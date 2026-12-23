///|
#derive(Eq)
priv enum TokKind {
  Ident
  IntLit
  FloatLit
  StrLit
  LParen
  RParen
  Comma
  Semicolon
  Dot
  Star
  Plus
  Minus
  Slash
  Percent
  Eq
  Neq
  Lt
  Le
  Gt
  Ge
  Eof
}

///|
priv struct Token {
  kind : TokKind
  lexeme : String
  upper : String
  span : SourceSpan
}

///|
priv struct Lexer {
  chars : Array[Char]
  mut pos : Int32
  mut line : Int32
  mut col : Int32
  mut last_window_seconds : Int64?
}

///|
fn is_ident_start(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
}

///|
fn is_ident_part(ch : Char) -> Bool {
  is_ident_start(ch) || (ch >= '0' && ch <= '9')
}

///|
fn is_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn ascii_upper(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch >= 'a' && ch <= 'z' {
      sb.write_char((ch.to_int() - 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn ascii_lower(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch >= 'A' && ch <= 'Z' {
      sb.write_char((ch.to_int() + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn Lexer::new(src : String) -> Lexer {
  let chars : Array[Char] = []
  for ch in src {
    chars.push(ch)
  }
  { chars, pos: 0, line: 1, col: 1, last_window_seconds: None, }
}

///|
fn Lexer::peek(self : Lexer) -> Char? {
  if self.pos < self.chars.length() {
    Some(self.chars[self.pos])
  } else {
    None
  }
}

///|
fn Lexer::peek_next(self : Lexer) -> Char? {
  if self.pos + 1 < self.chars.length() {
    Some(self.chars[self.pos + 1])
  } else {
    None
  }
}

///|
fn Lexer::advance(self : Lexer) -> Char {
  let ch = self.chars[self.pos]
  self.pos += 1
  if ch == '\n' {
    self.line += 1
    self.col = 1
  } else {
    self.col += 1
  }
  ch
}

///|
fn parse_window_directive(comment : String) -> Int64? {
  // Parse `-- @window(60s)` or `-- @window(60)`
  let lower = ascii_lower(comment)
  guard lower.find("@window(") is Some(idx) else { return None }
  let start = idx + 8
  let chars : Array[Char] = []
  for ch in lower {
    chars.push(ch)
  }
  let mut i = start
  let num_sb = StringBuilder()
  while i < chars.length() && is_digit(chars[i]) {
    num_sb.write_char(chars[i])
    i += 1
  }
  let num_str = num_sb.to_string()
  if num_str.is_empty() {
    return None
  }
  let n = @string.parse_int64(num_str) catch { _ => return None }
  if i < chars.length() && chars[i] == 'm' {
    Some(n * 60L)
  } else if i < chars.length() && chars[i] == 'h' {
    Some(n * 3600L)
  } else {
    Some(n)
  }
}

///|
fn Lexer::skip_ws_and_comments(self : Lexer) -> Unit raise SqlError {
  while true {
    match self.peek() {
      Some(' ') | Some('\t') | Some('\r') | Some('\n') => ignore(self.advance())
      Some('-') if self.peek_next() is Some('-') => {
        ignore(self.advance())
        ignore(self.advance())
        let sb = StringBuilder()
        while self.peek() is Some(c) && c != '\n' {
          sb.write_char(self.advance())
        }
        if parse_window_directive(sb.to_string()) is Some(secs) {
          self.last_window_seconds = Some(secs)
        }
      }
      Some('/') if self.peek_next() is Some('*') => {
        let start_line = self.line
        let start_col = self.col
        ignore(self.advance())
        ignore(self.advance())
        let mut closed = false
        while self.peek() is Some(_) {
          if self.peek() is Some('*') && self.peek_next() is Some('/') {
            ignore(self.advance())
            ignore(self.advance())
            closed = true
            break
          }
          ignore(self.advance())
        }
        if !closed {
          raise SyntaxError(
            { line: start_line, col: start_col, length: 2, },
            "unterminated block comment",
          )
        }
      }
      _ => break
    }
  }
}

///|
fn Lexer::next_token(self : Lexer) -> Token raise SqlError {
  self.skip_ws_and_comments()
  let line = self.line
  let col = self.col
  match self.peek() {
    None =>
      { kind: Eof, lexeme: "", upper: "", span: { line, col, length: 0, }, }
    Some(ch) =>
      if is_ident_start(ch) {
        let sb = StringBuilder()
        while self.peek() is Some(c) && is_ident_part(c) {
          sb.write_char(self.advance())
        }
        let lex = sb.to_string()
        {
          kind: Ident,
          lexeme: lex,
          upper: ascii_upper(lex),
          span: { line, col, length: lex.length(), },
        }
      } else if is_digit(ch) {
        let sb = StringBuilder()
        let mut is_float = false
        while self.peek() is Some(c) && is_digit(c) {
          sb.write_char(self.advance())
        }
        if self.peek() is Some('.') &&
          self.peek_next() is Some(nc) &&
          is_digit(nc) {
          is_float = true
          sb.write_char(self.advance())
          while self.peek() is Some(c) && is_digit(c) {
            sb.write_char(self.advance())
          }
        }
        let lex = sb.to_string()
        {
          kind: if is_float {
            FloatLit
          } else {
            IntLit
          },
          lexeme: lex,
          upper: lex,
          span: { line, col, length: lex.length(), },
        }
      } else if ch == '\'' {
        ignore(self.advance())
        let sb = StringBuilder()
        let mut closed = false
        while self.peek() is Some(c) {
          if c == '\'' {
            ignore(self.advance())
            if self.peek() is Some('\'') {
              sb.write_char(self.advance())
            } else {
              closed = true
              break
            }
          } else {
            sb.write_char(self.advance())
          }
        }
        if !closed {
          raise SyntaxError(
            { line, col, length: 1, },
            "unterminated string literal",
          )
        }
        let lex = sb.to_string()
        {
          kind: StrLit,
          lexeme: lex,
          upper: lex,
          span: { line, col, length: lex.length() + 2, },
        }
      } else if ch == '"' {
        ignore(self.advance())
        let sb = StringBuilder()
        let mut closed = false
        while self.peek() is Some(c) {
          if c == '"' {
            ignore(self.advance())
            closed = true
            break
          }
          sb.write_char(self.advance())
        }
        if !closed {
          raise SyntaxError(
            { line, col, length: 1, },
            "unterminated quoted identifier",
          )
        }
        let lex = sb.to_string()
        {
          kind: Ident,
          lexeme: lex,
          upper: ascii_upper(lex),
          span: { line, col, length: lex.length() + 2, },
        }
      } else {
        ignore(self.advance())
        let (kind, lex) = match ch {
          '(' => (LParen, "(")
          ')' => (RParen, ")")
          ',' => (Comma, ",")
          ';' => (Semicolon, ";")
          '.' => (Dot, ".")
          '*' => (Star, "*")
          '+' => (Plus, "+")
          '-' => (Minus, "-")
          '/' => (Slash, "/")
          '%' => (Percent, "%")
          '=' => (Eq, "=")
          '!' =>
            if self.peek() is Some('=') {
              ignore(self.advance())
              (Neq, "!=")
            } else {
              raise SyntaxError({ line, col, length: 1, }, "unexpected '!'")
            }
          '<' =>
            match self.peek() {
              Some('=') => {
                ignore(self.advance())
                (Le, "<=")
              }
              Some('>') => {
                ignore(self.advance())
                (Neq, "<>")
              }
              _ => (Lt, "<")
            }
          '>' =>
            if self.peek() is Some('=') {
              ignore(self.advance())
              (Ge, ">=")
            } else {
              (Gt, ">")
            }
          _ =>
            raise SyntaxError(
              { line, col, length: 1, },
              "unexpected character '\{ch}'",
            )
        }
        {
          kind,
          lexeme: lex,
          upper: lex,
          span: { line, col, length: lex.length(), },
        }
      }
  }
}

///|
priv struct Parser {
  lexer : Lexer
  mut cur : Token
  mut view_window_seconds : Int64?
}

///|
fn Parser::new(src : String) -> Parser raise SqlError {
  let lexer = Lexer::new(src)
  let first = lexer.next_token()
  let win = lexer.last_window_seconds
  lexer.last_window_seconds = None
  { lexer, cur: first, view_window_seconds: win, }
}

///|
fn Parser::bump(self : Parser) -> Token raise SqlError {
  let prev = self.cur
  let nxt = self.lexer.next_token()
  if self.lexer.last_window_seconds is Some(secs) {
    self.view_window_seconds = Some(secs)
    self.lexer.last_window_seconds = None
  }
  self.cur = nxt
  prev
}

///|
fn Parser::is_kw(self : Parser, kw : String) -> Bool {
  self.cur.kind == Ident && self.cur.upper == kw
}

///|
fn Parser::eat_kw(self : Parser, kw : String) -> Bool raise SqlError {
  if self.is_kw(kw) {
    ignore(self.bump())
    true
  } else {
    false
  }
}

///|
fn Parser::expect_kw(self : Parser, kw : String) -> Token raise SqlError {
  if self.is_kw(kw) {
    self.bump()
  } else {
    raise SyntaxError(
      self.cur.span,
      "expected keyword '\{kw}', found '\{self.cur.lexeme}'",
    )
  }
}

///|
fn Parser::expect(
  self : Parser,
  kind : TokKind,
  desc : String,
) -> Token raise SqlError {
  if self.cur.kind == kind {
    self.bump()
  } else {
    raise SyntaxError(
      self.cur.span,
      "expected \{desc}, found '\{self.cur.lexeme}'",
    )
  }
}

///|
fn Parser::expect_ident_lower(
  self : Parser,
) -> (String, SourceSpan) raise SqlError {
  let tok = self.expect(Ident, "identifier")
  (ascii_lower(tok.lexeme), tok.span)
}

///|
fn is_clause_keyword(upper : String) -> Bool {
  match upper {
    "FROM"
    | "WHERE"
    | "GROUP"
    | "HAVING"
    | "ORDER"
    | "LIMIT"
    | "UNION"
    | "EXCEPT"
    | "INTERSECT"
    | "INNER"
    | "LEFT"
    | "RIGHT"
    | "FULL"
    | "CROSS"
    | "OUTER"
    | "JOIN"
    | "ON"
    | "AS"
    | "AND"
    | "OR"
    | "WHEN"
    | "THEN"
    | "ELSE"
    | "END"
    | "ASC"
    | "DESC"
    | "NULLS" => true
    _ => false
  }
}

///|
fn Parser::parse_type(self : Parser) -> SqlType raise SqlError {
  let tok = self.expect(Ident, "column type")
  match tok.upper {
    "INT" | "INTEGER" | "BIGINT" | "INT64" | "SMALLINT" => TInt
    "DOUBLE" | "FLOAT" | "REAL" | "NUMERIC" | "DECIMAL" => TFloat
    "STRING" | "VARCHAR" | "TEXT" | "CHAR" => TStr
    "BOOL" | "BOOLEAN" => TBool
    "TIMESTAMP" => TTimestamp
    _ => raise SyntaxError(tok.span, "unknown SQL data type '\{tok.lexeme}'")
  }
}

///|
fn Parser::parse_primary(self : Parser) -> SqlExpr raise SqlError {
  let tok = self.cur
  match tok.kind {
    IntLit => {
      ignore(self.bump())
      let n = @string.parse_int64(tok.lexeme) catch {
        _ =>
          raise SyntaxError(tok.span, "invalid integer literal '\{tok.lexeme}'")
      }
      Lit(Int(n))
    }
    FloatLit => {
      ignore(self.bump())
      let f = @string.parse_double(tok.lexeme) catch {
        _ =>
          raise SyntaxError(tok.span, "invalid float literal '\{tok.lexeme}'")
      }
      Lit(Float(TotalFloat64::from_double(f)))
    }
    StrLit => {
      ignore(self.bump())
      Lit(Str(tok.lexeme))
    }
    LParen => {
      ignore(self.bump())
      if self.is_kw("SELECT") || self.is_kw("WITH") {
        raise UnsupportedFeature(
          tok.span,
          "SQL-E407",
          "scalar subquery",
          "rewrite as an explicit JOIN or LEFT JOIN ... WHERE key IS NULL",
        )
      }
      let inner = self.parse_expr()
      ignore(self.expect(RParen, "')'"))
      inner
    }
    Ident => {
      match tok.upper {
        "TRUE" => {
          ignore(self.bump())
          return Lit(Bool(true))
        }
        "FALSE" => {
          ignore(self.bump())
          return Lit(Bool(false))
        }
        "NULL" => {
          ignore(self.bump())
          return Lit(Null)
        }
        "OVER" | "PARTITION" =>
          raise UnsupportedFeature(
            tok.span,
            "SQL-E401",
            "window function OVER (...)",
            "use `-- @window(Ns)` rolling watermark GC with GROUP BY",
          )
        "LATERAL" | "EXISTS" =>
          raise UnsupportedFeature(
            tok.span,
            "SQL-E407",
            tok.upper,
            "rewrite as an explicit JOIN or antijoin (LEFT JOIN ... IS NULL)",
          )
        "CASE" => {
          ignore(self.bump())
          let branches : Array[(SqlExpr, SqlExpr)] = []
          while self.eat_kw("WHEN") {
            let cond = self.parse_expr()
            ignore(self.expect_kw("THEN"))
            let val = self.parse_expr()
            branches.push((cond, val))
          }
          if branches.is_empty() {
            raise SyntaxError(
              tok.span,
              "CASE requires at least one WHEN branch",
            )
          }
          let else_expr = if self.eat_kw("ELSE") {
            Some(self.parse_expr())
          } else {
            None
          }
          ignore(self.expect_kw("END"))
          return CaseWhen(branches, else_expr, tok.span)
        }
        _ => ()
      }
      ignore(self.bump())
      let name = ascii_lower(tok.lexeme)
      if self.cur.kind == LParen {
        ignore(self.bump())
        if name == "random" || name == "now" || name == "current_timestamp" {
          raise UnsupportedFeature(
            tok.span,
            "SQL-E408",
            "non-deterministic function '\{name}()'",
            "pass timestamps or random values as explicit columns in the input stream",
          )
        }
        if name == "count" && self.cur.kind == Star {
          ignore(self.bump())
          ignore(self.expect(RParen, "')'"))
          if self.is_kw("OVER") {
            raise UnsupportedFeature(
              self.cur.span,
              "SQL-E401",
              "window function OVER (...)",
              "use `-- @window(Ns)` rolling watermark GC with GROUP BY",
            )
          }
          return CountStar(tok.span)
        }
        let is_dist = self.eat_kw("DISTINCT")
        let args : Array[SqlExpr] = []
        if self.cur.kind != RParen {
          args.push(self.parse_expr())
          while self.cur.kind == Comma {
            ignore(self.bump())
            args.push(self.parse_expr())
          }
        }
        ignore(self.expect(RParen, "')'"))
        if self.is_kw("OVER") {
          raise UnsupportedFeature(
            self.cur.span,
            "SQL-E401",
            "window function OVER (...)",
            "use `-- @window(Ns)` rolling watermark GC with GROUP BY",
          )
        }
        if name == "stddev" || name == "variance" {
          raise UnsupportedFeature(
            tok.span,
            "SQL-E404",
            "aggregate function '\{name}'",
            "supported aggregates: COUNT, COUNT(DISTINCT), SUM, AVG, MIN, MAX, MEDIAN",
          )
        }
        Call(name, is_dist, args, tok.span)
      } else if self.cur.kind == Dot {
        ignore(self.bump())
        let (col, col_sp) = self.expect_ident_lower()
        Col(Some(name), col, {
          line: tok.span.line,
          col: tok.span.col,
          length: col_sp.col + col_sp.length - tok.span.col,
        })
      } else {
        Col(None, name, tok.span)
      }
    }
    _ =>
      raise SyntaxError(
        tok.span,
        "unexpected token '\{tok.lexeme}' in expression",
      )
  }
}

///|
fn Parser::parse_unary(self : Parser) -> SqlExpr raise SqlError {
  if self.cur.kind == Minus {
    let sp = self.bump().span
    Un(Neg, self.parse_unary(), sp)
  } else {
    self.parse_primary()
  }
}

///|
fn Parser::parse_mul(self : Parser) -> SqlExpr raise SqlError {
  let mut left = self.parse_unary()
  while true {
    match self.cur.kind {
      Star => {
        let sp = self.bump().span
        left = Bin(Mul, left, self.parse_unary(), sp)
      }
      Slash => {
        let sp = self.bump().span
        left = Bin(Div, left, self.parse_unary(), sp)
      }
      Percent => {
        let sp = self.bump().span
        left = Bin(Mod, left, self.parse_unary(), sp)
      }
      _ => break
    }
  }
  left
}

///|
fn Parser::parse_add(self : Parser) -> SqlExpr raise SqlError {
  let mut left = self.parse_mul()
  while true {
    match self.cur.kind {
      Plus => {
        let sp = self.bump().span
        left = Bin(Add, left, self.parse_mul(), sp)
      }
      Minus => {
        let sp = self.bump().span
        left = Bin(Sub, left, self.parse_mul(), sp)
      }
      _ => break
    }
  }
  left
}

///|
fn Parser::parse_cmp(self : Parser) -> SqlExpr raise SqlError {
  let left = self.parse_add()
  if self.eat_kw("IS") {
    let negated = self.eat_kw("NOT")
    let null_tok = self.expect_kw("NULL")
    return Un(if negated { IsNotNull } else { IsNull }, left, null_tok.span)
  }
  let op_opt : (BinOp, SourceSpan)? = match self.cur.kind {
    Eq => Some((Eq, self.bump().span))
    Neq => Some((Neq, self.bump().span))
    Lt => Some((Lt, self.bump().span))
    Le => Some((Le, self.bump().span))
    Gt => Some((Gt, self.bump().span))
    Ge => Some((Ge, self.bump().span))
    _ => None
  }
  match op_opt {
    Some((op, sp)) => Bin(op, left, self.parse_add(), sp)
    None => left
  }
}

///|
fn Parser::parse_not(self : Parser) -> SqlExpr raise SqlError {
  if self.is_kw("NOT") {
    let sp = self.bump().span
    Un(Not, self.parse_not(), sp)
  } else {
    self.parse_cmp()
  }
}

///|
fn Parser::parse_and(self : Parser) -> SqlExpr raise SqlError {
  let mut left = self.parse_not()
  while self.is_kw("AND") {
    let sp = self.bump().span
    left = Bin(And, left, self.parse_not(), sp)
  }
  left
}

///|
fn Parser::parse_expr(self : Parser) -> SqlExpr raise SqlError {
  let mut left = self.parse_and()
  while self.is_kw("OR") {
    let sp = self.bump().span
    left = Bin(Or, left, self.parse_and(), sp)
  }
  left
}

///|
fn Parser::parse_table_ref(self : Parser) -> TableRef raise SqlError {
  if self.cur.kind == LParen {
    let sp = self.bump().span
    let sub = self.parse_query()
    ignore(self.expect(RParen, "')'"))
    ignore(self.eat_kw("AS"))
    let (alias_name, _) = self.expect_ident_lower()
    return Subquery(sub, alias_name, sp)
  }
  let (name, sp) = self.expect_ident_lower()
  let alias_opt : String? = if self.eat_kw("AS") {
    let (a, _) = self.expect_ident_lower()
    Some(a)
  } else if self.cur.kind == Ident && !is_clause_keyword(self.cur.upper) {
    let (a, _) = self.expect_ident_lower()
    Some(a)
  } else {
    None
  }
  Table(name, alias_opt, sp)
}

///|
fn Parser::parse_select_core(self : Parser) -> SelectCore raise SqlError {
  let sp = self.expect_kw("SELECT").span
  let distinct = self.eat_kw("DISTINCT")
  let items : Array[SelectItem] = []
  while true {
    if self.cur.kind == Star {
      ignore(self.bump())
      items.push(Wildcard)
    } else {
      let mut is_tbl_wild = false
      if self.cur.kind == Ident {
        // Speculative lookahead for `alias.*`
        let saved_pos = self.lexer.pos
        let saved_line = self.lexer.line
        let saved_col = self.lexer.col
        let saved_win = self.lexer.last_window_seconds
        let saved_cur = self.cur
        let saved_vw = self.view_window_seconds
        let first_tok = self.bump()
        if self.cur.kind == Dot {
          ignore(self.bump())
          if self.cur.kind == Star {
            ignore(self.bump())
            items.push(TableWildcard(ascii_lower(first_tok.lexeme)))
            is_tbl_wild = true
          }
        }
        if !is_tbl_wild {
          self.lexer.pos = saved_pos
          self.lexer.line = saved_line
          self.lexer.col = saved_col
          self.lexer.last_window_seconds = saved_win
          self.cur = saved_cur
          self.view_window_seconds = saved_vw
        }
      }
      if !is_tbl_wild {
        let expr = self.parse_expr()
        let alias_opt : String? = if self.eat_kw("AS") {
          let (a, _) = self.expect_ident_lower()
          Some(a)
        } else if self.cur.kind == Ident && !is_clause_keyword(self.cur.upper) {
          let (a, _) = self.expect_ident_lower()
          Some(a)
        } else {
          None
        }
        items.push(ExprItem(expr, alias_opt))
      }
    }
    if self.cur.kind == Comma {
      ignore(self.bump())
    } else {
      break
    }
  }
  let from : TableRef? = if self.eat_kw("FROM") {
    Some(self.parse_table_ref())
  } else {
    None
  }
  let joins : Array[JoinClause] = []
  while true {
    let jsp = self.cur.span
    let kind_opt : JoinKind? = if self.eat_kw("INNER") {
      ignore(self.expect_kw("JOIN"))
      Some(Inner)
    } else if self.eat_kw("LEFT") {
      ignore(self.eat_kw("OUTER"))
      ignore(self.expect_kw("JOIN"))
      Some(Left)
    } else if self.eat_kw("FULL") {
      ignore(self.eat_kw("OUTER"))
      ignore(self.expect_kw("JOIN"))
      Some(Full)
    } else if self.eat_kw("CROSS") {
      ignore(self.expect_kw("JOIN"))
      Some(Cross)
    } else if self.eat_kw("JOIN") {
      Some(Inner)
    } else if self.is_kw("RIGHT") {
      raise UnsupportedFeature(
        jsp, "SQL-E402", "RIGHT JOIN", "rewrite by swapping table order and using LEFT JOIN",
      )
    } else {
      None
    }
    match kind_opt {
      None => break
      Some(kind) => {
        let tbl = self.parse_table_ref()
        let on_expr = if self.eat_kw("ON") {
          Some(self.parse_expr())
        } else {
          None
        }
        joins.push({ kind, table: tbl, on_expr, span: jsp, })
      }
    }
  }
  let where_clause = if self.eat_kw("WHERE") {
    Some(self.parse_expr())
  } else {
    None
  }
  let group_by : Array[SqlExpr] = []
  let mut having : SqlExpr? = None
  if self.eat_kw("GROUP") {
    ignore(self.expect_kw("BY"))
    while true {
      group_by.push(self.parse_expr())
      if self.cur.kind == Comma {
        ignore(self.bump())
      } else {
        break
      }
    }
    if self.eat_kw("HAVING") {
      having = Some(self.parse_expr())
    }
  } else if self.is_kw("HAVING") {
    having = Some(self.parse_expr())
  }
  { distinct, items, from, joins, where_clause, group_by, having, span: sp, }
}

///|
fn Parser::parse_set_expr(self : Parser) -> SetExpr raise SqlError {
  let mut left : SetExpr = Select(self.parse_select_core())
  while true {
    let sp = self.cur.span
    let op_opt : SetOp? = if self.eat_kw("UNION") {
      if self.eat_kw("ALL") {
        Some(UnionAll)
      } else {
        Some(Union)
      }
    } else if self.eat_kw("EXCEPT") {
      if self.is_kw("ALL") {
        raise UnsupportedFeature(
          self.cur.span,
          "SQL-E403",
          "EXCEPT ALL",
          "use set-based EXCEPT (bag difference is planned for v0.2)",
        )
      }
      Some(Except)
    } else if self.eat_kw("INTERSECT") {
      if self.is_kw("ALL") {
        raise UnsupportedFeature(
          self.cur.span,
          "SQL-E403",
          "INTERSECT ALL",
          "use set-based INTERSECT (bag intersection is planned for v0.2)",
        )
      }
      Some(Intersect)
    } else {
      None
    }
    match op_opt {
      None => break
      Some(op) => {
        let right : SetExpr = Select(self.parse_select_core())
        left = SetOpExpr(op, left, right, sp)
      }
    }
  }
  left
}

///|
fn Parser::parse_query(self : Parser) -> SqlQuery raise SqlError {
  let sp = self.cur.span
  let with_clause : WithClause? = if self.eat_kw("WITH") {
    let recursive = self.eat_kw("RECURSIVE")
    let ctes : Array[CteDef] = []
    while true {
      let (name, csp) = self.expect_ident_lower()
      let columns : Array[String]? = if self.cur.kind == LParen {
        ignore(self.bump())
        let cols : Array[String] = []
        while true {
          let (cn, _) = self.expect_ident_lower()
          cols.push(cn)
          if self.cur.kind == Comma {
            ignore(self.bump())
          } else {
            break
          }
        }
        ignore(self.expect(RParen, "')'"))
        Some(cols)
      } else {
        None
      }
      ignore(self.expect_kw("AS"))
      ignore(self.expect(LParen, "'('"))
      let cte_body = self.parse_set_expr()
      ignore(self.expect(RParen, "')'"))
      ctes.push({ name, columns, query: cte_body, span: csp, })
      if self.cur.kind == Comma {
        ignore(self.bump())
      } else {
        break
      }
    }
    Some({ recursive, ctes, })
  } else {
    None
  }
  let body = self.parse_set_expr()
  let order_by : Array[OrderByItem] = []
  if self.eat_kw("ORDER") {
    ignore(self.expect_kw("BY"))
    while true {
      let expr = self.parse_expr()
      let desc = if self.eat_kw("DESC") {
        true
      } else {
        ignore(self.eat_kw("ASC"))
        false
      }
      let nulls_first : Bool? = if self.eat_kw("NULLS") {
        if self.eat_kw("FIRST") {
          Some(true)
        } else {
          ignore(self.expect_kw("LAST"))
          Some(false)
        }
      } else {
        None
      }
      order_by.push({ expr, desc, nulls_first, })
      if self.cur.kind == Comma {
        ignore(self.bump())
      } else {
        break
      }
    }
  }
  let limit : Int32? = if self.eat_kw("LIMIT") {
    let tok = self.expect(IntLit, "integer LIMIT")
    let n = @string.parse_int(tok.lexeme) catch {
      _ => raise SyntaxError(tok.span, "invalid LIMIT value '\{tok.lexeme}'")
    }
    Some(n)
  } else {
    None
  }
  if !order_by.is_empty() && limit is None {
    raise UnsupportedFeature(
      sp, "SQL-E405", "ORDER BY without LIMIT", "add LIMIT k for incremental Top-K, or read OrdZSet output directly",
    )
  }
  { with_clause, body, order_by, limit, span: sp, }
}

///|
fn Parser::parse_stmt(self : Parser) -> SqlStmt raise SqlError {
  let _ = self.expect_kw("CREATE")
  if self.eat_kw("TABLE") {
    self.view_window_seconds = None
    let (name, _) = self.expect_ident_lower()
    ignore(self.expect(LParen, "'('"))
    let cols : Array[ColDef] = []
    while true {
      let (cname, _) = self.expect_ident_lower()
      let ctype = self.parse_type()
      cols.push({ name: cname, col_type: ctype, })
      if self.cur.kind == Comma {
        ignore(self.bump())
      } else {
        break
      }
    }
    ignore(self.expect(RParen, "')'"))
    CreateTable({ name, columns: cols, })
  } else {
    ignore(self.eat_kw("MATERIALIZED"))
    let view_tok = self.expect_kw("VIEW")
    // Capture any `-- @window(Ns)` placed right before CREATE VIEW
    let win = self.view_window_seconds
    self.view_window_seconds = None
    ignore(view_tok)
    let (name, _) = self.expect_ident_lower()
    ignore(self.expect_kw("AS"))
    let query = self.parse_query()
    CreateView({ name, query, window_seconds: win, })
  }
}

///|
/// Parse a SQL DDL script containing one or more CREATE TABLE / CREATE [MATERIALIZED] VIEW statements.
pub fn parse_script_lite(sql : String) -> Array[SqlStmt] raise SqlError {
  let p = Parser::new(sql)
  let stmts : Array[SqlStmt] = []
  while p.cur.kind != Eof {
    if p.cur.kind == Semicolon {
      ignore(p.bump())
      continue
    }
    stmts.push(p.parse_stmt())
    if p.cur.kind == Semicolon {
      ignore(p.bump())
    }
  }
  stmts
}
