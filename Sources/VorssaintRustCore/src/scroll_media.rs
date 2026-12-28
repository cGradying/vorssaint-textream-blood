// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Media sizing plans, GIF/video budget math, scroll tick normalization, and
//! a Rust spring integrator for head-to-head comparison with Blood.

use std::slice;

const MIN_TARGET_VIDEO_BITRATE: i64 = 240_000;
const TARGET_SIZE_HEADROOM: f64 = 0.94;
const TARGET_BITS_PER_PIXEL: f64 = 0.07;
const MAX_GIF_FRAMES: f64 = 300.0;
const MIN_TARGET_GIF_WIDTH: i64 = 160;
const MAX_TARGET_GIF_WIDTH: i64 = 1600;
const MIN_TARGET_GIF_FPS: f64 = 6.0;
const POINTS_PER_LINE: f64 = 10.0;

#[inline]
fn even_i64(v: i64) -> i64 {
    if v % 2 == 0 { v } else { v - 1 }
}

#[inline]
fn sanitized_fps(v: f64, fallback: f64, max_fps: f64) -> f64 {
    if v.is_finite() && v > 0.0 {
        v.round().max(1.0).min(max_fps)
    } else {
        fallback
    }
}

#[inline]
fn scaled_even_size(src_w: f64, src_h: f64, max_dim: i64) -> (f64, f64) {
    let w = src_w.abs().max(1.0);
    let h = src_h.abs().max(1.0);
    let longest = w.max(h);
    let scale = (max_dim.max(2) as f64 / longest).min(1.0);
    let ow = even_i64(((w * scale).round() as i64).max(2));
    let oh = even_i64(((h * scale).round() as i64).max(2));
    (ow as f64, oh as f64)
}

/// Computes `MediaSupport.videoSizePlan(...)`.
/// Writes `[width, height]` to `out_size_ptr` and `[video_bitrate, audio_bitrate]` to `out_rates_ptr`.
///
/// # Safety
/// `out_size_ptr` must hold 2 `f64`s and `out_rates_ptr` must hold 2 `i64`s.
#[no_mangle]
pub unsafe extern "C" fn vrs_media_video_size_plan(
    target_bytes: i64,
    duration: f64,
    src_w: f64,
    src_h: f64,
    frame_rate: f64,
    has_audio: u8,
    scale: f64,
    out_size_ptr: *mut f64,
    out_rates_ptr: *mut i64,
) -> u8 {
    if out_size_ptr.is_null()
        || out_rates_ptr.is_null()
        || target_bytes <= 0
        || !duration.is_finite()
        || duration <= 0.0
        || !src_w.is_finite()
        || !src_h.is_finite()
        || src_w <= 0.0
        || src_h <= 0.0
        || !scale.is_finite()
        || scale <= 0.0
    {
        return 0;
    }
    let fps = sanitized_fps(frame_rate, 30.0, 60.0);
    let audio = if has_audio != 0 {
        if (target_bytes as f64) * 8.0 / duration < 1_200_000.0 {
            64_000
        } else {
            128_000
        }
    } else {
        0
    };
    let budget = ((target_bytes as f64) * 8.0 * TARGET_SIZE_HEADROOM / duration).floor() as i64 - audio;
    let video = ((budget as f64) * scale.min(1.0)) as i64;
    if video < MIN_TARGET_VIDEO_BITRATE {
        return 0;
    }
    let affordable_pixels = (video as f64) / (fps * TARGET_BITS_PER_PIXEL);
    let source_pixels = src_w * src_h;
    let longest_edge = src_w.max(src_h);
    let ratio = (affordable_pixels / source_pixels).sqrt().min(1.0);
    let floor_ratio = (480.0 / longest_edge).min(1.0);
    let max_dim = (longest_edge * ratio.max(floor_ratio)).round() as i64;
    let (ow, oh) = scaled_even_size(src_w, src_h, max_dim);
    let out_s = slice::from_raw_parts_mut(out_size_ptr, 2);
    let out_r = slice::from_raw_parts_mut(out_rates_ptr, 2);
    out_s[0] = ow;
    out_s[1] = oh;
    out_r[0] = video;
    out_r[1] = audio;
    1
}

/// Computes `MediaSupport.gifSizePlan(...)`.
///
/// # Safety
/// `out_width_ptr` and `out_fps_ptr` must be valid writable pointers.
#[no_mangle]
pub unsafe extern "C" fn vrs_media_gif_size_plan(
    width: i64,
    fps: f64,
    actual_bytes: i64,
    target_bytes: i64,
    out_width_ptr: *mut i64,
    out_fps_ptr: *mut f64,
) -> u8 {
    if out_width_ptr.is_null()
        || out_fps_ptr.is_null()
        || actual_bytes <= 0
        || target_bytes <= 0
        || actual_bytes <= target_bytes
    {
        return 0;
    }
    let cur_w = width.max(1);
    let cur_fps = sanitized_fps(fps, 12.0, 30.0);
    let ratio = ((target_bytes as f64) * TARGET_SIZE_HEADROOM / (actual_bytes as f64)).min(0.9);
    let next_fps = (cur_fps * ratio).round().max(MIN_TARGET_GIF_FPS);
    let remaining = (ratio / (next_fps / cur_fps)).min(1.0);
    let next_w = ((cur_w as f64) * remaining.sqrt()).round() as i64;
    let clamped_w = next_w.max(MIN_TARGET_GIF_WIDTH).min(MAX_TARGET_GIF_WIDTH);
    if clamped_w >= cur_w && next_fps >= cur_fps {
        return 0;
    }
    *out_width_ptr = clamped_w;
    *out_fps_ptr = next_fps;
    1
}

