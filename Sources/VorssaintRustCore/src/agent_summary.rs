// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! High-speed bucket bisection and 5-hour Claude block rollup mirroring
//! `AgentUsageSummary.swift`.

use std::slice;

/// Returns index of the last timestamp `<= target` in sorted `starts`, or `-1`.
#[no_mangle]
pub unsafe extern "C" fn vrs_agent_bucket_index(
    starts_ptr: *const f64,
    starts_len: usize,
    target: f64,
) -> i64 {
    if starts_ptr.is_null() || starts_len == 0 {
        return -1;
    }
    let starts = slice::from_raw_parts(starts_ptr, starts_len);
    if target < starts[0] {
        return -1;
    }
    let mut low = 0usize;
    let mut high = starts_len - 1;
    while low < high {
        let mid = (low + high + 1) / 2;
        if starts[mid] <= target {
            low = mid;
        } else {
            high = mid - 1;
        }
    }
    low as i64
}

/// Computes the active 5-hour Claude usage block from packed record arrays.
/// Writes `out_ints = [input, cache_write, cache_read, output, reasoning, requests, unpriced]`
/// and `out_doubles = [start_ts, end_ts, cost, savings]`.
/// Returns `1` when an active block ends after `now_ts`, `0` otherwise.
#[no_mangle]
pub unsafe extern "C" fn vrs_agent_claude_block(
    dates_ptr: *const f64,
    inputs_ptr: *const i64,
    cache_writes_ptr: *const i64,
    cache_reads_ptr: *const i64,
    outputs_ptr: *const i64,
    reasonings_ptr: *const i64,
    reqs_ptr: *const i64,
    costs_ptr: *const f64,
    has_cost_ptr: *const u8,
    savings_ptr: *const f64,
    count: usize,
    now_ts: f64,
    block_len_secs: f64,
    out_ints_ptr: *mut i64,
    out_doubles_ptr: *mut f64,
) -> u8 {
    if count == 0
        || dates_ptr.is_null()
        || inputs_ptr.is_null()
        || cache_writes_ptr.is_null()
        || cache_reads_ptr.is_null()
        || outputs_ptr.is_null()
        || reasonings_ptr.is_null()
        || reqs_ptr.is_null()
        || costs_ptr.is_null()
        || has_cost_ptr.is_null()
        || savings_ptr.is_null()
        || out_ints_ptr.is_null()
        || out_doubles_ptr.is_null()
    {
        return 0;
    }
    let dates = slice::from_raw_parts(dates_ptr, count);
    let inputs = slice::from_raw_parts(inputs_ptr, count);
    let cw = slice::from_raw_parts(cache_writes_ptr, count);
    let cr = slice::from_raw_parts(cache_reads_ptr, count);
    let outputs = slice::from_raw_parts(outputs_ptr, count);
    let reas = slice::from_raw_parts(reasonings_ptr, count);
    let reqs = slice::from_raw_parts(reqs_ptr, count);
    let costs = slice::from_raw_parts(costs_ptr, count);
    let has_cost = slice::from_raw_parts(has_cost_ptr, count);
    let savings = slice::from_raw_parts(savings_ptr, count);

    let mut order: Vec<usize> = (0..count).collect();
    order.sort_by(|&a, &b| dates[a].total_cmp(&dates[b]));

    let mut has_block = false;
    let mut b_start = 0.0_f64;
    let mut b_end = 0.0_f64;
    let mut b_ints = [0i64; 7];
    let mut b_cost = 0.0_f64;
    let mut b_sav = 0.0_f64;

    for idx in order {
        let d = dates[idx];
        if !has_block || !(d < b_end) {
            has_block = true;
            b_start = d;
            b_end = d + block_len_secs;
            b_ints = [0; 7];
            b_cost = 0.0;
            b_sav = 0.0;
        }
        b_ints[0] = b_ints[0].wrapping_add(inputs[idx]);
        b_ints[1] = b_ints[1].wrapping_add(cw[idx]);
        b_ints[2] = b_ints[2].wrapping_add(cr[idx]);
        b_ints[3] = b_ints[3].wrapping_add(outputs[idx]);
        b_ints[4] = b_ints[4].wrapping_add(reas[idx]);
        b_ints[5] = b_ints[5].wrapping_add(reqs[idx].max(0));
        b_sav += savings[idx];
        if has_cost[idx] != 0 {
            b_cost += costs[idx];
        } else {
            b_ints[6] += 1;
        }
    }
    if !has_block || !(b_end > now_ts) {
        return 0;
    }
    let out_i = slice::from_raw_parts_mut(out_ints_ptr, 7);
    let out_d = slice::from_raw_parts_mut(out_doubles_ptr, 4);
    out_i.copy_from_slice(&b_ints);
    out_d[0] = b_start;
    out_d[1] = b_end;
    out_d[2] = b_cost;
    out_d[3] = b_sav;
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bisection_and_claude_block() {
        let starts = [100.0, 200.0, 300.0, 400.0];
        unsafe {
            assert_eq!(vrs_agent_bucket_index(starts.as_ptr(), 4, 50.0), -1);
            assert_eq!(vrs_agent_bucket_index(starts.as_ptr(), 4, 250.0), 1);
            assert_eq!(vrs_agent_bucket_index(starts.as_ptr(), 4, 400.0), 3);

            let dates = [20_000.0, 100.0, 20_500.0];
            let inp = [10, 99, 20];
            let z = [0i64; 3];
            let rq = [1i64; 3];
            let cs = [0.5, 1.0, 0.25];
            let hc = [1u8, 1, 0];
            let sv = [0.1, 0.2, 0.3];
            let mut oi = [0i64; 7];
            let mut od = [0.0f64; 4];
            let ok = vrs_agent_claude_block(
                dates.as_ptr(), inp.as_ptr(), z.as_ptr(), z.as_ptr(), z.as_ptr(), z.as_ptr(),
                rq.as_ptr(), cs.as_ptr(), hc.as_ptr(), sv.as_ptr(), 3, 21_000.0, 18_000.0,
                oi.as_mut_ptr(), od.as_mut_ptr(),
            );
            assert_eq!(ok, 1);
            assert_eq!(oi[0], 30);
            assert_eq!(oi[5], 2);
            assert_eq!(oi[6], 1);
            assert!((od[2] - 0.5).abs() < 1e-12);
        }
    }
}
