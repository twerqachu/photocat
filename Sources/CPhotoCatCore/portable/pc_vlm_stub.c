#include "photocat_core.h"

#include <stdio.h>

pc_status_t pc_vlm_init(const char *model_path, const char *mmproj_path,
                        char *out_err, size_t out_err_len) {
    (void)model_path; (void)mmproj_path;
    if (out_err && out_err_len > 0) {
        snprintf(out_err, out_err_len, "VLM backend disabled in portable build");
    }
    return PC_ERR_UNSUPPORTED;
}

void pc_vlm_shutdown(void) {}
int pc_vlm_is_loaded(void) { return 0; }

pc_status_t pc_vlm_analyze(const pc_image_t *img,
                           const char *user_prompt,
                           const char *telemetry_json,
                           char *out_json, size_t out_json_len,
                           double *out_infer_ms,
                           pc_vlm_status_fn status_cb, void *status_user_data,
                           char *out_err, size_t out_err_len) {
    (void)img; (void)user_prompt; (void)telemetry_json;
    (void)out_json; (void)out_json_len; (void)out_infer_ms;
    (void)status_cb; (void)status_user_data;
    if (out_err && out_err_len > 0) {
        snprintf(out_err, out_err_len, "VLM backend disabled in portable build");
    }
    return PC_ERR_UNSUPPORTED;
}
