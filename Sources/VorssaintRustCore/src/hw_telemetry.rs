// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 cGradying (AlloyBar personal fork; originally Vorssaint)

//! Direct macOS hardware telemetry via Mach, libproc, CoreFoundation, and IOKit.
//! Eliminates `/bin/ps` fork/exec for top-memory, caches Mach host port and
//! `IOAccelerator` service handle(s), and reads `PerformanceStatistics` /
//! `AppUsage` directly via CoreFoundation without Swift dictionary bridging.

use std::collections::HashMap;
use std::ffi::c_void;
use std::ptr;
use std::slice;
use std::sync::{Mutex, OnceLock};

const KERN_SUCCESS: i32 = 0;
const HOST_CPU_LOAD_INFO: i32 = 3;
const HOST_CPU_LOAD_INFO_COUNT: u32 = 4;
const PROCESSOR_CPU_LOAD_INFO: i32 = 2;
const CPU_STATE_MAX: usize = 4;
const RUSAGE_INFO_CURRENT: i32 = 6;
const K_IO_MAIN_PORT_DEFAULT: u32 = 0;
const K_CF_STRING_ENCODING_UTF8: u32 = 0x0800_0100;
const K_CF_NUMBER_SINT64_TYPE: isize = 4;
const K_CF_NUMBER_FLOAT64_TYPE: isize = 6;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct MachTimebaseInfo {
    numer: u32,
    denom: u32,
}

#[repr(C, align(8))]
struct RawRusageV6([u8; 464]);

impl RawRusageV6 {
    #[inline(always)]
    fn new() -> Self {
        Self([0u8; 464])
    }
    #[inline(always)]
    fn read_u64(&self, off: usize) -> u64 {
        let b: [u8; 8] = self.0[off..off + 8].try_into().unwrap();
        u64::from_ne_bytes(b)
    }
    #[inline(always)]
    fn user_time(&self) -> u64 {
        self.read_u64(16)
    }
    #[inline(always)]
    fn system_time(&self) -> u64 {
        self.read_u64(24)
    }
    #[inline(always)]
    fn phys_footprint(&self) -> u64 {
        self.read_u64(72)
    }
}

extern "C" {
    fn mach_host_self() -> u32;
    fn mach_task_self() -> u32;
    fn mach_timebase_info(info: *mut MachTimebaseInfo) -> i32;
    fn host_statistics(
        host_priv: u32,
        flavor: i32,
        host_info_out: *mut i32,
        host_info_out_cnt: *mut u32,
    ) -> i32;
    fn host_processor_info(
        host: u32,
        flavor: i32,
        out_processor_count: *mut u32,
        out_processor_info: *mut *mut i32,
        out_processor_info_cnt: *mut u32,
    ) -> i32;
    fn vm_deallocate(target_task: u32, address: usize, size: usize) -> i32;
    fn proc_listallpids(buffer: *mut c_void, buffersize: i32) -> i32;
    fn proc_pid_rusage(pid: i32, flavor: i32, buffer: *mut c_void) -> i32;
    fn proc_name(pid: i32, buffer: *mut c_void, buffersize: u32) -> i32;
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(cf: *const c_void);
    fn CFGetTypeID(cf: *const c_void) -> usize;
    fn CFDictionaryGetTypeID() -> usize;
    fn CFArrayGetTypeID() -> usize;
    fn CFNumberGetTypeID() -> usize;
    fn CFStringGetTypeID() -> usize;
    fn CFDictionaryGetValue(dict: *const c_void, key: *const c_void) -> *const c_void;
    fn CFArrayGetCount(array: *const c_void) -> isize;
    fn CFArrayGetValueAtIndex(array: *const c_void, idx: isize) -> *const c_void;
    fn CFNumberGetValue(number: *const c_void, the_type: isize, value_ptr: *mut c_void) -> u8;
    fn CFStringCreateWithBytesNoCopy(
        alloc: *const c_void,
        bytes: *const u8,
        num_bytes: isize,
        encoding: u32,
        is_external_representation: u8,
        contents_deallocator: *const c_void,
    ) -> *const c_void;
    fn CFStringGetCString(
        the_string: *const c_void,
        buffer: *mut u8,
        buffer_size: isize,
        encoding: u32,
    ) -> u8;
    static kCFAllocatorNull: *const c_void;
}

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOServiceMatching(name: *const u8) -> *mut c_void;
    fn IOServiceGetMatchingServices(
        main_port: u32,
        matching: *mut c_void,
        existing: *mut u32,
    ) -> i32;
    fn IOIteratorNext(iterator: u32) -> u32;
    fn IOObjectRelease(object: u32) -> i32;
    fn IORegistryEntryCreateCFProperty(
        entry: u32,
        key: *const c_void,
        allocator: *const c_void,
        options: u32,
    ) -> *const c_void;
    fn IORegistryEntryGetChildIterator(
        entry: u32,
        plane: *const u8,
        iterator: *mut u32,
    ) -> i32;
}

