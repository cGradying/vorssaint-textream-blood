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
    #[inline(always)]
    fn proc_start_abstime(&self) -> u64 {
        self.read_u64(80)
    }
}

extern "C" {
    fn mach_host_self() -> u32;
    fn mach_task_self() -> u32;
    fn mach_absolute_time() -> u64;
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
    fn sysctl(
        name: *const i32,
        namelen: u32,
        oldp: *mut c_void,
        oldlenp: *mut usize,
        newp: *const c_void,
        newlen: usize,
    ) -> i32;
    fn if_indextoname(ifindex: u32, ifname: *mut u8) -> *mut u8;
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(cf: *const c_void);
    fn CFGetTypeID(cf: *const c_void) -> usize;
    fn CFDictionaryGetTypeID() -> usize;
    fn CFArrayGetTypeID() -> usize;
    fn CFNumberGetTypeID() -> usize;
    fn CFBooleanGetTypeID() -> usize;
    fn CFBooleanGetValue(boolean: *const c_void) -> u8;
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
    fn IOServiceGetMatchingService(main_port: u32, matching: *mut c_void) -> u32;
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
unsafe fn cf_key_gpu_core_count() -> *const c_void {
    static K: OnceLock<StaticCFStr> = OnceLock::new();
    K.get_or_init(|| make_static_cf_key(b"gpu-core-count")).0 as *const c_void
}

/// Reads the hardware GPU core count (`"gpu-core-count"`) directly from the
/// cached `IOAccelerator` handle (returns `0` when unavailable).
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_gpu_core_count() -> u32 {
    let key = cf_key_gpu_core_count();
    let num_tid = CFNumberGetTypeID();
    let mut guard = match accel_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    if guard.0.is_empty() {
        guard.refresh();
    }
    for &svc in &guard.0 {
        let prop = IORegistryEntryCreateCFProperty(svc, key, ptr::null(), 0);
        if prop.is_null() {
            continue;
        }
        let mut cores: u32 = 0;
        if CFGetTypeID(prop) == num_tid {
            let mut n: i64 = 0;
            if CFNumberGetValue(prop, K_CF_NUMBER_SINT64_TYPE, &mut n as *mut i64 as *mut c_void) != 0
                && n > 0
                && n <= 256
            {
                cores = n as u32;
            }
        }
        CFRelease(prop);
        if cores > 0 {
            return cores;
        }
    }
    0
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

// MARK: - Stateful monotonic CPU & GPU process delta engines

struct CpuDeltaCache {
    time_ns: u64,
    samples: HashMap<i32, (u64, u64)>, // pid -> (cpu_ns, proc_start_abstime)
    pid_buf: Vec<i32>,
}

impl CpuDeltaCache {
    fn new() -> Self {
        Self {
            time_ns: 0,
            samples: HashMap::with_capacity(1024),
            pid_buf: Vec::with_capacity(1024),
        }
    }
}

fn cpu_delta_cache() -> &'static Mutex<CpuDeltaCache> {
    static CACHE: OnceLock<Mutex<CpuDeltaCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(CpuDeltaCache::new()))
}

struct GpuDeltaCache {
    time_ns: u64,
    samples: HashMap<i32, f64>, // pid -> accumulatedGPUTime ns
}

impl GpuDeltaCache {
    fn new() -> Self {
        Self {
            time_ns: 0,
            samples: HashMap::with_capacity(128),
        }
    }
}

fn gpu_delta_cache() -> &'static Mutex<GpuDeltaCache> {
    static CACHE: OnceLock<Mutex<GpuDeltaCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(GpuDeltaCache::new()))
}

#[inline]
unsafe fn now_monotonic_ns() -> u64 {
    let tb = timebase();
    mach_to_ns(mach_absolute_time(), tb).unwrap_or(0)
}

unsafe fn fill_cpu_map(pid_buf: &mut Vec<i32>, out: &mut HashMap<i32, (u64, u64)>) {
    let tb = timebase();
    let est = proc_listallpids(ptr::null_mut(), 0).max(1) as usize;
    let needed = est + 64;
    if pid_buf.len() < needed {
        pid_buf.resize(needed, 0);
    }
    let byte_len = (pid_buf.len() * std::mem::size_of::<i32>()) as i32;
    let count = proc_listallpids(pid_buf.as_mut_ptr() as *mut c_void, byte_len);
    out.clear();
    if count <= 0 {
        return;
    }
    let n = (count as usize).min(pid_buf.len());
    let mut info = RawRusageV6::new();
    for &pid in &pid_buf[..n] {
        if pid <= 0 {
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
            out.insert(pid, (ns, info.proc_start_abstime()));
        }
    }
}

