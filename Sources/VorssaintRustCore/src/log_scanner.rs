// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 cGradying (AlloyBar personal fork; originally Vorssaint)

//! Zero-allocation JSONL log scanners for Google Antigravity and Claude Code.
//!
//! Runs directly over raw chunk bytes with zero heap allocations and falls back
//! cleanly (`-1`) to the Swift readers on escaped metadata or rare edge cases.

use std::slice;

const MAX_TOKENS: u64 = 1_000_000_000_000;

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VrsAgLine {
    pub created_at: f64,
    pub input_tokens: u64,
    pub cache_read_tokens: u64,
    pub output_tokens: u64,
    pub step_index: u64,
    pub model_off: usize,
    pub model_len: usize,
    pub has_created_at: u8,
    pub has_step_index: u8,
    pub has_tool_calls: u8,
    pub status_failed: u8,
    pub _pad: [u8; 4],
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VrsClaudeLine {
    pub timestamp: f64,
    pub input_tokens: u64,
    pub cache_write_tokens: u64,
    pub cache_read_tokens: u64,
    pub output_tokens: u64,
    pub thinking_tokens: u64,
    pub long_cache_write_tokens: u64,
    pub web_search_requests: u64,
    pub session_off: usize,
    pub session_len: usize,
    pub cwd_off: usize,
    pub cwd_len: usize,
    pub request_off: usize,
    pub request_len: usize,
    pub msg_id_off: usize,
    pub msg_id_len: usize,
    pub model_off: usize,
    pub model_len: usize,
    pub has_timestamp: u8,
    pub is_sidechain: u8,
    pub is_api_error: u8,
    pub has_usage: u8,
    pub speed_fast: u8,
    pub geo_us: u8,
    /// 0 = none/null/other, 1 = end_turn/stop_sequence/max_tokens/refusal
    pub stop_kind: u8,
    pub stop_present: u8,
    pub bash_id_count: u8,
    pub _pad: [u8; 5],
    pub bash_id_offs: [usize; 16],
    pub bash_id_lens: [usize; 16],
}

#[inline(always)]
fn is_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\r' | b'\n')
}

#[inline(always)]
fn skip_ws(bytes: &[u8], mut pos: usize) -> usize {
    let n = bytes.len();
    while pos < n && is_ws(bytes[pos]) {
        pos += 1;
    }
    pos
}

/// Scans a JSON quoted string starting at `pos` (pointing to `"`).
/// Returns `(content_start, content_end, next_pos, had_escape)`.
#[inline]
fn scan_quoted(bytes: &[u8], pos: usize) -> Option<(usize, usize, usize, bool)> {
    let n = bytes.len();
    if pos >= n || bytes[pos] != b'"' {
        return None;
    }
    let start = pos + 1;
    let mut i = start;
    let mut escaped = false;
    while i < n {
        let b = bytes[i];
        if b == b'"' {
            return Some((start, i, i + 1, escaped));
        }
        if b == b'\\' {
            escaped = true;
            i += 2;
            continue;
        }
        i += 1;
    }
    None
}

/// Skips any JSON value starting at `pos`. Returns `next_pos` or `None` on invalid syntax.
#[inline]
fn skip_value(bytes: &[u8], mut pos: usize) -> Option<usize> {
    let n = bytes.len();
    if pos >= n {
        return None;
    }
    match bytes[pos] {
        b'"' => {
            let (_, _, next, _) = scan_quoted(bytes, pos)?;
            Some(next)
        }
        b'{' | b'[' => {
            let mut depth = 0usize;
            while pos < n {
                match bytes[pos] {
                    b'"' => {
                        let (_, _, next, _) = scan_quoted(bytes, pos)?;
                        pos = next;
                        continue;
                    }
                    b'{' | b'[' => {
                        depth += 1;
                        if depth > 128 {
                            return None;
                        }
                    }
                    b'}' | b']' => {
                        depth = depth.checked_sub(1)?;
                        pos += 1;
                        if depth == 0 {
                            return Some(pos);
                        }
                        continue;
                    }
                    _ => {}
                }
                pos += 1;
            }
            None
        }
        _ => {
            let start = pos;
            while pos < n && !matches!(bytes[pos], b' ' | b'\t' | b'\r' | b'\n' | b',' | b'}' | b']') {
                pos += 1;
            }
            if pos > start { Some(pos) } else { None }
        }
    }
}

