// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Screen-recording pointer smoothing, resampling, click anchoring, easing,
//! and shake detection mirroring `RecorderMotion.swift`.

use std::slice;

const CLICK_ANCHOR_WINDOW: f64 = 0.12;
const SHAKE_WINDOW: f64 = 0.1;
const SHAKE_DISTANCE: f64 = 0.015;
const SHAKE_REVERSALS: i32 = 3;

#[inline]
fn smoothstep_impl(t: f64) -> f64 {
    let x = t.clamp(0.0, 1.0);
    x * x * (3.0 - 2.0 * x)
}

#[inline]
fn smootherstep_impl(t: f64) -> f64 {
    let x = t.clamp(0.0, 1.0);
    x * x * x * (10.0 - 15.0 * x + 6.0 * x * x)
}

#[no_mangle]
pub extern "C" fn vrs_motion_smoothstep(t: f64) -> f64 {
    smoothstep_impl(t)
}

#[no_mangle]
pub extern "C" fn vrs_motion_smootherstep(t: f64) -> f64 {
    smootherstep_impl(t)
}

#[no_mangle]
pub extern "C" fn vrs_motion_overlay_opacity(time: f64, start: f64, end: f64, fade: f64) -> f64 {
    let duration = end - start;
    if !(duration > 0.0) || time < start || time > end {
        return 0.0;
    }
    let ramp = fade.min(duration / 2.0);
    if !(ramp > 0.0) {
        return 1.0;
    }
    if time < start + ramp {
        return smoothstep_impl((time - start) / ramp);
    }
    if time > end - ramp {
        return smoothstep_impl((end - time) / ramp);
    }
    1.0
}

#[no_mangle]
pub unsafe extern "C" fn vrs_motion_filtfilt(
    values_ptr: *const f64,
    len: usize,
    alpha: f64,
    out_ptr: *mut f64,
) -> u8 {
    if values_ptr.is_null() || out_ptr.is_null() || len == 0 {
        return 0;
    }
    let values = slice::from_raw_parts(values_ptr, len);
    let out = slice::from_raw_parts_mut(out_ptr, len);
    if len <= 1 || !(alpha > 0.0) || !(alpha < 1.0) {
        out.copy_from_slice(values);
        return 1;
    }
    let padding = ((3.0 / alpha).round() as usize).max(1).min(len);
    let total = padding + len + padding;
    let mut padded = Vec::with_capacity(total);
    padded.resize(padding, values[0]);
    padded.extend_from_slice(values);
    padded.resize(total, values[len - 1]);

    let mut carry = padded[0];
    for v in &mut padded {
        carry += alpha * (*v - carry);
        *v = carry;
    }
    carry = padded[total - 1];
    for v in padded.iter_mut().rev() {
        carry += alpha * (*v - carry);
        *v = carry;
    }
    out.copy_from_slice(&padded[padding..padding + len]);
    1
}

#[no_mangle]
pub unsafe extern "C" fn vrs_motion_resample_points(
    times_ptr: *const f64,
    xs_ptr: *const f64,
    ys_ptr: *const f64,
    sample_count: usize,
    frame_rate: i64,
    duration: f64,
    out_xs_ptr: *mut f64,
    out_ys_ptr: *mut f64,
    out_cap: usize,
) -> usize {
    let fps = frame_rate.max(1) as f64;
    let count = ((duration * fps).round() as isize).max(1) as usize;
    if count > out_cap || out_xs_ptr.is_null() || out_ys_ptr.is_null() {
        return 0;
    }
    let out_xs = slice::from_raw_parts_mut(out_xs_ptr, count);
    let out_ys = slice::from_raw_parts_mut(out_ys_ptr, count);
    if sample_count == 0 || times_ptr.is_null() || xs_ptr.is_null() || ys_ptr.is_null() {
        out_xs.fill(0.0);
        out_ys.fill(0.0);
        return count;
    }
    let times = slice::from_raw_parts(times_ptr, sample_count);
    let xs = slice::from_raw_parts(xs_ptr, sample_count);
    let ys = slice::from_raw_parts(ys_ptr, sample_count);
    if sample_count == 1 {
        out_xs.fill(xs[0]);
        out_ys.fill(ys[0]);
        return count;
    }
    let mut cursor = 0usize;
    let step = 1.0 / fps;
    for i in 0..count {
        let time = i as f64 * step;
        while cursor + 1 < sample_count && times[cursor + 1] <= time {
            cursor += 1;
        }
        if cursor + 1 >= sample_count {
            out_xs[i] = xs[sample_count - 1];
            out_ys[i] = ys[sample_count - 1];
            continue;
        }
        let span = times[cursor + 1] - times[cursor];
        let t = if span > 0.0 {
            ((time - times[cursor]) / span).clamp(0.0, 1.0)
        } else {
            0.0
        };
        out_xs[i] = xs[cursor] + (xs[cursor + 1] - xs[cursor]) * t;
        out_ys[i] = ys[cursor] + (ys[cursor + 1] - ys[cursor]) * t;
    }
    count
}