unsafe fn fill_gpu_map(totals: &mut HashMap<i32, f64>) -> bool {
    totals.clear();
    let creator_key = cf_key_creator();
    let app_usage_key = cf_key_app_usage();
    let gpu_time_key = cf_key_gpu_time();
    let str_tid = CFStringGetTypeID();
    let arr_tid = CFArrayGetTypeID();
    let dict_tid = CFDictionaryGetTypeID();
    let num_tid = CFNumberGetTypeID();

    let mut guard = match accel_cache().lock() {
        Ok(g) => g,
        Err(_) => return false,
    };
    if guard.0.is_empty() {
        guard.refresh();
    }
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
    true
}

/// Primes the monotonic per-PID CPU baseline inside Rust (`< 0.5 ms` on M5)
/// so opening "Apps using CPU" produces real deltas immediately.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_cpu_prime() -> u8 {
    let mut guard = match cpu_delta_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    let CpuDeltaCache {
        ref mut time_ns,
        ref mut samples,
        ref mut pid_buf,
    } = *guard;
    let now = now_monotonic_ns();
    if now == 0 {
        return 0;
    }
    fill_cpu_map(pid_buf, samples);
    *time_ns = now;
    if samples.is_empty() { 0 } else { 1 }
}

/// Computes per-PID CPU% delta directly in Rust against the cached monotonic
/// baseline, checks PID reuse via `ri_proc_start_abstime`, partially sorts
/// top-`limit` rows in O(N), and avoids allocating a Swift dictionary.
/// `*out_primed` is set to `1` when no valid baseline existed and this call
/// only primed it (returning `0`).
/// `*out_too_soon` is set to `1` when `now - prev < min_elapsed_ns`.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_cpu_delta_top(
    limit: usize,
    min_pct: f64,
    processor_count: u32,
    min_elapsed_ns: u64,
    max_age_ns: u64,
    out_pids: *mut i32,
    out_pcts: *mut f64,
    out_starts: *mut u64,
    out_primed: *mut u8,
    out_too_soon: *mut u8,
    cap: usize,
) -> usize {
    if !out_primed.is_null() {
        *out_primed = 0;
    }
    if !out_too_soon.is_null() {
        *out_too_soon = 0;
    }
    let want = limit.min(cap);
    if out_pids.is_null() || out_pcts.is_null() || want == 0 || processor_count == 0 {
        return 0;
    }
    let mut guard = match cpu_delta_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    let now = now_monotonic_ns();
    if now == 0 {
        return 0;
    }
    if guard.time_ns > 0 && now >= guard.time_ns && (now - guard.time_ns) < min_elapsed_ns {
        if !out_too_soon.is_null() {
            *out_too_soon = 1;
        }
        return 0;
    }
    let prev_time = guard.time_ns;
    let mut current: HashMap<i32, (u64, u64)> = HashMap::with_capacity(guard.samples.len().max(512));
    fill_cpu_map(&mut guard.pid_buf, &mut current);
    let prev_map = std::mem::replace(&mut guard.samples, current);
    guard.time_ns = now;

    if prev_time == 0 || now <= prev_time || (now - prev_time) > max_age_ns || prev_map.is_empty() {
        if !out_primed.is_null() {
            *out_primed = 1;
        }
        return 0;
    }

    let elapsed_ns = (now - prev_time) as f64;
    let cores_f = processor_count as f64;
    let mut rows: Vec<(i32, f64, u64)> = Vec::with_capacity(128);
    for (&pid, &(cur_ns, cur_start)) in &guard.samples {
        if let Some(&(prev_ns, prev_start)) = prev_map.get(&pid) {
            if prev_start != 0 && cur_start != 0 && prev_start != cur_start {
                continue;
            }
            if cur_ns <= prev_ns {
                continue;
            }
            let pct = ((cur_ns - prev_ns) as f64 / elapsed_ns) * 100.0;
            let clamped = if pct > cores_f * 100.0 { cores_f * 100.0 } else { pct };
            if clamped >= min_pct {
                rows.push((pid, clamped, cur_start));
            }
        }
    }
    if rows.len() > want {
        rows.select_nth_unstable_by(want - 1, |a, b| b.1.total_cmp(&a.1));
        rows.truncate(want);
    }
    rows.sort_unstable_by(|a, b| b.1.total_cmp(&a.1));
    for (i, &(pid, pct, start)) in rows.iter().enumerate() {
        *out_pids.add(i) = pid;
        *out_pcts.add(i) = pct;
        if !out_starts.is_null() {
            *out_starts.add(i) = start;
        }
    }
    rows.len()
}

