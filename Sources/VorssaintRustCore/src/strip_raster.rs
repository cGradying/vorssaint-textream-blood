// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Painter for the Arch menu bar pills. Draws the shapes laid out by Blood's
//! `vcore_strip_plan` into a premultiplied BGRA bitmap with the antialiased
//! edges Core Graphics gave them. One pill is one call with no allocation.

use std::ops::Range;
use std::slice;

const WORDS: usize = 10;
const FILL: f64 = 0.0;
const STROKE: f64 = 1.0;
const MASK: f64 = 2.0;
/// Subsamples a side for pixels on a rounded corner.
const GRID: usize = 8;

/// A rounded rectangle in pixels, from the bottom left.
#[derive(Clone, Copy)]
struct Shape {
    left: f64,
    bottom: f64,
    right: f64,
    top: f64,
    radius: f64,
}

impl Shape {
    fn grown(self, by: f64) -> Shape {
        Shape {
            left: self.left - by,
            bottom: self.bottom - by,
            right: self.right + by,
            top: self.top + by,
            radius: (self.radius + by).max(0.0),
        }
    }

    /// The columns of row `py` that the shape covers whole, corners left out.
    fn solid(&self, py: usize) -> Range<usize> {
        let y = py as f64;
        if y < self.bottom || y + 1.0 > self.top {
            return 0..0;
        }
        let r = self.radius.min((self.right - self.left) / 2.0).min((self.top - self.bottom) / 2.0).max(0.0);
        (self.left + r).ceil().max(0.0) as usize..(self.right - r).floor().max(0.0) as usize
    }

    /// The share of the pixel at `px`, `py` that the shape covers.
    fn coverage(&self, px: usize, py: usize) -> f64 {
        let (x, y) = (px as f64, py as f64);
        let across = (self.right.min(x + 1.0) - self.left.max(x)).max(0.0);
        let along = (self.top.min(y + 1.0) - self.bottom.max(y)).max(0.0);
        let area = across * along;
        let r = self.radius.min((self.right - self.left) / 2.0).min((self.top - self.bottom) / 2.0);
        let beside = x < self.left + r || x + 1.0 > self.right - r;
        let above = y < self.bottom + r || y + 1.0 > self.top - r;
        if area == 0.0 || r <= 0.0 || !beside || !above {
            return area;
        }
        let mut hits = 0;
        for sy in 0..GRID {
            let v = y + (sy as f64 + 0.5) / GRID as f64;
            let dy = (self.bottom + r - v).max(v - (self.top - r)).max(0.0);
            for sx in 0..GRID {
                let u = x + (sx as f64 + 0.5) / GRID as f64;
                let dx = (self.left + r - u).max(u - (self.right - r)).max(0.0);
                let inside = u >= self.left && u <= self.right && v >= self.bottom && v <= self.top;
                hits += usize::from(inside && dx * dx + dy * dy <= r * r);
            }
        }
        hits as f64 / (GRID * GRID) as f64
    }
}

/// Lays `rgb` at `alpha` over a premultiplied BGRA pixel.
#[inline]
fn blend(pixel: &mut [u8], rgb: [u8; 3], alpha: f64) {
    let a = (alpha * 255.0 + 0.5) as u32;
    if a == 0 {
        return;
    }
    let keep = 255 - a;
    for (channel, value) in pixel.iter_mut().zip([rgb[2], rgb[1], rgb[0], 255]) {
        *channel = ((value as u32 * a + *channel as u32 * keep + 127) / 255) as u8;
    }
}

/// Coverage images of one size, one after the other, each top row first.
pub struct Masks<'a> {
    pub pixels: &'a [u8],
    pub width: usize,
}

/// The bitmap: `height` rows of `stride` bytes, top row first.
pub struct Canvas<'a> {
    pub pixels: &'a mut [u8],
    pub width: usize,
    pub height: usize,
    pub stride: usize,
}