#[no_mangle]
pub unsafe extern "C" fn vrs_motion_anchor_batch(
    sm_xs_ptr: *const f64,
    sm_ys_ptr: *const f64,
    raw_xs_ptr: *const f64,
    raw_ys_ptr: *const f64,
    count: usize,
    click_times_ptr: *const f64,
    click_downs_ptr: *const u8,
    click_count: usize,
    frame_rate: i64,
    out_xs_ptr: *mut f64,
    out_ys_ptr: *mut f64,
) -> u8 {
    if count == 0 {
        return 1;
    }
    if sm_xs_ptr.is_null()
        || sm_ys_ptr.is_null()
        || raw_xs_ptr.is_null()
        || raw_ys_ptr.is_null()
        || out_xs_ptr.is_null()
        || out_ys_ptr.is_null()
    {
        return 0;
    }
    let sm_xs = slice::from_raw_parts(sm_xs_ptr, count);
    let sm_ys = slice::from_raw_parts(sm_ys_ptr, count);
    let raw_xs = slice::from_raw_parts(raw_xs_ptr, count);
    let raw_ys = slice::from_raw_parts(raw_ys_ptr, count);
    let out_xs = slice::from_raw_parts_mut(out_xs_ptr, count);
    let out_ys = slice::from_raw_parts_mut(out_ys_ptr, count);
    if click_count == 0 || click_times_ptr.is_null() || click_downs_ptr.is_null() {
        out_xs.copy_from_slice(sm_xs);
        out_ys.copy_from_slice(sm_ys);
        return 1;
    }
    let click_times = slice::from_raw_parts(click_times_ptr, click_count);
    let click_downs = slice::from_raw_parts(click_downs_ptr, click_count);
    let step = 1.0 / frame_rate.max(1) as f64;
    let last_is_down = click_downs[click_count - 1] != 0;
    let last_time = click_times[click_count - 1];
    let mut cursor = 0usize;

    for i in 0..count {
        let time = i as f64 * step;
        let weight = if last_is_down && time >= last_time {
            // Advance cursor only over completed releases just as Swift does.
            let mut idx = cursor;
            let mut pressed_at: Option<f64> = None;
            let mut settled = cursor;
            while idx < click_count {
                let ct = click_times[idx];
                if pressed_at.is_none() && ct > time + CLICK_ANCHOR_WINDOW {
                    break;
                }
                idx += 1;
                if click_downs[idx - 1] != 0 {
                    pressed_at = Some(ct);
                } else {
                    pressed_at = None;
                    if ct + CLICK_ANCHOR_WINDOW < time {
                        settled = idx;
                    }
                }
            }
            cursor = settled;
            1.0
        } else {
            let mut w = 0.0_f64;
            let mut pressed_at: Option<f64> = None;
            let mut settled = cursor;
            let mut idx = cursor;
            while idx < click_count {
                let ct = click_times[idx];
                if pressed_at.is_none() && ct > time + CLICK_ANCHOR_WINDOW {
                    break;
                }
                let is_down = click_downs[idx] != 0;
                idx += 1;
                if is_down {
                    pressed_at = Some(ct);
                } else {
                    if let Some(down) = pressed_at {
                        if time >= down && time <= ct {
                            w = 1.0;
                        }
                        pressed_at = None;
                    }
                    if ct + CLICK_ANCHOR_WINDOW < time {
                        settled = idx;
                    }
                }
                let dist = (time - ct).abs();
                if dist <= CLICK_ANCHOR_WINDOW {
                    w = w.max(smoothstep_impl(1.0 - dist / CLICK_ANCHOR_WINDOW));
                }
            }
            cursor = settled;
            w
        };
        if weight > 0.0 {
            out_xs[i] = sm_xs[i] + (raw_xs[i] - sm_xs[i]) * weight;
            out_ys[i] = sm_ys[i] + (raw_ys[i] - sm_ys[i]) * weight;
        } else {
            out_xs[i] = sm_xs[i];
            out_ys[i] = sm_ys[i];
        }
    }
    1
}

