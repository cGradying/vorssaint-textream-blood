// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Numeric-aware application version comparison mirroring `AppUpdatesSupport.swift`.

use std::cmp::Ordering;
use std::slice;

fn version_core_slice(raw: &[u8]) -> &[u8] {
    let mut s = 0usize;
    let mut e = raw.len();
    while s < e && raw[s].is_ascii_whitespace() { s += 1; }
    while e > s && raw[e - 1].is_ascii_whitespace() { e -= 1; }
    let mut t = &raw[s..e];
    if t.len() >= 2 && (t[0] == b'v' || t[0] == b'V') && t[1].is_ascii_digit() {
        t = &t[1..];
    }
    if let Some(pos) = t.iter().position(|&b| b == b',') {
        &t[..pos]
    } else {
        t
    }
}

fn strip_leading_zeros(s: &[u8]) -> &[u8] {
    let mut i = 0;
    while i < s.len() && s[i] == b'0' {
        i += 1;
    }
    &s[i..]
}

fn cmp_digits(lhs: &[u8], rhs: &[u8]) -> Ordering {
    let a = strip_leading_zeros(lhs);
    let b = strip_leading_zeros(rhs);
    match a.len().cmp(&b.len()) {
        Ordering::Equal => a.cmp(b),
        other => other,
    }
}

fn split_alnum_parts(v: &[u8]) -> Vec<&[u8]> {
    let mut parts = Vec::new();
    let mut i = 0;
    while i < v.len() {
        while i < v.len() && !v[i].is_ascii_alphanumeric() { i += 1; }
        let start = i;
        while i < v.len() && v[i].is_ascii_alphanumeric() { i += 1; }
        if i > start {
            parts.push(&v[start..i]);
        }
    }
    parts
}

fn split_runs(s: &[u8]) -> Vec<&[u8]> {
    let mut runs = Vec::new();
    let mut i = 0;
    while i < s.len() {
        let is_dig = s[i].is_ascii_digit();
        let start = i;
        while i < s.len() && s[i].is_ascii_digit() == is_dig {
            i += 1;
        }
        runs.push(&s[start..i]);
    }
    runs
}

fn cmp_part(lhs: &[u8], rhs: &[u8]) -> Ordering {
    let l_dig = !lhs.is_empty() && lhs.iter().all(|b| b.is_ascii_digit());
    let r_dig = !rhs.is_empty() && rhs.iter().all(|b| b.is_ascii_digit());
    if l_dig && r_dig {
        return cmp_digits(lhs, rhs);
    }
    if lhs.is_empty() {
        return if r_dig && strip_leading_zeros(rhs).is_empty() {
            Ordering::Equal
        } else {
            Ordering::Less
        };
    }
    if rhs.is_empty() {
        return if l_dig && strip_leading_zeros(lhs).is_empty() {
            Ordering::Equal
        } else {
            Ordering::Greater
        };
    }
    if lhs == rhs {
        return Ordering::Equal;
    }
    let l_num_len = lhs.iter().take_while(|b| b.is_ascii_digit()).count();
    let r_num_len = rhs.iter().take_while(|b| b.is_ascii_digit()).count();
    if (l_num_len == 0) != (r_num_len == 0) {
        return if l_num_len == 0 { Ordering::Less } else { Ordering::Greater };
    }
    if l_num_len > 0 {
        let nc = cmp_digits(&lhs[..l_num_len], &rhs[..r_num_len]);
        if nc != Ordering::Equal {
            return nc;
        }
        let l_bare = l_num_len == lhs.len();
        let r_bare = r_num_len == rhs.len();
        if l_bare != r_bare {
            return if l_bare { Ordering::Greater } else { Ordering::Less };
        }
    }
    let l_lo: Vec<u8> = lhs.iter().map(|b| b.to_ascii_lowercase()).collect();
    let r_lo: Vec<u8> = rhs.iter().map(|b| b.to_ascii_lowercase()).collect();
    if l_lo == r_lo {
        return Ordering::Equal;
    }
    let l_runs = split_runs(&l_lo);
    let r_runs = split_runs(&r_lo);
    for (a, b) in l_runs.iter().zip(r_runs.iter()) {
        if a != b {
            if a[0].is_ascii_digit() && b[0].is_ascii_digit() {
                let nc = cmp_digits(a, b);
                if nc != Ordering::Equal {
                    return nc;
                }
            } else {
                return a.cmp(b);
            }
        }
    }
    l_runs.len().cmp(&r_runs.len())
}