#[inline(always)]
fn parse_u64_range(bytes: &[u8], start: usize, end: usize) -> Option<u64> {
    let len = end.saturating_sub(start);
    if len == 0 || len > 15 {
        return None;
    }
    let mut val = 0u64;
    for &b in &bytes[start..end] {
        if !b.is_ascii_digit() {
            return None;
        }
        val = val * 10 + (b - b'0') as u64;
    }
    Some(val)
}

#[inline(always)]
fn parse_bool_range(bytes: &[u8], start: usize, end: usize) -> Option<bool> {
    match &bytes[start..end] {
        b"true" => Some(true),
        b"false" => Some(false),
        _ => None,
    }
}

#[inline]
fn parse_digits(b: &[u8], start: usize, end: usize) -> Option<i64> {
    let mut v = 0i64;
    for &c in &b[start..end] {
        if !c.is_ascii_digit() {
            return None;
        }
        v = v * 10 + (c - b'0') as i64;
    }
    Some(v)
}

/// Exact Gregorian civil-date ISO-8601 parser matching `AgentTimestamp.fast`.
#[inline]
pub fn parse_iso8601_bytes(b: &[u8]) -> Option<f64> {
    if b.len() < 20 || b[4] != b'-' || b[7] != b'-' || b[10] != b'T' || b[13] != b':' || b[16] != b':' {
        return None;
    }
    let year = parse_digits(b, 0, 4)?;
    let month = parse_digits(b, 5, 7)?;
    let day = parse_digits(b, 8, 10)?;
    let hour = parse_digits(b, 11, 13)?;
    let minute = parse_digits(b, 14, 16)?;
    let second = parse_digits(b, 17, 19)?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) || hour >= 24 || minute >= 60 || second >= 61 {
        return None;
    }
    let mut idx = 19;
    let mut frac = 0.0f64;
    if b[idx] == b'.' {
        let mut scale = 0.1f64;
        idx += 1;
        while idx < b.len() && b[idx].is_ascii_digit() {
            frac += (b[idx] - b'0') as f64 * scale;
            scale /= 10.0;
            idx += 1;
        }
    }
    if idx >= b.len() {
        return None;
    }
    let offset: i64;
    if b[idx] == b'Z' {
        if idx != b.len() - 1 {
            return None;
        }
        offset = 0;
    } else if (b[idx] == b'+' || b[idx] == b'-') && b.len() == idx + 6 && b[idx + 3] == b':' {
        let oh = parse_digits(b, idx + 1, idx + 3)?;
        let om = parse_digits(b, idx + 4, idx + 6)?;
        offset = (oh * 3600 + om * 60) * if b[idx] == b'+' { 1 } else { -1 };
    } else {
        return None;
    }
    // Howard Hinnant civil-from-days inverse.
    let y = if month <= 2 { year - 1 } else { year };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = if month > 2 { month - 3 } else { month + 9 };
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    let secs = days * 86_400 + hour * 3600 + minute * 60 + second - offset;
    Some(secs as f64 + frac)
}

#[no_mangle]
pub unsafe extern "C" fn vrs_parse_iso8601(ptr: *const u8, len: usize, out_epoch: *mut f64) -> i32 {
    if ptr.is_null() || out_epoch.is_null() || len == 0 {
        return 0;
    }
    let bytes = slice::from_raw_parts(ptr, len);
    match parse_iso8601_bytes(bytes) {
        Some(v) => {
            *out_epoch = v;
            1
        }
        None => 0,
    }
}

#[inline]
fn has_array_items(bytes: &[u8], start: usize, end: usize) -> bool {
    if start >= end || bytes[start] != b'[' {
        return false;
    }
    for &b in &bytes[start + 1..end] {
        if !is_ws(b) {
            return b != b']';
        }
    }
    false
}

