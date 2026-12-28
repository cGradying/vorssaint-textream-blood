// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Window tiling geometry, gap clamping, anchoring, and multi-display
//! neighbour selection mirroring `WindowLayoutSupport.swift`.
//! Action IDs match `WindowLayoutAction.shortcutID` (30..=70).

use std::slice;

const ACT_LEFT_HALF: u32 = 30;
const ACT_RIGHT_HALF: u32 = 31;
const ACT_TOP_HALF: u32 = 32;
const ACT_BOTTOM_HALF: u32 = 33;
const ACT_TOP_LEFT: u32 = 34;
const ACT_TOP_RIGHT: u32 = 35;
const ACT_BOTTOM_LEFT: u32 = 36;
const ACT_BOTTOM_RIGHT: u32 = 37;
const ACT_MAXIMIZE: u32 = 38;
const ACT_CENTER: u32 = 39;
const ACT_RESTORE: u32 = 40;
const ACT_LEFT_THIRD: u32 = 41;
const ACT_CENTER_THIRD: u32 = 42;
const ACT_RIGHT_THIRD: u32 = 43;
const ACT_LEFT_TWO_THIRDS: u32 = 44;
const ACT_RIGHT_TWO_THIRDS: u32 = 45;
const ACT_NEXT_DISPLAY: u32 = 46;
const ACT_TOP_LEFT_SIXTH: u32 = 47;
const ACT_TOP_CENTER_SIXTH: u32 = 48;
const ACT_TOP_RIGHT_SIXTH: u32 = 49;
const ACT_BOTTOM_LEFT_SIXTH: u32 = 50;
const ACT_BOTTOM_CENTER_SIXTH: u32 = 51;
const ACT_BOTTOM_RIGHT_SIXTH: u32 = 52;
const ACT_FULL_SCREEN: u32 = 53;
const ACT_PREVIOUS_DISPLAY: u32 = 54;
const ACT_MARGIN_MAXIMIZE: u32 = 55;
const ACT_CENTER_TWO_THIRDS: u32 = 56;
const ACT_CENTER_HALF: u32 = 57;
const ACT_UPPER_MIDDLE_QUARTER: u32 = 58;
const ACT_LOWER_MIDDLE_QUARTER: u32 = 59;
const ACT_BOTTOM_QUARTER: u32 = 60;
const ACT_TOP_THIRD: u32 = 61;
const ACT_MIDDLE_THIRD: u32 = 62;
const ACT_BOTTOM_THIRD: u32 = 63;
const ACT_TOP_TWO_THIRDS: u32 = 64;
const ACT_BOTTOM_TWO_THIRDS: u32 = 65;
const ACT_TOP_QUARTER: u32 = 66;
const ACT_LEFT_QUARTER: u32 = 67;
const ACT_LEFT_MIDDLE_QUARTER: u32 = 68;
const ACT_RIGHT_MIDDLE_QUARTER: u32 = 69;
const ACT_RIGHT_QUARTER: u32 = 70;

#[inline]
fn rect_integral(r: [f64; 4]) -> [f64; 4] {
    let min_x = r[0].min(r[0] + r[2]);
    let max_x = r[0].max(r[0] + r[2]);
    let min_y = r[1].min(r[1] + r[3]);
    let max_y = r[1].max(r[1] + r[3]);
    let x0 = min_x.floor();
    let y0 = min_y.floor();
    let x1 = max_x.ceil();
    let y1 = max_y.ceil();
    [x0, y0, x1 - x0, y1 - y0]
}

#[inline]
fn rect_inset(r: [f64; 4], dx: f64, dy: f64) -> [f64; 4] {
    [r[0] + dx, r[1] + dy, r[2] - 2.0 * dx, r[3] - 2.0 * dy]
}

#[inline]
fn sanitized_margin(v: f64) -> f64 {
    if v.is_finite() { v.clamp(0.0, 25.0) } else { 5.0 }
}

