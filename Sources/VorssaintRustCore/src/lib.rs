// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

//! Native Rust core for Vorssaint (`libvorssaint_rust_core.a`, `vrs_*` C ABI).
//! Complementary to and called by `Sources/VorssaintBloodCore/`; zero external crates.

pub mod agent_summary;
pub mod app_updates;
pub mod brightness_ddc;
pub mod disk_smart;
pub mod expr_eval;
pub mod hw_telemetry;
pub mod keyboard_debounce;
pub mod log_scanner;
pub mod peripheral_battery;
pub mod recorder_motion;
pub mod scroll_media;
pub mod strip_raster;
pub mod window_layout;
pub mod window_probe;