#[derive(Clone, Copy)]
struct StaticCFStr(usize);

unsafe fn make_static_cf_key(s: &'static [u8]) -> StaticCFStr {
    let cf = CFStringCreateWithBytesNoCopy(
        ptr::null(),
        s.as_ptr(),
        s.len() as isize,
        K_CF_STRING_ENCODING_UTF8,
        0,
        kCFAllocatorNull,
    );
    StaticCFStr(cf as usize)
}

#[inline]
unsafe fn host_port() -> u32 {
    static HOST: OnceLock<u32> = OnceLock::new();
    *HOST.get_or_init(|| mach_host_self())
}

#[inline]
unsafe fn timebase() -> MachTimebaseInfo {
    static TB: OnceLock<MachTimebaseInfo> = OnceLock::new();
    *TB.get_or_init(|| {
        let mut info = MachTimebaseInfo::default();
        if mach_timebase_info(&mut info) == KERN_SUCCESS && info.denom > 0 {
            info
        } else {
            MachTimebaseInfo { numer: 1, denom: 1 }
        }
    })
}

#[inline(always)]
fn mach_to_ns(ticks: u64, tb: MachTimebaseInfo) -> Option<u64> {
    if tb.denom == 0 {
        return None;
    }
    if tb.numer == tb.denom {
        return Some(ticks);
    }
    let wide = (ticks as u128).checked_mul(tb.numer as u128)? / (tb.denom as u128);
    u64::try_from(wide).ok()
}

/// Cached `IOAccelerator` service handles; refreshed automatically if a call fails.
struct AccelCache(Vec<u32>);

impl AccelCache {
    unsafe fn refresh(&mut self) {
        for svc in self.0.drain(..) {
            IOObjectRelease(svc);
        }
        let matching = IOServiceMatching(b"IOAccelerator\0".as_ptr());
        if matching.is_null() {
            return;
        }
        let mut iter: u32 = 0;
        if IOServiceGetMatchingServices(K_IO_MAIN_PORT_DEFAULT, matching, &mut iter) != KERN_SUCCESS {
            return;
        }
        loop {
            let entry = IOIteratorNext(iter);
            if entry == 0 {
                break;
            }
            self.0.push(entry);
        }
        IOObjectRelease(iter);
    }
}

fn accel_cache() -> &'static Mutex<AccelCache> {
    static CACHE: OnceLock<Mutex<AccelCache>> = OnceLock::new();
    CACHE.get_or_init(|| {
        let mut c = AccelCache(Vec::new());
        unsafe { c.refresh() };
        Mutex::new(c)
    })
}

#[inline]
unsafe fn cf_key_perf_stats() -> *const c_void {
    static K: OnceLock<StaticCFStr> = OnceLock::new();
    K.get_or_init(|| make_static_cf_key(b"PerformanceStatistics")).0 as *const c_void
}

