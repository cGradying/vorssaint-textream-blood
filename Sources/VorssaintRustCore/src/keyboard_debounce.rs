// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Real-time per-key bounce gate mirroring `KeyboardDebounceSupport.swift`.
//! Value-oriented C ABI so Swift keeps `KeyboardDebounceState` as a pure struct.

use std::slice;

const STALE_GAP_NS: u64 = 5_000_000_000;

/// Evaluates one keyboard event and updates in-out state buffers.
/// `state_flags`: `[is_down, has_press, has_release, has_last_ts, has_last_key]`
/// `state_u64s`:  `[press_ns, release_ns, last_ts_ns]`
/// `last_accepted_key`: 1-element `i64` slice
/// Returns `1` when the event should be suppressed, `0` otherwise.
#[no_mangle]
pub unsafe extern "C" fn vrs_kb_eval_event(
    key_code: i64,
    is_auto_repeat: u8,
    is_key_down: u8,
    timestamp_ns: u64,
    window_ms: i64,
    enabled: u8,
    state_flags_ptr: *mut u8,
    state_u64s_ptr: *mut u64,
    last_key_ptr: *mut i64,
) -> u8 {
    if state_flags_ptr.is_null() || state_u64s_ptr.is_null() || last_key_ptr.is_null() {
        return 0;
    }
    let flags = slice::from_raw_parts_mut(state_flags_ptr, 5);
    let u64s = slice::from_raw_parts_mut(state_u64s_ptr, 3);
    let last_key = &mut *last_key_ptr;

    if enabled == 0 {
        flags[0] = 0;
        flags[1] = 0;
        flags[2] = 0;
        flags[3] = 0;
        if flags[4] != 0 && *last_key == key_code {
            flags[4] = 0;
        }
        return 0;
    }

    // Stale-state sanitization (sleep/clock-backwards protection).
    if flags[3] != 0 {
        let prev_ts = u64s[2];
        if timestamp_ns < prev_ts || timestamp_ns - prev_ts > STALE_GAP_NS {
            flags[0] = 0;
            flags[1] = 0;
            flags[2] = 0;
            if flags[4] != 0 && *last_key == key_code {
                flags[4] = 0;
            }
        }
    }

    let suppress = if is_key_down == 0 {
        if flags[0] != 0 {
            flags[0] = 0;
            flags[2] = 1;
            u64s[1] = timestamp_ns;
        }
        0
    } else if is_auto_repeat != 0 {
        flags[0] = 1;
        0
    } else {
        let window_ns = (window_ms.max(0) as u64).saturating_mul(1_000_000);
        if window_ns == 0 {
            flags[0] = 1;
            flags[1] = 1;
            u64s[0] = timestamp_ns;
            flags[4] = 1;
            *last_key = key_code;
            0
        } else if flags[0] != 0
            && flags[1] != 0
            && timestamp_ns >= u64s[0]
            && timestamp_ns - u64s[0] < window_ns
        {
            1
        } else if flags[2] != 0
            && flags[4] != 0
            && *last_key == key_code
            && timestamp_ns >= u64s[1]
            && timestamp_ns - u64s[1] < window_ns
        {
            1
        } else {
            flags[0] = 1;
            flags[1] = 1;
            u64s[0] = timestamp_ns;
            flags[4] = 1;
            *last_key = key_code;
            0
        }
    };

    flags[3] = 1;
    u64s[2] = timestamp_ns;
    suppress
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn suppresses_fast_bounce_and_allows_after_window() {
        let mut flags = [0u8; 5];
        let mut u64s = [0u64; 3];
        let mut lk = 0i64;
        unsafe {
            assert_eq!(vrs_kb_eval_event(0, 0, 1, 1_000_000_000, 50, 1, flags.as_mut_ptr(), u64s.as_mut_ptr(), &mut lk), 0);
            assert_eq!(vrs_kb_eval_event(0, 0, 0, 1_010_000_000, 50, 1, flags.as_mut_ptr(), u64s.as_mut_ptr(), &mut lk), 0);
            assert_eq!(vrs_kb_eval_event(0, 0, 1, 1_030_000_000, 50, 1, flags.as_mut_ptr(), u64s.as_mut_ptr(), &mut lk), 1);
            assert_eq!(vrs_kb_eval_event(0, 0, 1, 1_070_000_000, 50, 1, flags.as_mut_ptr(), u64s.as_mut_ptr(), &mut lk), 0);
        }
    }
}
