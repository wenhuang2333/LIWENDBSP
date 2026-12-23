///|
priv struct AggNode[K, M] {
  mut key : K
  mut weight : @algebra.ZWeight
  mut node_agg : M
  mut height : Int32
  mut subtree_distinct : Int32
  mut subtree_weight : @algebra.ZWeight
  mut subtree_agg : M
  mut left : AggNode[K, M]?
  mut right : AggNode[K, M]?
}

///|
/// Augmented AVL tree supporting O(log N) Min/Max/Kth/Median, O(k + log N) TopK/BottomK,
/// O(1) arbitrary associative Semigroup total aggregation, and full signed Z-Set robustness
/// via an auxiliary negative-weight overflow map (empty on positive streams).
struct AggTree[K, M] {
  mut root : AggNode[K, M]?
  neg_overflow : @hashmap.HashMap[K, @algebra.ZWeight]
  leaf_fn : (K, @algebra.ZWeight) -> M
}

///|
fn[K, M] node_height(n : AggNode[K, M]?) -> Int32 {
  match n {
    None => 0
    Some(node) => node.height
  }
}

///|
fn[K, M] node_distinct(n : AggNode[K, M]?) -> Int32 {
  match n {
    None => 0
    Some(node) => node.subtree_distinct
  }
}

///|
fn[K, M] node_weight(n : AggNode[K, M]?) -> @algebra.ZWeight {
  match n {
    None => 0L
    Some(node) => node.subtree_weight
  }
}

///|
fn[K, M : @algebra.Semigroup] pull_up(node : AggNode[K, M]) -> Unit {
  let lh = node_height(node.left)
  let rh = node_height(node.right)
  node.height = 1 + (if lh > rh { lh } else { rh })
  node.subtree_distinct = 1 +
    node_distinct(node.left) +
    node_distinct(node.right)
  node.subtree_weight = node.weight +
    node_weight(node.left) +
    node_weight(node.right)
  let mut agg = node.node_agg
  if node.left is Some(l) {
    agg = @algebra.Semigroup::combine(l.subtree_agg, agg)
  }
  if node.right is Some(r) {
    agg = @algebra.Semigroup::combine(agg, r.subtree_agg)
  }
  node.subtree_agg = agg
}

///|
fn[K, M] balance_factor(node : AggNode[K, M]) -> Int32 {
  node_height(node.left) - node_height(node.right)
}

///|
fn[K, M : @algebra.Semigroup] rotate_right(y : AggNode[K, M]) -> AggNode[K, M] {
  guard y.left is Some(x) else { return y }
  let t2 = x.right
  x.right = Some(y)
  y.left = t2
  pull_up(y)
  pull_up(x)
  x
}

///|
fn[K, M : @algebra.Semigroup] rotate_left(x : AggNode[K, M]) -> AggNode[K, M] {
  guard x.right is Some(y) else { return x }
  let t2 = y.left
  y.left = Some(x)
  x.right = t2
  pull_up(x)
  pull_up(y)
  y
}

///|
fn[K, M : @algebra.Semigroup] rebalance(node : AggNode[K, M]) -> AggNode[K, M] {
  pull_up(node)
  let bf = balance_factor(node)
  if bf > 1 {
    if node.left is Some(l) && balance_factor(l) < 0 {
      node.left = Some(rotate_left(l))
    }
    return rotate_right(node)
  }
  if bf < -1 {
    if node.right is Some(r) && balance_factor(r) > 0 {
      node.right = Some(rotate_right(r))
    }
    return rotate_left(node)
  }
  node
}

///|
fn[K, M : @algebra.Semigroup] pop_min(
  node : AggNode[K, M],
) -> (AggNode[K, M]?, AggNode[K, M]) {
  match node.left {
    None => (node.right, node)
    Some(l) => {
      let (new_left, min_node) = pop_min(l)
      node.left = new_left
      (Some(rebalance(node)), min_node)
    }
  }
}

///|
fn[K, M : @algebra.Semigroup] delete_node(
  node : AggNode[K, M],
) -> AggNode[K, M]? {
  match (node.left, node.right) {
    (None, r) => r
    (l, None) => l
    (_, Some(r)) => {
      let (new_right, succ) = pop_min(r)
      node.key = succ.key
      node.weight = succ.weight
      node.node_agg = succ.node_agg
      node.right = new_right
      Some(rebalance(node))
    }
  }
}