/// Computes `WindowLayoutGeometry.rect(...)` into `out_ptr` (`[x, y, w, h]`).
/// Returns `1` on valid action ID, `0` otherwise.
///
/// # Safety
/// `cur_ptr`, `vis_ptr`, and `out_ptr` must each point to 4 contiguous `f64` values.
#[no_mangle]
pub unsafe extern "C" fn vrs_win_rect(
    action_id: u32,
    cur_ptr: *const f64,
    vis_ptr: *const f64,
    window_gap: f64,
    screen_gap: f64,
    margin_percent: f64,
    out_ptr: *mut f64,
) -> u8 {
    if cur_ptr.is_null() || vis_ptr.is_null() || out_ptr.is_null() {
        return 0;
    }
    let cur = slice::from_raw_parts(cur_ptr, 4);
    let vis_raw = slice::from_raw_parts(vis_ptr, 4);
    let vis = [vis_raw[0], vis_raw[1], vis_raw[2], vis_raw[3]];
    let c = [cur[0], cur[1], cur[2], cur[3]];

    let frame = match action_id {
        ACT_MARGIN_MAXIMIZE | ACT_CENTER | ACT_RESTORE | ACT_PREVIOUS_DISPLAY
        | ACT_NEXT_DISPLAY | ACT_FULL_SCREEN => vis,
        _ => {
            if screen_gap > 0.0 {
                let dx = screen_gap.min(((vis[2] - 80.0) / 2.0).max(0.0));
                let dy = screen_gap.min(((vis[3] - 80.0) / 2.0).max(0.0));
                rect_inset(vis, dx, dy)
            } else {
                vis
            }
        }
    };

    let min_x = frame[0];
    let min_y = frame[1];
    let w = frame[2];
    let h = frame[3];
    let max_x = min_x + w;
    let max_y = min_y + h;
    let mid_x = min_x + w / 2.0;
    let mid_y = min_y + h / 2.0;
    let hw = w / 2.0;
    let hh = h / 2.0;
    let tw = w / 3.0;
    let ttw = tw * 2.0;
    let th = h / 3.0;
    let tth = th * 2.0;
    let qw = w / 4.0;
    let qh = h / 4.0;

    let raw = match action_id {
        ACT_LEFT_HALF => [min_x, min_y, hw, h],
        ACT_RIGHT_HALF => [mid_x, min_y, hw, h],
        ACT_TOP_HALF => [min_x, mid_y, w, hh],
        ACT_BOTTOM_HALF => [min_x, min_y, w, hh],
        ACT_CENTER_HALF => [mid_x - hw / 2.0, min_y, hw, h],
        ACT_LEFT_THIRD => [min_x, min_y, tw, h],
        ACT_CENTER_THIRD => [min_x + tw, min_y, tw, h],
        ACT_RIGHT_THIRD => [max_x - tw, min_y, tw, h],
        ACT_LEFT_TWO_THIRDS => [min_x, min_y, ttw, h],
        ACT_RIGHT_TWO_THIRDS => [max_x - ttw, min_y, ttw, h],
        ACT_CENTER_TWO_THIRDS => [mid_x - ttw / 2.0, min_y, ttw, h],
        ACT_TOP_THIRD => [min_x, max_y - th, w, th],
        ACT_MIDDLE_THIRD => [min_x, min_y + th, w, th],
        ACT_BOTTOM_THIRD => [min_x, min_y, w, th],
        ACT_TOP_TWO_THIRDS => [min_x, max_y - tth, w, tth],
        ACT_BOTTOM_TWO_THIRDS => [min_x, min_y, w, tth],
        ACT_TOP_QUARTER => [min_x, max_y - qh, w, qh],
        ACT_UPPER_MIDDLE_QUARTER => [min_x, min_y + qh * 2.0, w, qh],
        ACT_LOWER_MIDDLE_QUARTER => [min_x, min_y + qh, w, qh],
        ACT_BOTTOM_QUARTER => [min_x, min_y, w, qh],
        ACT_LEFT_QUARTER => [min_x, min_y, qw, h],
        ACT_LEFT_MIDDLE_QUARTER => [min_x + qw, min_y, qw, h],
        ACT_RIGHT_MIDDLE_QUARTER => [min_x + qw * 2.0, min_y, qw, h],
        ACT_RIGHT_QUARTER => [max_x - qw, min_y, qw, h],
        ACT_TOP_LEFT_SIXTH => [min_x, mid_y, tw, hh],
        ACT_TOP_CENTER_SIXTH => [min_x + tw, mid_y, tw, hh],
        ACT_TOP_RIGHT_SIXTH => [max_x - tw, mid_y, tw, hh],
        ACT_BOTTOM_LEFT_SIXTH => [min_x, min_y, tw, hh],
        ACT_BOTTOM_CENTER_SIXTH => [min_x + tw, min_y, tw, hh],
        ACT_BOTTOM_RIGHT_SIXTH => [max_x - tw, min_y, tw, hh],
        ACT_TOP_LEFT => [min_x, mid_y, hw, hh],
        ACT_TOP_RIGHT => [mid_x, mid_y, hw, hh],
        ACT_BOTTOM_LEFT => [min_x, min_y, hw, hh],
        ACT_BOTTOM_RIGHT => [mid_x, min_y, hw, hh],
        ACT_MAXIMIZE => frame,
        ACT_MARGIN_MAXIMIZE => {
            let frac = sanitized_margin(margin_percent) / 100.0;
            rect_inset(frame, w * frac, h * frac)
        }
        ACT_CENTER => {
            let cw = c[2].min(w);
            let ch = c[3].min(h);
            [mid_x - cw / 2.0, mid_y - ch / 2.0, cw, ch]
        }
        ACT_PREVIOUS_DISPLAY | ACT_NEXT_DISPLAY | ACT_RESTORE | ACT_FULL_SCREEN => c,
        _ => return 0,
    };

    let mut r = rect_integral(raw);
    if window_gap > 0.0
        && !matches!(
            action_id,
            ACT_MAXIMIZE
                | ACT_MARGIN_MAXIMIZE
                | ACT_FULL_SCREEN
                | ACT_CENTER
                | ACT_RESTORE
                | ACT_PREVIOUS_DISPLAY
                | ACT_NEXT_DISPLAY
        )
    {
        let half = window_gap / 2.0;
        let r_min_x = r[0];
        let r_max_x = r[0] + r[2];
        let r_min_y = r[1];
        let r_max_y = r[1] + r[3];
        if r_min_x - min_x > 1.0 {
            r[0] += half;
            r[2] -= half;
        }
        if max_x - r_max_x > 1.0 {
            r[2] -= half;
        }
        if r_min_y - min_y > 1.0 {
            r[1] += half;
            r[3] -= half;
        }
        if max_y - r_max_y > 1.0 {
            r[3] -= half;
        }
        r[2] = r[2].max(1.0);
        r[3] = r[3].max(1.0);
        r = rect_integral(r);
    }

    let out = slice::from_raw_parts_mut(out_ptr, 4);
    out.copy_from_slice(&r);
    1
}