/// Primes the monotonic per-PID GPU baseline inside Rust.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_gpu_prime() -> u8 {
    let mut guard = match gpu_delta_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    let now = now_monotonic_ns();
    if now == 0 {
        return 0;
    }
    let ok = fill_gpu_map(&mut guard.samples);
    if !ok {
        return 0;
    }
    guard.time_ns = now;
    1
}

/// Computes per-PID GPU% delta directly in Rust against the cached monotonic baseline.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_proc_gpu_delta_top(
    limit: usize,
    min_pct: f64,
    min_elapsed_ns: u64,
    max_age_ns: u64,
    out_pids: *mut i32,
    out_pcts: *mut f64,
    out_primed: *mut u8,
    out_too_soon: *mut u8,
    cap: usize,
) -> usize {
    if !out_primed.is_null() {
        *out_primed = 0;
    }
    if !out_too_soon.is_null() {
        *out_too_soon = 0;
    }
    let want = limit.min(cap);
    if out_pids.is_null() || out_pcts.is_null() || want == 0 {
        return 0;
    }
    let mut guard = match gpu_delta_cache().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    let now = now_monotonic_ns();
    if now == 0 {
        return 0;
    }
    if guard.time_ns > 0 && now >= guard.time_ns && (now - guard.time_ns) < min_elapsed_ns {
        if !out_too_soon.is_null() {
            *out_too_soon = 1;
        }
        return 0;
    }
    let prev_time = guard.time_ns;
    let mut current: HashMap<i32, f64> = HashMap::with_capacity(guard.samples.len().max(64));
    if !fill_gpu_map(&mut current) {
        return 0;
    }
    let prev_map = std::mem::replace(&mut guard.samples, current);
    guard.time_ns = now;

    if prev_time == 0 || now <= prev_time || (now - prev_time) > max_age_ns {
        if !out_primed.is_null() {
            *out_primed = 1;
        }
        return 0;
    }
    let elapsed_ns = (now - prev_time) as f64;
    let mut rows: Vec<(i32, f64)> = Vec::with_capacity(32);
    for (&pid, &cur_ns) in &guard.samples {
        if let Some(&prev_ns) = prev_map.get(&pid) {
            if cur_ns > prev_ns {
                let pct = ((cur_ns - prev_ns) / elapsed_ns * 100.0).min(100.0);
                if pct >= min_pct {
                    rows.push((pid, pct));
                }
            }
        }
    }
    if rows.len() > want {
        rows.select_nth_unstable_by(want - 1, |a, b| b.1.total_cmp(&a.1));
        rows.truncate(want);
    }
    rows.sort_unstable_by(|a, b| b.1.total_cmp(&a.1));
    for (i, &(pid, pct)) in rows.iter().enumerate() {
        *out_pids.add(i) = pid;
        *out_pcts.add(i) = pct;
    }
    rows.len()
}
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

// MARK: - Network counters (`NET_RT_IFLIST2`, reusable buffer)