///|
fn[K : Compare, M : @algebra.Semigroup] avl_add_delta(
  node_opt : AggNode[K, M]?,
  key : K,
  dw : @algebra.ZWeight,
  leaf_fn : (K, @algebra.ZWeight) -> M,
) -> (AggNode[K, M]?, @algebra.ZWeight?) {
  match node_opt {
    None =>
      if dw > 0L {
        let agg = leaf_fn(key, dw)
        let n : AggNode[K, M] = {
          key,
          weight: dw,
          node_agg: agg,
          height: 1,
          subtree_distinct: 1,
          subtree_weight: dw,
          subtree_agg: agg,
          left: None,
          right: None,
        }
        (Some(n), None)
      } else {
        (None, Some(dw))
      }
    Some(node) => {
      let c = key.compare(node.key)
      if c < 0 {
        let (new_left, neg) = avl_add_delta(node.left, key, dw, leaf_fn)
        node.left = new_left
        (Some(rebalance(node)), neg)
      } else if c > 0 {
        let (new_right, neg) = avl_add_delta(node.right, key, dw, leaf_fn)
        node.right = new_right
        (Some(rebalance(node)), neg)
      } else {
        let next = node.weight + dw
        if next > 0L {
          node.weight = next
          node.node_agg = leaf_fn(node.key, next)
          pull_up(node)
          (Some(node), None)
        } else if next == 0L {
          (delete_node(node), None)
        } else {
          (delete_node(node), Some(next))
        }
      }
    }
  }
}

///|
fn[K : Compare, M] avl_weight(
  node_opt : AggNode[K, M]?,
  key : K,
) -> @algebra.ZWeight {
  let mut curr = node_opt
  while curr is Some(node) {
    let c = key.compare(node.key)
    if c < 0 {
      curr = node.left
    } else if c > 0 {
      curr = node.right
    } else {
      return node.weight
    }
  }
  0L
}

///|
/// Create an empty AggTree parameterized by the leaf semigroup projection `leaf_fn`.
pub fn[K, M] AggTree::new(
  leaf_fn : (K, @algebra.ZWeight) -> M,
) -> AggTree[K, M] {
  { root: None, neg_overflow: Default::default(), leaf_fn, }
}

///|
/// Create an empty AggTree with unit semigroup payload (zero extra aggregation cost).
pub fn[K] AggTree::new_unit() -> AggTree[K, UnitSemigroup] {
  AggTree::new(fn(_, _) { UnitSemigroup(()) })
}

///|
/// Incrementally adjust the signed weight of `key` by `dw` in O(log N) time.
pub fn[K : Compare + Eq + Hash, M : @algebra.Semigroup] AggTree::add_weight(
  self : AggTree[K, M],
  key : K,
  dw : @algebra.ZWeight,
) -> Unit {
  if dw == 0L {
    return
  }
  match self.neg_overflow.get(key) {
    Some(old_neg) => {
      let next = old_neg + dw
      if next < 0L {
        self.neg_overflow.set(key, next)
      } else if next == 0L {
        self.neg_overflow.remove(key)
      } else {
        self.neg_overflow.remove(key)
        let (new_root, _) = avl_add_delta(self.root, key, next, self.leaf_fn)
        self.root = new_root
      }
    }
    None => {
      let (new_root, neg) = avl_add_delta(self.root, key, dw, self.leaf_fn)
      self.root = new_root
      if neg is Some(nw) {
        self.neg_overflow.set(key, nw)
      }
    }
  }
}

///|
/// Query the signed weight of `key` (returns negative if in overflow table, 0L if absent).
pub fn[K : Compare + Eq + Hash, M] AggTree::weight(
  self : AggTree[K, M],
  key : K,
) -> @algebra.ZWeight {
  match self.neg_overflow.get(key) {
    Some(neg) => neg
    None => avl_weight(self.root, key)
  }
}

///|
/// Return the smallest positive `(key, weight)` entry in O(log N) time.
pub fn[K, M] AggTree::min_entry(self : AggTree[K, M]) -> (K, @algebra.ZWeight)? {
  let mut curr = self.root
  let mut best : (K, @algebra.ZWeight)? = None
  while curr is Some(node) {
    best = Some((node.key, node.weight))
    curr = node.left
  }
  best
}

