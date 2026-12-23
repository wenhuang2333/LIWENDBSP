///|
/// Rolling-window WatermarkGC operator for unbounded timestamped event streams.
/// Automatically tracks `max_ts` seen so far, computes `watermark = max_ts - window_size`,
/// drops events arriving strictly behind the watermark, and emits negative retractions `-w`
/// for all previously admitted events whose timestamp falls below the advancing watermark.
pub fn[P : Eq + Hash] rolling_window_gc(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[(Int64, P)]],
  window_size : Int64,
) -> @circuit.Stream[@algebra.ZSet[(Int64, P)]] {
  let window : @algebra.OrdIndexedZSet[Int64, P] = @algebra.OrdIndexedZSet::empty()
  let mut has_ts = false
  let mut max_ts = 0L
  let mut watermark = 0L
  let out_slot : @ref.Ref[@algebra.ZSet[(Int64, P)]] = Ref(
    @algebra.ZSet::empty(),
  )
  let node_id = circuit.register_node(
    "RollingWindowGC(\{window_size})",
    [input.node_id],
    fn() {
      let delta = input.slot.val
      if delta.is_empty() {
        out_slot.val = @algebra.ZSet::empty()
        return
      }
      let mut wm_changed = false
      // Pass 1: advance max_ts from positive arrivals
      delta.each(fn(item, w) {
        if w > 0L && (!has_ts || item.0 > max_ts) {
          has_ts = true
          max_ts = item.0
          let candidate = max_ts - window_size
          if !wm_changed && watermark != candidate {
            wm_changed = true
          }
          watermark = candidate
        }
      })
      let out : @algebra.ZSet[(Int64, P)] = @algebra.ZSet::empty()
      // Pass 2: admit non-expired events (and retractions for events still in window)
      delta.each(fn(item, w) {
        let (ts, payload) = item
        if !has_ts || ts >= watermark {
          window.add_kv(ts, payload, w)
          out.add_weight(item, w)
        }
      })
      // Pass 3: evict expired buckets strictly below watermark
      if has_ts {
        for exp in window.pop_before(watermark) {
          let (exp_ts, bucket) = exp
          bucket.each(fn(payload, w) { out.add_weight((exp_ts, payload), -w) })
        }
      }
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { window.total_entries() }),
    metrics_hook=Some(fn() { (input.slot.val.length(), out_slot.val.length()) }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}

///|
/// WatermarkGC operator driven by an explicit monotonic external watermark stream.
pub fn[P : Eq + Hash] watermark_gc_explicit(
  circuit : @circuit.RootCircuit,
  input : @circuit.Stream[@algebra.ZSet[(Int64, P)]],
  watermark_stream : @circuit.Stream[Int64],
) -> @circuit.Stream[@algebra.ZSet[(Int64, P)]] {
  let window : @algebra.OrdIndexedZSet[Int64, P] = @algebra.OrdIndexedZSet::empty()
  let mut current_wm : Int64? = None
  let out_slot : @ref.Ref[@algebra.ZSet[(Int64, P)]] = Ref(
    @algebra.ZSet::empty(),
  )
  let node_id = circuit.register_node(
    "WatermarkGC",
    [input.node_id, watermark_stream.node_id],
    fn() {
      let delta = input.slot.val
      let wm_val = watermark_stream.slot.val
      let eff_wm = match current_wm {
        None => wm_val
        Some(prev) => if wm_val > prev { wm_val } else { prev }
      }
      current_wm = Some(eff_wm)
      let out : @algebra.ZSet[(Int64, P)] = @algebra.ZSet::empty()
      delta.each(fn(item, w) {
        if item.0 >= eff_wm {
          window.add_kv(item.0, item.1, w)
          out.add_weight(item, w)
        }
      })
      for exp in window.pop_before(eff_wm) {
        let (exp_ts, bucket) = exp
        bucket.each(fn(payload, w) { out.add_weight((exp_ts, payload), -w) })
      }
      out_slot.val = out
    },
    live_keys_hook=Some(fn() { window.total_entries() }),
  )
  { slot: out_slot, node_id, scope_id: 0, }
}