/// Computes `WindowLayoutGeometry.anchoredRect(...)` into `out_ptr`.
/// Returns `1` on valid action ID, `0` otherwise.
///
/// # Safety
/// `target_ptr`, `vis_ptr`, and `out_ptr` must point to 4 `f64`s;
/// `actual_w` and `actual_h` are passed by value.
#[no_mangle]
pub unsafe extern "C" fn vrs_win_anchored_rect(
    action_id: u32,
    target_ptr: *const f64,
    actual_w: f64,
    actual_h: f64,
    vis_ptr: *const f64,
    out_ptr: *mut f64,
) -> u8 {
    if target_ptr.is_null() || vis_ptr.is_null() || out_ptr.is_null() {
        return 0;
    }
    let t = slice::from_raw_parts(target_ptr, 4);
    let vis = slice::from_raw_parts(vis_ptr, 4);
    let out = slice::from_raw_parts_mut(out_ptr, 4);
    let target = [t[0], t[1], t[2], t[3]];
    if matches!(
        action_id,
        ACT_MAXIMIZE | ACT_RESTORE | ACT_PREVIOUS_DISPLAY | ACT_NEXT_DISPLAY | ACT_FULL_SCREEN
    ) {
        out.copy_from_slice(&rect_integral(target));
        return 1;
    }
    let w = actual_w.max(1.0);
    let h = actual_h.max(1.0);
    let t_min_x = target[0];
    let t_min_y = target[1];
    let t_max_x = target[0] + target[2];
    let t_max_y = target[1] + target[3];
    let t_mid_x = target[0] + target[2] / 2.0;
    let t_mid_y = target[1] + target[3] / 2.0;

    let (mut ox, mut oy) = match action_id {
        ACT_LEFT_HALF | ACT_BOTTOM_HALF | ACT_BOTTOM_THIRD | ACT_BOTTOM_TWO_THIRDS
        | ACT_BOTTOM_QUARTER | ACT_LOWER_MIDDLE_QUARTER | ACT_LEFT_THIRD | ACT_LEFT_TWO_THIRDS
        | ACT_LEFT_QUARTER | ACT_LEFT_MIDDLE_QUARTER | ACT_BOTTOM_LEFT_SIXTH
        | ACT_BOTTOM_LEFT => (t_min_x, t_min_y),
        ACT_RIGHT_HALF | ACT_RIGHT_THIRD | ACT_RIGHT_TWO_THIRDS | ACT_RIGHT_MIDDLE_QUARTER
        | ACT_RIGHT_QUARTER | ACT_BOTTOM_RIGHT_SIXTH | ACT_BOTTOM_RIGHT => (t_max_x - w, t_min_y),
        ACT_TOP_HALF | ACT_TOP_THIRD | ACT_TOP_TWO_THIRDS | ACT_TOP_QUARTER
        | ACT_UPPER_MIDDLE_QUARTER | ACT_TOP_LEFT_SIXTH | ACT_TOP_LEFT => (t_min_x, t_max_y - h),
        ACT_CENTER_THIRD | ACT_CENTER_HALF | ACT_CENTER_TWO_THIRDS | ACT_BOTTOM_CENTER_SIXTH => {
            (t_mid_x - w / 2.0, t_min_y)
        }
        ACT_MIDDLE_THIRD => (t_min_x, t_mid_y - h / 2.0),
        ACT_TOP_CENTER_SIXTH => (t_mid_x - w / 2.0, t_max_y - h),
        ACT_TOP_RIGHT_SIXTH | ACT_TOP_RIGHT => (t_max_x - w, t_max_y - h),
        ACT_MARGIN_MAXIMIZE | ACT_CENTER => (t_mid_x - w / 2.0, t_mid_y - h / 2.0),
        _ => return 0,
    };

    if w <= vis[2] {
        ox = ox.max(vis[0]).min(vis[0] + vis[2] - w);
    } else {
        ox = vis[0];
    }
    if h <= vis[3] {
        oy = oy.max(vis[1]).min(vis[1] + vis[3] - h);
    } else {
        oy = vis[1];
    }
    out.copy_from_slice(&rect_integral([ox, oy, w, h]));
    1
}