///|
/// Return the largest positive `(key, weight)` entry in O(log N) time.
pub fn[K, M] AggTree::max_entry(self : AggTree[K, M]) -> (K, @algebra.ZWeight)? {
  let mut curr = self.root
  let mut best : (K, @algebra.ZWeight)? = None
  while curr is Some(node) {
    best = Some((node.key, node.weight))
    curr = node.right
  }
  best
}

///|
/// Return the combined semigroup aggregate over all positive entries in O(1) time.
pub fn[K, M] AggTree::total_agg(self : AggTree[K, M]) -> M? {
  match self.root {
    None => None
    Some(r) => Some(r.subtree_agg)
  }
}

///|
/// Total multiplicity sum of all positive entries in the AVL tree.
pub fn[K, M] AggTree::total_positive_weight(
  self : AggTree[K, M],
) -> @algebra.ZWeight {
  node_weight(self.root)
}

///|
/// Number of distinct keys with strictly positive weight.
pub fn[K, M] AggTree::distinct_count(self : AggTree[K, M]) -> Int32 {
  node_distinct(self.root)
}

///|
/// Number of distinct keys currently residing in the negative overflow table.
pub fn[K, M] AggTree::neg_count(self : AggTree[K, M]) -> Int32 {
  self.neg_overflow.length()
}

///|
/// Return true if neither positive AVL entries nor negative overflow entries exist.
pub fn[K, M] AggTree::is_completely_empty(self : AggTree[K, M]) -> Bool {
  self.root is None && self.neg_overflow.is_empty()
}

///|
/// Remove all positive and negative entries.
pub fn[K, M] AggTree::clear(self : AggTree[K, M]) -> Unit {
  self.root = None
  self.neg_overflow.clear()
}

///|
/// Weighted order statistic lookup in O(log N): returns the key at 0-based `rank`.
pub fn[K, M] AggTree::kth_by_weight(
  self : AggTree[K, M],
  rank : @algebra.ZWeight,
) -> K? {
  if rank < 0L || rank >= self.total_positive_weight() {
    return None
  }
  let mut curr = self.root
  let mut rem = rank
  while curr is Some(node) {
    let lw = node_weight(node.left)
    if rem < lw {
      curr = node.left
    } else if rem < lw + node.weight {
      return Some(node.key)
    } else {
      rem -= lw + node.weight
      curr = node.right
    }
  }
  None
}

///|
fn[K, M] collect_desc(
  node_opt : AggNode[K, M]?,
  limit : Int32,
  out : Array[(K, @algebra.ZWeight)],
) -> Unit {
  if out.length() >= limit {
    return
  }
  if node_opt is Some(node) {
    collect_desc(node.right, limit, out)
    if out.length() < limit {
      out.push((node.key, node.weight))
    }
    if out.length() < limit {
      collect_desc(node.left, limit, out)
    }
  }
}

///|
fn[K, M] collect_asc(
  node_opt : AggNode[K, M]?,
  limit : Int32,
  out : Array[(K, @algebra.ZWeight)],
) -> Unit {
  if out.length() >= limit {
    return
  }
  if node_opt is Some(node) {
    collect_asc(node.left, limit, out)
    if out.length() < limit {
      out.push((node.key, node.weight))
    }
    if out.length() < limit {
      collect_asc(node.right, limit, out)
    }
  }
}

///|
/// Return up to `k` largest positive `(key, weight)` entries in descending key order.
pub fn[K, M] AggTree::top_k(
  self : AggTree[K, M],
  k : Int32,
) -> Array[(K, @algebra.ZWeight)] {
  if k <= 0 {
    return []
  }
  let out : Array[(K, @algebra.ZWeight)] = []
  collect_desc(self.root, k, out)
  out
}

///|
/// Return up to `k` smallest positive `(key, weight)` entries in ascending key order.
pub fn[K, M] AggTree::bottom_k(
  self : AggTree[K, M],
  k : Int32,
) -> Array[(K, @algebra.ZWeight)] {
  if k <= 0 {
    return []
  }
  let out : Array[(K, @algebra.ZWeight)] = []
  collect_asc(self.root, k, out)
  out
}