/// Reads 64-bit interface byte counters via `NET_RT_IFLIST2` using a cached
/// heap buffer so repeated sampling ticks do zero buffer reallocations.
/// Writes NUL-padded 16-byte names into `out_names` and `(rx, tx)` pairs into
/// `out_rx`/`out_tx`. Returns interface count.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_net_counters(
    out_names: *mut u8,
    out_rx: *mut u64,
    out_tx: *mut u64,
    cap: usize,
) -> usize {
    if out_names.is_null() || out_rx.is_null() || out_tx.is_null() || cap == 0 {
        return 0;
    }
    static NET_BUF: OnceLock<Mutex<(Vec<u8>, HashMap<u32, [u8; 16]>)>> = OnceLock::new();
    let mutex = NET_BUF.get_or_init(|| Mutex::new((Vec::with_capacity(8192), HashMap::with_capacity(32))));
    let mut guard = match mutex.lock() {
        Ok(b) => b,
        Err(_) => return 0,
    };
    let (ref mut buf, ref mut if_names) = *guard;
    let mib: [i32; 6] = [4, 17, 0, 0, 6, 0]; // CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0
    if buf.len() < 8192 {
        buf.resize(8192, 0);
    }
    let mut actual = buf.len();
    if sysctl(mib.as_ptr(), 6, buf.as_mut_ptr() as *mut c_void, &mut actual, ptr::null(), 0) != 0 {
        let mut length: usize = 0;
        if sysctl(mib.as_ptr(), 6, ptr::null_mut(), &mut length, ptr::null(), 0) != 0 || length == 0 {
            return 0;
        }
        buf.resize(length + 512, 0);
        actual = buf.len();
        if sysctl(mib.as_ptr(), 6, buf.as_mut_ptr() as *mut c_void, &mut actual, ptr::null(), 0) != 0 {
            return 0;
        }
    }
    let mut offset = 0usize;
    let mut written = 0usize;
    while offset + 112 <= actual && written < cap {
        let msg_len = u16::from_ne_bytes([buf[offset], buf[offset + 1]]) as usize;
        if msg_len == 0 || offset + msg_len > actual {
            break;
        }
        let msg_type = buf[offset + 3];
        if msg_type == 18 && offset + 160 <= actual {
            // RTM_IFINFO2
            let if_index = u16::from_ne_bytes([buf[offset + 12], buf[offset + 13]]) as u32;
            let cached = match if_names.get(&if_index) {
                Some(n) => Some(*n),
                None => {
                    let mut name_buf = [0u8; 16];
                    if !if_indextoname(if_index, name_buf.as_mut_ptr()).is_null() {
                        if_names.insert(if_index, name_buf);
                        Some(name_buf)
                    } else {
                        None
                    }
                }
            };
            if let Some(name_buf) = cached {
                let ib = u64::from_ne_bytes(buf[offset + 96..offset + 104].try_into().unwrap());
                let ob = u64::from_ne_bytes(buf[offset + 104..offset + 112].try_into().unwrap());
                let dst = out_names.add(written * 16);
                ptr::copy_nonoverlapping(name_buf.as_ptr(), dst, 16);
                *out_rx.add(written) = ib;
                *out_tx.add(written) = ob;
                written += 1;
            }
        }
        offset += msg_len;
    }
    written
}

// MARK: - Disk IO counters (cached `IOBlockStorageDriver` / `IOMedia` stats)

#[inline]
unsafe fn cf_read_u64(dict: *const c_void, key: *const c_void, num_tid: usize) -> Option<u64> {
    let val = CFDictionaryGetValue(dict, key);
    if val.is_null() || CFGetTypeID(val) != num_tid {
        return None;
    }
    let mut iv: i64 = 0;
    if CFNumberGetValue(val, K_CF_NUMBER_SINT64_TYPE, &mut iv as *mut i64 as *mut c_void) != 0 && iv >= 0 {
        return Some(iv as u64);
    }
    let mut fv: f64 = 0.0;
    if CFNumberGetValue(val, K_CF_NUMBER_FLOAT64_TYPE, &mut fv as *mut f64 as *mut c_void) != 0 && fv >= 0.0 {
        return Some(fv as u64);
    }
    None
}

#[inline]
unsafe fn cf_read_i64(dict: *const c_void, key: *const c_void, num_tid: usize) -> Option<i64> {
    let val = CFDictionaryGetValue(dict, key);
    if val.is_null() || CFGetTypeID(val) != num_tid {
        return None;
    }
    let mut iv: i64 = 0;
    if CFNumberGetValue(val, K_CF_NUMBER_SINT64_TYPE, &mut iv as *mut i64 as *mut c_void) != 0 {
        return Some(iv);
    }
    None
}

#[inline]
unsafe fn cf_read_bool(dict: *const c_void, key: *const c_void, bool_tid: usize) -> Option<bool> {
    let val = CFDictionaryGetValue(dict, key);
    if val.is_null() || CFGetTypeID(val) != bool_tid {
        return None;
    }
    Some(CFBooleanGetValue(val) != 0)
}

#[inline]
fn is_whole_disk_bsd(name: &[u8]) -> bool {
    if !name.starts_with(b"disk") || name.len() <= 4 {
        return false;
    }
    name[4..].iter().all(|b| b.is_ascii_digit())
}

