# VorssaintRustCore

Zero-dependency Rust (`std`-only) static library (`libvorssaint_rust_core.a`, `vrs_*` C ABI) complementing `Sources/VorssaintBloodCore/` for Vorssaint's pure-logic subsystems.

## Modules (14 modules, 59 `vrs_*` exports, `5,404` LOC)

- `recorder_motion.rs` — smoothstep/smootherstep, overlay opacity, zero-phase `filtfilt`, resampling, click anchoring, shake detection *(also called directly from Blood `recorder_timeline.blood` via `extern service RustMotion`)*
- `keyboard_debounce.rs` — per-key bounce gate with stale-clock sanitization
- `disk_smart.rs` — volume capacity math, NVMe data-unit bytes, SMART Kelvin→Celsius, wear health %, filesystem labels
- `app_updates.rs` — numeric-aware version core extraction, comparison, `is_newer`, `is_uncomparable`
- `agent_summary.rs` — timestamp bucket bisection and 5-hour Claude usage block rollup
- `expr_eval.rs` — pure ASCII arithmetic fast-path (rejects units, `%`, commas, and non-ASCII to fall back to Swift)
- `brightness_ddc.rs` — DDC/CI packet framing & XOR checksum, reply parser *(kept in Rust; Swift uses inline 10-byte loop where faster)*, 50 ms pacing, gamma LUT scaling, brightness key decoder
- `window_layout.rs` — all 41 tiling rectangles, screen/window gap clamping, anchored rects, directional neighbour search, settle tolerance check
- `peripheral_battery.rs` — ASCII percent parsing, device kind classification (text + HID usages), Bluetooth refresh throttle
- `scroll_media.rs` — video/GIF target-size plans, GIF start FPS, discrete/linear scroll tick normalization, spring solver benchmark kernel
- `strip_raster.rs` — paints the menu bar pills planned by Blood's `vcore_strip_plan` into a premultiplied BGRA surface
- `window_probe.rs` — whether Mission Control or a like overview is up, describing only the windows that can tell

## Build

`build.sh` compiles the crate automatically when `rustc`/`cargo` is installed (targeting `macos 14.0` arm64 with `RUSTFLAGS="-C embed-bitcode=no"` and `lto = false` for clean Apple `ld`/`nm` compatibility). `libvorssaint_rust_core.a` is gitignored so large `std` archive objects are not pushed to GitHub.

`FanControlHelper` intentionally links neither `VorssaintBloodCore` nor `VorssaintRustCore`.
