#ifndef PHOTOCAT_INTERNAL_H
#define PHOTOCAT_INTERNAL_H

#include "photocat_core.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ============================================================================
 * Fast math helpers
 * ============================================================================ */

static inline float pc_clampf(float x, float lo, float hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

static inline int pc_clampi(int x, int lo, int hi) {
    if (x < lo) return lo;
    if (x > hi) return hi;
    return x;
}

static inline float pc_lerpf(float a, float b, float t) {
    return a + (b - a) * t;
}

static inline float pc_smoothstep(float edge0, float edge1, float x) {
    if (edge1 == edge0) return x >= edge1 ? 1.0f : 0.0f;
    float t = pc_clampf((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float pc_luma(float r, float g, float b) {
    return 0.2126f * r + 0.7152f * g + 0.0722f * b;
}

static inline float pc_srgb_to_linear(float c) {
    if (c <= 0.0f) return 0.0f;
    if (c <= 0.04045f) return c / 12.92f;
    return powf((c + 0.055f) / 1.055f, 2.4f);
}

static inline float pc_linear_to_srgb(float c) {
    if (c <= 0.0f) return 0.0f;
    if (c <= 0.0031308f) return c * 12.92f;
    return 1.055f * powf(c, 1.0f / 2.4f) - 0.055f;
}

/* L1-cached 4096-entry sRGB <-> Linear LUTs (initialized via pthread_once) */
#define PC_COLOR_LUT_SIZE 4096
extern float pc_lut_s2l[PC_COLOR_LUT_SIZE + 1];
extern float pc_lut_l2s[PC_COLOR_LUT_SIZE + 1];
void pc_init_fast_luts(void);

/* LibRaw's AHD demosaic (quality 3) on all cores (pc_demosaic.c) */
pc_status_t pc_demosaic_ahd(uint16_t (*image)[4], int w, int h, uint32_t filters, const float rgb_cam[3][4]);

/* Internal feature passes (pc_masks.c / pc_auto_layers.c / pc_lens.c) */
/* Rotation, crop, transform or lens correction is active (pc_pipeline.c) */
int pc_params_have_geometry(const pc_edit_params_t *p);

/* Radial mask with its defaults filled in (pc_masks.c) */
typedef struct pc_mask_radial { float cx, cy, rx, ry, angle; } pc_mask_radial_t;
pc_mask_radial_t pc_mask_radial_of(const pc_mask_layer_t *m);
void pc_apply_lens_blur_in_place(pc_image_t *img, const pc_edit_params_t *p);
void pc_apply_gen_erase_in_place(pc_image_t *img, const pc_edit_params_t *p);

/* Two-phase mask cache & helpers shared between pc_masks.c, pc_auto_layers.c, pc_pipeline.c */
typedef struct pc_mask_cache {
    int w, h;
    int count;
    float *alphas[PC_MAX_MASKS]; /* combined [0..1] alpha per enabled layer, NULL if disabled */
    float *guide_luma;           /* perceptual [0..1] luma guide */
    float *base_luma;            /* guided-filtered base luma */
    float *depth;                /* optional Depth Anything V2 map */
} pc_mask_cache_t;

/* The image being processed is a detail of the frame: masks keep the place they have in the whole frame */
typedef struct pc_mask_view {
    float x, y, w, h;             /* the detail inside the frame, 0..1 */
    float px, py, pw, ph;         /* the detail inside the uncropped photo, 0..1 */
    const pc_mask_cache_t *frame; /* masks that need the whole frame (sky, depth), before combining */
} pc_mask_view_t;

void pc_mask_cache_free(pc_mask_cache_t *cache);
/* Sky and depth masks can only be found on the whole frame */
int pc_mask_needs_frame(const pc_mask_layer_t *m);
int pc_masks_need_frame(const pc_edit_params_t *p);
void pc_masks_render_frame(const pc_image_t *img, const pc_edit_params_t *p, pc_mask_cache_t *cache);
void pc_masks_render_frame_from_linear(const float *lin_rgb, int w, int h, const pc_edit_params_t *p, pc_mask_cache_t *cache);
/* How much of each pixel of the detail belongs to object removal; 0 = nothing was removed in it */
int pc_erase_coverage(const pc_edit_params_t *p, int frame_w, int frame_h,
                      const pc_mask_view_t *view, int w, int h, float *out);
int pc_masks_have_linear_ops(const pc_edit_params_t *p);
int pc_masks_have_display_ops(const pc_edit_params_t *p);
void pc_masks_prepare_from_linear(const float *lin_rgb, int w, int h, int is_linear_src,
                                  const pc_edit_params_t *p, const pc_mask_view_t *view_opt, pc_mask_cache_t *cache);
void pc_apply_masks_linear_in_place(float *lin_rgb, int w, int h, int is_linear_src,
                                    const float *tone_logY, const float *tone_base,
                                    const pc_edit_params_t *p, const pc_mask_cache_t *cache);
void pc_apply_masks_display_in_place(pc_image_t *img, const pc_edit_params_t *p,
                                     const pc_mask_cache_t *cache_opt);
void pc_apply_masks_in_place(pc_image_t *img, const pc_edit_params_t *p, const pc_mask_view_t *view_opt);
void pc_apply_hdr_fusion_linear_in_place(float *lin_rgb, int w, int h, float amount_01);
int pc_mask_sample_ai_alpha(uint32_t mask_id, int dst_w, int dst_h, float *out_buf);
void pc_compute_sky_mask_rgba(const float *rgba, const float *guide_luma, const float *base_luma,
                              const float *opt_depth, int w, int h, float *out_alpha);

static inline float pc_srgb_to_linear_fast(float c) {
    if (c <= 0.0f) return 0.0f;
    if (c >= 1.0f) return 1.0f;
    float fx = c * (float)PC_COLOR_LUT_SIZE;
    int i = (int)fx;
    float t = fx - (float)i;
    float a = pc_lut_s2l[i];
    return a + (pc_lut_s2l[i + 1] - a) * t;
}

static inline float pc_linear_to_srgb_fast(float c) {
    if (c <= 0.0f) return 0.0f;
    if (c >= 1.0f) return 1.0f;
    float fx = c * (float)PC_COLOR_LUT_SIZE;
    int i = (int)fx;
    float t = fx - (float)i;
    float a = pc_lut_l2s[i];
    return a + (pc_lut_l2s[i + 1] - a) * t;
}

static inline float pc_fast_cbrtf(float x) {
    float ax = fabsf(x);
    if (ax < 1e-20f) return 0.0f;
    uint32_t ui;
    float y;
    memcpy(&ui, &ax, sizeof(ui));
    ui = ui / 3u + 0x2a5137a0u;
    memcpy(&y, &ui, sizeof(y));
    y = (2.0f * y + ax / (y * y)) * (1.0f / 3.0f);
    y = (2.0f * y + ax / (y * y)) * (1.0f / 3.0f);
    return x < 0.0f ? -y : y;
}

static inline void pc_rgb_to_hsl(float r, float g, float b, float *h, float *s, float *l) {
    float mx = fmaxf(r, fmaxf(g, b));
    float mn = fminf(r, fminf(g, b));
    float d = mx - mn;
    *l = 0.5f * (mx + mn);

    if (d <= 1e-6f) {
        *h = 0.0f;
        *s = 0.0f;
        return;
    }

    *s = (*l > 0.5f) ? (d / fmaxf(1e-6f, 2.0f - mx - mn)) : (d / fmaxf(1e-6f, mx + mn));
    float hue;
    if (mx == r) {
        hue = (g - b) / d + (g < b ? 6.0f : 0.0f);
    } else if (mx == g) {
        hue = (b - r) / d + 2.0f;
    } else {
        hue = (r - g) / d + 4.0f;
    }
    *h = hue * 60.0f;
    if (*h < 0.0f) *h += 360.0f;
    if (*h >= 360.0f) *h -= 360.0f;
}

static inline float pc_hue_to_rgb(float p, float q, float t) {
    if (t < 0.0f) t += 1.0f;
    if (t > 1.0f) t -= 1.0f;
    if (t < 1.0f / 6.0f) return p + (q - p) * 6.0f * t;
    if (t < 0.5f) return q;
    if (t < 2.0f / 3.0f) return p + (q - p) * (2.0f / 3.0f - t) * 6.0f;
    return p;
}

static inline void pc_hsl_to_rgb(float h, float s, float l, float *r, float *g, float *b) {
    if (s <= 1e-6f) {
        *r = *g = *b = l;
        return;
    }
    float hn = fmodf(h, 360.0f);
    if (hn < 0.0f) hn += 360.0f;
    hn /= 360.0f;

    float q = (l < 0.5f) ? (l * (1.0f + s)) : (l + s - l * s);
    float p = 2.0f * l - q;
    *r = pc_hue_to_rgb(p, q, hn + 1.0f / 3.0f);
    *g = pc_hue_to_rgb(p, q, hn);
    *b = pc_hue_to_rgb(p, q, hn - 1.0f / 3.0f);
}

static inline float pc_hue_distance(float a, float b) {
    float d = fabsf(a - b);
    return d > 180.0f ? 360.0f - d : d;
}

/* Luminance-anchored C1 filmic highlight rolloff in linear RGB space.
 * Exact identity for Y <= 0.84; smoothly compresses HDR highlights into [0.84, 1.0)
 * using tanh shoulder so bright clouds stay crisp white while avoiding clipping. */
static inline void pc_filmic_shoulder_rgb(float r, float g, float b,
                                          float *or_, float *og, float *ob) {
    r = r > 0.0f ? r : 0.0f;
    g = g > 0.0f ? g : 0.0f;
    b = b > 0.0f ? b : 0.0f;
    float y = pc_luma(r, g, b);
    if (y > 0.84f) {
        float d = y - 0.84f;
        float y_out = 0.84f + 0.16f * tanhf(d / 0.16f);
        float s = y_out / fmaxf(y, 1e-6f);
        r *= s; g *= s; b *= s;
        float mx = fmaxf(r, fmaxf(g, b));
        if (mx > 1.0f) {
            float t = pc_clampf((mx - 1.0f) / fmaxf(mx - y_out, 1e-5f), 0.0f, 1.0f);
            r = pc_lerpf(r, y_out, t);
            g = pc_lerpf(g, y_out, t);
            b = pc_lerpf(b, y_out, t);
        }
    } else {
        float mx = fmaxf(r, fmaxf(g, b));
        if (mx > 1.0f) {
            float t = pc_clampf((mx - 1.0f) / fmaxf(mx - y, 1e-5f), 0.0f, 1.0f);
            r = pc_lerpf(r, y, t);
            g = pc_lerpf(g, y, t);
            b = pc_lerpf(b, y, t);
        }
    }
    *or_ = pc_clampf(r, 0.0f, 1.0f);
    *og = pc_clampf(g, 0.0f, 1.0f);
    *ob = pc_clampf(b, 0.0f, 1.0f);
}

/* Björn Ottosson's exact D65 linear sRGB <-> Oklab conversion */
static inline void pc_linear_rgb_to_oklab(float r, float g, float b,
                                          float *L, float *a, float *ob) {
    float l = 0.4122214708f * r + 0.5363325363f * g + 0.0514459929f * b;
    float m = 0.2119034982f * r + 0.6806995451f * g + 0.1073969566f * b;
    float s = 0.0883024619f * r + 0.2817188376f * g + 0.6299787005f * b;

    float l_ = pc_fast_cbrtf(l);
    float m_ = pc_fast_cbrtf(m);
    float s_ = pc_fast_cbrtf(s);

    *L  = 0.2104542553f * l_ + 0.7936177850f * m_ - 0.0040720468f * s_;
    *a  = 1.9779984951f * l_ - 2.4285922050f * m_ + 0.4505937099f * s_;
    *ob = 0.0259040371f * l_ + 0.7827717662f * m_ - 0.8086757660f * s_;
}

static inline void pc_oklab_to_linear_rgb(float L, float a, float b,
                                          float *r, float *g, float *ob) {
    float l_ = L + 0.3963377774f * a + 0.2158037573f * b;
    float m_ = L - 0.1055613458f * a - 0.0638541728f * b;
    float s_ = L - 0.0894841775f * a - 1.2914855480f * b;

    float l = l_ * l_ * l_;
    float m = m_ * m_ * m_;
    float s = s_ * s_ * s_;

    *r  =  4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s;
    *g  = -1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s;
    *ob = -0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s;
}

/* Gamut-map Oklab (L, a, b) into linear sRGB [0, 1] by scaling chroma radially */
static inline void pc_oklab_gamut_clip(float L, float a, float b,
                                       float *r_out, float *g_out, float *b_out) {
    float Lc = pc_clampf(L, 0.0f, 1.0f);
    float r, g, bl;
    pc_oklab_to_linear_rgb(Lc, a, b, &r, &g, &bl);
    if (r >= 0.0f && r <= 1.0f && g >= 0.0f && g <= 1.0f && bl >= 0.0f && bl <= 1.0f) {
        *r_out = r; *g_out = g; *b_out = bl;
        return;
    }
    float lo = 0.0f, hi = 1.0f;
    for (int i = 0; i < 6; i++) {
        float mid = 0.5f * (lo + hi);
        float tr, tg, tb;
        pc_oklab_to_linear_rgb(Lc, a * mid, b * mid, &tr, &tg, &tb);
        if (tr >= 0.0f && tr <= 1.0f && tg >= 0.0f && tg <= 1.0f && tb >= 0.0f && tb <= 1.0f) {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    pc_oklab_to_linear_rgb(Lc, a * lo, b * lo, &r, &g, &bl);
    *r_out = pc_clampf(r, 0.0f, 1.0f);
    *g_out = pc_clampf(g, 0.0f, 1.0f);
    *b_out = pc_clampf(bl, 0.0f, 1.0f);
}

/* Bradford LMS chromatic adaptation matrix in linear sRGB (row-major 3x3).
 * temp_n in [-1, 1]: shifts mireds cool->warm; tint_n in [-1, 1]: green->magenta.
 * Normalized so D65 white (1,1,1) preserves luminance = 1.0. */
static inline void pc_bradford_wb_matrix(float temp_n, float tint_n, float m[9]) {
    if (fabsf(temp_n) < 1e-5f && fabsf(tint_n) < 1e-5f) {
        m[0] = 1.0f; m[1] = 0.0f; m[2] = 0.0f;
        m[3] = 0.0f; m[4] = 1.0f; m[5] = 0.0f;
        m[6] = 0.0f; m[7] = 0.0f; m[8] = 1.0f;
        return;
    }
    /* Map normalized controls to CCT around D65 (~154 mireds) & Duv offset */
    float mired = 153.85f + temp_n * 115.0f;
    float T = pc_clampf(1e6f / fmaxf(mired, 40.0f), 2000.0f, 25000.0f);
    /* CIE daylight / Planckian chromaticity approximation (x, y) */
    float x;
    if (T <= 4000.0f) {
        x = -0.2661239e9f / (T * T * T) - 0.2343589e6f / (T * T) + 0.8776956e3f / T + 0.179910f;
    } else if (T <= 7000.0f) {
        x = -3.0258469e9f / (T * T * T) + 2.1070379e6f / (T * T) + 0.2226347e3f / T + 0.240390f;
    } else {
        x = -2.0064e9f / (T * T * T) + 1.9018e6f / (T * T) + 0.24748e3f / T + 0.237040f;
    }
    float y;
    if (T <= 4000.0f) {
        y = -1.1063814f * x * x * x - 1.34811020f * x * x + 2.18555832f * x - 0.20219683f;
    } else {
        y = -3.000f * x * x + 2.870f * x - 0.275f;
    }
    /* Shift y perpendicular for green(-) <-> magenta(+) tint */
    y = pc_clampf(y - tint_n * 0.032f, 0.18f, 0.55f);

    float Xs = x / y, Ys = 1.0f, Zs = (1.0f - x - y) / y;
    const float Xd = 0.95047f, Yd = 1.0f, Zd = 1.08883f; /* D65 */

    /* Bradford cone responses */
    float Ls =  0.8951f * Xs + 0.2664f * Ys - 0.1614f * Zs;
    float Ms = -0.7502f * Xs + 1.7135f * Ys + 0.0367f * Zs;
    float Ss =  0.0389f * Xs - 0.0685f * Ys + 1.0296f * Zs;

    float Ld =  0.8951f * Xd + 0.2664f * Yd - 0.1614f * Zd;
    float Md = -0.7502f * Xd + 1.7135f * Yd + 0.0367f * Zd;
    float Sd =  0.0389f * Xd - 0.0685f * Yd + 1.0296f * Zd;

    /* Adapt scene illuminant -> D65 (warming photo means assuming cooler scene light) */
    float dL = pc_clampf(Ld / fmaxf(Ls, 1e-4f), 0.4f, 2.5f);
    float dM = pc_clampf(Md / fmaxf(Ms, 1e-4f), 0.4f, 2.5f);
    float dS = pc_clampf(Sd / fmaxf(Ss, 1e-4f), 0.4f, 2.5f);
    /* Invert temp direction so positive slider = warmer output */
    dL = 1.0f / dL; dM = 1.0f / dM; dS = 1.0f / dS;

    /* Combined M_rgb_to_bradford = M_bradford * M_srgb_to_xyz */
    static const float A[9] = {
         0.43628f, 0.56256f, 0.00116f,
         0.20071f, 0.72894f, 0.07035f,
         0.01780f, 0.11127f, 0.87093f
    };
    /* M_bradford_to_rgb = inv(A) */
    static const float Ai[9] = {
         3.52400f, -2.74298f,  0.21898f,
        -0.96893f,  2.14223f, -0.17330f,
         0.05212f, -0.21790f,  1.16578f
    };
    /* m = Ai * diag(dL, dM, dS) * A */
    float d[3] = { dL, dM, dS };
    for (int r = 0; r < 3; r++) {
        for (int c = 0; c < 3; c++) {
            m[r * 3 + c] = Ai[r * 3 + 0] * d[0] * A[0 * 3 + c]
                         + Ai[r * 3 + 1] * d[1] * A[1 * 3 + c]
                         + Ai[r * 3 + 2] * d[2] * A[2 * 3 + c];
        }
    }
    /* Normalize so D65 white luminance stays 1.0 */
    float wr = m[0] + m[1] + m[2];
    float wg = m[3] + m[4] + m[5];
    float wb = m[6] + m[7] + m[8];
    float wl = 0.2126f * wr + 0.7152f * wg + 0.0722f * wb;
    if (wl > 1e-4f) {
        float inv = 1.0f / wl;
        for (int i = 0; i < 9; i++) m[i] *= inv;
    }
}

static inline float pc_hash_u32(int32_t x, int32_t y, uint32_t seed) {
    uint32_t h = (uint32_t)x * 374761393u + (uint32_t)y * 668265263u + seed * 1442695041u;
    h = (h ^ (h >> 13)) * 1274126177u;
    h = h ^ (h >> 16);
    return ((float)(h & 0xFFFFu) / 32767.5f) - 1.0f;
}

/* Smooth bilinear 2D value noise in [-1, 1] for organic film grain */
static inline float pc_value_noise_2d(float x, float y, uint32_t seed) {
    int32_t ix = (int32_t)floorf(x);
    int32_t iy = (int32_t)floorf(y);
    float fx = x - (float)ix;
    float fy = y - (float)iy;
    float ux = fx * fx * (3.0f - 2.0f * fx);
    float uy = fy * fy * (3.0f - 2.0f * fy);
    float v00 = pc_hash_u32(ix,     iy,     seed);
    float v10 = pc_hash_u32(ix + 1, iy,     seed);
    float v01 = pc_hash_u32(ix,     iy + 1, seed);
    float v11 = pc_hash_u32(ix + 1, iy + 1, seed);
    return pc_lerpf(pc_lerpf(v00, v10, ux), pc_lerpf(v01, v11, ux), uy);
}

static inline void pc_copy_str(char *dst, size_t dst_size, const char *src) {
    if (!dst || dst_size == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t n = strlen(src);
    if (n >= dst_size) n = dst_size - 1;
    memcpy(dst, src, n);
    dst[n] = '\0';
}

/* ============================================================================
 * Thread pool / parallel rows
 * ============================================================================ */

typedef void (*pc_row_fn)(int y0, int y1, void *ctx);
void pc_parallel_rows(int height, pc_row_fn fn, void *ctx);

/* ============================================================================
 * Separable O(W*H) Box-Gaussian blur on 3-channel RGB or 1-channel float buffers
 * ============================================================================ */

void pc_blur_rgb_plane(const float *src_rgba, float *dst_rgb, int w, int h, int radius, int passes);
void pc_blur_scalar_plane(const float *src, float *dst, int w, int h, int radius, int passes);
void pc_guided_filter_scalar(const float *guide, const float *src, float *dst, int w, int h, int radius, float eps);
void pc_erode_scalar_plane(const float *src, float *dst, int w, int h, int radius);

/* ============================================================================
 * Metal GPU Compute Hooks (each returns 1 on success, 0 to fall back to CPU)
 * ============================================================================ */

enum {
    PC_GPU_S2_SUPERCONTRAST = (1u << 0),
    PC_GPU_S2_ENHANCE       = (1u << 1),
    PC_GPU_S2_STRUCTURE     = (1u << 2),
    PC_GPU_S2_DETAILS       = (1u << 3),
    PC_GPU_S2_LANDSCAPE     = (1u << 4),
    PC_GPU_S2_COLOR         = (1u << 5),
    PC_GPU_S2_COLOR_HARMONY = (1u << 6),
    PC_GPU_S2_BW            = (1u << 7),
    PC_GPU_S2_RELIGHT       = (1u << 8),
    PC_GPU_S2_ATMO          = (1u << 9),
    PC_GPU_S2_SUNRAYS       = (1u << 10),
    PC_GPU_S2_DRAMATIC      = (1u << 11),
    PC_GPU_S2_GLOW          = (1u << 12),
    PC_GPU_S2_HIGHKEY       = (1u << 13),
    PC_GPU_S2_MATTE         = (1u << 14),
    PC_GPU_S2_MOOD          = (1u << 15),
    PC_GPU_S2_TONING        = (1u << 16),
    PC_GPU_S2_DODGE_BURN    = (1u << 17),
    PC_GPU_S2_GRAIN         = (1u << 18),
    PC_GPU_S2_VIGNETTE      = (1u << 19),
    PC_GPU_S2_SKIP_SAT_VIB  = (1u << 20),
};

int pc_gpu_guided_filter_scalar(const float *guide, const float *src, float *dst,
                                int w, int h, int radius, float eps);
int pc_gpu_blur_rgb_plane(const float *src_rgba, float *dst_rgb,
                          int w, int h, int radius, int passes);
int pc_gpu_resize(const pc_image_t *src, pc_image_t *dst);
int pc_gpu_to_rgba8(const pc_image_t *src, int highlight_clip,
                    int focus_mask, float focus_threshold, uint8_t *dst_rgba8);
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
                          const float lut_g[1024], const float lut_b[1024]);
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
                          uint32_t stage2_flags);
int pc_gpu_apply_rsfnet(const pc_image_t *src, pc_image_t *dst,
                        const float *pix_masks, int k_ch, int hm, int wm,
                        int ww, int hh, int pad_left, int pad_top,
                        int eff_w, int eff_h, const float shift[3],
                        float mean_val, float amount);
int pc_gpu_apply_lut_retouch(const pc_image_t *src, pc_image_t *dst,
                             int is_adaint, int d1, int d3,
                             const float *aux, const float *lut3d,
                             float amount);
int pc_gpu_apply_mask_display(pc_image_t *img, const float *alpha,
                              const float *blur_luma_opt,
                              const pc_mask_layer_t *m,
                              int apply_linear_fallback,
                              const float wb_m[9], float exp_mult);

/* ============================================================================
 * Internal I/O helpers shared between pc_io_raw.c and pc_io_formats.c
 * ============================================================================ */

const char *pc_get_extension_lower(const char *path, char *buf, size_t buf_size);
void pc_apply_orientation(pc_image_t **img_ptr, int orientation);
void pc_icc_apply_to_srgb(float *rgba, int w, int h, const void *icc_data, size_t icc_len);
void pc_icc_convert_from_srgb(float *rgba, int w, int h, int target_cs);
pc_status_t pc_decode_jpeg_mem(const unsigned char *buf, size_t len, pc_image_t **out_img);
pc_status_t pc_decode_jpeg_mem_scaled(const unsigned char *buf, size_t len, int max_dim, int *out_oriented, pc_image_t **out_img);
pc_status_t pc_jpeg_probe_mem_header(const unsigned char *buf, size_t len,
                                     int *out_raw_w, int *out_raw_h,
                                     int *out_exif_ori);
pc_status_t pc_decode_jpeg_mem_roi(const unsigned char *buf, size_t len,
                                   int exif_orientation_override,
                                   float norm_x, float norm_y,
                                   float norm_w, float norm_h,
                                   int out_max_dim,
                                   pc_image_t **out_img);
pc_status_t pc_encode_jpeg_file(const pc_image_t *img, const char *path, int quality);
pc_status_t pc_raw_probe_exif(const char *path, pc_exif_t *out_exif);
pc_status_t pc_raw_probe_and_thumb(const char *path, int max_dim, int load_thumb, pc_exif_t *out_exif, pc_image_t **out_thumb);
pc_status_t pc_raw_load_thumbnail(const char *path, int max_dim, pc_image_t **out_img);
pc_status_t pc_raw_extract_jpeg_thumb_bytes(const char *path,
                                            unsigned char **out_bytes,
                                            size_t *out_len,
                                            int *out_libraw_flip);
typedef struct pc_raw_zoom_meta {
    char path[1024];
    int cleft, ctop, cwidth, cheight;
    int flip;
    int display_w, display_h;
    float total_scale;
} pc_raw_zoom_meta_t;

pc_status_t pc_raw_load_image(const char *path, int max_dim, int half_size, pc_image_t **out_img);
pc_status_t pc_raw_load_image_ex(const char *path, int max_dim, int half_size,
                                 pc_image_t **out_img, pc_raw_zoom_meta_t *out_meta);
pc_status_t pc_raw_load_roi_fullres(const pc_raw_zoom_meta_t *meta,
                                    float norm_x, float norm_y,
                                    float norm_w, float norm_h,
                                    int out_max_dim,
                                    pc_image_t **out_img);

/* Internal LUT definition */
struct pc_lut3d {
    int size;
    float domain_min[3];
    float domain_max[3];
    float *data; /* size * size * size * 3 floats, R fastest */
};

/* Internal AI retouch helper (returns fitted Develop/Color sliders alongside output) */
pc_status_t pc_ai_apply_retouch_with_fit(const pc_image_t *src, int style, float amount_01,
                                         pc_image_t **out_dst, pc_edit_params_t *out_fitted);

/* Same without the fit. drag_base (may be NULL) is the unedited source: when given, masks predicted for
 * an earlier frame of the same photo may be reused, which keeps slider drags real-time. */
pc_status_t pc_ai_apply_retouch_ex(const pc_image_t *src, int style, float amount_01,
                                   const pc_image_t *drag_base, pc_image_t **out_dst);

/* Internal JSON string helpers */
pc_status_t pc_preset_json_serialize(const pc_preset_record_t *preset, char **out_json);
pc_status_t pc_preset_json_parse(const char *json, pc_preset_record_t *out_preset);

/* Safe string comparison ignoring ASCII case */
int pc_strcasecmp(const char *a, const char *b);
int pc_strcasestr_match(const char *haystack, const char *needle);

/* File stat helper */
int pc_file_stat(const char *path, int64_t *out_size, int64_t *out_mtime);

#endif /* PHOTOCAT_INTERNAL_H */