///|
/// Return up to `limit` positive `(key, weight)` entries where each key multiplicity counts toward `limit`.
pub fn[K, M] AggTree::top_k_weighted(
  self : AggTree[K, M],
  limit : Int32,
) -> Array[(K, @algebra.ZWeight)] {
  if limit <= 0 {
    return []
  }
  let out : Array[(K, @algebra.ZWeight)] = []
  let rem = limit.to_int64()
  fn go(node_opt : AggNode[K, M]?, left_budget : Int64) -> Int64 {
    if left_budget <= 0L {
      return 0L
    }
    match node_opt {
      None => left_budget
      Some(node) => {
        let after_r = go(node.right, left_budget)
        if after_r <= 0L {
          return 0L
        }
        let take = if node.weight < after_r { node.weight } else { after_r }
        out.push((node.key, take))
        go(node.left, after_r - take)
      }
    }
  }
  ignore(go(self.root, rem))
  out
}

///|
/// Return up to `limit` smallest positive entries where multiplicity counts toward `limit`.
pub fn[K, M] AggTree::bottom_k_weighted(
  self : AggTree[K, M],
  limit : Int32,
) -> Array[(K, @algebra.ZWeight)] {
  if limit <= 0 {
    return []
  }
  let out : Array[(K, @algebra.ZWeight)] = []
  let rem = limit.to_int64()
  fn go(node_opt : AggNode[K, M]?, left_budget : Int64) -> Int64 {
    if left_budget <= 0L {
      return 0L
    }
    match node_opt {
      None => left_budget
      Some(node) => {
        let after_l = go(node.left, left_budget)
        if after_l <= 0L {
          return 0L
        }
        let take = if node.weight < after_l { node.weight } else { after_l }
        out.push((node.key, take))
        go(node.right, after_l - take)
      }
    }
  }
  ignore(go(self.root, rem))
  out
}

///|
/// Export all positive `(key, weight)` entries in ascending key order.
pub fn[K, M] AggTree::to_sorted_array(
  self : AggTree[K, M],
) -> Array[(K, @algebra.ZWeight)] {
  let out : Array[(K, @algebra.ZWeight)] = []
  collect_asc(self.root, 2147483647, out)
  out
}

///|
fn[K : Compare, M : @algebra.Semigroup + Eq] check_node(
  node_opt : AggNode[K, M]?,
  low : K?,
  high : K?,
  leaf_fn : (K, @algebra.ZWeight) -> M,
) -> (Bool, Int32, Int32, @algebra.ZWeight, M?) {
  match node_opt {
    None => (true, 0, 0, 0L, None)
    Some(n) => {
      if n.weight <= 0L {
        return (false, 0, 0, 0L, None)
      }
      if low is Some(lo) && n.key <= lo {
        return (false, 0, 0, 0L, None)
      }
      if high is Some(hi) && n.key >= hi {
        return (false, 0, 0, 0L, None)
      }
      let (lok, lh, ld, lw, la) = check_node(n.left, low, Some(n.key), leaf_fn)
      let (rok, rh, rd, rw, ra) = check_node(
        n.right,
        Some(n.key),
        high,
        leaf_fn,
      )
      if !lok || !rok {
        return (false, 0, 0, 0L, None)
      }
      let bf = lh - rh
      let exp_h = 1 + (if lh > rh { lh } else { rh })
      let exp_d = 1 + ld + rd
      let exp_w = n.weight + lw + rw
      let leaf = leaf_fn(n.key, n.weight)
      let mut exp_agg = leaf
      if la is Some(lagg) {
        exp_agg = @algebra.Semigroup::combine(lagg, exp_agg)
      }
      if ra is Some(ragg) {
        exp_agg = @algebra.Semigroup::combine(exp_agg, ragg)
      }
      let ok = bf >= -1 &&
        bf <= 1 &&
        n.height == exp_h &&
        n.subtree_distinct == exp_d &&
        n.subtree_weight == exp_w &&
        n.node_agg == leaf &&
        n.subtree_agg == exp_agg
      (ok, exp_h, exp_d, exp_w, Some(exp_agg))
    }
  }
}

///|
/// Verify BST ordering, AVL height balance, augmented subtree sums/aggregates, and sign invariants.
pub fn[K : Compare, M : @algebra.Semigroup + Eq] AggTree::check_invariants(
  self : AggTree[K, M],
) -> Bool {
  let (avl_ok, _, _, _, _) = check_node(self.root, None, None, self.leaf_fn)
  if !avl_ok {
    return false
  }
  let mut neg_ok = true
  self.neg_overflow.each(fn(k, w) {
    if w >= 0L || avl_weight(self.root, k) > 0L {
      neg_ok = false
    }
  })
  neg_ok
}
