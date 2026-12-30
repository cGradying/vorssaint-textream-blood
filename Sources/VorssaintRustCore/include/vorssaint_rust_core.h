/* C ABI header for Sources/VorssaintRustCore (libvorssaint_rust_core.a). */
#ifndef VRS_VORSSAINT_RUST_CORE_H
#define VRS_VORSSAINT_RUST_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Recorder motion & smoothing */
double vrs_motion_smoothstep(double t);
double vrs_motion_smootherstep(double t);
double vrs_motion_overlay_opacity(double time, double start, double end, double fade);
uint8_t vrs_motion_filtfilt(const double *values_ptr, size_t len, double alpha, double *out_ptr);
size_t vrs_motion_resample_points(const double *times_ptr, const double *xs_ptr, const double *ys_ptr, size_t sample_count, int64_t frame_rate, double duration, double *out_xs_ptr, double *out_ys_ptr, size_t out_cap);
uint8_t vrs_motion_anchor_batch(const double *sm_xs_ptr, const double *sm_ys_ptr, const double *raw_xs_ptr, const double *raw_ys_ptr, size_t count, const double *click_times_ptr, const uint8_t *click_downs_ptr, size_t click_count, int64_t frame_rate, double *out_xs_ptr, double *out_ys_ptr);
uint8_t vrs_motion_is_shaking(const double *xs_ptr, const double *ys_ptr, size_t count, int64_t index, int64_t frame_rate);
uint8_t vrs_motion_spring_path(const double *targets_ptr, size_t len, int64_t frame_rate, double *out_ptr);

/* Keyboard debounce gate */
uint8_t vrs_kb_eval_event(int64_t key_code, uint8_t is_auto_repeat, uint8_t is_key_down, uint64_t timestamp_ns, int64_t window_ms, uint8_t enabled, uint8_t *state_flags_ptr, uint64_t *state_u64s_ptr, int64_t *last_key_ptr);

/* Disk capacity & NVMe SMART */
uint8_t vrs_disk_capacity(uint64_t total, uint8_t has_raw, uint64_t raw_free, uint8_t has_imp, uint64_t imp_free, uint64_t *out_triple_ptr, uint8_t *out_has_purgeable_ptr);
uint8_t vrs_disk_nvme_bytes(uint8_t has_low, uint64_t low, uint8_t has_high, uint64_t high, uint64_t *out_val_ptr);
uint8_t vrs_disk_smart_celsius(uint8_t has_raw, uint64_t raw, double *out_val_ptr);
int64_t vrs_disk_health_percent(uint8_t has_used, uint64_t used);
size_t vrs_disk_fs_label(const uint8_t *type_ptr, size_t type_len, const uint8_t *name_ptr, size_t name_len, uint8_t *out_ptr, size_t out_cap);

/* App updates version comparison */
uint8_t vrs_appupd_is_uncomparable(const uint8_t *raw_ptr, size_t raw_len);
int32_t vrs_appupd_compare(const uint8_t *lhs_ptr, size_t lhs_len, const uint8_t *rhs_ptr, size_t rhs_len);
uint8_t vrs_appupd_is_newer(const uint8_t *cand_ptr, size_t cand_len, const uint8_t *inst_ptr, size_t inst_len);

/* Agent usage summary & Claude 5h block */
int64_t vrs_agent_bucket_index(const double *starts_ptr, size_t starts_len, double target);
uint8_t vrs_agent_claude_block(const double *dates_ptr, const int64_t *inputs_ptr, const int64_t *cache_writes_ptr, const int64_t *cache_reads_ptr, const int64_t *outputs_ptr, const int64_t *reasonings_ptr, const int64_t *reqs_ptr, const double *costs_ptr, const uint8_t *has_cost_ptr, const double *savings_ptr, size_t count, double now_ts, double block_len_secs, int64_t *out_ints_ptr, double *out_doubles_ptr);

/* Command bar pure arithmetic evaluator */
uint8_t vrs_expr_eval_pure_math(const uint8_t *input_ptr, size_t input_len, double *out_val_ptr, uint32_t *out_closings_ptr);

