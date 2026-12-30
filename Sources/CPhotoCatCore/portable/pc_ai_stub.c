#include "pc_internal.h"

pc_status_t pc_ai_init(const char *models_dir) {
    (void)models_dir;
    return PC_OK;
}

void pc_ai_shutdown(void) {}
int pc_ai_is_available(void) { return 0; }
int pc_ai_has_3dlut_model(void) { return 0; }
int pc_ai_has_geoclip(void) { return 0; }
int pc_ai_has_rsfnet(void) { return 0; }
int pc_ai_has_retouch_model(int style) { (void)style; return 0; }
int pc_ai_has_aesthetic_model(void) { return 0; }
int pc_ai_has_inpaint_model(void) { return 0; }
int pc_ai_has_depth_model(void) { return 0; }
int pc_ai_has_lama_model(void) { return 0; }
int pc_ai_has_denoise_model(void) { return 0; }
int pc_ai_has_superres_model(void) { return 0; }

pc_status_t pc_ai_predict_params(const pc_image_t *img, int style_id, pc_ai_prediction_t *out_pred) {
    (void)img; (void)style_id; (void)out_pred;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_generate_adaptive_cube(const pc_image_t *img, const char *out_cube_path, float *out_weights3) {
    (void)img; (void)out_cube_path; (void)out_weights3;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_geolocate(const pc_image_t *img, pc_geo_prediction_t *out_pred) {
    (void)img; (void)out_pred;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_clip_embed(const pc_image_t *img, float out_embed768[768]) {
    (void)img; (void)out_embed768;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_predict_aesthetic(const pc_image_t *img,
                                    float *out_score_10,
                                    float *out_embed768_opt) {
    (void)img; (void)out_score_10; (void)out_embed768_opt;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_apply_rsfnet(const pc_image_t *src, int style, float amount_01, pc_image_t **out_dst) {
    (void)src; (void)style; (void)amount_01; (void)out_dst;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_estimate_retouch_sliders(const pc_image_t *src, int style, pc_edit_params_t *out_sliders) {
    (void)src; (void)style; (void)out_sliders;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_inpaint_rgb8(const uint8_t *rgb_chw, const uint8_t *mask_1ch, int w, int h, uint8_t *out_rgb_chw) {
    (void)rgb_chw; (void)mask_1ch; (void)w; (void)h; (void)out_rgb_chw;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_predict_depth(const pc_image_t *img, float *out_depth, int dst_w, int dst_h) {
    (void)img; (void)out_depth; (void)dst_w; (void)dst_h;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_inpaint_lama_rgb8(const uint8_t *rgb_chw, const uint8_t *mask_1ch, int w, int h, uint8_t *out_rgb_chw) {
    (void)rgb_chw; (void)mask_1ch; (void)w; (void)h; (void)out_rgb_chw;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_denoise_neural(const pc_image_t *src, float amount_01, pc_image_t **out_dst) {
    (void)src; (void)amount_01; (void)out_dst;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_super_resolution(const pc_image_t *src, int scale, pc_image_t **out_dst) {
    (void)src; (void)scale; (void)out_dst;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_apply_retouch_with_fit(const pc_image_t *src, int style, float amount_01,
                                         pc_image_t **out_dst, pc_edit_params_t *out_fitted) {
    (void)src; (void)style; (void)amount_01; (void)out_dst; (void)out_fitted;
    return PC_ERR_UNSUPPORTED;
}

pc_status_t pc_ai_apply_retouch_ex(const pc_image_t *src, int style, float amount_01,
                                   const pc_image_t *drag_base, pc_image_t **out_dst) {
    (void)src; (void)style; (void)amount_01; (void)drag_base; (void)out_dst;
    return PC_ERR_UNSUPPORTED;
}