fn cmp_versions(lhs: &[u8], rhs: &[u8]) -> i32 {
    let lp = split_alnum_parts(lhs);
    let rp = split_alnum_parts(rhs);
    let max_len = lp.len().max(rp.len());
    for i in 0..max_len {
        let a = lp.get(i).copied().unwrap_or(b"");
        let b = rp.get(i).copied().unwrap_or(b"");
        match cmp_part(a, b) {
            Ordering::Less => return -1,
            Ordering::Greater => return 1,
            Ordering::Equal => {}
        }
    }
    0
}

#[no_mangle]
pub unsafe extern "C" fn vrs_appupd_is_uncomparable(raw_ptr: *const u8, raw_len: usize) -> u8 {
    if raw_ptr.is_null() || raw_len == 0 {
        return 1;
    }
    let raw = slice::from_raw_parts(raw_ptr, raw_len);
    let core = version_core_slice(raw);
    if core.is_empty() || core.eq_ignore_ascii_case(b"latest") {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn vrs_appupd_compare(
    lhs_ptr: *const u8,
    lhs_len: usize,
    rhs_ptr: *const u8,
    rhs_len: usize,
) -> i32 {
    let lhs = if lhs_ptr.is_null() || lhs_len == 0 { b"".as_slice() } else { slice::from_raw_parts(lhs_ptr, lhs_len) };
    let rhs = if rhs_ptr.is_null() || rhs_len == 0 { b"".as_slice() } else { slice::from_raw_parts(rhs_ptr, rhs_len) };
    cmp_versions(lhs, rhs)
}

#[no_mangle]
pub unsafe extern "C" fn vrs_appupd_is_newer(
    cand_ptr: *const u8,
    cand_len: usize,
    inst_ptr: *const u8,
    inst_len: usize,
) -> u8 {
    let cand = if cand_ptr.is_null() || cand_len == 0 { b"".as_slice() } else { slice::from_raw_parts(cand_ptr, cand_len) };
    let inst = if inst_ptr.is_null() || inst_len == 0 { b"".as_slice() } else { slice::from_raw_parts(inst_ptr, inst_len) };
    if cmp_versions(version_core_slice(cand), version_core_slice(inst)) > 0 { 1 } else { 0 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn handles_cask_commas_leading_zeros_and_beta_runs() {
        unsafe {
            assert_eq!(vrs_appupd_is_newer(b"3.5.263,999".as_ptr(), 11, b"v3.5.262,111".as_ptr(), 12), 1);
            assert_eq!(vrs_appupd_compare(b"1.2".as_ptr(), 3, b"1.2.0".as_ptr(), 5), 0);
            assert_eq!(vrs_appupd_compare(b"1.0beta10".as_ptr(), 9, b"1.0beta9".as_ptr(), 8), 1);
            assert_eq!(vrs_appupd_compare(b"10".as_ptr(), 2, b"9a".as_ptr(), 2), 1);
            assert_eq!(vrs_appupd_compare(b"5".as_ptr(), 1, b"5beta".as_ptr(), 5), 1);
            assert_eq!(vrs_appupd_is_uncomparable(b"latest".as_ptr(), 6), 1);
            assert_eq!(vrs_appupd_is_uncomparable(b"1.0".as_ptr(), 3), 0);
        }
    }
}
