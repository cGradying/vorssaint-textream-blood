// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! DDC/CI packet framing, reply verification, pacing, gamma LUT scaling, and
//! brightness key decoding mirroring `BrightnessSupport.swift`.

use std::slice;

const CHIP_ADDRESS: u8 = 0x37;
const DATA_ADDRESS: u8 = 0x51;
const REPLY_OPCODE: u8 = 0x02;
const REPLY_MIN_LEN: usize = 11;
const COMMAND_INTERVAL_US: u64 = 50_000;
const BRIGHTNESS_KEY_STEP: f64 = 1.0 / 16.0;

/// Wraps a DDC/CI payload into `[0x80 | (len + 1), len, payload..., checksum]`.
/// Returns bytes written (`payload_len + 3`), or `0` on invalid input / small buffer.
///
/// # Safety
/// `out_ptr` must be valid for writes of `out_cap` bytes; if `payload_len > 0`,
/// `payload_ptr` must be valid for reads of `payload_len` bytes.
#[no_mangle]
pub unsafe extern "C" fn vrs_ddc_packet(
    payload_ptr: *const u8,
    payload_len: usize,
    out_ptr: *mut u8,
    out_cap: usize,
) -> usize {
    if out_ptr.is_null() || payload_len > 125 || out_cap < payload_len + 3 {
        return 0;
    }
    if payload_len > 0 && payload_ptr.is_null() {
        return 0;
    }
    let out = slice::from_raw_parts_mut(out_ptr, payload_len + 3);
    out[0] = 0x80 | ((payload_len + 1) as u8);
    out[1] = payload_len as u8;
    if payload_len > 0 {
        let payload = slice::from_raw_parts(payload_ptr, payload_len);
        out[2..2 + payload_len].copy_from_slice(payload);
    }
    let mut checksum = (CHIP_ADDRESS << 1) ^ DATA_ADDRESS;
    for &b in &out[..2 + payload_len] {
        checksum ^= b;
    }
    out[2 + payload_len] = checksum;
    payload_len + 3
}

/// Validates and decodes a DDC/CI Get VCP Feature reply.
/// Returns `1` when valid and writes `current` and `maximum`, `0` otherwise.
///
/// # Safety
/// When non-empty, `reply_ptr` must be valid for `reply_len` reads;
/// `out_current_ptr` and `out_max_ptr` must be valid writable pointers.
#[no_mangle]
pub unsafe extern "C" fn vrs_ddc_parse_reply(
    reply_ptr: *const u8,
    reply_len: usize,
    code: u8,
    out_current_ptr: *mut u16,
    out_max_ptr: *mut u16,
) -> u8 {
    if reply_ptr.is_null()
        || reply_len < REPLY_MIN_LEN
        || out_current_ptr.is_null()
        || out_max_ptr.is_null()
    {
        return 0;
    }
    let reply = slice::from_raw_parts(reply_ptr, reply_len);
    let mut checksum = 0x50u8;
    for &b in &reply[..reply_len - 1] {
        checksum ^= b;
    }
    if checksum != reply[reply_len - 1]
        || reply[2] != REPLY_OPCODE
        || reply[3] != 0
        || reply[4] != code
    {
        return 0;
    }
    let max_val = ((reply[6] as u16) << 8) | (reply[7] as u16);
    let cur_val = ((reply[8] as u16) << 8) | (reply[9] as u16);
    *out_max_ptr = max_val;
    *out_current_ptr = cur_val;
    1
}

/// Returns remaining inter-command pacing delay in microseconds (0..=50_000).
#[no_mangle]
pub extern "C" fn vrs_ddc_command_delay(
    now_us: u64,
    has_last: u8,
    last_us: u64,
) -> u32 {
    if has_last == 0 || last_us > now_us {
        return 0;
    }
    let elapsed = now_us - last_us;
    if elapsed >= COMMAND_INTERVAL_US {
        return 0;
    }
    (COMMAND_INTERVAL_US - elapsed) as u32
}