/// Finds the nearest neighbour display index in `direction` (`0=left, 1=right, 2=up, 3=down`).
/// `frames_flat_ptr` holds `frame_count` rects of `[x, y, w, h]`. Returns `-1` if none.
///
/// # Safety
/// `frames_flat_ptr` must be valid for `frame_count * 4` `f64` reads.
#[no_mangle]
pub unsafe extern "C" fn vrs_win_neighbour_index(
    current_idx: i64,
    frames_flat_ptr: *const f64,
    frame_count: usize,
    direction: u8,
) -> i64 {
    if frames_flat_ptr.is_null() || current_idx < 0 || (current_idx as usize) >= frame_count {
        return -1;
    }
    let flat = slice::from_raw_parts(frames_flat_ptr, frame_count * 4);
    let cur_i = current_idx as usize;
    let cx = flat[cur_i * 4];
    let cy = flat[cur_i * 4 + 1];
    let cw = flat[cur_i * 4 + 2];
    let ch = flat[cur_i * 4 + 3];
    let c_max_x = cx + cw;
    let c_max_y = cy + ch;
    let c_mid_x = cx + cw / 2.0;
    let c_mid_y = cy + ch / 2.0;
    let _ = c_max_x;

    let mut best: Option<(usize, f64, f64)> = None;
    for i in 0..frame_count {
        let fx = flat[i * 4];
        let fy = flat[i * 4 + 1];
        let fw = flat[i * 4 + 2];
        let fh = flat[i * 4 + 3];
        let f_max_y = fy + fh;
        let f_mid_x = fx + fw / 2.0;
        let f_mid_y = fy + fh / 2.0;

        let (eligible, pos, cdist) = match direction {
            0 => (fx < cx, fx, (f_mid_y - c_mid_y).abs()),
            1 => (fx > cx, fx, (f_mid_y - c_mid_y).abs()),
            2 => (fy >= c_max_y, fy, (f_mid_x - c_mid_x).abs()),
            3 => (f_max_y <= cy, f_max_y, (f_mid_x - c_mid_x).abs()),
            _ => return -1,
        };
        if !eligible {
            continue;
        }
        let better = match best {
            None => true,
            Some((bi, bp, bc)) => {
                if pos != bp {
                    match direction {
                        1 | 2 => pos < bp,
                        _ => pos > bp,
                    }
                } else if cdist != bc {
                    cdist < bc
                } else {
                    i < bi
                }
            }
        };
        if better {
            best = Some((i, pos, cdist));
        }
    }
    best.map(|(i, _, _)| i as i64).unwrap_or(-1)
}

