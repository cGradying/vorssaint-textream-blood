# VorssaintBloodCore

Pure-logic hot-path kernels written in [Blood `v0.0.25`](https://github.com/anomalyco/blood) (MIT), compiled to a single static library (`libvorssaint_core.a`) with `--rt-prefix vcore` and linked into Swift via Clang modulemap (`module.modulemap` + `include/vorssaint_core.h`).

## Architecture

- **21 logic modules + `package.blood`** (`5,958` LOC)
- **84 `@export("vcore_*")` C-ABI entry points** (`89` `T _vcore_*` symbols including 5 runtime hooks)
- **Hybrid Blood ↔ Rust cross-language FFI**: `recorder_timeline.blood` declares `extern service RustMotion` and directly invokes Rust's `_vrs_motion_resample_points`, `_vrs_motion_filtfilt`, and `_vrs_motion_anchor_batch` inside `vcore_motion_solve_timeline` (resolved at final link time against `libvorssaint_rust_core.a`).
- **31+ Swift integration sites** — every call site checks `vcore_last_trap_code() == 0` and falls back to the original Swift implementation on traps, non-ASCII text, multi-scalar graphemes (e.g. ZWJ emoji, NFD combining sequences), buffer truncation, or edge-case Unicode ordering.
- **No external dependencies or dynamic runtime** — built statically with `--release --emit staticlib --opt 3 --rt-prefix vcore`.

## Modules

| Module | Exports | Swift Integration |
|---|---|---|
| `speech_align.blood` | `vcore_speech_match_step`, `vcore_speech_best_offset`, `vcore_speech_should_commit`, `vcore_speech_text_direction`, `vcore_speech_advance_past_annotations`, `vcore_speech_annotation_ranges` | Teleprompter speech alignment & direction |
| `command_bar.blood` | `vcore_cb_score_ascii`, `vcore_cb_rank_batch`, `vcore_cb_highlight_ascii` | `CommandBarSupport.swift` |
| `clipboard_search.blood` | `vcore_clip_score_ascii`, `vcore_clip_rank_batch` | `ClipboardHistorySupport.swift` |
| `lyrics.blood` | `vcore_lyrics_parse`, `vcore_lyrics_active_index` | `NotchLyricsSupport.swift` |
| `watch.blood` | `vcore_watch_quantize_fingerprint`, `vcore_watch_same_fingerprint`, `vcore_watch_parse_number` | `NotchWatchSupport.swift` |
| `url_clean.blood` | `vcore_url_clean_query` | `Core/URLCleaning.swift` |
| `snippets.blood` | `vcore_snippet_completes`, `vcore_snippet_match_best`, `vcore_snippet_needs_clipboard` | `TextSnippetSupport.swift` |
| `file_search.blood` | `vcore_fs_escape_md`, `vcore_fs_is_ignored` | `CommandBarFileSearchSupport.swift` |
| `color.blood` | `vcore_color_parse`, `vcore_color_rgb_to_hsl` | `Core/ColorValue.swift` |
| `semver.blood` | `vcore_semver_compare`, `vcore_semver_is_newer` | `UpdateServiceSupport.swift` |
| `fan_curve.blood` | `vcore_fan_interpolate`, `vcore_fan_target_rpm_matches` | `FanControlSupport.swift` |
| `metrics.blood` | `vcore_metric_memory_used`, `vcore_metric_app_memory`, `vcore_metric_scale_1024`, `vcore_vad_process` | `MetricFormat.swift`, `TeleprompterVoiceActivityDetector.swift` |
| `menu_strip.blood` | `vcore_strip_plan` *(painted by Rust `vrs_strip_raster`)* | `MenuBarStrip.swift` |
| `agent_pricing.blood` | `vcore_agent_compute_cost` | `AgentPricing.swift` |
| `calc.blood` | `vcore_calc_looks_like_date_or_time`, `vcore_calc_expr_without_equals`, `vcore_calc_fraction_digits`, `vcore_calc_feet_and_inches`, `vcore_calc_significant_rounded` | `CommandBarCalculator.swift` |
| `scratchpad.blood` | `vcore_scratchpad_sanitized_text_size`, `vcore_scratchpad_sanitized_opacity`, `vcore_scratchpad_line_starts`, `vcore_scratchpad_task_marker`, `vcore_scratchpad_task_box_at` | `ScratchpadSupport.swift` |
| `system_gates.blood` | `vcore_battery_remaining_seconds`, `vcore_battery_formatted_parts`, `vcore_sustained_alert_step`, `vcore_notch_artwork_tint`, `vcore_url_escape_unreserved` | `BatteryTimeSupport.swift`, `SustainedAlertGate.swift`, `NotchMusicSupport.swift`, `CommandBarLinks.swift` |
| `image_ops.blood` | `vcore_img_has_transparency_rgba32`, `vcore_img_alpha_bbox`, `vcore_img_alpha_sum`, `vcore_img_erase_blend_rgba` *(plus unwired `vcore_img_scramble_rgba`, `vcore_scroll_*`)* | `ScreenshotImageFile.swift`, `ScreenshotScrollingCapture.swift`, `ScreenshotRenderer.swift`, `ScreenshotSupport.swift` |
| `heavy_data.blood` | `vcore_fnv1a_update`, `vcore_cleaner_looks_like_bundle_id`, `vcore_cleaner_is_team_id`, `vcore_cleaner_is_protected_bundle_id`, `vcore_cleaner_contains_uuid`, `vcore_cleaner_is_owned_batch`, `vcore_cleaner_shares_vendor_batch` | `AgentUsageArchive.swift`, `CleanerSupport.swift` |
| `recorder_timeline.blood` | `vcore_motion_solve_timeline` *(hybrid Blood → Rust)*, `vcore_motion_pointer_opacity`, `vcore_motion_focus_clusters`, `vcore_recorder_snapped_rect` *(plus unwired benchmarked `vcore_motion_spring_path`)* | `RecorderMotion.swift`, `RecorderComposerPlan.swift`, `RecorderSupport.swift` |
| `scroll_gesture.blood` | `vcore_gesture_decide`, `vcore_gesture_resize_edges`, `vcore_gesture_directional_action`, `vcore_scroll_zoom_delta`, `vcore_scroll_inversion_plan` | `WindowGestureSupport.swift`, `ScrollWheelSupport.swift` |

## Build & Verify

```sh
cd Sources/VorssaintBloodCore
$HOME/.blood/bin/blood check
$HOME/.blood/bin/blood test
$HOME/.blood/bin/blood test --asan --engine native -k "agent pricing" ...
$HOME/.blood/bin/blood test --ubsan --engine native -k "agent pricing" ...
$HOME/.blood/bin/blood build vorssaint_core --release --emit staticlib --opt 3 --rt-prefix vcore --emit-header include/vorssaint_core.h -o libvorssaint_core.a
```

`build.sh` automatically rebuilds `libvorssaint_core.a` whenever any `*.blood` file is newer than the archive and `blood` is installed at `$HOME/.blood/bin/blood`.

## Caveats

- Blood `v0.0.25` is pre-alpha software (no pre-1.0 backward-compatibility guarantee).
- Its standard library archive targets macOS 15.0+, producing one harmless linker deployment-target warning when linking Vorssaint's macOS 14.0 target on macOS 15+.
- Only pure, deterministic computation kernels live here; AppKit, SwiftUI, CoreGraphics, IOKit, AVFoundation, Combine, FinderSync, and privileged helper layers remain in Swift.