/// Scans one Antigravity `transcript.jsonl` line with zero heap allocations.
/// Returns: 0 = skip/unknown, 1 = USER_INPUT, 2 = PLANNER_RESPONSE,
///          3 = GENERIC/SYSTEM_MESSAGE/CHECKPOINT/ERROR_MESSAGE, -1 = fallback to Swift.
#[no_mangle]
pub unsafe extern "C" fn vrs_ag_scan_line(ptr: *const u8, len: usize, out: *mut VrsAgLine) -> i32 {
    if ptr.is_null() || out.is_null() || len == 0 {
        return 0;
    }
    let bytes = slice::from_raw_parts(ptr, len);
    let mut rec = VrsAgLine::default();
    let mut pos = skip_ws(bytes, 0);
    if pos >= bytes.len() || bytes[pos] != b'{' {
        return -1;
    }
    pos = skip_ws(bytes, pos + 1);
    let mut kind: i32 = 0;
    let mut seen_type = false;

    if pos < bytes.len() && bytes[pos] != b'}' {
        loop {
            let (ks, ke, next, kesc) = match scan_quoted(bytes, pos) {
                Some(v) => v,
                None => return -1,
            };
            if kesc || ke - ks > 256 {
                return -1;
            }
            let key = &bytes[ks..ke];
            pos = skip_ws(bytes, next);
            if pos >= bytes.len() || bytes[pos] != b':' {
                return -1;
            }
            pos = skip_ws(bytes, pos + 1);
            let vs = pos;
            let ve = match skip_value(bytes, pos) {
                Some(v) => v,
                None => return -1,
            };
            pos = ve;

            match key {
                b"type" => {
                    if seen_type {
                        return -1;
                    }
                    seen_type = true;
                    if bytes[vs] != b'"' || ve - vs > 50 {
                        return 0;
                    }
                    let tv = &bytes[vs + 1..ve - 1];
                    if tv.contains(&b'\\') {
                        return -1;
                    }
                    kind = match tv {
                        b"USER_INPUT" => 1,
                        b"PLANNER_RESPONSE" => 2,
                        b"GENERIC" | b"SYSTEM_MESSAGE" | b"CHECKPOINT" | b"ERROR_MESSAGE" => 3,
                        _ => 0,
                    };
                }
                b"created_at" => {
            if bytes[vs] == b'"' && ve - vs <= 66 {
                let cv = &bytes[vs + 1..ve - 1];
                if cv.contains(&b'\\') {
                    return -1;
                }
                if let Some(ts) = parse_iso8601_bytes(cv) {
                    rec.created_at = ts;
                    rec.has_created_at = 1;
                } else {
                    return -1;
                }
            } else {
                return -1;
            }
                }
                b"model" => {
                    if bytes[vs] == b'"' && ve - vs <= 130 {
                        let mv = &bytes[vs + 1..ve - 1];
                        if mv.contains(&b'\\') {
                            return -1;
                        }
                        rec.model_off = vs + 1;
                        rec.model_len = mv.len();
                    }
                }
                b"input_tokens" => {
                    if let Some(v) = parse_u64_range(bytes, vs, ve) {
                        rec.input_tokens = v.min(MAX_TOKENS);
                    }
                }
                b"cache_read_tokens" => {
                    if let Some(v) = parse_u64_range(bytes, vs, ve) {
                        rec.cache_read_tokens = v.min(MAX_TOKENS);
                    }
                }
                b"output_tokens" => {
                    if let Some(v) = parse_u64_range(bytes, vs, ve) {
                        rec.output_tokens = v.min(MAX_TOKENS);
                    }
                }
                b"step_index" => {
                    if let Some(v) = parse_u64_range(bytes, vs, ve) {
                        rec.step_index = v;
                        rec.has_step_index = 1;
                    }
                }
                b"status" => {
                    if bytes[vs] == b'"' && ve - vs <= 34 {
                        let sv = &bytes[vs + 1..ve - 1];
                        if sv.contains(&b'\\') {
                            return -1;
                        }
                        if sv == b"ERROR" || sv == b"CANCELED" {
                            rec.status_failed = 1;
                        }
                    }
                }
                b"tool_calls" => {
                    if has_array_items(bytes, vs, ve) {
                        rec.has_tool_calls = 1;
                    }
                }
                _ => {}
            }

            pos = skip_ws(bytes, pos);
            if pos >= bytes.len() {
                return -1;
            }
            if bytes[pos] != b',' {
                break;
            }
            pos = skip_ws(bytes, pos + 1);
        }
    }
    if pos >= bytes.len() || bytes[pos] != b'}' {
        return -1;
    }
    pos = skip_ws(bytes, pos + 1);
    if pos != bytes.len() {
        return -1;
    }
    if !seen_type {
        return 0;
    }
    *out = rec;
    kind
}

