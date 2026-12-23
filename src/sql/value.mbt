///|
/// Totally ordered, hashable IEEE-754 Float64 wrapper for safe use inside ZSet and AggTree keys.
/// Canonicalizes `-0.0` to `+0.0` and all NaN bit patterns to a single quiet NaN.
#derive(@debug.Debug)
pub struct TotalFloat64 {
  bits : Int64
}

///|
/// Wrap a Double into a canonical TotalFloat64.
pub fn TotalFloat64::from_double(x : Double) -> TotalFloat64 {
  if x.is_nan() {
    { bits: 0x7FF8_0000_0000_0000L, }
  } else if x == 0.0 {
    { bits: 0L, }
  } else {
    { bits: x.reinterpret_as_int64(), }
  }
}

///|
/// Unwrap the underlying Double value.
pub fn TotalFloat64::to_double(self : TotalFloat64) -> Double {
  self.bits.reinterpret_as_double()
}

///|
/// Raw canonical bit representation.
pub fn TotalFloat64::bits(self : TotalFloat64) -> Int64 {
  self.bits
}

///|
pub impl Eq for TotalFloat64 with fn equal(self, other) {
  self.bits == other.bits
}

///|
pub impl Hash for TotalFloat64 with fn hash_combine(self, hasher) {
  hasher.combine_int64(self.bits)
}

///|
pub impl Compare for TotalFloat64 with fn compare(self, other) {
  if self.bits == other.bits {
    return 0
  }
  let a = self.to_double()
  let b = other.to_double()
  if a.is_nan() {
    return 1
  }
  if b.is_nan() {
    return -1
  }
  if a < b {
    -1
  } else if a > b {
    1
  } else {
    0
  }
}

///|
/// SQL column data type declared in CREATE TABLE schemas.
#derive(Eq, @debug.Debug)
pub(all) enum SqlType {
  TInt
  TFloat
  TStr
  TBool
  TTimestamp
}

///|
/// Dynamic, totally ordered, hashable SQL scalar value safe as ZSet/AggTree key.
#derive(@debug.Debug)
pub(all) enum SqlValue {
  Null
  Bool(Bool)
  Int(Int64)
  Float(TotalFloat64)
  Str(String)
  Timestamp(Int64)
}

///|
fn sql_value_tag(v : SqlValue) -> Int32 {
  match v {
    Bool(_) => 0
    Int(_) => 1
    Float(_) => 2
    Str(_) => 3
    Timestamp(_) => 4
    Null => 5 // NULLS LAST by default
  }
}

///|
pub impl Eq for SqlValue with fn equal(self, other) {
  match (self, other) {
    (Null, Null) => true
    (Bool(a), Bool(b)) => a == b
    (Int(a), Int(b)) => a == b
    (Float(a), Float(b)) => a == b
    (Str(a), Str(b)) => a == b
    (Timestamp(a), Timestamp(b)) => a == b
    (Int(a), Timestamp(b)) => a == b
    (Timestamp(a), Int(b)) => a == b
    _ => false
  }
}

///|
pub impl Hash for SqlValue with fn hash_combine(self, hasher) {
  match self {
    Null => hasher.combine_int(5)
    Bool(b) => {
      hasher.combine_int(0)
      hasher.combine_bool(b)
    }
    Int(i) => {
      hasher.combine_int(1)
      hasher.combine_int64(i)
    }
    Float(f) => {
      hasher.combine_int(2)
      hasher.combine_int64(f.bits)
    }
    Str(s) => {
      hasher.combine_int(3)
      hasher.combine_string(s)
    }
    Timestamp(t) => {
      // Matches Eq: Int(x) == Timestamp(x)
      hasher.combine_int(1)
      hasher.combine_int64(t)
    }
  }
}

///|
pub impl Compare for SqlValue with fn compare(self, other) {
  match (self, other) {
    (Null, Null) => 0
    (Null, _) => 1
    (_, Null) => -1
    (Bool(a), Bool(b)) => a.compare(b)
    (Int(a), Int(b)) => a.compare(b)
    (Timestamp(a), Timestamp(b)) => a.compare(b)
    (Int(a), Timestamp(b)) => a.compare(b)
    (Timestamp(a), Int(b)) => a.compare(b)
    (Float(a), Float(b)) => Compare::compare(a, b)
    (Int(a), Float(b)) => a.to_double().compare(b.to_double())
    (Float(a), Int(b)) => a.to_double().compare(b.to_double())
    (Str(a), Str(b)) => a.compare(b)
    _ => sql_value_tag(self).compare(sql_value_tag(other))
  }
}

///|
pub impl Show for SqlValue with fn output(self, logger) {
  match self {
    Null => logger.write_string("NULL")
    Bool(b) => logger.write_string(if b { "TRUE" } else { "FALSE" })
    Int(i) => logger.write_string("\{i}")
    Float(f) => logger.write_string("\{f.to_double()}")
    Str(s) => logger.write_string(s)
    Timestamp(t) => logger.write_string("\{t}")
  }
}