/// `scale` is pixels per point; `palette` holds RGB triplets. Masks are as tall
/// as the canvas. Whatever falls outside is clipped, and a shape with an
/// unknown ink, mask or kind is skipped.
pub fn raster(shapes: &[f64], scale: f64, palette: &[u8], masks: &Masks, canvas: Canvas) -> bool {
    let Canvas { pixels, width, height, stride } = canvas;
    let fits = width.checked_mul(4).is_some_and(|row| row <= stride)
        && stride.checked_mul(height).is_some_and(|len| len <= pixels.len());
    if width == 0 || height == 0 || !fits || !(scale > 0.0) {
        return false;
    }
    for row in pixels.chunks_exact_mut(stride).take(height) {
        row[..width * 4].fill(0);
    }
    for op in shapes.chunks_exact(WORDS) {
        let (ink, alpha) = (op[7] as usize, op[8].clamp(0.0, 1.0));
        let Some(&[r, g, b]) = palette.chunks_exact(3).nth(ink).and_then(|c| c.first_chunk::<3>()) else { continue };
        let rgb = [r, g, b];
        if op[0] == MASK {
            let size = masks.width.saturating_mul(height);
            let start = (op[6] as usize).saturating_mul(size);
            let Some(mask) = masks.pixels.get(start..start.saturating_add(size)) else { continue };
            let left = (op[1] * scale).round() as usize;
            for row in 0..height {
                for column in 0..masks.width.min(width.saturating_sub(left)) {
                    let cover = mask[row * masks.width + column];
                    if cover > 0 {
                        let at = row * stride + (left + column) * 4;
                        blend(&mut pixels[at..at + 4], rgb, alpha * cover as f64 / 255.0);
                    }
                }
            }
            continue;
        }
        let shape = Shape {
            left: op[1] * scale,
            bottom: op[2] * scale,
            right: (op[1] + op[3]) * scale,
            top: (op[2] + op[4]) * scale,
            radius: op[5] * scale,
        };
        let half = op[6] * scale / 2.0;
        let (outer, inner) = match op[0] {
            FILL => (shape, None),
            STROKE => (shape.grown(half), Some(shape.grown(-half))),
            _ => continue,
        };
        let columns = outer.left.max(0.0) as usize..(outer.right.ceil().max(0.0) as usize).min(width);
        for py in outer.bottom.max(0.0) as usize..(outer.top.ceil().max(0.0) as usize).min(height) {
            // Whole pixels need no sampling: a stroke is empty inside.
            let (filled, hollow) = (outer.solid(py), inner.map_or(0..0, |s| s.solid(py)));
            let mut px = columns.start;
            while px < columns.end {
                if hollow.contains(&px) {
                    px = hollow.end;
                    continue;
                }
                let cover = if inner.is_none() && filled.contains(&px) {
                    1.0
                } else {
                    outer.coverage(px, py) - inner.map_or(0.0, |s| s.coverage(px, py))
                };
                if cover > 0.0 {
                    let at = (height - 1 - py) * stride + px * 4;
                    blend(&mut pixels[at..at + 4], rgb, alpha * cover);
                }
                px += 1;
            }
        }
    }
    true
}

/// # Safety
/// Pointers must be valid for their stated lengths and `out_ptr` writable.
#[no_mangle]
pub unsafe extern "C" fn vrs_strip_raster(
    shapes_ptr: *const f64,
    shapes_len: usize,
    scale: f64,
    palette_ptr: *const u8,
    palette_len: usize,
    masks_ptr: *const u8,
    masks_len: usize,
    mask_width: usize,
    out_ptr: *mut u8,
    out_len: usize,
    width: usize,
    height: usize,
    stride: usize,
) -> u8 {
    if shapes_ptr.is_null() || palette_ptr.is_null() || masks_ptr.is_null() || out_ptr.is_null() {
        return 0;
    }
    raster(
        slice::from_raw_parts(shapes_ptr, shapes_len),
        scale,
        slice::from_raw_parts(palette_ptr, palette_len),
        &Masks { pixels: slice::from_raw_parts(masks_ptr, masks_len), width: mask_width },
        Canvas { pixels: slice::from_raw_parts_mut(out_ptr, out_len), width, height, stride },
    )
    .into()
}

#[cfg(test)]
mod tests {
    use super::*;

    const GREEN: [u8; 3] = [0, 255, 0];
    const NONE: Masks = Masks { pixels: &[], width: 0 };

    fn paint(shapes: &[f64], masks: &Masks) -> Vec<u8> {
        let mut pixels = vec![9u8; 20 * 20 * 4];
        let canvas = Canvas { pixels: &mut pixels, width: 20, height: 20, stride: 80 };
        assert!(raster(shapes, 2.0, &GREEN, masks, canvas));
        pixels
    }

