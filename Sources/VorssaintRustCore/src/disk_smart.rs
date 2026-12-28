// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Disk capacity, NVMe SMART math, and filesystem labels mirroring `DiskSupport.swift`.

use std::slice;

const NVME_DATA_UNIT_BYTES: u64 = 512_000;

/// Writes `[free, used, purgeable]` into `out_triple` and sets `out_has_purgeable`.
/// Returns 1 when valid, 0 otherwise.
#[no_mangle]
pub unsafe extern "C" fn vrs_disk_capacity(
    total: u64,
    has_raw: u8,
    raw_free: u64,
    has_imp: u8,
    imp_free: u64,
    out_triple_ptr: *mut u64,
    out_has_purgeable_ptr: *mut u8,
) -> u8 {
    if out_triple_ptr.is_null() || out_has_purgeable_ptr.is_null() {
        return 0;
    }
    if total == 0 || (has_raw == 0 && has_imp == 0) {
        return 0;
    }
    let rf = if has_raw != 0 { raw_free } else { 0 };
    let im = if has_imp != 0 { imp_free } else { 0 };
    let free = rf.max(im).min(total);
    let physical_free = if has_raw != 0 { raw_free } else { free }.min(total);
    let out = slice::from_raw_parts_mut(out_triple_ptr, 3);
    out[0] = free;
    out[1] = total - physical_free;
    if has_raw != 0 && free > physical_free {
        *out_has_purgeable_ptr = 1;
        out[2] = free - physical_free;
    } else {
        *out_has_purgeable_ptr = 0;
        out[2] = 0;
    }
    1
}

#[no_mangle]
pub unsafe extern "C" fn vrs_disk_nvme_bytes(
    has_low: u8,
    low: u64,
    has_high: u8,
    high: u64,
    out_val_ptr: *mut u64,
) -> u8 {
    if has_low == 0 || out_val_ptr.is_null() {
        return 0;
    }
    let hi = if has_high != 0 { high } else { 0 };
    if hi > u32::MAX as u64 {
        return 0;
    }
    let units = match low.checked_add(hi << 32) {
        Some(v) => v,
        None => return 0,
    };
    match units.checked_mul(NVME_DATA_UNIT_BYTES) {
        Some(b) => {
            *out_val_ptr = b;
            1
        }
        None => 0,
    }
}

#[no_mangle]
pub unsafe extern "C" fn vrs_disk_smart_celsius(has_raw: u8, raw: u64, out_val_ptr: *mut f64) -> u8 {
    if has_raw == 0 || out_val_ptr.is_null() {
        return 0;
    }
    let v = raw as f64;
    if v > 150.0 {
        let c = v - 273.15;
        if (-40.0..=125.0).contains(&c) {
            *out_val_ptr = c;
            return 1;
        }
        return 0;
    }
    if (1.0..=125.0).contains(&v) {
        *out_val_ptr = v;
        return 1;
    }
    0
}

#[no_mangle]
pub extern "C" fn vrs_disk_health_percent(has_used: u8, used: u64) -> i64 {
    if has_used == 0 {
        return -1;
    }
    let clamped = used.min(i64::MAX as u64) as i64;
    (100 - clamped).clamp(0, 100)
}

#[no_mangle]
pub unsafe extern "C" fn vrs_disk_fs_label(
    type_ptr: *const u8,
    type_len: usize,
    name_ptr: *const u8,
    name_len: usize,
    out_ptr: *mut u8,
    out_cap: usize,
) -> usize {
    if type_ptr.is_null() || type_len == 0 || out_ptr.is_null() {
        return 0;
    }
    let raw_t = slice::from_raw_parts(type_ptr, type_len);
    let trimmed = {
        let mut s = 0;
        let mut e = raw_t.len();
        while s < e && raw_t[s].is_ascii_whitespace() { s += 1; }
        while e > s && raw_t[e - 1].is_ascii_whitespace() { e -= 1; }
        &raw_t[s..e]
    };
    if trimmed.is_empty() {
        return 0;
    }
    let lower: Vec<u8> = trimmed.iter().map(|b| b.to_ascii_lowercase()).collect();
    let static_label: Option<&[u8]> = match lower.as_slice() {
        b"apfs" => Some(b"APFS"),
        b"hfs" => Some(b"HFS+"),
        b"exfat" => Some(b"exFAT"),
        b"ntfs" => Some(b"NTFS"),
        b"cd9660" => Some(b"ISO 9660"),
        b"msdos" => {
            if !name_ptr.is_null() && name_len > 0 {
                let name = slice::from_raw_parts(name_ptr, name_len);
                if name.windows(2).any(|w| w == b"32") {
                    Some(b"FAT32")
                } else if name.windows(2).any(|w| w == b"16") {
                    Some(b"FAT16")
                } else if name.windows(2).any(|w| w == b"12") {
                    Some(b"FAT12")
                } else {
                    Some(b"FAT")
                }
            } else {
                Some(b"FAT")
            }
        }
        _ => None,
    };
    let out = slice::from_raw_parts_mut(out_ptr, out_cap);
    if let Some(lbl) = static_label {
        if lbl.len() > out_cap {
            return 0;
        }
        out[..lbl.len()].copy_from_slice(lbl);
        return lbl.len();
    }
    if !(2..=6).contains(&lower.len())
        || !lower.iter().all(|b| b.is_ascii_alphanumeric())
        || !lower.iter().any(|b| b.is_ascii_alphabetic())
    {
        return 0;
    }
    if lower.len() > out_cap {
        return 0;
    }
    for (i, b) in lower.iter().enumerate() {
        out[i] = b.to_ascii_uppercase();
    }
    lower.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capacity_nvme_smart_and_labels() {
        let mut tri = [0u64; 3];
        let mut hp = 0u8;
        unsafe {
            assert_eq!(vrs_disk_capacity(1000, 1, 200, 1, 350, tri.as_mut_ptr(), &mut hp), 1);
            assert_eq!(tri, [350, 800, 150]);
            assert_eq!(hp, 1);
            let mut nb = 0u64;
            assert_eq!(vrs_disk_nvme_bytes(1, 2, 0, 0, &mut nb), 1);
            assert_eq!(nb, 1_024_000);
            let mut c = 0.0f64;
            assert_eq!(vrs_disk_smart_celsius(1, 310, &mut c), 1);
            assert!((c - 36.85).abs() < 1e-6);
            assert_eq!(vrs_disk_health_percent(1, 7), 93);
            let mut buf = [0u8; 16];
            let n = vrs_disk_fs_label(b"msdos".as_ptr(), 5, b"MS-DOS (FAT32)".as_ptr(), 14, buf.as_mut_ptr(), 16);
            assert_eq!(&buf[..n], b"FAT32");
        }
    }
}