/// Returns `1` if `actual` moves toward (or matches within `tolerance`) `requested`
/// relative to `earlier`.
///
/// # Safety
/// `actual_ptr`, `earlier_ptr`, and `req_ptr` must each point to 4 contiguous `f64` values.
#[no_mangle]
pub unsafe extern "C" fn vrs_win_settled_refresh_accepts(
    actual_ptr: *const f64,
    earlier_ptr: *const f64,
    req_ptr: *const f64,
    tolerance: f64,
) -> u8 {
    if actual_ptr.is_null() || earlier_ptr.is_null() || req_ptr.is_null() {
        return 0;
    }
    let a = slice::from_raw_parts(actual_ptr, 4);
    let e = slice::from_raw_parts(earlier_ptr, 4);
    let r = slice::from_raw_parts(req_ptr, 4);
    let close = (a[0] - r[0]).abs() <= tolerance
        && (a[1] - r[1]).abs() <= tolerance
        && (a[2] - r[2]).abs() <= tolerance
        && (a[3] - r[3]).abs() <= tolerance;
    if close {
        return 1;
    }
    for i in 0..4 {
        if (a[i] - r[i]).abs() > (e[i] - r[i]).abs() + tolerance {
            return 0;
        }
    }
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rects_gaps_and_neighbours() {
        let cur = [100.0, 100.0, 800.0, 600.0];
        let vis = [0.0, 0.0, 1920.0, 1080.0];
        let mut out = [0.0; 4];
        unsafe {
            assert_eq!(vrs_win_rect(ACT_LEFT_HALF, cur.as_ptr(), vis.as_ptr(), 16.0, 8.0, 5.0, out.as_mut_ptr()), 1);
            // screenGap=8 -> [8,8,1904,1064]; leftHalf -> [8,8,952,1064]; windowGap=16 -> shave 8 off maxX -> [8,8,944,1064]
            assert_eq!(out, [8.0, 8.0, 944.0, 1064.0]);

            let frames = [
                0.0, 0.0, 1920.0, 1080.0,
                1920.0, 0.0, 1920.0, 1080.0,
                -1920.0, 0.0, 1920.0, 1080.0,
            ];
            assert_eq!(vrs_win_neighbour_index(0, frames.as_ptr(), 3, 1), 1);
            assert_eq!(vrs_win_neighbour_index(0, frames.as_ptr(), 3, 0), 2);
            assert_eq!(vrs_win_neighbour_index(1, frames.as_ptr(), 3, 1), -1);
            assert_eq!(vrs_win_neighbour_index(0, frames.as_ptr(), 3, 2), -1);

            let mut anc = [0.0; 4];
            assert_eq!(vrs_win_anchored_rect(ACT_TOP_RIGHT, out.as_ptr(), 500.0, 400.0, vis.as_ptr(), anc.as_mut_ptr()), 1);
            assert_eq!(anc, [452.0, 672.0, 500.0, 400.0]);
        }
    }
}