    /// Alpha at `x` and `y` from the bottom.
    fn alpha(pixels: &[u8], x: usize, y: usize) -> u8 {
        pixels[(19 - y) * 80 + x * 4 + 3]
    }

    #[test]
    fn fills_cover_exactly_their_share_of_a_pixel() {
        // 1.25pt wide from 1pt: pixels 2 and 3 whole, half of pixel 4.
        let out = paint(&[FILL, 1.0, 0.0, 1.25, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0], &NONE);
        assert_eq!([1, 2, 3, 4, 5].map(|x| alpha(&out, x, 0)), [0, 255, 255, 128, 0]);
        assert_eq!((alpha(&out, 2, 1), alpha(&out, 2, 2)), (255, 0));
        let at = 19 * 80 + 4 * 4;
        assert_eq!(out[at..at + 4], [0, 128, 0, 128]);
    }

    #[test]
    fn corners_are_round_and_strokes_are_hollow() {
        let out = paint(&[FILL, 0.0, 0.0, 10.0, 10.0, 5.0, 0.0, 0.0, 1.0, 0.0], &NONE);
        let total: f64 = out.chunks(4).map(|p| p[3] as f64 / 255.0).sum();
        assert!((total - std::f64::consts::PI * 100.0).abs() < 1.0, "{total}");
        let out = paint(&[STROKE, 1.0, 1.0, 8.0, 8.0, 0.0, 1.0, 0.0, 1.0, 0.0], &NONE);
        assert_eq!([0, 1, 2, 3, 10].map(|x| alpha(&out, x, 10)), [0, 255, 255, 0, 0]);
    }

    #[test]
    fn solid_columns_are_exactly_the_whole_pixels_sampling_finds() {
        for step in 0..400 {
            let at = |n: usize| (step * n % 97) as f64 / 7.0;
            let (left, bottom) = (at(13), at(31));
            let shape = Shape { left, bottom, right: left + at(57), top: bottom + at(71), radius: at(5) / 3.0 };
            for py in 0..40 {
                assert!(shape.solid(py).all(|px| shape.coverage(px, py) == 1.0), "{step} {py}");
            }
        }
        let square = Shape { left: 2.0, bottom: 2.0, right: 18.0, top: 18.0, radius: 3.0 };
        assert_eq!((square.solid(1), square.solid(2), square.solid(17)), (0..0, 5..15, 5..15));
    }

    #[test]
    fn masks_land_upright_where_they_are_told() {
        // Two masks one pixel wide; the second is lit in its top row.
        let mut pixels = vec![0u8; 40];
        pixels[20] = 255;
        let out = paint(&[MASK, 3.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.5, 0.0], &Masks { pixels: &pixels, width: 1 });
        assert_eq!(alpha(&out, 6, 19), 128);
        assert_eq!(out.iter().filter(|b| **b > 0).count(), 2);
    }

    #[test]
    fn clips_and_rejects_bad_input() {
        let wild = [
            [FILL, -5.0, -5.0, 900.0, 900.0, 3.0, 0.0, 0.0, 1.0, 0.0],
            [FILL, f64::NAN, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0],
            [STROKE, 2.0, 2.0, 0.1, 0.1, 9.0, 5.0, 0.0, f64::NAN, 0.0],
            [MASK, 1e300, 0.0, 0.0, 0.0, 0.0, 1e300, 0.0, 1.0, 0.0],
            [FILL, 0.0, 0.0, 9.0, 9.0, 0.0, 0.0, 7.0, 1.0, 0.0],
            [9.0, 0.0, 0.0, 9.0, 9.0, 0.0, 0.0, 0.0, 1.0, 0.0],
        ];
        assert_eq!(alpha(&paint(&wild.concat(), &NONE), 10, 10), 255);
        let mut small = vec![7u8; 24 * 4 * 2];
        let canvas = Canvas { pixels: &mut small, width: 20, height: 2, stride: 96 };
        assert!(raster(&[], 2.0, &GREEN, &NONE, canvas));
        assert!(small.chunks(96).all(|row| row[..80].iter().all(|b| *b == 0) && row[80..].iter().all(|b| *b == 7)));
        for (width, height, stride) in [(21, 2, 80), (20, 3, 96), (usize::MAX, 2, 96), (0, 2, 96)] {
            assert!(!raster(&[], 2.0, &GREEN, &NONE, Canvas { pixels: &mut small, width, height, stride }));
        }
    }
}