/* Display DDC/CI packets, gamma LUT & brightness keys */
size_t vrs_ddc_packet(const uint8_t *payload_ptr, size_t payload_len, uint8_t *out_ptr, size_t out_cap);
uint8_t vrs_ddc_parse_reply(const uint8_t *reply_ptr, size_t reply_len, uint8_t code, uint16_t *out_current_ptr, uint16_t *out_max_ptr);
uint32_t vrs_ddc_command_delay(uint64_t now_us, uint8_t has_last, uint64_t last_us);
uint8_t vrs_ddc_scale_gamma(const float *in_ptr, size_t len, float factor, float *out_ptr);
uint8_t vrs_ddc_key_event(int64_t subtype, int64_t data1, double *out_delta_ptr, uint8_t *out_is_down_ptr, uint8_t *out_is_repeat_ptr);

/* Window layout geometry & multi-display neighbours */
uint8_t vrs_win_rect(uint32_t action_id, const double *cur_ptr, const double *vis_ptr, double window_gap, double screen_gap, double margin_percent, double *out_ptr);
uint8_t vrs_win_anchored_rect(uint32_t action_id, const double *target_ptr, double actual_w, double actual_h, const double *vis_ptr, double *out_ptr);
int64_t vrs_win_neighbour_index(int64_t current_idx, const double *frames_flat_ptr, size_t frame_count, uint8_t direction);
uint8_t vrs_win_settled_refresh_accepts(const double *actual_ptr, const double *earlier_ptr, const double *req_ptr, double tolerance);

/* Peripheral battery parsing, classification & refresh gate */
int32_t vrs_pbatt_parse_percent(const uint8_t *bytes_ptr, size_t len);
uint8_t vrs_pbatt_classify_kind(const uint8_t *text_ptr, size_t text_len, const int64_t *usages_flat_ptr, size_t usage_count);
uint8_t vrs_pbatt_should_refresh(double now, double last_started, double last_finished, uint8_t is_running, double interval);

/* Media sizing & scroll wheel math */
uint8_t vrs_media_video_size_plan(int64_t target_bytes, double duration, double src_w, double src_h, double frame_rate, uint8_t has_audio, double scale, double *out_size_ptr, int64_t *out_rates_ptr);
uint8_t vrs_media_gif_size_plan(int64_t width, double fps, int64_t actual_bytes, int64_t target_bytes, int64_t *out_width_ptr, double *out_fps_ptr);
uint8_t vrs_media_target_size(uint8_t kind, double src_w, double src_h, int64_t max_dim, int64_t width, int64_t height, double *out_w_ptr, double *out_h_ptr);
double vrs_media_gif_start_fps(double duration, double preferred);
double vrs_scroll_discrete_ticks(int64_t line, double fixed_point, int64_t point);
double vrs_scroll_linear_lines(double ticks, int64_t lines_per_notch);

/* Zero-allocation JSONL log scanners (Antigravity & Claude Code) */
typedef struct {
    double created_at;
    uint64_t input_tokens;
    uint64_t cache_read_tokens;
    uint64_t output_tokens;
    uint64_t step_index;
    size_t model_off;
    size_t model_len;
    uint8_t has_created_at;
    uint8_t has_step_index;
    uint8_t has_tool_calls;
    uint8_t status_failed;
    uint8_t _pad[4];
} VrsAgLine;

typedef struct {
    double timestamp;
    uint64_t input_tokens;
    uint64_t cache_write_tokens;
    uint64_t cache_read_tokens;
    uint64_t output_tokens;
    uint64_t thinking_tokens;
    uint64_t long_cache_write_tokens;
    uint64_t web_search_requests;
    size_t session_off;
    size_t session_len;
    size_t cwd_off;
    size_t cwd_len;
    size_t request_off;
    size_t request_len;
    size_t msg_id_off;
    size_t msg_id_len;
    size_t model_off;
    size_t model_len;
    uint8_t has_timestamp;
    uint8_t is_sidechain;
    uint8_t is_api_error;
    uint8_t has_usage;
    uint8_t speed_fast;
    uint8_t geo_us;
    uint8_t stop_kind;
    uint8_t stop_present;
    uint8_t bash_id_count;
    uint8_t _pad[5];
    size_t bash_id_offs[16];
    size_t bash_id_lens[16];
} VrsClaudeLine;