///|
/// Return true if this SqlValue is SQL NULL.
pub fn SqlValue::is_null(self : SqlValue) -> Bool {
  self is Null
}

///|
/// Convert a SqlValue to its JSON string fragment for Playground / CLI JSONL output.
pub fn SqlValue::to_json_string(self : SqlValue) -> String {
  match self {
    Null => "null"
    Bool(b) => if b { "true" } else { "false" }
    Int(i) => "\{i}"
    Float(f) => {
      let d = f.to_double()
      if d.is_nan() || d.is_inf() {
        "null"
      } else {
        "\{d}"
      }
    }
    Str(s) => {
      let sb = StringBuilder()
      sb.write_char('"')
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
      sb.write_char('"')
      sb.to_string()
    }
    Timestamp(t) => "\{t}"
  }
}

///|
/// Compact fixed-width SQL row storing values by ordinal position (O(1) column access).
#derive(@debug.Debug)
pub(all) struct Row {
  cols : FixedArray[SqlValue]
}

///|
/// Build a Row from an array of SqlValues.
pub fn Row::from_array(values : Array[SqlValue]) -> Row {
  { cols: FixedArray::from_array(values), }
}

///|
/// Build a Row containing `n` NULL values.
pub fn Row::nulls(n : Int32) -> Row {
  { cols: FixedArray::make(n, Null), }
}

///|
/// Number of columns in this Row.
pub fn Row::length(self : Row) -> Int32 {
  self.cols.length()
}

///|
/// Read column value at ordinal index `idx` (returns Null if out of range).
pub fn Row::get(self : Row, idx : Int32) -> SqlValue {
  if idx < 0 || idx >= self.cols.length() {
    Null
  } else {
    self.cols[idx]
  }
}

///|
/// Concatenate two Rows into a wider joined Row.
pub fn Row::concat(self : Row, other : Row) -> Row {
  let n1 = self.cols.length()
  let n2 = other.cols.length()
  let arr : FixedArray[SqlValue] = FixedArray::make(n1 + n2, Null)
  for i = 0; i < n1; i = i + 1 {
    arr[i] = self.cols[i]
  }
  for j = 0; j < n2; j = j + 1 {
    arr[n1 + j] = other.cols[j]
  }
  { cols: arr, }
}

///|
/// Convert this Row to a JSON array string.
pub fn Row::to_json_string(self : Row) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i = 0; i < self.cols.length(); i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(self.cols[i].to_json_string())
  }
  sb.write_char(']')
  sb.to_string()
}

///|
pub impl Eq for Row with fn equal(self, other) {
  let n = self.cols.length()
  if n != other.cols.length() {
    return false
  }
  for i = 0; i < n; i = i + 1 {
    if self.cols[i] != other.cols[i] {
      return false
    }
  }
  true
}

///|
pub impl Hash for Row with fn hash_combine(self, hasher) {
  hasher.combine_int(self.cols.length())
  for i = 0; i < self.cols.length(); i = i + 1 {
    Hash::hash_combine(self.cols[i], hasher)
  }
}

///|
pub impl Compare for Row with fn compare(self, other) {
  let n1 = self.cols.length()
  let n2 = other.cols.length()
  let n = if n1 < n2 { n1 } else { n2 }
  for i = 0; i < n; i = i + 1 {
    let c = Compare::compare(self.cols[i], other.cols[i])
    if c != 0 {
      return c
    }
  }
  n1.compare(n2)
}

///|
/// SQL three-valued logic used by WHERE, HAVING, and ON predicates.
/// Only `TriBool::True` passes filter predicates.
#derive(Eq, @debug.Debug)
pub(all) enum TriBool {
  True
  False
  Unknown
}

///|
/// Convert a SqlValue into TriBool (`Null` => `Unknown`).
pub fn TriBool::from_value(v : SqlValue) -> TriBool {
  match v {
    Bool(true) => True
    Bool(false) => False
    Null => Unknown
    Int(0L) => False
    Int(_) => True
    _ => Unknown
  }
}

///|
/// Convert a TriBool back to a SqlValue.
pub fn TriBool::to_value(self : TriBool) -> SqlValue {
  match self {
    True => Bool(true)
    False => Bool(false)
    Unknown => Null
  }
}

///|
/// Kleene three-valued AND.
pub fn TriBool::tri_and(self : TriBool, other : TriBool) -> TriBool {
  match (self, other) {
    (False, _) | (_, False) => False
    (True, True) => True
    _ => Unknown
  }
}

///|
/// Kleene three-valued OR.
pub fn TriBool::tri_or(self : TriBool, other : TriBool) -> TriBool {
  match (self, other) {
    (True, _) | (_, True) => True
    (False, False) => False
    _ => Unknown
  }
}

///|
/// Kleene three-valued NOT.
pub fn TriBool::tri_not(self : TriBool) -> TriBool {
  match self {
    True => False
    False => True
    Unknown => Unknown
  }
}

///|
/// Return true iff this TriBool is strictly `True`.
pub fn TriBool::is_true(self : TriBool) -> Bool {
  self is True
}
