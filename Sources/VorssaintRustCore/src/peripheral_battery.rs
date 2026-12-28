// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Peripheral battery percentage parsing, device classification, and refresh
//! throttling mirroring `PeripheralBatterySupport.swift`.

use std::slice;

fn contains_ascii_ci(haystack: &[u8], needle_lower: &[u8]) -> bool {
    if needle_lower.is_empty() || haystack.len() < needle_lower.len() {
        return false;
    }
    haystack
        .windows(needle_lower.len())
        .any(|w| w.iter().zip(needle_lower.iter()).all(|(&a, &b)| a.to_ascii_lowercase() == b))
}

/// Parses an ASCII battery percentage string (stripping `%` and whitespace).
/// Returns `0..=100` on success, `-1` otherwise.
///
/// # Safety
/// When `len > 0`, `bytes_ptr` must be valid for `len` reads.
#[no_mangle]
pub unsafe extern "C" fn vrs_pbatt_parse_percent(bytes_ptr: *const u8, len: usize) -> i32 {
    if bytes_ptr.is_null() || len == 0 {
        return -1;
    }
    let raw = slice::from_raw_parts(bytes_ptr, len);
    let mut cleaned = Vec::with_capacity(len);
    for &b in raw {
        if b != b'%' {
            cleaned.push(b);
        }
    }
    let mut s = 0usize;
    let mut e = cleaned.len();
    while s < e && cleaned[s].is_ascii_whitespace() { s += 1; }
    while e > s && cleaned[e - 1].is_ascii_whitespace() { e -= 1; }
    if s == e {
        return -1;
    }
    let text = match std::str::from_utf8(&cleaned[s..e]) {
        Ok(t) => t,
        Err(_) => return -1,
    };
    let val: f64 = match text.parse::<f64>() {
        Ok(v) if v.is_finite() => v,
        _ => return -1,
    };
    let rounded = val.round();
    if !(0.0..=100.0).contains(&rounded) {
        return -1;
    }
    rounded as i32
}

/// Classifies peripheral kind from ASCII `text` (`product + " " + minorType`)
/// and packed HID usage pairs `[page0, usage0, page1, usage1, ...]`.
/// Returns: `0=keyboard, 1=mouse, 2=trackpad, 3=audio, 4=device`.
///
/// # Safety
/// When `text_len > 0`, `text_ptr` must be valid for `text_len` reads;
/// when `usage_count > 0`, `usages_flat_ptr` must be valid for `usage_count * 2` reads.
#[no_mangle]
pub unsafe extern "C" fn vrs_pbatt_classify_kind(
    text_ptr: *const u8,
    text_len: usize,
    usages_flat_ptr: *const i64,
    usage_count: usize,
) -> u8 {
    if !text_ptr.is_null() && text_len > 0 {
        let text = slice::from_raw_parts(text_ptr, text_len);
        if contains_ascii_ci(text, b"keyboard") { return 0; }
        if contains_ascii_ci(text, b"mouse") { return 1; }
        if contains_ascii_ci(text, b"trackpad") || contains_ascii_ci(text, b"track pad") { return 2; }
        if contains_ascii_ci(text, b"airpods")
            || contains_ascii_ci(text, b"headphone")
            || contains_ascii_ci(text, b"headset")
            || contains_ascii_ci(text, b"buds")
        {
            return 3;
        }
    }
    if !usages_flat_ptr.is_null() && usage_count > 0 {
        let usages = slice::from_raw_parts(usages_flat_ptr, usage_count * 2);
        for pair in usages.chunks_exact(2) {
            if pair[0] == 1 && pair[1] == 2 { return 1; }
        }
        for pair in usages.chunks_exact(2) {
            if (pair[0] == 1 && pair[1] == 6) || pair[0] == 7 { return 0; }
        }
        for pair in usages.chunks_exact(2) {
            if pair[0] == 13 && pair[1] == 5 { return 2; }
        }
    }
    4
}

/// Returns `1` when a Bluetooth battery refresh may start, `0` otherwise.
#[no_mangle]
pub extern "C" fn vrs_pbatt_should_refresh(
    now: f64,
    last_started: f64,
    last_finished: f64,
    is_running: u8,
    interval: f64,
) -> u8 {
    if is_running != 0 {
        return 0;
    }
    let last_attempt = last_started.max(last_finished);
    if now - last_attempt >= interval { 1 } else { 0 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_classify_and_throttle() {
        unsafe {
            assert_eq!(vrs_pbatt_parse_percent(b" 84.6% ".as_ptr(), 7), 85);
            assert_eq!(vrs_pbatt_parse_percent(b"101".as_ptr(), 3), -1);
            assert_eq!(vrs_pbatt_parse_percent(b"nan".as_ptr(), 3), -1);
            assert_eq!(vrs_pbatt_parse_percent(b" 100 % ".as_ptr(), 7), 100);
            assert_eq!(vrs_pbatt_classify_kind(b"Magic Trackpad".as_ptr(), 14, std::ptr::null(), 0), 2);
            assert_eq!(vrs_pbatt_classify_kind(b"AirPods Pro".as_ptr(), 11, std::ptr::null(), 0), 3);
            let usages = [13i64, 5, 1, 2];
            assert_eq!(vrs_pbatt_classify_kind(b"Unknown".as_ptr(), 7, usages.as_ptr(), 2), 1);
            assert_eq!(vrs_pbatt_should_refresh(100.0, 40.0, 50.0, 0, 50.0), 1);
            assert_eq!(vrs_pbatt_should_refresh(100.0, 60.0, 50.0, 0, 50.0), 0);
            assert_eq!(vrs_pbatt_should_refresh(100.0, 10.0, 10.0, 1, 50.0), 0);
        }
    }
}