/// Computes `MediaImageResizeMode.targetSize(for:)`.
/// `kind`: `0=none, 1=maxDimension, 2=width, 3=height, 4=exact`.
///
/// # Safety
/// `out_w_ptr` and `out_h_ptr` must be valid writable pointers.
#[no_mangle]
pub unsafe extern "C" fn vrs_media_target_size(
    kind: u8,
    src_w: f64,
    src_h: f64,
    max_dim: i64,
    width: i64,
    height: i64,
    out_w_ptr: *mut f64,
    out_h_ptr: *mut f64,
) -> u8 {
    if out_w_ptr.is_null() || out_h_ptr.is_null() {
        return 0;
    }
    let sw = src_w.abs().max(1.0);
    let sh = src_h.abs().max(1.0);
    let (ow, oh) = match kind {
        0 => (sw.round(), sh.round()),
        1 => {
            let ms = max_dim.max(1) as f64;
            let s = (ms / sw.max(sh)).min(1.0);
            ((sw * s).round().max(1.0), (sh * s).round().max(1.0))
        }
        2 => {
            let w = width.max(1) as f64;
            (w, (w * sh / sw).round().max(1.0))
        }
        3 => {
            let h = height.max(1) as f64;
            ((h * sw / sh).round().max(1.0), h)
        }
        4 => (width.max(1) as f64, height.max(1) as f64),
        _ => return 0,
    };
    *out_w_ptr = ow;
    *out_h_ptr = oh;
    1
}

/// Computes `MediaSupport.targetGIFStartFPS`.
#[no_mangle]
pub extern "C" fn vrs_media_gif_start_fps(duration: f64, preferred: f64) -> f64 {
    if !duration.is_finite() || duration <= 0.0 {
        return preferred;
    }
    let fitting = (MAX_GIF_FRAMES / duration).floor();
    preferred.min(fitting).max(MIN_TARGET_GIF_FPS)
}

/// Computes `ScrollWheelSupport.discreteTicks`.
#[no_mangle]
pub extern "C" fn vrs_scroll_discrete_ticks(line: i64, fixed_point: f64, point: i64) -> f64 {
    if line != 0 {
        return if line > 0 { 1.0 } else { -1.0 };
    }
    if fixed_point.is_finite() && fixed_point != 0.0 {
        return fixed_point;
    }
    (point as f64) / POINTS_PER_LINE
}

/// Computes `ScrollWheelSupport.linearLines`.
#[no_mangle]
pub extern "C" fn vrs_scroll_linear_lines(ticks: f64, lines_per_notch: i64) -> f64 {
    if !ticks.is_finite() || ticks == 0.0 {
        return 0.0;
    }
    let lpn = if lines_per_notch == 0 { 3 } else { lines_per_notch.clamp(1, 10) };
    let lines = ticks.abs().min(1.0) * (lpn as f64);
    if ticks < 0.0 { -lines } else { lines }
}

/// Critically damped spring integrator over `targets` (for Blood vs Rust comparison).
///
/// # Safety
/// `targets_ptr` and `out_ptr` must be valid for `len` `f64` elements.
#[no_mangle]
pub unsafe extern "C" fn vrs_motion_spring_path(
    targets_ptr: *const f64,
    len: usize,
    frame_rate: i64,
    out_ptr: *mut f64,
) -> u8 {
    if len == 0 {
        return 1;
    }
    if targets_ptr.is_null() || out_ptr.is_null() {
        return 0;
    }
    let targets = slice::from_raw_parts(targets_ptr, len);
    let out = slice::from_raw_parts_mut(out_ptr, len);
    if len == 1 {
        out[0] = targets[0];
        return 1;
    }
    let fps = frame_rate.max(1) as f64;
    let frame_step: f64 = 1.0 / fps;
    let substep: f64 = 1.0 / 240.0;
    let mut value = targets[0];
    let mut velocity = 0.0_f64;
    for (o, &target) in out.iter_mut().zip(targets.iter()) {
        let mut elapsed = 0.0_f64;
        while elapsed < frame_step {
            let dt = substep.min(frame_step - elapsed);
            if dt > 0.0 {
                let accel = (200.0 * (target - value) - 40.0 * velocity) / 2.25;
                velocity += accel * dt;
                value += velocity * dt;
            }
            elapsed += substep;
        }
        *o = value;
    }
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_scroll_and_spring() {
        unsafe {
            let mut sz = [0.0f64; 2];
            let mut rt = [0i64; 2];
            assert_eq!(vrs_media_video_size_plan(10_000_000, 10.0, 1920.0, 1080.0, 30.0, 1, 1.0, sz.as_mut_ptr(), rt.as_mut_ptr()), 1);
            assert!(rt[0] >= MIN_TARGET_VIDEO_BITRATE && rt[1] == 128_000);
            let (mut nw, mut nfps) = (0i64, 0.0f64);
            assert_eq!(vrs_media_gif_size_plan(800, 15.0, 12_000_000, 6_000_000, &mut nw, &mut nfps), 1);
            assert!(nfps < 15.0);
            assert_eq!(vrs_scroll_discrete_ticks(-3, 0.0, 0), -1.0);
            assert!((vrs_scroll_linear_lines(2.5, 4) - 4.0).abs() < 1e-12);
            let t = [1.0, 1.0, 2.0, 2.0, 2.0];
            let mut o = [0.0; 5];
            assert_eq!(vrs_motion_spring_path(t.as_ptr(), 5, 60, o.as_mut_ptr()), 1);
            assert!((o[0] - 1.0).abs() < 1e-6 && o[4] > o[2]);
        }
    }
}