#[inline]
unsafe fn cf_key_device_util() -> *const c_void {
    static K: OnceLock<StaticCFStr> = OnceLock::new();
    K.get_or_init(|| make_static_cf_key(b"Device Utilization %")).0 as *const c_void
}

#[inline]
unsafe fn cf_key_creator() -> *const c_void {
    static K: OnceLock<StaticCFStr> = OnceLock::new();
    K.get_or_init(|| make_static_cf_key(b"IOUserClientCreator")).0 as *const c_void
}

#[inline]
unsafe fn cf_key_app_usage() -> *const c_void {
    static K: OnceLock<StaticCFStr> = OnceLock::new();
    K.get_or_init(|| make_static_cf_key(b"AppUsage")).0 as *const c_void
}

#[inline]
unsafe fn cf_key_gpu_time() -> *const c_void {
    static K: OnceLock<StaticCFStr> = OnceLock::new();
    K.get_or_init(|| make_static_cf_key(b"accumulatedGPUTime")).0 as *const c_void
}

#[inline]
fn parse_creator_pid(buf: &[u8]) -> Option<i32> {
    if !buf.starts_with(b"pid ") {
        return None;
    }
    let mut pid: i32 = 0;
    let mut saw_digit = false;
    for &b in &buf[4..] {
        if !b.is_ascii_digit() {
            break;
        }
        saw_digit = true;
        pid = pid.checked_mul(10)?.checked_add((b - b'0') as i32)?;
    }
    if saw_digit && pid > 0 { Some(pid) } else { None }
}

/// Reads aggregate CPU load ticks (`busy = user + system + nice`, `total = busy + idle`).
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_cpu_aggregate(out_busy: *mut u64, out_total: *mut u64) -> u8 {
    if out_busy.is_null() || out_total.is_null() {
        return 0;
    }
    let mut info = [0u32; 4];
    let mut count = HOST_CPU_LOAD_INFO_COUNT;
    let kr = host_statistics(
        host_port(),
        HOST_CPU_LOAD_INFO,
        info.as_mut_ptr() as *mut i32,
        &mut count,
    );
    if kr != KERN_SUCCESS {
        return 0;
    }
    let busy = info[0] as u64 + info[1] as u64 + info[3] as u64;
    let total = busy + info[2] as u64;
    *out_busy = busy;
    *out_total = total;
    1
}

/// Reads per-core CPU ticks and optionally computes rollover-safe usage ratios
/// straight into flat buffers (`-1.0` sentinel for invalid/baseline core).
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_cpu_cores(
    prev_ticks_ptr: *const u32,
    prev_core_count: usize,
    has_prev: u8,
    core_cap: usize,
    out_ticks_ptr: *mut u32,
    out_usage_ptr: *mut f64,
) -> usize {
    if out_ticks_ptr.is_null() || out_usage_ptr.is_null() || core_cap == 0 {
        return 0;
    }
    let mut processors: u32 = 0;
    let mut info: *mut i32 = ptr::null_mut();
    let mut count: u32 = 0;
    let kr = host_processor_info(
        host_port(),
        PROCESSOR_CPU_LOAD_INFO,
        &mut processors,
        &mut info,
        &mut count,
    );
    if kr != KERN_SUCCESS || info.is_null() {
        return 0;
    }
    let proc_count = processors as usize;
    let available = (count as usize) / CPU_STATE_MAX;
    let n = proc_count.min(available).min(core_cap);
    let can_delta = has_prev != 0 && !prev_ticks_ptr.is_null() && prev_core_count == n;

    for i in 0..n {
        let base = i * CPU_STATE_MAX;
        let cur = [
            *info.add(base) as u32,
            *info.add(base + 1) as u32,
            *info.add(base + 2) as u32,
            *info.add(base + 3) as u32,
        ];
        *out_ticks_ptr.add(base) = cur[0];
        *out_ticks_ptr.add(base + 1) = cur[1];
        *out_ticks_ptr.add(base + 2) = cur[2];
        *out_ticks_ptr.add(base + 3) = cur[3];

        let mut usage = -1.0f64;
        if can_delta {
            let mut valid = true;
            let mut deltas = [0u64; 4];
            for k in 0..4 {
                let new_v = cur[k];
                let old_v = *prev_ticks_ptr.add(base + k);
                if new_v < old_v && old_v - new_v <= u32::MAX / 2 {
                    valid = false;
                    break;
                }
                deltas[k] = new_v.wrapping_sub(old_v) as u64;
            }
            if valid {
                let total = deltas[0] + deltas[1] + deltas[2] + deltas[3];
                if total > 0 {
                    usage = (total - deltas[2]) as f64 / total as f64;
                }
            }
        }
        *out_usage_ptr.add(i) = usage;
    }

    vm_deallocate(
        mach_task_self(),
        info as usize,
        (count as usize) * std::mem::size_of::<i32>(),
    );
    n
}