/// Scales a gamma LUT by `factor`. Copies verbatim when `factor >= 1.0`.
/// Returns `1` on success, `0` on null pointer.
///
/// # Safety
/// If `len > 0`, `in_ptr` must be valid for `len` reads and `out_ptr` for `len` writes.
#[no_mangle]
pub unsafe extern "C" fn vrs_ddc_scale_gamma(
    in_ptr: *const f32,
    len: usize,
    factor: f32,
    out_ptr: *mut f32,
) -> u8 {
    if len == 0 {
        return 1;
    }
    if in_ptr.is_null() || out_ptr.is_null() {
        return 0;
    }
    let src = slice::from_raw_parts(in_ptr, len);
    let dst = slice::from_raw_parts_mut(out_ptr, len);
    if factor >= 1.0 {
        dst.copy_from_slice(src);
    } else {
        for (o, &v) in dst.iter_mut().zip(src.iter()) {
            *o = v * factor;
        }
    }
    1
}

/// Decodes a system-defined brightness key event (`subtype == 8`).
/// Returns `1` when matched and writes delta, is_down (0/1), is_repeat (0/1).
///
/// # Safety
/// Output pointers must be valid for writes.
#[no_mangle]
pub unsafe extern "C" fn vrs_ddc_key_event(
    subtype: i64,
    data1: i64,
    out_delta_ptr: *mut f64,
    out_is_down_ptr: *mut u8,
    out_is_repeat_ptr: *mut u8,
) -> u8 {
    if subtype != 8
        || out_delta_ptr.is_null()
        || out_is_down_ptr.is_null()
        || out_is_repeat_ptr.is_null()
    {
        return 0;
    }
    let raw = data1 as u32;
    let state = (raw >> 8) & 0xFF;
    if state != 10 && state != 11 {
        return 0;
    }
    let delta = match (raw >> 16) & 0xFFFF {
        2 => BRIGHTNESS_KEY_STEP,
        3 => -BRIGHTNESS_KEY_STEP,
        _ => return 0,
    };
    *out_delta_ptr = delta;
    *out_is_down_ptr = if state == 10 { 1 } else { 0 };
    *out_is_repeat_ptr = if (raw & 0x1) != 0 { 1 } else { 0 };
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packet_reply_pacing_gamma_and_keys() {
        unsafe {
            let mut pkt = [0u8; 8];
            let n = vrs_ddc_packet([0x10u8, 0x00, 0x32].as_ptr(), 3, pkt.as_mut_ptr(), 8);
            assert_eq!(n, 6);
            let expected_xor = (0x37u8 << 1) ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32;
            assert_eq!(&pkt[..n], &[0x84, 0x03, 0x10, 0x00, 0x32, expected_xor]);

            let mut reply = [0x6Eu8, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x2A, 0x00];
            let mut cs = 0x50u8;
            for &b in &reply[..10] { cs ^= b; }
            reply[10] = cs;
            let (mut cur, mut maxv) = (0u16, 0u16);
            assert_eq!(vrs_ddc_parse_reply(reply.as_ptr(), reply.len(), 0x10, &mut cur, &mut maxv), 1);
            assert_eq!((cur, maxv), (42, 100));
            assert_eq!(vrs_ddc_parse_reply(reply.as_ptr(), reply.len(), 0x62, &mut cur, &mut maxv), 0);

            assert_eq!(vrs_ddc_command_delay(120_000, 1, 100_000), 30_000);
            assert_eq!(vrs_ddc_command_delay(160_000, 1, 100_000), 0);
            assert_eq!(vrs_ddc_command_delay(90_000, 1, 100_000), 0);

            let lut = [0.0f32, 0.5, 1.0];
            let mut out = [0.0f32; 3];
            assert_eq!(vrs_ddc_scale_gamma(lut.as_ptr(), 3, 0.4, out.as_mut_ptr()), 1);
            assert!((out[1] - 0.2).abs() < 1e-6);

            let (mut d, mut dn, mut rp) = (0.0, 0u8, 0u8);
            assert_eq!(vrs_ddc_key_event(8, (2 << 16) | (10 << 8) | 1, &mut d, &mut dn, &mut rp), 1);
            assert!((d - BRIGHTNESS_KEY_STEP).abs() < 1e-12);
            assert_eq!((dn, rp), (1, 1));
        }
    }
}