pub const VRS_CLAUDE_ASSISTANT: u8 = 1 << 0;
pub const VRS_CLAUDE_USER: u8 = 1 << 1;
pub const VRS_CLAUDE_SIDECHAIN: u8 = 1 << 2;
pub const VRS_CLAUDE_END_HINT: u8 = 1 << 3;
pub const VRS_CLAUDE_TOOL_ENDS: u8 = 1 << 4;
pub const VRS_CLAUDE_CMD_NAME: u8 = 1 << 5;

#[inline(always)]
fn match_at(bytes: &[u8], i: usize, pat: &[u8]) -> bool {
    i + pat.len() <= bytes.len() && &bytes[i..i + pat.len()] == pat
}

#[inline(always)]
fn has_byte(word: u64, byte: u8) -> u64 {
    let x = word ^ (0x0101_0101_0101_0101u64 * (byte as u64));
    x.wrapping_sub(0x0101_0101_0101_0101u64) & !x & 0x8080_8080_8080_8080u64
}

/// Single-pass SWAR 8-byte classifier replacing 5+ redundant `contains` scans
/// across multi-GB Claude JSONL logs. Exits immediately on `"type":"assistant"`.
#[no_mangle]
pub unsafe extern "C" fn vrs_claude_classify_line(ptr: *const u8, len: usize) -> u8 {
    if ptr.is_null() || len == 0 {
        return 0;
    }
    let bytes = slice::from_raw_parts(ptr, len);
    let mut flags: u8 = 0;
    let n = bytes.len();
    let mut i = 0usize;
    while i < n {
        // Fast SWAR skip across 8 bytes at a time when none of '"', '[', '<' are present.
        if i + 8 <= n {
            let chunk = bytes.as_ptr().add(i) as *const u64;
            let w = u64::from_le(chunk.read_unaligned());
            let hit = has_byte(w, b'"') | has_byte(w, b'[') | has_byte(w, b'<');
            if hit == 0 {
                i += 8;
                continue;
            }
            i += (hit.trailing_zeros() as usize) >> 3;
        }
        match bytes[i] {
            b'"' => {
                if i + 12 <= n && bytes[i + 1] == b't' {
                    if match_at(bytes, i, br#""type":"assistant""#) {
                        // ClaudeReader immediately dispatches assistant lines without checking user flags.
                        return flags | VRS_CLAUDE_ASSISTANT;
                    }
                    if (flags & VRS_CLAUDE_USER) == 0 && match_at(bytes, i, br#""type":"user""#) {
                        flags |= VRS_CLAUDE_USER;
                        i += 13;
                        continue;
                    }
                    if (flags & VRS_CLAUDE_TOOL_ENDS) == 0 && match_at(bytes, i, br#""toolEndsTurn":true"#) {
                        flags |= VRS_CLAUDE_TOOL_ENDS;
                        i += 19;
                        continue;
                    }
                } else if (flags & VRS_CLAUDE_SIDECHAIN) == 0
                    && i + 18 <= n
                    && bytes[i + 1] == b'i'
                    && match_at(bytes, i, br#""isSidechain":true"#)
                {
                    flags |= VRS_CLAUDE_SIDECHAIN;
                    i += 18;
                    continue;
                }
            }
            b'[' => {
                if (flags & VRS_CLAUDE_END_HINT) == 0 && match_at(bytes, i, b"[Request interrupted by user") {
                    flags |= VRS_CLAUDE_END_HINT;
                    i += 28;
                    continue;
                }
            }
            b'<' => {
                if (flags & VRS_CLAUDE_END_HINT) == 0 && match_at(bytes, i, b"<local-command-std") {
                    flags |= VRS_CLAUDE_END_HINT;
                    i += 18;
                    continue;
                }
                if (flags & VRS_CLAUDE_CMD_NAME) == 0 && match_at(bytes, i, b"<command-name>") {
                    flags |= VRS_CLAUDE_CMD_NAME;
                    i += 14;
                    continue;
                }
            }
            _ => {}
        }
        i += 1;
    }
    flags
}

/// Helper: iterates fields of a JSON object starting at `start` (must point to `{`).
/// Calls `on_field(key, vs, ve)` for each field. Returns `true` on clean parse.
#[inline]
fn walk_object<F: FnMut(&[u8], usize, usize) -> i32>(bytes: &[u8], start: usize, end: usize, mut on_field: F) -> bool {
    let sub = &bytes[..end];
    let mut pos = skip_ws(sub, start);
    if pos >= end || sub[pos] != b'{' {
        return false;
    }
    pos = skip_ws(sub, pos + 1);
    if pos < end && sub[pos] != b'}' {
        loop {
            let (ks, ke, next, kesc) = match scan_quoted(sub, pos) {
                Some(v) => v,
                None => return false,
            };
            if kesc || ke - ks > 256 {
                return false;
            }
            pos = skip_ws(sub, next);
            if pos >= end || sub[pos] != b':' {
                return false;
            }
            pos = skip_ws(sub, pos + 1);
            let vs = pos;
            let ve = match skip_value(sub, pos) {
                Some(v) => v,
                None => return false,
            };
            pos = ve;
            if on_field(&sub[ks..ke], vs, ve) < 0 {
                return false;
            }
            pos = skip_ws(sub, pos);
            if pos >= end {
                return false;
            }
            if sub[pos] != b',' {
                break;
            }
            pos = skip_ws(sub, pos + 1);
        }
    }
    if pos >= end || sub[pos] != b'}' {
        return false;
    }
    skip_ws(sub, pos + 1) == end
}

/// Extracts up to 16 `tool_use` `"Bash"` call IDs inline so Bash replies stay on
/// the zero-alloc Rust path. Returns `0` if clean, `-1` on overflow/escape/malformed.
#[inline]
fn extract_bash_tool_ids(bytes: &[u8], start: usize, end: usize, rec: &mut VrsClaudeLine) -> i32 {
    if start >= end || bytes[start] != b'[' {
        return 0;
    }
    let sub = &bytes[..end];
    let mut pos = skip_ws(sub, start + 1);
    while pos < end && sub[pos] != b']' {
        if sub[pos] != b'{' {
            let next = match skip_value(sub, pos) {
                Some(v) => v,
                None => return -1,
            };
            pos = skip_ws(sub, next);
            if pos < end && sub[pos] == b',' {
                pos = skip_ws(sub, pos + 1);
            }
            continue;
        }
        let next = match skip_value(sub, pos) {
            Some(v) => v,
            None => return -1,
        };
        let mut is_tool_use = false;
        let mut is_bash = false;
        let mut id_off = 0usize;
        let mut id_len = 0usize;
        let mut id_escaped = false;
        let ok = walk_object(bytes, pos, next, |k, vs, ve| {
            if k == b"type" && ve - vs >= 2 && bytes[vs] == b'"' {
                if &bytes[vs + 1..ve - 1] == b"tool_use" {
                    is_tool_use = true;
                }
            } else if k == b"name" && ve - vs >= 2 && bytes[vs] == b'"' {
                if &bytes[vs + 1..ve - 1] == b"Bash" {
                    is_bash = true;
                }
            } else if k == b"id" && ve - vs >= 2 && bytes[vs] == b'"' {
                if !copy_plain_str(bytes, vs, ve, &mut id_off, &mut id_len) {
                    id_escaped = true;
                }
            }
            0
        });
        if !ok {
            return -1;
        }
        if is_tool_use && is_bash {
            if id_escaped {
                return -1;
            }
            if id_len > 0 {
                let idx = rec.bash_id_count as usize;
                if idx >= 16 {
                    return -1;
                }
                rec.bash_id_offs[idx] = id_off;
                rec.bash_id_lens[idx] = id_len;
                rec.bash_id_count += 1;
            }
        }
        pos = skip_ws(sub, next);
        if pos < end && sub[pos] == b',' {
            pos = skip_ws(sub, pos + 1);
        }
    }
    0
}

#[inline]
fn copy_plain_str(bytes: &[u8], vs: usize, ve: usize, out_off: &mut usize, out_len: &mut usize) -> bool {
    if ve - vs < 2 || bytes[vs] != b'"' {
        return false;
    }
    let s = &bytes[vs + 1..ve - 1];
    if s.contains(&b'\\') {
        return false;
    }
    *out_off = vs + 1;
    *out_len = s.len();
    true
}

/// Zero-allocation extractor for standard Claude Code `"type":"assistant"` lines.
/// Returns: 1 = extracted, 0 = not an assistant message, -1 = fallback to Swift `ClaudeReader`.
#[no_mangle]
pub unsafe extern "C" fn vrs_claude_extract_assistant(ptr: *const u8, len: usize, out: *mut VrsClaudeLine) -> i32 {
    if ptr.is_null() || out.is_null() || len == 0 {
        return 0;
    }
    let bytes = slice::from_raw_parts(ptr, len);
    let mut rec = VrsClaudeLine::default();
    let mut is_assistant = false;
    let mut has_message = false;
    let mut fallback = false;
    let mut has_bash = false;

    let ok = walk_object(bytes, 0, bytes.len(), |key, vs, ve| match key {
        b"type" => {
            if ve - vs >= 2 && bytes[vs] == b'"' && &bytes[vs + 1..ve - 1] == b"assistant" {
                is_assistant = true;
            }
            0
        }
        b"timestamp" => {
            if bytes[vs] == b'"' && ve - vs <= 66 {
                let tv = &bytes[vs + 1..ve - 1];
                if tv.contains(&b'\\') {
                    fallback = true;
                    return -1;
                }
                if let Some(ts) = parse_iso8601_bytes(tv) {
                    rec.timestamp = ts;
                    rec.has_timestamp = 1;
                } else {
                    fallback = true;
                    return -1;
                }
            } else {
                fallback = true;
                return -1;
            }
            0
        }
        b"sessionId" => {
            if bytes[vs] == b'"' && !copy_plain_str(bytes, vs, ve, &mut rec.session_off, &mut rec.session_len) {
                fallback = true;
                return -1;
            }
            0
        }
        b"cwd" => {
            if bytes[vs] == b'"' && !copy_plain_str(bytes, vs, ve, &mut rec.cwd_off, &mut rec.cwd_len) {
                fallback = true;
                return -1;
            }
            0
        }
        b"requestId" => {
            if bytes[vs] == b'"' && !copy_plain_str(bytes, vs, ve, &mut rec.request_off, &mut rec.request_len) {
                fallback = true;
                return -1;
            }
            0
        }
        b"isSidechain" => {
            if let Some(true) = parse_bool_range(bytes, vs, ve) {
                rec.is_sidechain = 1;
            }
            0
        }
        b"isApiErrorMessage" => {
            if let Some(true) = parse_bool_range(bytes, vs, ve) {
                rec.is_api_error = 1;
            }
            0
        }
        b"message" => {
            if bytes[vs] != b'{' {
                return 0;
            }
            has_message = true;
            let mok = walk_object(bytes, vs, ve, |mk, mvs, mve| match mk {
                b"model" => {
                    if bytes[mvs] == b'"' && !copy_plain_str(bytes, mvs, mve, &mut rec.model_off, &mut rec.model_len) {
                        fallback = true;
                        return -1;
                    }
                    0
                }
                b"id" => {
                    if bytes[mvs] == b'"' && !copy_plain_str(bytes, mvs, mve, &mut rec.msg_id_off, &mut rec.msg_id_len) {
                        fallback = true;
                        return -1;
                    }
                    0
                }
                b"stop_reason" => {
                    if bytes[mvs] == b'"' {
                        rec.stop_present = 1;
                        let sv = &bytes[mvs + 1..mve - 1];
                        if matches!(sv, b"end_turn" | b"stop_sequence" | b"max_tokens" | b"refusal") {
                            rec.stop_kind = 1;
                        }
                    }
                    0
                }
                b"content" => {
                    if extract_bash_tool_ids(bytes, mvs, mve, &mut rec) != 0 {
                        has_bash = true;
                        fallback = true;
                        return -1;
                    }
                    0
                }
                b"usage" => {
                    if bytes[mvs] != b'{' {
                        return 0;
                    }
                    rec.has_usage = 1;
                    let uok = walk_object(bytes, mvs, mve, |uk, uvs, uve| match uk {
                        b"input_tokens" => {
                            if let Some(v) = parse_u64_range(bytes, uvs, uve) { rec.input_tokens = v; }
                            0
                        }
                        b"cache_creation_input_tokens" => {
                            if let Some(v) = parse_u64_range(bytes, uvs, uve) { rec.cache_write_tokens = v; }
                            0
                        }
                        b"cache_read_input_tokens" => {
                            if let Some(v) = parse_u64_range(bytes, uvs, uve) { rec.cache_read_tokens = v; }
                            0
                        }
                        b"output_tokens" => {
                            if let Some(v) = parse_u64_range(bytes, uvs, uve) { rec.output_tokens = v; }
                            0
                        }
                        b"speed" => {
                            if uve - uvs >= 2 && bytes[uvs] == b'"' && &bytes[uvs + 1..uve - 1] == b"fast" {
                                rec.speed_fast = 1;
                            }
                            0
                        }
                        b"inference_geo" => {
                            if uve - uvs >= 2 && bytes[uvs] == b'"' && &bytes[uvs + 1..uve - 1] == b"us" {
                                rec.geo_us = 1;
                            }
                            0
                        }
                        b"output_tokens_details" => {
                            if bytes[uvs] == b'{' {
                                let _ = walk_object(bytes, uvs, uve, |dk, dvs, dve| {
                                    if dk == b"thinking_tokens" {
                                        if let Some(v) = parse_u64_range(bytes, dvs, dve) { rec.thinking_tokens = v; }
                                    }
                                    0
                                });
                            }
                            0
                        }
                        b"cache_creation" => {
                            if bytes[uvs] == b'{' {
                                let _ = walk_object(bytes, uvs, uve, |dk, dvs, dve| {
                                    if dk == b"ephemeral_1h_input_tokens" {
                                        if let Some(v) = parse_u64_range(bytes, dvs, dve) { rec.long_cache_write_tokens = v; }
                                    }
                                    0
                                });
                            }
                            0
                        }
                        b"server_tool_use" => {
                            if bytes[uvs] == b'{' {
                                let _ = walk_object(bytes, uvs, uve, |dk, dvs, dve| {
                                    if dk == b"web_search_requests" {
                                        if let Some(v) = parse_u64_range(bytes, dvs, dve) { rec.web_search_requests = v; }
                                    }
                                    0
                                });
                            }
                            0
                        }
                        _ => 0,
                    });
                    if !uok {
                        fallback = true;
                        return -1;
                    }
                    0
                }
                _ => 0,
            });
            if !mok {
                fallback = true;
                return -1;
            }
            0
        }
        _ => 0,
    });

    if !ok || fallback || has_bash {
        return -1;
    }
    if !is_assistant || !has_message {
        return 0;
    }
    // Defer local-command synthetic output guard to Swift ClaudeReader.
    if rec.stop_present == 0 && rec.request_len == 0 {
        let model_slice = &bytes[rec.model_off..rec.model_off + rec.model_len];
        if model_slice == b"<synthetic>" || (rec.model_len == 0 && rec.msg_id_len == 0) {
            return -1;
        }
    }
    *out = rec;
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_iso8601() {
        let s = b"2026-12-28T15:00:00.500Z";
        let ts = parse_iso8601_bytes(s).unwrap();
        assert!((ts - 1_798_470_000.5).abs() < 1e-3);
        let s2 = b"2026-12-28T23:00:00+08:00";
        let ts2 = parse_iso8601_bytes(s2).unwrap();
        assert!((ts2 - 1_798_470_000.0).abs() < 1e-3);
    }

    #[test]
    fn test_ag_scanner() {
        let line = br#"{"step_index":42,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-28T15:00:00Z","model":"gemini-4-neon-xhigh","input_tokens":123,"cache_read_tokens":456,"output_tokens":78,"tool_calls":[{"name":"x"}]}"#;
        let mut out = VrsAgLine::default();
        let kind = unsafe { vrs_ag_scan_line(line.as_ptr(), line.len(), &mut out) };
        assert_eq!(kind, 2);
        assert_eq!(out.step_index, 42);
        assert_eq!(out.input_tokens, 123);
        assert_eq!(out.cache_read_tokens, 456);
        assert_eq!(out.output_tokens, 78);
        assert_eq!(out.has_tool_calls, 1);
        assert_eq!(out.status_failed, 0);
        assert_eq!(&line[out.model_off..out.model_off + out.model_len], b"gemini-4-neon-xhigh");
    }

    #[test]
    fn test_claude_classifier_and_extractor() {
        let line = br#"{"type":"assistant","timestamp":"2026-12-28T15:00:00Z","sessionId":"s1","cwd":"/tmp/app","requestId":"r1","message":{"id":"m1","model":"claude-opus-4","stop_reason":"end_turn","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":30,"output_tokens":5,"speed":"fast","inference_geo":"us","output_tokens_details":{"thinking_tokens":2},"cache_creation":{"ephemeral_1h_input_tokens":7},"server_tool_use":{"web_search_requests":1}}}}"#;
        let cls = unsafe { vrs_claude_classify_line(line.as_ptr(), line.len()) };
        assert_eq!(cls & VRS_CLAUDE_ASSISTANT, VRS_CLAUDE_ASSISTANT);
        let mut out = VrsClaudeLine::default();
        let res = unsafe { vrs_claude_extract_assistant(line.as_ptr(), line.len(), &mut out) };
        assert_eq!(res, 1);
        assert_eq!(out.input_tokens, 10);
        assert_eq!(out.cache_write_tokens, 20);
        assert_eq!(out.cache_read_tokens, 30);
        assert_eq!(out.output_tokens, 5);
        assert_eq!(out.thinking_tokens, 2);
        assert_eq!(out.long_cache_write_tokens, 7);
        assert_eq!(out.web_search_requests, 1);
        assert_eq!(out.speed_fast, 1);
        assert_eq!(out.geo_us, 1);
        assert_eq!(out.stop_kind, 1);
        assert_eq!(&line[out.model_off..out.model_off + out.model_len], b"claude-opus-4");
    }

    #[test]
    fn test_claude_bash_inline() {
        let line = br#"{"type":"assistant","timestamp":"2026-12-28T15:00:00Z","message":{"id":"m1","model":"claude-opus-4","content":[{"type":"tool_use","name":"Bash","id":"t1"}],"stop_reason":"tool_use"}}"#;
        let mut out = VrsClaudeLine::default();
        let res = unsafe { vrs_claude_extract_assistant(line.as_ptr(), line.len(), &mut out) };
        assert_eq!(res, 1);
        assert_eq!(out.bash_id_count, 1);
        assert_eq!(&line[out.bash_id_offs[0]..out.bash_id_offs[0] + out.bash_id_lens[0]], b"t1");
    }
}