/// Reads GPU `"Device Utilization %"` directly from cached `IOAccelerator` handle(s)
/// using `CFDictionaryGetValue` / `CFNumberGetValue` (zero Swift dictionary bridge).
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_gpu_utilization(out_pct: *mut f64) -> u8 {
    if out_pct.is_null() {
        return 0;
    }
    let perf_key = cf_key_perf_stats();
    let util_key = cf_key_device_util();
    let dict_tid = CFDictionaryGetTypeID();
    let num_tid = CFNumberGetTypeID();

    let mut guard = match accel_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };

    for attempt in 0..2 {
        if guard.0.is_empty() || attempt == 1 {
            guard.refresh();
        }
        for &svc in &guard.0 {
            let prop = IORegistryEntryCreateCFProperty(svc, perf_key, ptr::null(), 0);
            if prop.is_null() {
                continue;
            }
            let mut found: Option<f64> = None;
            if CFGetTypeID(prop) == dict_tid {
                let val = CFDictionaryGetValue(prop, util_key);
                if !val.is_null() && CFGetTypeID(val) == num_tid {
                    let mut n: i64 = 0;
                    if CFNumberGetValue(val, K_CF_NUMBER_SINT64_TYPE, &mut n as *mut i64 as *mut c_void) != 0 {
                        found = Some((n as f64) / 100.0);
                    } else {
                        let mut f: f64 = 0.0;
                        if CFNumberGetValue(val, K_CF_NUMBER_FLOAT64_TYPE, &mut f as *mut f64 as *mut c_void) != 0 {
                            found = Some(f / 100.0);
                        }
                    }
                }
            }
            CFRelease(prop);
            if let Some(pct) = found {
                *out_pct = pct;
                return 1;
            }
        }
    }
    0
}