/// Reads cumulative `(read, write)` byte counters for whole disks directly from
/// cached `IOBlockStorageDriver` / `IOMedia` services via CoreFoundation.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_disk_io_counters(
    out_names: *mut u8,
    out_read: *mut u64,
    out_write: *mut u64,
    cap: usize,
) -> usize {
    if out_names.is_null() || out_read.is_null() || out_write.is_null() || cap == 0 {
        return 0;
    }
    static K_STATS: OnceLock<StaticCFStr> = OnceLock::new();
    static K_READ: OnceLock<StaticCFStr> = OnceLock::new();
    static K_WRITE: OnceLock<StaticCFStr> = OnceLock::new();
    static K_BSD: OnceLock<StaticCFStr> = OnceLock::new();
    let k_stats = K_STATS.get_or_init(|| make_static_cf_key(b"Statistics")).0 as *const c_void;
    let k_read = K_READ.get_or_init(|| make_static_cf_key(b"Bytes (Read)")).0 as *const c_void;
    let k_write = K_WRITE.get_or_init(|| make_static_cf_key(b"Bytes (Write)")).0 as *const c_void;
    let k_bsd = K_BSD.get_or_init(|| make_static_cf_key(b"BSD Name")).0 as *const c_void;
    let dict_tid = CFDictionaryGetTypeID();
    let num_tid = CFNumberGetTypeID();
    let str_tid = CFStringGetTypeID();

    static DISK_CACHE: OnceLock<Mutex<Vec<(u32, [u8; 16])>>> = OnceLock::new();
    let cache = DISK_CACHE.get_or_init(|| Mutex::new(Vec::new()));
    let mut entries = match cache.lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };

    if entries.is_empty() {
        // Primary path matches DiskSampler.readBlockStorageCounters(): Statistics live on IOBlockStorageDriver.
        let matching = IOServiceMatching(b"IOBlockStorageDriver\0".as_ptr());
        if !matching.is_null() {
            let mut iter: u32 = 0;
            if IOServiceGetMatchingServices(K_IO_MAIN_PORT_DEFAULT, matching, &mut iter) == KERN_SUCCESS {
                let mut nbuf = [0u8; 32];
                loop {
                    let drv = IOIteratorNext(iter);
                    if drv == 0 {
                        break;
                    }
                    let mut kept = false;
                    let stats = IORegistryEntryCreateCFProperty(drv, k_stats, ptr::null(), 0);
                    let has_stats = !stats.is_null() && CFGetTypeID(stats) == dict_tid;
                    if !stats.is_null() {
                        CFRelease(stats);
                    }
                    if has_stats {
                        let mut children: u32 = 0;
                        if IORegistryEntryGetChildIterator(drv, b"IOService\0".as_ptr(), &mut children) == KERN_SUCCESS {
                            loop {
                                let child = IOIteratorNext(children);
                                if child == 0 {
                                    break;
                                }
                                let bsd = IORegistryEntryCreateCFProperty(child, k_bsd, ptr::null(), 0);
                                if !bsd.is_null() {
                                    if CFGetTypeID(bsd) == str_tid
                                        && CFStringGetCString(bsd, nbuf.as_mut_ptr(), nbuf.len() as isize, K_CF_STRING_ENCODING_UTF8) != 0
                                    {
                                        let len = nbuf.iter().position(|&b| b == 0).unwrap_or(nbuf.len());
                                        if len <= 15 && is_whole_disk_bsd(&nbuf[..len]) {
                                            let mut fixed = [0u8; 16];
                                            fixed[..len].copy_from_slice(&nbuf[..len]);
                                            entries.push((drv, fixed));
                                            kept = true;
                                        }
                                    }
                                    CFRelease(bsd);
                                }
                                IOObjectRelease(child);
                                if kept {
                                    break;
                                }
                            }
                            IOObjectRelease(children);
                        }
                    }
                    if !kept {
                        IOObjectRelease(drv);
                    }
                }
                IOObjectRelease(iter);
            }
        }
        // Fallback: IOMedia services that carry Statistics directly.
        if entries.is_empty() {
            let matching = IOServiceMatching(b"IOMedia\0".as_ptr());
            if !matching.is_null() {
                let mut iter: u32 = 0;
                if IOServiceGetMatchingServices(K_IO_MAIN_PORT_DEFAULT, matching, &mut iter) == KERN_SUCCESS {
                    let mut nbuf = [0u8; 32];
                    loop {
                        let media = IOIteratorNext(iter);
                        if media == 0 {
                            break;
                        }
                        let stats = IORegistryEntryCreateCFProperty(media, k_stats, ptr::null(), 0);
                        let has_stats = !stats.is_null() && CFGetTypeID(stats) == dict_tid;
                        if !stats.is_null() {
                            CFRelease(stats);
                        }
                        let mut kept = false;
                        if has_stats {
                            let bsd = IORegistryEntryCreateCFProperty(media, k_bsd, ptr::null(), 0);
                            if !bsd.is_null() {
                                if CFGetTypeID(bsd) == str_tid
                                    && CFStringGetCString(bsd, nbuf.as_mut_ptr(), nbuf.len() as isize, K_CF_STRING_ENCODING_UTF8) != 0
                                {
                                    let len = nbuf.iter().position(|&b| b == 0).unwrap_or(nbuf.len());
                                    if len <= 15 && is_whole_disk_bsd(&nbuf[..len]) {
                                        let mut fixed = [0u8; 16];
                                        fixed[..len].copy_from_slice(&nbuf[..len]);
                                        entries.push((media, fixed));
                                        kept = true;
                                    }
                                }
                                CFRelease(bsd);
                            }
                        }
                        if !kept {
                            IOObjectRelease(media);
                        }
                    }
                    IOObjectRelease(iter);
                }
            }
        }
    }

    let mut written = 0usize;
    let mut any_stale = false;
    for &(svc, ref name) in entries.iter() {
        if written >= cap {
            break;
        }
        let stats = IORegistryEntryCreateCFProperty(svc, k_stats, ptr::null(), 0);
        if stats.is_null() {
            any_stale = true;
            continue;
        }
        if CFGetTypeID(stats) == dict_tid {
            let r = cf_read_u64(stats, k_read, num_tid).unwrap_or(0);
            let w = cf_read_u64(stats, k_write, num_tid).unwrap_or(0);
            ptr::copy_nonoverlapping(name.as_ptr(), out_names.add(written * 16), 16);
            *out_read.add(written) = r;
            *out_write.add(written) = w;
            written += 1;
        }
        CFRelease(stats);
    }
    if any_stale {
        for (svc, _) in entries.drain(..) {
            IOObjectRelease(svc);
        }
    }
    written
}