int32_t vrs_parse_iso8601(const uint8_t *ptr, size_t len, double *out_epoch);
int32_t vrs_ag_scan_line(const uint8_t *ptr, size_t len, VrsAgLine *out);
uint8_t vrs_claude_classify_line(const uint8_t *ptr, size_t len);
int32_t vrs_claude_extract_assistant(const uint8_t *ptr, size_t len, VrsClaudeLine *out);

/* Direct macOS hardware telemetry (CPU, cores, GPU, top memory/CPU, names) */
uint8_t vrs_hw_cpu_aggregate(uint64_t *out_busy, uint64_t *out_total);
size_t vrs_hw_cpu_cores(const uint32_t *prev_ticks_ptr, size_t prev_core_count, uint8_t has_prev, size_t core_cap, uint32_t *out_ticks_ptr, double *out_usage_ptr);
uint8_t vrs_hw_gpu_utilization(double *out_pct);
uint32_t vrs_hw_gpu_core_count(void);
size_t vrs_hw_gpu_time_per_pid(int32_t *out_pids, double *out_ns, size_t cap);
size_t vrs_hw_proc_cpu_all(int32_t *out_pids, uint64_t *out_ns, size_t cap);
uint8_t vrs_hw_proc_cpu_prime(void);
size_t vrs_hw_proc_cpu_delta_top(size_t limit, double min_pct, uint32_t processor_count, uint64_t min_elapsed_ns, uint64_t max_age_ns, int32_t *out_pids, double *out_pcts, uint64_t *out_starts, uint8_t *out_primed, uint8_t *out_too_soon, size_t cap);
uint8_t vrs_hw_proc_gpu_prime(void);
size_t vrs_hw_proc_gpu_delta_top(size_t limit, double min_pct, uint64_t min_elapsed_ns, uint64_t max_age_ns, int32_t *out_pids, double *out_pcts, uint8_t *out_primed, uint8_t *out_too_soon, size_t cap);
size_t vrs_hw_proc_top_memory(size_t limit, int32_t *out_pids, uint64_t *out_bytes, size_t cap);
size_t vrs_hw_proc_name(int32_t pid, uint8_t *out_ptr, size_t cap);

typedef struct {
    double adapter_max_watts;
    int64_t voltage_mv;
    int64_t amperage_ma;
    int64_t current_capacity;
    int64_t max_capacity;
    int64_t cycle_count;
    int64_t design_capacity;
    int64_t full_charge_capacity;
    uint32_t present_mask;
    uint8_t flags;
    uint8_t _pad[3];
} VrsBatterySnapshot;

size_t vrs_hw_net_counters(uint8_t *out_names, uint64_t *out_rx, uint64_t *out_tx, size_t cap);
size_t vrs_hw_disk_io_counters(uint8_t *out_names, uint64_t *out_read, uint64_t *out_write, size_t cap);
uint8_t vrs_hw_battery_snapshot(VrsBatterySnapshot *out);

/* Whether Mission Control or a like overview is up (window numbers first, details only where needed) */
uint8_t vrs_overview_visible(double width, double height);

/* Menu bar pills: Blood's shapes and text masks into premultiplied BGRA */
uint8_t vrs_strip_raster(const double *shapes_ptr, size_t shapes_len, double scale, const uint8_t *palette_ptr, size_t palette_len, const uint8_t *masks_ptr, size_t masks_len, size_t mask_width, uint8_t *out_ptr, size_t out_len, size_t width, size_t height, size_t stride);

#ifdef __cplusplus
}
#endif

#endif /* VRS_VORSSAINT_RUST_CORE_H */
