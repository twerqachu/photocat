#include "pc_internal.h"

int pc_gpu_is_available(void) { return 0; }
const char *pc_gpu_device_name(void) { return "CPU (C11 portable)"; }
void pc_gpu_set_enabled(int enabled) { (void)enabled; }

int pc_gpu_guided_filter_scalar(const float *guide, const float *src, float *dst,
                                int w, int h, int radius, float eps) {
    (void)guide; (void)src; (void)dst; (void)w; (void)h; (void)radius; (void)eps;
    return 0;
}

int pc_gpu_blur_rgb_plane(const float *src_rgba, float *dst_rgb,
                          int w, int h, int radius, int passes) {
    (void)src_rgba; (void)dst_rgb; (void)w; (void)h; (void)radius; (void)passes;
    return 0;
}

int pc_gpu_resize(const pc_image_t *src, pc_image_t *dst) {
    (void)src; (void)dst;
    return 0;
}

int pc_gpu_to_rgba8(const pc_image_t *src, int highlight_clip,
                    int focus_mask, float focus_threshold, uint8_t *dst_rgba8) {
    (void)src; (void)highlight_clip; (void)focus_mask; (void)focus_threshold; (void)dst_rgba8;
    return 0;
}

int pc_gpu_stage1_develop(const pc_image_t *base, pc_image_t *dst,
                          const pc_edit_params_t *p,
                          const float *lin_buf_opt,
                          const float *tone_logY_opt,
                          const float *tone_base_opt,
                          const float wb_m[9],
                          float pivot_lin,
                          int use_develop,
                          int has_curve_rgb, int has_curve_r, int has_curve_g, int has_curve_b,
                          const float lut_rgb[1024], const float lut_r[1024],
                          const float lut_g[1024], const float lut_b[1024]) {
    (void)base; (void)dst; (void)p; (void)lin_buf_opt; (void)tone_logY_opt; (void)tone_base_opt;
    (void)wb_m; (void)pivot_lin; (void)use_develop;
    (void)has_curve_rgb; (void)has_curve_r; (void)has_curve_g; (void)has_curve_b;
    (void)lut_rgb; (void)lut_r; (void)lut_g; (void)lut_b;
    return 0;
}

int pc_gpu_stage2_filters(const pc_image_t *dev, pc_image_t *dst,
                          const pc_edit_params_t *p,
                          const pc_lut3d_t *lut,
                          const float *g_small, const float *g_med, const float *g_large,
                          const float *blur_glow_lin, const float *dehaze_t,
                          const float *depth_map, const float *sun_buf,
                          int sun_w, int sun_h,
                          float accent_p02, float accent_p50, float accent_p98,
                          const float cast_m[9],
                          float air_r, float air_g, float air_b,
                          float tone_hi_a, float tone_hi_b,
                          float tone_sh_a, float tone_sh_b,
                          float matte_tint_a, float matte_tint_b,
                          uint32_t stage2_flags) {
    (void)dev; (void)dst; (void)p; (void)lut; (void)g_small; (void)g_med; (void)g_large;
    (void)blur_glow_lin; (void)dehaze_t; (void)depth_map; (void)sun_buf; (void)sun_w; (void)sun_h;
    (void)accent_p02; (void)accent_p50; (void)accent_p98; (void)cast_m;
    (void)air_r; (void)air_g; (void)air_b;
    (void)tone_hi_a; (void)tone_hi_b; (void)tone_sh_a; (void)tone_sh_b;
    (void)matte_tint_a; (void)matte_tint_b; (void)stage2_flags;
    return 0;
}

int pc_gpu_apply_rsfnet(const pc_image_t *src, pc_image_t *dst,
                        const float *pix_masks, int k_ch, int hm, int wm,
                        int ww, int hh, int pad_left, int pad_top,
                        int eff_w, int eff_h, const float shift[3],
                        float mean_val, float amount) {
    (void)src; (void)dst; (void)pix_masks; (void)k_ch; (void)hm; (void)wm;
    (void)ww; (void)hh; (void)pad_left; (void)pad_top;
    (void)eff_w; (void)eff_h; (void)shift; (void)mean_val; (void)amount;
    return 0;
}

int pc_gpu_apply_lut_retouch(const pc_image_t *src, pc_image_t *dst,
                             int is_adaint, int d1, int d3,
                             const float *aux, const float *lut3d,
                             float amount) {
    (void)src; (void)dst; (void)is_adaint; (void)d1; (void)d3;
    (void)aux; (void)lut3d; (void)amount;
    return 0;
}

int pc_gpu_apply_mask_display(pc_image_t *img, const float *alpha,
                              const float *blur_luma_opt,
                              const pc_mask_layer_t *m,
                              int apply_linear_fallback,
                              const float wb_m[9], float exp_mult) {
    (void)img; (void)alpha; (void)blur_luma_opt; (void)m;
    (void)apply_linear_fallback; (void)wb_m; (void)exp_mult;
    return 0;
}