/// Sums `accumulatedGPUTime` per PID directly from cached `IOAccelerator` user clients.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_gpu_time_per_pid(
    out_pids: *mut i32,
    out_ns: *mut f64,
    cap: usize,
) -> usize {
    if out_pids.is_null() || out_ns.is_null() || cap == 0 {
        return 0;
    }
    let creator_key = cf_key_creator();
    let app_usage_key = cf_key_app_usage();
    let gpu_time_key = cf_key_gpu_time();
    let str_tid = CFStringGetTypeID();
    let arr_tid = CFArrayGetTypeID();
    let dict_tid = CFDictionaryGetTypeID();
    let num_tid = CFNumberGetTypeID();

    let mut guard = match accel_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    if guard.0.is_empty() {
        guard.refresh();
    }

    let mut totals: HashMap<i32, f64> = HashMap::with_capacity(64);
    let mut cbuf = [0u8; 128];

    for &svc in &guard.0 {
        let mut clients: u32 = 0;
        if IORegistryEntryGetChildIterator(svc, b"IOService\0".as_ptr(), &mut clients) != KERN_SUCCESS {
            continue;
        }
        loop {
            let client = IOIteratorNext(clients);
            if client == 0 {
                break;
            }
            let creator = IORegistryEntryCreateCFProperty(client, creator_key, ptr::null(), 0);
            let pid = if !creator.is_null() {
                let p = if CFGetTypeID(creator) == str_tid
                    && CFStringGetCString(creator, cbuf.as_mut_ptr(), cbuf.len() as isize, K_CF_STRING_ENCODING_UTF8) != 0
                {
                    let len = cbuf.iter().position(|&b| b == 0).unwrap_or(cbuf.len());
                    parse_creator_pid(&cbuf[..len])
                } else {
                    None
                };
                CFRelease(creator);
                p
            } else {
                None
            };

            if let Some(pid) = pid {
                let usage = IORegistryEntryCreateCFProperty(client, app_usage_key, ptr::null(), 0);
                if !usage.is_null() {
                    if CFGetTypeID(usage) == arr_tid {
                        let count = CFArrayGetCount(usage);
                        let mut sum = 0.0f64;
                        for idx in 0..count {
                            let entry = CFArrayGetValueAtIndex(usage, idx);
                            if entry.is_null() || CFGetTypeID(entry) != dict_tid {
                                continue;
                            }
                            let t = CFDictionaryGetValue(entry, gpu_time_key);
                            if t.is_null() || CFGetTypeID(t) != num_tid {
                                continue;
                            }
                            let mut f: f64 = 0.0;
                            if CFNumberGetValue(t, K_CF_NUMBER_FLOAT64_TYPE, &mut f as *mut f64 as *mut c_void) != 0 {
                                sum += f;
                            } else {
                                let mut iv: i64 = 0;
                                if CFNumberGetValue(t, K_CF_NUMBER_SINT64_TYPE, &mut iv as *mut i64 as *mut c_void) != 0 {
                                    sum += iv as f64;
                                }
                            }
                        }
                        if sum > 0.0 {
                            *totals.entry(pid).or_insert(0.0) += sum;
                        }
                    }
                    CFRelease(usage);
                }
            }
            IOObjectRelease(client);
        }
        IOObjectRelease(clients);
    }

    let mut written = 0usize;
    for (pid, ns) in totals {
        if written >= cap {
            break;
        }
        *out_pids.add(written) = pid;
        *out_ns.add(written) = ns;
        written += 1;
    }
    written
}

/// Collects cumulative CPU nanoseconds (user + system) for all visible PIDs via
/// `proc_listallpids` + `proc_pid_rusage` in one crossing.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_cpu_all(
    out_pids: *mut i32,
    out_ns: *mut u64,
    cap: usize,
) -> usize {
    if out_pids.is_null() || out_ns.is_null() || cap == 0 {
        return 0;
    }
    let tb = timebase();
    let est = proc_listallpids(ptr::null_mut(), 0).max(1) as usize;
    let mut pids = vec![0i32; est + 64];
    let byte_len = (pids.len() * std::mem::size_of::<i32>()) as i32;
    let count = proc_listallpids(pids.as_mut_ptr() as *mut c_void, byte_len);
    if count <= 0 {
        return 0;
    }
    let n = (count as usize).min(pids.len());
    let mut info = RawRusageV6::new();
    let mut written = 0usize;
    for &pid in &pids[..n] {
        if pid <= 0 || written >= cap {
            continue;
        }
        if proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, info.0.as_mut_ptr() as *mut c_void) != 0 {
            continue;
        }
        let total = match info.user_time().checked_add(info.system_time()) {
            Some(v) => v,
            None => continue,
        };
        if let Some(ns) = mach_to_ns(total, tb) {
            *out_pids.add(written) = pid;
            *out_ns.add(written) = ns;
            written += 1;
        }
    }
    written
}