// MARK: - SmartBattery snapshot (cached `AppleSmartBattery` handle, zero Swift dict bridge)

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct VrsBatterySnapshot {
    pub adapter_max_watts: f64,
    pub voltage_mv: i64,
    pub amperage_ma: i64,
    pub current_capacity: i64,
    pub max_capacity: i64,
    pub cycle_count: i64,
    pub design_capacity: i64,
    pub full_charge_capacity: i64,
    pub present_mask: u32,
    pub flags: u8, // bit 0 = external_connected, bit 1 = is_charging
    pub _pad: [u8; 3],
}

/// Reads key `AppleSmartBattery` fields via direct CoreFoundation lookups
/// without bridging the full property dictionary into Swift.
#[no_mangle]
pub unsafe extern "C" fn vrs_hw_battery_snapshot(out: *mut VrsBatterySnapshot) -> u8 {
    if out.is_null() {
        return 0;
    }
    static BAT_SVC: OnceLock<Mutex<u32>> = OnceLock::new();
    let mutex = BAT_SVC.get_or_init(|| Mutex::new(0));
    let mut svc = match mutex.lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    if *svc == 0 {
        let matching = IOServiceMatching(b"AppleSmartBattery\0".as_ptr());
        if matching.is_null() {
            return 0;
        }
        *svc = IOServiceGetMatchingService(K_IO_MAIN_PORT_DEFAULT, matching);
        if *svc == 0 {
            return 0;
        }
    }

    static K_EXT: OnceLock<StaticCFStr> = OnceLock::new();
    static K_CHG: OnceLock<StaticCFStr> = OnceLock::new();
    static K_ADAPTER: OnceLock<StaticCFStr> = OnceLock::new();
    static K_WATTS: OnceLock<StaticCFStr> = OnceLock::new();
    static K_VOLT: OnceLock<StaticCFStr> = OnceLock::new();
    static K_AMP: OnceLock<StaticCFStr> = OnceLock::new();
    static K_IAMP: OnceLock<StaticCFStr> = OnceLock::new();
    static K_CUR: OnceLock<StaticCFStr> = OnceLock::new();
    static K_MAX: OnceLock<StaticCFStr> = OnceLock::new();
    static K_CYC: OnceLock<StaticCFStr> = OnceLock::new();
    static K_DES: OnceLock<StaticCFStr> = OnceLock::new();
    static K_NOM: OnceLock<StaticCFStr> = OnceLock::new();
    static K_FULL: OnceLock<StaticCFStr> = OnceLock::new();
    static K_RAWM: OnceLock<StaticCFStr> = OnceLock::new();
    static K_BDATA: OnceLock<StaticCFStr> = OnceLock::new();

    let bool_tid = CFBooleanGetTypeID();
    let num_tid = CFNumberGetTypeID();
    let dict_tid = CFDictionaryGetTypeID();

    let mut snap = VrsBatterySnapshot::default();
    let ext_p = IORegistryEntryCreateCFProperty(*svc, K_EXT.get_or_init(|| make_static_cf_key(b"ExternalConnected")).0 as *const c_void, ptr::null(), 0);
    if ext_p.is_null() {
        IOObjectRelease(*svc);
        *svc = 0;
        return 0;
    }
    if CFGetTypeID(ext_p) == bool_tid && CFBooleanGetValue(ext_p) != 0 {
        snap.flags |= 1;
    }
    CFRelease(ext_p);

    let chg_p = IORegistryEntryCreateCFProperty(*svc, K_CHG.get_or_init(|| make_static_cf_key(b"IsCharging")).0 as *const c_void, ptr::null(), 0);
    if !chg_p.is_null() {
        if CFGetTypeID(chg_p) == bool_tid && CFBooleanGetValue(chg_p) != 0 {
            snap.flags |= 2;
        }
        CFRelease(chg_p);
    }

    let ad_p = IORegistryEntryCreateCFProperty(*svc, K_ADAPTER.get_or_init(|| make_static_cf_key(b"AdapterDetails")).0 as *const c_void, ptr::null(), 0);
    if !ad_p.is_null() {
        if CFGetTypeID(ad_p) == dict_tid {
            if let Some(w) = cf_read_i64(ad_p, K_WATTS.get_or_init(|| make_static_cf_key(b"Watts")).0 as *const c_void, num_tid) {
                if w > 0 {
                    snap.adapter_max_watts = w as f64;
                    snap.present_mask |= 1 << 0;
                }
            }
        }
        CFRelease(ad_p);
    }

    let read_i64_prop = |s: u32, key: *const c_void| -> Option<i64> {
        let p = IORegistryEntryCreateCFProperty(s, key, ptr::null(), 0);
        if p.is_null() {
            return None;
        }
        let res = if CFGetTypeID(p) == num_tid {
            let mut iv: i64 = 0;
            if CFNumberGetValue(p, K_CF_NUMBER_SINT64_TYPE, &mut iv as *mut i64 as *mut c_void) != 0 {
                Some(iv)
            } else {
                None
            }
        } else {
            None
        };
        CFRelease(p);
        res
    };

    if let Some(v) = read_i64_prop(*svc, K_VOLT.get_or_init(|| make_static_cf_key(b"Voltage")).0 as *const c_void) {
        snap.voltage_mv = v;
        snap.present_mask |= 1 << 1;
    }
    if let Some(a) = read_i64_prop(*svc, K_AMP.get_or_init(|| make_static_cf_key(b"Amperage")).0 as *const c_void)
        .or_else(|| read_i64_prop(*svc, K_IAMP.get_or_init(|| make_static_cf_key(b"InstantAmperage")).0 as *const c_void))
    {
        snap.amperage_ma = a;
        snap.present_mask |= 1 << 2;
    }
    if let Some(c) = read_i64_prop(*svc, K_CUR.get_or_init(|| make_static_cf_key(b"CurrentCapacity")).0 as *const c_void) {
        snap.current_capacity = c;
        snap.present_mask |= 1 << 3;
    }
    if let Some(m) = read_i64_prop(*svc, K_MAX.get_or_init(|| make_static_cf_key(b"MaxCapacity")).0 as *const c_void) {
        snap.max_capacity = m;
        snap.present_mask |= 1 << 4;
    }
    if let Some(cyc) = read_i64_prop(*svc, K_CYC.get_or_init(|| make_static_cf_key(b"CycleCount")).0 as *const c_void) {
        snap.cycle_count = cyc;
        snap.present_mask |= 1 << 5;
    }
    let k_des = K_DES.get_or_init(|| make_static_cf_key(b"DesignCapacity")).0 as *const c_void;
    let k_nom = K_NOM.get_or_init(|| make_static_cf_key(b"NominalChargeCapacity")).0 as *const c_void;
    let k_full = K_FULL.get_or_init(|| make_static_cf_key(b"FullChargeCapacity")).0 as *const c_void;
    let k_rawm = K_RAWM.get_or_init(|| make_static_cf_key(b"AppleRawMaxCapacity")).0 as *const c_void;
    let mut bdata: *const c_void = ptr::null();
    let design = read_i64_prop(*svc, k_des).or_else(|| {
        bdata = IORegistryEntryCreateCFProperty(*svc, K_BDATA.get_or_init(|| make_static_cf_key(b"BatteryData")).0 as *const c_void, ptr::null(), 0);
        if !bdata.is_null() && CFGetTypeID(bdata) == dict_tid { cf_read_i64(bdata, k_des, num_tid) } else { None }
    });
    if let Some(d) = design {
        snap.design_capacity = d;
        snap.present_mask |= 1 << 6;
    }
    let full = read_i64_prop(*svc, k_nom)
        .or_else(|| read_i64_prop(*svc, k_full))
        .or_else(|| read_i64_prop(*svc, k_rawm))
        .or_else(|| {
            if bdata.is_null() {
                bdata = IORegistryEntryCreateCFProperty(*svc, K_BDATA.get_or_init(|| make_static_cf_key(b"BatteryData")).0 as *const c_void, ptr::null(), 0);
            }
            if !bdata.is_null() && CFGetTypeID(bdata) == dict_tid {
                cf_read_i64(bdata, k_nom, num_tid).or_else(|| cf_read_i64(bdata, k_full, num_tid))
            } else {
                None
            }
        });
    if !bdata.is_null() {
        CFRelease(bdata);
    }
    if let Some(fc) = full {
        snap.full_charge_capacity = fc;
        snap.present_mask |= 1 << 7;
    }
    let _ = cf_read_bool;
    *out = snap;
    1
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

            let mut net_names = [0u8; 64 * 16];
            let mut net_rx = [0u64; 64];
            let mut net_tx = [0u64; 64];
            let nn = vrs_hw_net_counters(net_names.as_mut_ptr(), net_rx.as_mut_ptr(), net_tx.as_mut_ptr(), 64);
            assert!(nn > 0);

            let mut d_names = [0u8; 16 * 16];
            let mut d_r = [0u64; 16];
            let mut d_w = [0u64; 16];
            let dn = vrs_hw_disk_io_counters(d_names.as_mut_ptr(), d_r.as_mut_ptr(), d_w.as_mut_ptr(), 16);
            assert!(dn > 0);

            let mut bat = VrsBatterySnapshot::default();
            let bok = vrs_hw_battery_snapshot(&mut bat);
            assert!(bok == 0 || bok == 1);

            assert_eq!(vrs_hw_proc_cpu_prime(), 1);
            let mut dpids = [0i32; 16];
            let mut dpcts = [0.0f64; 16];
            let mut dstarts = [0u64; 16];
            let mut primed = 9u8;
            let mut too_soon = 9u8;
            // Immediately after prime, min_elapsed_ns=5s should flag too_soon.
            let _ = vrs_hw_proc_cpu_delta_top(
                16,
                0.0,
                10,
                5_000_000_000,
                30_000_000_000,
                dpids.as_mut_ptr(),
                dpcts.as_mut_ptr(),
                dstarts.as_mut_ptr(),
                &mut primed,
                &mut too_soon,
                16,
            );
            assert_eq!(too_soon, 1);
            std::thread::sleep(std::time::Duration::from_millis(20));
            // Real short-window delta works with no Swift dictionary!
            let _ = vrs_hw_proc_cpu_delta_top(
                16,
                0.0,
                10,
                1_000_000,
                30_000_000_000,
                dpids.as_mut_ptr(),
                dpcts.as_mut_ptr(),
                dstarts.as_mut_ptr(),
                &mut primed,
                &mut too_soon,
                16,
            );
            assert_eq!(primed, 0);
            assert_eq!(too_soon, 0);

            let _ = vrs_hw_proc_gpu_prime();
            let _ = vrs_hw_proc_gpu_delta_top(
                8,
                0.0,
                1_000_000,
                30_000_000_000,
                dpids.as_mut_ptr(),
                dpcts.as_mut_ptr(),
                &mut primed,
                &mut too_soon,
                8,
            );

            assert!(vrs_hw_gpu_core_count() > 0);
        }
    }
}