#[no_mangle]
pub unsafe extern "C" fn vrs_motion_is_shaking(
    xs_ptr: *const f64,
    ys_ptr: *const f64,
    count: usize,
    index: i64,
    frame_rate: i64,
) -> u8 {
    if count < 4 || xs_ptr.is_null() || ys_ptr.is_null() {
        return 0;
    }
    let xs = slice::from_raw_parts(xs_ptr, count);
    let ys = slice::from_raw_parts(ys_ptr, count);
    let span = ((SHAKE_WINDOW * frame_rate.max(1) as f64).round() as i64).max(2);
    let lower = (index - span / 2).max(0) as usize;
    let upper = (index + span / 2).min(count as i64 - 1).max(0) as usize;
    if upper < lower + 3 {
        return 0;
    }
    let mut travel = 0.0_f64;
    let mut reversals = 0_i32;
    let mut prev_sign = 0_i32;
    for i in (lower + 1)..=upper {
        let dx = xs[i] - xs[i - 1];
        let dy = ys[i] - ys[i - 1];
        travel += (dx * dx + dy * dy).sqrt();
        let sign = if dx > 0.0 {
            1
        } else if dx < 0.0 {
            -1
        } else {
            0
        };
        if sign != 0 && prev_sign != 0 && sign != prev_sign {
            reversals += 1;
        }
        if sign != 0 {
            prev_sign = sign;
        }
    }
    if travel > SHAKE_DISTANCE * 4.0 && reversals >= SHAKE_REVERSALS {
        1
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filtfilt_preserves_constant_and_smooths_step() {
        let c = [5.0; 16];
        let mut out = [0.0; 16];
        unsafe { assert_eq!(vrs_motion_filtfilt(c.as_ptr(), 16, 0.3, out.as_mut_ptr()), 1) };
        for v in out {
            assert!((v - 5.0).abs() < 1e-12);
        }
        let mut step = [0.0; 20];
        for v in &mut step[10..] {
            *v = 1.0;
        }
        let mut s_out = [0.0; 20];
        unsafe { assert_eq!(vrs_motion_filtfilt(step.as_ptr(), 20, 0.4, s_out.as_mut_ptr()), 1) };
        assert!(s_out[9] > 0.0 && s_out[9] < 1.0);
        assert!(s_out[10] > s_out[9]);
    }

    #[test]
    fn easing_and_opacity_match() {
        assert!((vrs_motion_smoothstep(0.5) - 0.5).abs() < 1e-12);
        assert!((vrs_motion_smootherstep(0.5) - 0.5).abs() < 1e-12);
        assert_eq!(vrs_motion_overlay_opacity(0.0, 1.0, 5.0, 0.5), 0.0);
        assert_eq!(vrs_motion_overlay_opacity(3.0, 1.0, 5.0, 0.5), 1.0);
    }

    #[test]
    fn shake_detects_reversals() {
        let xs = [0.0, 0.05, 0.0, 0.05, 0.0, 0.05];
        let ys = [0.0; 6];
        unsafe { assert_eq!(vrs_motion_is_shaking(xs.as_ptr(), ys.as_ptr(), 6, 3, 60), 1) };
    }
}