/// Returns top-`limit` processes by kernel physical footprint (`ri_phys_footprint`),
/// completely eliminating the `/bin/ps` fork/exec + text parsing overhead.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_top_memory(
    limit: usize,
    out_pids: *mut i32,
    out_bytes: *mut u64,
    cap: usize,
) -> usize {
    let want = limit.min(cap);
    if out_pids.is_null() || out_bytes.is_null() || want == 0 {
        return 0;
    }
    let est = proc_listallpids(ptr::null_mut(), 0).max(1) as usize;
    let mut pids = vec![0i32; est + 64];
    let byte_len = (pids.len() * std::mem::size_of::<i32>()) as i32;
    let count = proc_listallpids(pids.as_mut_ptr() as *mut c_void, byte_len);
    if count <= 0 {
        return 0;
    }
    let n = (count as usize).min(pids.len());
    let mut rows: Vec<(i32, u64)> = Vec::with_capacity(n);
    let mut info = RawRusageV6::new();
    for &pid in &pids[..n] {
        if pid <= 0 {
            continue;
        }
        if proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, info.0.as_mut_ptr() as *mut c_void) != 0 {
            continue;
        }
        let fp = info.phys_footprint();
        if fp > 0 {
            rows.push((pid, fp));
        }
    }
    if rows.len() > want {
        rows.select_nth_unstable_by(want - 1, |a, b| b.1.cmp(&a.1));
        rows.truncate(want);
    }
    rows.sort_unstable_by(|a, b| b.1.cmp(&a.1));
    for (i, &(pid, fp)) in rows.iter().enumerate() {
        *out_pids.add(i) = pid;
        *out_bytes.add(i) = fp;
    }
    rows.len()
}

/// Copies the kernel process name (`proc_name`) into `out_ptr` for top-K fallback labels.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_name(pid: i32, out_ptr: *mut u8, cap: usize) -> usize {
    if pid <= 0 || out_ptr.is_null() || cap == 0 {
        return 0;
    }
    let wrote = proc_name(pid, out_ptr as *mut c_void, cap as u32);
    if wrote <= 0 {
        return 0;
    }
    let buf = slice::from_raw_parts(out_ptr, (wrote as usize).min(cap));
    buf.iter().position(|&b| b == 0).unwrap_or(buf.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_live_hw_reads() {
        unsafe {
            let mut busy = 0u64;
            let mut total = 0u64;
            assert_eq!(vrs_hw_cpu_aggregate(&mut busy, &mut total), 1);
            assert!(total > 0 && busy <= total);

            let mut ticks = [0u32; 64 * 4];
            let mut usage = [0.0f64; 64];
            let cores = vrs_hw_cpu_cores(ptr::null(), 0, 0, 64, ticks.as_mut_ptr(), usage.as_mut_ptr());
            assert!(cores > 0);
            let cores2 = vrs_hw_cpu_cores(ticks.as_ptr(), cores, 1, 64, ticks.as_mut_ptr(), usage.as_mut_ptr());
            assert_eq!(cores, cores2);

            let mut mem_pids = [0i32; 8];
            let mut mem_bytes = [0u64; 8];
            let top = vrs_hw_proc_top_memory(8, mem_pids.as_mut_ptr(), mem_bytes.as_mut_ptr(), 8);
            assert!(top > 0);
            for w in mem_bytes[..top].windows(2) {
                assert!(w[0] >= w[1]);
            }

            let mut cpu_pids = [0i32; 2048];
            let mut cpu_ns = [0u64; 2048];
            let cn = vrs_hw_proc_cpu_all(cpu_pids.as_mut_ptr(), cpu_ns.as_mut_ptr(), 2048);
            assert!(cn > 0);

            assert_eq!(parse_creator_pid(b"pid 437, WindowServer"), Some(437));
            assert_eq!(parse_creator_pid(b"bad"), None);
        }
    }
}
