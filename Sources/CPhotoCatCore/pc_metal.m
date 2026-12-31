#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "pc_internal.h"

/* ============================================================================
 * Shared C / MSL Uniform Structs (only 4-byte scalars & flat arrays)
 * ============================================================================ */

typedef struct {
    int width;
    int height;
    int is_linear;
    int has_lin_buf;
    int has_tone;
    int use_develop;
    int has_curve_rgb;
    int has_curve_r;
    int has_curve_g;
    int has_curve_b;
    float exp_mult;
    float hi_n;
    float sh_n;
    float wh_n;
    float bl_n;
    float contrast_n;
    float log_pivot;
    float has_wb;
    float wb_m[9];
    float pad0;
} PCStage1Uniforms;

typedef struct {
    int width;
    int height;
    uint32_t flags;
    int has_g_small;
    int has_g_med;
    int has_g_large;
    int has_blur_glow;
    int has_dehaze;
    int has_depth;
    int has_sun_buf;
    int sun_w;
    int sun_h;
    int has_lut;
    int lut_size;
    int glow_type;
    int atmosphere_mode;
    int db_count;
    int any_hsl;
    int any_ch_bal;
    int pad0;

    float aspect;
    float accent_n;
    float sky_n;
    float accent_p02;
    float accent_p50;
    float accent_p98;
    float struct_n;
    float struct_boost;

    float det_s;
    float det_m;
    float det_l;
    float det_mask;
    float sharp_n;
    float sharp_mask;

    float sat_n;
    float vib_n;
    float cast_n;
    float cast_m[9];

    float dehaze_n;
    float air_r;
    float air_g;
    float air_b;
    float gold_n;
    float foliage_n;
    float foliage_hue;

    float vig_amt;
    float vig_size;
    float vig_feather;
    float vig_round;
    float vig_inner;
    float vig_cx;
    float vig_cy;

    float rel_near;
    float rel_far;
    float rel_depth;
    float rel_wn;
    float rel_wf;

    float atmo_amt;
    float atmo_depth;
    float atmo_light;

    float sun_amt;
    float sun_look;
    float sun_rad;
    float sun_glow_r;
    float sun_glow_a;
    float sun_warm;
    float sun_rwarm;
    float sun_cx;
    float sun_cy;

    float dram_amt;
    float dram_lc;
    float dram_br;
    float dram_sat;

    float glow_amt;
    float glow_br;
    float glow_con;
    float glow_warm;

    float matte_amt;
    float matte_fade;
    float matte_con;
    float matte_viv;
    float matte_range;
    float matte_tsat;
    float matte_tint_a;
    float matte_tint_b;

    float hk_amt;
    float hk_std;
    float hk_dyn;
    float hk_bl;
    float hk_glow;
    float hk_sat;
    float hk_con;

    float lut_amt;
    float lut_con;
    float lut_sat;
    float lut_dmin[3];
    float lut_dmax[3];

    float tone_hi_s;
    float tone_sh_s;
    float tone_bal;
    float tone_hi_a;
    float tone_hi_b;
    float tone_sh_a;
    float tone_sh_b;

    float grain_amt;
    float grain_freq;
    float grain_rough;

    float sc_hi;
    float sc_hi_c;
    float sc_mid;
    float sc_mid_c;
    float sc_sh;
    float sc_sh_c;

    float ch_bril;
    float ch_warm;
    float ch_con_a;
    float ch_con_h;
    float ch_sw;
    float ch_sc;
    float ch_bal_sh[3];
    float ch_bal_mid[3];
    float ch_bal_hi[3];

    float db_amt;
    float hsl_hue[8];
    float hsl_sat[8];
    float hsl_lum[8];
    float bw_lum[8];
    float bw_sat[8];

    float db_x[PC_MAX_DB_STROKES];
    float db_y[PC_MAX_DB_STROKES];
    float db_r[PC_MAX_DB_STROKES];
    float db_s[PC_MAX_DB_STROKES];
} PCStage2Uniforms;

typedef struct {
    int width;
    int height;
    int is_linear;
    int highlight_clip;
    int focus_mask;
    float focus_thresh;
    int pad0;
    int pad1;
} PCTo8Uniforms;

typedef struct {
    int sw;
    int sh;
    int dw;
    int dh;
    float sx_scale;
    float sy_scale;
    int pad0;
    int pad1;
} PCResizeUniforms;

typedef struct {
    int width;
    int height;
    int radius;
    int count;
    float inv;
    float eps;
    int self_guided;
    int pad0;
} PCBlurUniforms;

typedef struct {
    int width;
    int height;
    int k_ch;
    int hm;
    int wm;
    float sx;
    float sy;
    float ox;
    float oy;
    float s0;
    float s1;
    float s2;
    float mean_val;
    float amount;
    int pad0;
    int pad1;
} PCRsfnetUniforms;

typedef struct {
    int width;
    int height;
    int is_adaint;
    int d1;
    int d3;
    float amount;
    int pad0;
    int pad1;
} PCLutRetouchUniforms;

typedef struct {
    int width;
    int height;
    int has_blur_luma;
    int apply_linear_fallback;
    int use_wb;
    float opac;
    float con;
    float wh;
    float bl;
    float dh;
    float sat;
    float vib;
    float struc;
    float den;
    float hi;
    float sh;
    float exp_mult;
    float pad0;
    float wb_m[9];
    float pad1;
} PCMaskDisplayUniforms;

/* ============================================================================
 * Metal Shading Language Source (exact 1:1 port of C11 core kernels)
 * ============================================================================ */

static NSString * const kPhotoCatMSLSource = @""
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"constant uint S2_SUPERCONTRAST = (1u << 0);\n"
"constant uint S2_ENHANCE       = (1u << 1);\n"
"constant uint S2_STRUCTURE     = (1u << 2);\n"
"constant uint S2_DETAILS       = (1u << 3);\n"
"constant uint S2_LANDSCAPE     = (1u << 4);\n"
"constant uint S2_COLOR         = (1u << 5);\n"
"constant uint S2_COLOR_HARMONY = (1u << 6);\n"
"constant uint S2_BW            = (1u << 7);\n"
"constant uint S2_RELIGHT       = (1u << 8);\n"
"constant uint S2_ATMO          = (1u << 9);\n"
"constant uint S2_SUNRAYS       = (1u << 10);\n"
"constant uint S2_DRAMATIC      = (1u << 11);\n"
"constant uint S2_GLOW          = (1u << 12);\n"
"constant uint S2_HIGHKEY       = (1u << 13);\n"
"constant uint S2_MATTE         = (1u << 14);\n"
"constant uint S2_MOOD          = (1u << 15);\n"
"constant uint S2_TONING        = (1u << 16);\n"
"constant uint S2_DODGE_BURN    = (1u << 17);\n"
"constant uint S2_GRAIN         = (1u << 18);\n"
"constant uint S2_VIGNETTE      = (1u << 19);\n"
"constant uint S2_SKIP_SAT_VIB  = (1u << 20);\n"
"\n"
"constant int GLOW_SOFT_FOCUS = 0;\n"
"constant int GLOW_GLOW       = 1;\n"
"constant int GLOW_ORTON      = 2;\n"
"constant int ATMO_FOG         = 0;\n"
"constant int ATMO_LAYERED_FOG = 1;\n"
"constant int ATMO_MIST        = 2;\n"
"constant int MAX_DB_STROKES   = 64;\n"
"\n"
"static inline float pc_clampf(float v, float lo, float hi) { return clamp(v, lo, hi); }\n"
"static inline float pc_lerpf(float a, float b, float t) { return a + (b - a) * t; }\n"
"static inline float pc_luma(float r, float g, float b) { return 0.2126f * r + 0.7152f * g + 0.0722f * b; }\n"
"static inline float pc_smoothstep(float e0, float e1, float x) {\n"
"    float t = clamp((x - e0) / max(1e-6f, e1 - e0), 0.0f, 1.0f);\n"
"    return t * t * (3.0f - 2.0f * t);\n"
"}\n"
"static inline float pc_hue_distance(float a, float b) {\n"
"    float d = fabs(a - b);\n"
"    if (d > 180.0f) d = 360.0f - d;\n"
"    return d;\n"
"}\n"
"static inline float pc_srgb_to_lin(float c) {\n"
"    c = clamp(c, 0.0f, 1.0f);\n"
"    return (c <= 0.04045f) ? (c * (1.0f / 12.92f)) : pow((c + 0.055f) * (1.0f / 1.055f), 2.4f);\n"
"}\n"
"static inline float pc_lin_to_srgb(float c) {\n"
"    c = clamp(c, 0.0f, 1.0f);\n"
"    return (c <= 0.0031308f) ? (c * 12.92f) : (1.055f * pow(c, 1.0f / 2.4f) - 0.055f);\n"
"}\n"
"static inline void pc_filmic_shoulder(float r, float g, float b, thread float &or_, thread float &og, thread float &ob) {\n"
"    r = max(0.0f, r); g = max(0.0f, g); b = max(0.0f, b);\n"
"    float y = pc_luma(r, g, b);\n"
"    if (y > 0.84f) {\n"
"        float d = y - 0.84f;\n"
"        float y_out = 0.84f + 0.16f * tanh(d / 0.16f);\n"
"        float s = y_out / max(y, 1e-6f);\n"
"        r *= s; g *= s; b *= s;\n"
"        float mx = max(r, max(g, b));\n"
"        if (mx > 1.0f) {\n"
"            float t = clamp((mx - 1.0f) / max(mx - y_out, 1e-5f), 0.0f, 1.0f);\n"
"            r = pc_lerpf(r, y_out, t); g = pc_lerpf(g, y_out, t); b = pc_lerpf(b, y_out, t);\n"
"        }\n"
"    } else {\n"
"        float mx = max(r, max(g, b));\n"
"        if (mx > 1.0f) {\n"
"            float t = clamp((mx - 1.0f) / max(mx - y, 1e-5f), 0.0f, 1.0f);\n"
"            r = pc_lerpf(r, y, t); g = pc_lerpf(g, y, t); b = pc_lerpf(b, y, t);\n"
"        }\n"
"    }\n"
"    or_ = clamp(r, 0.0f, 1.0f);\n"
"    og  = clamp(g, 0.0f, 1.0f);\n"
"    ob  = clamp(b, 0.0f, 1.0f);\n"
"}\n"
"static inline float pc_cbrtf(float x) {\n"
"    return (x >= 0.0f) ? pow(x, 1.0f / 3.0f) : -pow(-x, 1.0f / 3.0f);\n"
"}\n"
"static inline void pc_lin_to_oklab(float r, float g, float b, thread float &L, thread float &a, thread float &ob) {\n"
"    float l = 0.4122214708f * r + 0.5363325363f * g + 0.0514459929f * b;\n"
"    float m = 0.2119034982f * r + 0.6806995451f * g + 0.1073969566f * b;\n"
"    float s = 0.0883024619f * r + 0.2817188376f * g + 0.6299787005f * b;\n"
"    float l_ = pc_cbrtf(max(0.0f, l));\n"
"    float m_ = pc_cbrtf(max(0.0f, m));\n"
"    float s_ = pc_cbrtf(max(0.0f, s));\n"
"    L  = 0.2104542553f * l_ + 0.7936177850f * m_ - 0.0040720468f * s_;\n"
"    a  = 1.9779984951f * l_ - 2.4285922050f * m_ + 0.4505937099f * s_;\n"
"    ob = 0.0259040371f * l_ + 0.7827717662f * m_ - 0.8086757660f * s_;\n"
"}\n"
"static inline void pc_oklab_to_lin(float L, float a, float ob, thread float &r, thread float &g, thread float &b) {\n"
"    float l_ = L + 0.3963377774f * a + 0.2158037573f * ob;\n"
"    float m_ = L - 0.1055613458f * a - 0.0638541728f * ob;\n"
"    float s_ = L - 0.0894841775f * a - 1.2914855480f * ob;\n"
"    float l = l_ * l_ * l_;\n"
"    float m = m_ * m_ * m_;\n"
"    float s = s_ * s_ * s_;\n"
"    r =  4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s;\n"
"    g = -1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s;\n"
"    b = -0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s;\n"
"}\n"
"static inline void pc_oklab_gamut_clip(float L, float a, float ob, thread float &or_, thread float &og, thread float &ob_) {\n"
"    float Lc = clamp(L, 0.0f, 1.0f);\n"
"    float r, g, bl;\n"
"    pc_oklab_to_lin(Lc, a, ob, r, g, bl);\n"
"    if (r >= 0.0f && r <= 1.0f && g >= 0.0f && g <= 1.0f && bl >= 0.0f && bl <= 1.0f) {\n"
"        or_ = r; og = g; ob_ = bl; return;\n"
"    }\n"
"    float lo = 0.0f, hi = 1.0f;\n"
"    for (int i = 0; i < 6; i++) {\n"
"        float mid = (lo + hi) * 0.5f;\n"
"        float tr, tg, tb;\n"
"        pc_oklab_to_lin(Lc, a * mid, ob * mid, tr, tg, tb);\n"
"        if (tr >= 0.0f && tr <= 1.0f && tg >= 0.0f && tg <= 1.0f && tb >= 0.0f && tb <= 1.0f) {\n"
"            lo = mid;\n"
"        } else {\n"
"            hi = mid;\n"
"        }\n"
"    }\n"
"    pc_oklab_to_lin(Lc, a * lo, ob * lo, r, g, bl);\n"
"    or_ = clamp(r, 0.0f, 1.0f);\n"
"    og  = clamp(g, 0.0f, 1.0f);\n"
"    ob_ = clamp(bl, 0.0f, 1.0f);\n"
"}\n"
"static inline void pc_oklab_to_lch(float a, float b, thread float &C, thread float &h_deg) {\n"
"    C = sqrt(a * a + b * b);\n"
"    float h = atan2(b, a) * (180.0f / 3.14159265f);\n"
"    if (h < 0.0f) h += 360.0f;\n"
"    h_deg = h;\n"
"}\n"
"static inline void pc_lch_to_oklab(float C, float h_deg, thread float &a, thread float &b) {\n"
"    float rad = h_deg * (3.14159265f / 180.0f);\n"
"    a = C * cos(rad);\n"
"    b = C * sin(rad);\n"
"}\n"
"static inline float pc_remap_bw(float v, float bl_n, float wh_n) {\n"
"    if (fabs(bl_n) < 1e-4f && fabs(wh_n) < 1e-4f) return v;\n"
"    float x = clamp(v, 0.0f, 1.0f);\n"
"    if (fabs(bl_n) >= 1e-4f) {\n"
"        float toe = pow(1.0f - x, 2.2f);\n"
"        x = x + bl_n * 0.14f * toe;\n"
"        if (x < 0.0f) x = 0.0f;\n"
"    }\n"
"    if (fabs(wh_n) >= 1e-4f) {\n"
"        float sh = pow(clamp(x, 0.0f, 1.0f), 2.2f);\n"
"        x = x + wh_n * 0.14f * sh;\n"
"    }\n"
"    return clamp(x, 0.0f, 1.0f);\n"
"}\n"
"static inline float pc_sample_curve(device const float *lut, float x) {\n"
"    float fx = clamp(x, 0.0f, 1.0f) * 1023.0f;\n"
"    int i0 = (int)fx;\n"
"    int i1 = i0 < 1023 ? i0 + 1 : 1023;\n"
"    float t = fx - (float)i0;\n"
"    return lut[i0] + (lut[i1] - lut[i0]) * t;\n"
"}\n"
"static inline float pc_hash_u32(int x, int y, uint seed) {\n"
"    uint h = (uint)x * 374761393u + (uint)y * 668265263u + seed * 2147483647u;\n"
"    h = (h ^ (h >> 13)) * 1274126177u;\n"
"    h = h ^ (h >> 16);\n"
"    return ((float)(h & 0x00FFFFFFu) / 8388607.5f) - 1.0f;\n"
"}\n"
"static inline float pc_value_noise_2d(float x, float y, uint seed) {\n"
"    int ix = (int)floor(x);\n"
"    int iy = (int)floor(y);\n"
"    float fx = x - (float)ix;\n"
"    float fy = y - (float)iy;\n"
"    float ux = fx * fx * (3.0f - 2.0f * fx);\n"
"    float uy = fy * fy * (3.0f - 2.0f * fy);\n"
"    float v00 = pc_hash_u32(ix,     iy,     seed);\n"
"    float v10 = pc_hash_u32(ix + 1, iy,     seed);\n"
"    float v01 = pc_hash_u32(ix,     iy + 1, seed);\n"
"    float v11 = pc_hash_u32(ix + 1, iy + 1, seed);\n"
"    return pc_lerpf(pc_lerpf(v00, v10, ux), pc_lerpf(v01, v11, ux), uy);\n"
"}\n"
"static inline float pc_sample_scalar_bilinear(device const float *buf, int w, int h, float fx, float fy) {\n"
"    fx = clamp(fx, 0.0f, (float)(w - 1));\n"
"    fy = clamp(fy, 0.0f, (float)(h - 1));\n"
"    int x0 = (int)floor(fx), y0 = (int)floor(fy);\n"
"    int x1 = x0 + 1 < w ? x0 + 1 : x0;\n"
"    int y1 = y0 + 1 < h ? y0 + 1 : y0;\n"
"    float tx = fx - (float)x0, ty = fy - (float)y0;\n"
"    float v00 = buf[(uint)y0 * (uint)w + (uint)x0];\n"
"    float v10 = buf[(uint)y0 * (uint)w + (uint)x1];\n"
"    float v01 = buf[(uint)y1 * (uint)w + (uint)x0];\n"
"    float v11 = buf[(uint)y1 * (uint)w + (uint)x1];\n"
"    return pc_lerpf(pc_lerpf(v00, v10, tx), pc_lerpf(v01, v11, tx), ty);\n"
"}\n"
"static inline float3 pc_lut_sample(device const float *lut_data, int s, int ir, int ig, int ib) {\n"
"    uint idx = (((uint)ib * (uint)s + (uint)ig) * (uint)s + (uint)ir) * 3u;\n"
"    return float3(lut_data[idx + 0], lut_data[idx + 1], lut_data[idx + 2]);\n"
"}\n"
"static inline void pc_lut_eval_rgb(device const float *lut_data, int s, constant float dmin[3], constant float dmax[3],\n"
"                                   float r, float g, float b, thread float &out_r, thread float &out_g, thread float &out_b) {\n"
"    float rn = clamp((r - dmin[0]) / max(1e-6f, dmax[0] - dmin[0]), 0.0f, 1.0f);\n"
"    float gn = clamp((g - dmin[1]) / max(1e-6f, dmax[1] - dmin[1]), 0.0f, 1.0f);\n"
"    float bn = clamp((b - dmin[2]) / max(1e-6f, dmax[2] - dmin[2]), 0.0f, 1.0f);\n"
"    float max_i = (float)(s - 1);\n"
"    float rf = rn * max_i, gf = gn * max_i, bf = bn * max_i;\n"
"    int r0 = clamp((int)floor(rf), 0, s - 1);\n"
"    int g0 = clamp((int)floor(gf), 0, s - 1);\n"
"    int b0 = clamp((int)floor(bf), 0, s - 1);\n"
"    int r1 = min(r0 + 1, s - 1);\n"
"    int g1 = min(g0 + 1, s - 1);\n"
"    int b1 = min(b0 + 1, s - 1);\n"
"    float dr = rf - (float)r0, dg = gf - (float)g0, db = bf - (float)b0;\n"
"    float3 c000 = pc_lut_sample(lut_data, s, r0, g0, b0);\n"
"    float3 c111 = pc_lut_sample(lut_data, s, r1, g1, b1);\n"
"    float3 ca, cb;\n"
"    float w1, w2, w3, w4;\n"
"    if (dr >= dg) {\n"
"        if (dg >= db) {\n"
"            ca = pc_lut_sample(lut_data, s, r1, g0, b0);\n"
"            cb = pc_lut_sample(lut_data, s, r1, g1, b0);\n"
"            w1 = 1.0f - dr; w2 = dr - dg; w3 = dg - db; w4 = db;\n"
"        } else if (dr >= db) {\n"
"            ca = pc_lut_sample(lut_data, s, r1, g0, b0);\n"
"            cb = pc_lut_sample(lut_data, s, r1, g0, b1);\n"
"            w1 = 1.0f - dr; w2 = dr - db; w3 = db - dg; w4 = dg;\n"
"        } else {\n"
"            ca = pc_lut_sample(lut_data, s, r0, g0, b1);\n"
"            cb = pc_lut_sample(lut_data, s, r1, g0, b1);\n"
"            w1 = 1.0f - db; w2 = db - dr; w3 = dr - dg; w4 = dg;\n"
"        }\n"
"    } else {\n"
"        if (db >= dg) {\n"
"            ca = pc_lut_sample(lut_data, s, r0, g0, b1);\n"
"            cb = pc_lut_sample(lut_data, s, r0, g1, b1);\n"
"            w1 = 1.0f - db; w2 = db - dg; w3 = dg - dr; w4 = dr;\n"
"        } else if (db >= dr) {\n"
"            ca = pc_lut_sample(lut_data, s, r0, g1, b0);\n"
"            cb = pc_lut_sample(lut_data, s, r0, g1, b1);\n"
"            w1 = 1.0f - dg; w2 = dg - db; w3 = db - dr; w4 = dr;\n"
"        } else {\n"
"            ca = pc_lut_sample(lut_data, s, r0, g1, b0);\n"
"            cb = pc_lut_sample(lut_data, s, r1, g1, b0);\n"
"            w1 = 1.0f - dg; w2 = dg - dr; w3 = dr - db; w4 = db;\n"
"        }\n"
"    }\n"
"    float3 res = w1 * c000 + w2 * ca + w3 * cb + w4 * c111;\n"
"    out_r = res.x; out_g = res.y; out_b = res.z;\n"
"}\n"
"\n"
"struct Stage1Uniforms {\n"
"    int width; int height; int is_linear; int has_lin_buf;\n"
"    int has_tone; int use_develop; int has_curve_rgb; int has_curve_r;\n"
"    int has_curve_g; int has_curve_b; float exp_mult; float hi_n;\n"
"    float sh_n; float wh_n; float bl_n; float contrast_n;\n"
"    float log_pivot; float has_wb; float wb_m[9]; float pad0;\n"
"};\n"
"\n"
"kernel void k_stage1_develop(\n"
"    device const float4 *base_px [[buffer(0)]],\n"
"    device float4 *dst_px        [[buffer(1)]],\n"
"    device const float *lin_buf  [[buffer(2)]],\n"
"    device const float *tone_log [[buffer(3)]],\n"
"    device const float *tone_bas [[buffer(4)]],\n"
"    device const float *lut_rgb  [[buffer(5)]],\n"
"    device const float *lut_r    [[buffer(6)]],\n"
"    device const float *lut_g    [[buffer(7)]],\n"
"    device const float *lut_b    [[buffer(8)]],\n"
"    constant Stage1Uniforms &u   [[buffer(9)]],\n"
"    uint gid                     [[thread_position_in_grid]]\n"
") {\n"
"    uint total = (uint)u.width * (uint)u.height;\n"
"    if (gid >= total) return;\n"
"    float4 s = base_px[gid];\n"
"    float r, g, b;\n"
"    if (u.has_lin_buf != 0) {\n"
"        uint li = gid * 3u;\n"
"        r = lin_buf[li + 0]; g = lin_buf[li + 1]; b = lin_buf[li + 2];\n"
"    } else {\n"
"        r = (u.is_linear != 0) ? max(0.0f, s.x) : pc_srgb_to_lin(s.x);\n"
"        g = (u.is_linear != 0) ? max(0.0f, s.y) : pc_srgb_to_lin(s.y);\n"
"        b = (u.is_linear != 0) ? max(0.0f, s.z) : pc_srgb_to_lin(s.z);\n"
"        if (u.use_develop != 0) {\n"
"            if (u.has_wb > 0.5f) {\n"
"                float nr = u.wb_m[0] * r + u.wb_m[1] * g + u.wb_m[2] * b;\n"
"                float ng = u.wb_m[3] * r + u.wb_m[4] * g + u.wb_m[5] * b;\n"
"                float nb = u.wb_m[6] * r + u.wb_m[7] * g + u.wb_m[8] * b;\n"
"                r = max(0.0f, nr); g = max(0.0f, ng); b = max(0.0f, nb);\n"
"            }\n"
"            r *= u.exp_mult; g *= u.exp_mult; b *= u.exp_mult;\n"
"        }\n"
"    }\n"
"    if (u.use_develop != 0) {\n"
"        if (u.has_tone != 0) {\n"
"            float ly = tone_log[gid];\n"
"            float base_ly = tone_bas[gid];\n"
"            float detail = ly - base_ly;\n"
"            float y_lin = pc_luma(r, g, b);\n"
"            float w_hi = pc_smoothstep(-1.45f, 0.55f, base_ly);\n"
"            float taper = 1.0f;\n"
"            if (u.is_linear == 0 && u.hi_n < 0.0f) {\n"
"                taper = 1.0f - 0.30f * pc_smoothstep(0.88f, 1.0f, y_lin);\n"
"            }\n"
"            float delta_hi = u.hi_n * 1.55f * w_hi * taper;\n"
"            if (u.hi_n < 0.0f) detail *= (1.0f + 0.20f * (-u.hi_n) * w_hi);\n"
"            float w_sh = (1.0f - pc_smoothstep(-5.8f, -1.35f, base_ly)) * pc_smoothstep(0.0002f, 0.006f, y_lin);\n"
"            float delta_sh = u.sh_n * 2.15f * w_sh;\n"
"            float new_ly = base_ly + delta_hi + delta_sh + detail;\n"
"            float gain = clamp(exp2(new_ly - ly), 0.12f, 8.0f);\n"
"            r *= gain; g *= gain; b *= gain;\n"
"            if (u.sh_n > 0.0f) {\n"
"                float y_new = pc_luma(r, g, b);\n"
"                float sat_keep = 1.0f - 0.08f * u.sh_n * w_sh;\n"
"                r = max(0.0f, pc_lerpf(y_new, r, sat_keep));\n"
"                g = max(0.0f, pc_lerpf(y_new, g, sat_keep));\n"
"                b = max(0.0f, pc_lerpf(y_new, b, sat_keep));\n"
"            }\n"
"        }\n"
"        if (fabs(u.contrast_n) > 1e-4f) {\n"
"            float y_lin = pc_luma(r, g, b);\n"
"            if (y_lin > 1e-5f) {\n"
"                float d = log2(y_lin) - u.log_pivot;\n"
"                float d_new;\n"
"                if (u.contrast_n >= 0.0f) {\n"
"                    float k = 1.0f + u.contrast_n * 0.58f;\n"
"                    d_new = d * (1.0f + (k - 1.0f) * exp(-(d * d) / 6.5f));\n"
"                } else {\n"
"                    float k = 1.0f + u.contrast_n * 0.44f;\n"
"                    d_new = d * (1.0f + (k - 1.0f) * exp(-(d * d) / 5.5f));\n"
"                }\n"
"                float gain = clamp(exp2(d_new - d), 0.25f, 4.0f);\n"
"                r *= gain; g *= gain; b *= gain;\n"
"                float y_new = pc_luma(r, g, b);\n"
"                float sat_k = 1.0f + u.contrast_n * 0.18f;\n"
"                r = max(0.0f, pc_lerpf(y_new, r, sat_k));\n"
"                g = max(0.0f, pc_lerpf(y_new, g, sat_k));\n"
"                b = max(0.0f, pc_lerpf(y_new, b, sat_k));\n"
"            }\n"
"        }\n"
"    }\n"
"    pc_filmic_shoulder(r, g, b, r, g, b);\n"
"    r = pc_lin_to_srgb(r); g = pc_lin_to_srgb(g); b = pc_lin_to_srgb(b);\n"
"    if (u.is_linear != 0) {\n"
"        float sr = r * r * (3.0f - 2.0f * r);\n"
"        float sg = g * g * (3.0f - 2.0f * g);\n"
"        float sb = b * b * (3.0f - 2.0f * b);\n"
"        r = pc_lerpf(r, sr, 0.16f); g = pc_lerpf(g, sg, 0.16f); b = pc_lerpf(b, sb, 0.16f);\n"
"        float l = pc_luma(r, g, b);\n"
"        r = clamp(pc_lerpf(l, r, 1.10f), 0.0f, 1.0f);\n"
"        g = clamp(pc_lerpf(l, g, 1.10f), 0.0f, 1.0f);\n"
"        b = clamp(pc_lerpf(l, b, 1.10f), 0.0f, 1.0f);\n"
"    }\n"
"    if (u.use_develop != 0) {\n"
"        if (fabs(u.bl_n) > 1e-4f || fabs(u.wh_n) > 1e-4f) {\n"
"            r = pc_remap_bw(r, u.bl_n, u.wh_n);\n"
"            g = pc_remap_bw(g, u.bl_n, u.wh_n);\n"
"            b = pc_remap_bw(b, u.bl_n, u.wh_n);\n"
"        }\n"
"        if (u.has_curve_rgb != 0) { r = pc_sample_curve(lut_rgb, r); g = pc_sample_curve(lut_rgb, g); b = pc_sample_curve(lut_rgb, b); }\n"
"        if (u.has_curve_r != 0) r = pc_sample_curve(lut_r, r);\n"
"        if (u.has_curve_g != 0) g = pc_sample_curve(lut_g, g);\n"
"        if (u.has_curve_b != 0) b = pc_sample_curve(lut_b, b);\n"
"    }\n"
"    dst_px[gid] = float4(clamp(r, 0.0f, 1.0f), clamp(g, 0.0f, 1.0f), clamp(b, 0.0f, 1.0f), s.w);\n"
"}\n"
"\n"
"struct Stage2Uniforms {\n"
"    int width; int height; uint flags; int has_g_small;\n"
"    int has_g_med; int has_g_large; int has_blur_glow; int has_dehaze;\n"
"    int has_depth; int has_sun_buf; int sun_w; int sun_h;\n"
"    int has_lut; int lut_size; int glow_type; int atmosphere_mode;\n"
"    int db_count; int any_hsl; int any_ch_bal; int pad0;\n"
"    float aspect; float accent_n; float sky_n; float accent_p02;\n"
"    float accent_p50; float accent_p98; float struct_n; float struct_boost;\n"
"    float det_s; float det_m; float det_l; float det_mask;\n"
"    float sharp_n; float sharp_mask;\n"
"    float sat_n; float vib_n; float cast_n; float cast_m[9];\n"
"    float dehaze_n; float air_r; float air_g; float air_b;\n"
"    float gold_n; float foliage_n; float foliage_hue;\n"
"    float vig_amt; float vig_size; float vig_feather; float vig_round;\n"
"    float vig_inner; float vig_cx; float vig_cy;\n"
"    float rel_near; float rel_far; float rel_depth; float rel_wn; float rel_wf;\n"
"    float atmo_amt; float atmo_depth; float atmo_light;\n"
"    float sun_amt; float sun_look; float sun_rad; float sun_glow_r;\n"
"    float sun_glow_a; float sun_warm; float sun_rwarm; float sun_cx; float sun_cy;\n"
"    float dram_amt; float dram_lc; float dram_br; float dram_sat;\n"
"    float glow_amt; float glow_br; float glow_con; float glow_warm;\n"
"    float matte_amt; float matte_fade; float matte_con; float matte_viv;\n"
"    float matte_range; float matte_tsat; float matte_tint_a; float matte_tint_b;\n"
"    float hk_amt; float hk_std; float hk_dyn; float hk_bl;\n"
"    float hk_glow; float hk_sat; float hk_con;\n"
"    float lut_amt; float lut_con; float lut_sat; float lut_dmin[3]; float lut_dmax[3];\n"
"    float tone_hi_s; float tone_sh_s; float tone_bal;\n"
"    float tone_hi_a; float tone_hi_b; float tone_sh_a; float tone_sh_b;\n"
"    float grain_amt; float grain_freq; float grain_rough;\n"
"    float sc_hi; float sc_hi_c; float sc_mid; float sc_mid_c; float sc_sh; float sc_sh_c;\n"
"    float ch_bril; float ch_warm; float ch_con_a; float ch_con_h; float ch_sw; float ch_sc;\n"
"    float ch_bal_sh[3]; float ch_bal_mid[3]; float ch_bal_hi[3];\n"
"    float db_amt;\n"
"    float hsl_hue[8]; float hsl_sat[8]; float hsl_lum[8];\n"
"    float bw_lum[8]; float bw_sat[8];\n"
"    float db_x[64]; float db_y[64]; float db_r[64]; float db_s[64];\n"
"};\n"
"\n"
"constant float k_oklch_centers[8] = { 29.0f, 58.0f, 109.0f, 142.0f, 195.0f, 264.0f, 305.0f, 340.0f };\n"
"constant float k_oklch_widths[8]  = { 34.0f, 34.0f, 40.0f, 44.0f, 42.0f, 44.0f, 38.0f, 36.0f };\n"
"\n"
"kernel void k_stage2_filters(\n"
"    device float4 *pixels          [[buffer(0)]],\n"
"    device const float *g_small    [[buffer(1)]],\n"
"    device const float *g_med      [[buffer(2)]],\n"
"    device const float *g_large    [[buffer(3)]],\n"
"    device const float *blur_glow  [[buffer(4)]],\n"
"    device const float *dehaze_t   [[buffer(5)]],\n"
"    device const float *depth_map  [[buffer(6)]],\n"
"    device const float *sun_buf    [[buffer(7)]],\n"
"    device const float *lut_data   [[buffer(8)]],\n"
"    constant Stage2Uniforms &u     [[buffer(9)]],\n"
"    uint2 gid                      [[thread_position_in_grid]]\n"
") {\n"
"    int x = (int)gid.x, y = (int)gid.y;\n"
"    if (x >= u.width || y >= u.height) return;\n"
"    uint pi = (uint)y * (uint)u.width + (uint)x;\n"
"    float nx = u.width > 1 ? (float)x / (float)(u.width - 1) : 0.0f;\n"
"    float ny = u.height > 1 ? (float)y / (float)(u.height - 1) : 0.0f;\n"
"    float4 px = pixels[pi];\n"
"    float r = px.x, g = px.y, b = px.z, a = px.w;\n"
"    uint f = u.flags;\n"
"\n"
"    if ((f & S2_SUPERCONTRAST) != 0u) {\n"
"        float l = pc_luma(r, g, b);\n"
"        float gl = u.has_g_large ? g_large[pi] : l;\n"
"        float detail = l - gl;\n"
"        float delta = 0.0f;\n"
"        float env = clamp(l * (1.0f - l) * 3.6f, 0.08f, 1.0f);\n"
"        if (u.sc_hi > 1e-4f) {\n"
"            float w_hi = exp(-((l - u.sc_hi_c) * (l - u.sc_hi_c)) / 0.048f);\n"
"            delta += w_hi * u.sc_hi * (tanh((l - u.sc_hi_c) * 3.2f) * 0.075f * env + detail * 0.65f);\n"
"        }\n"
"        if (u.sc_mid > 1e-4f) {\n"
"            float w_mid = exp(-((l - u.sc_mid_c) * (l - u.sc_mid_c)) / 0.068f);\n"
"            delta += w_mid * u.sc_mid * (tanh((l - u.sc_mid_c) * 3.0f) * 0.08f * env + detail * 0.72f);\n"
"        }\n"
"        if (u.sc_sh > 1e-4f) {\n"
"            float w_sh = exp(-((l - u.sc_sh_c) * (l - u.sc_sh_c)) / 0.048f);\n"
"            delta += w_sh * u.sc_sh * (tanh((l - u.sc_sh_c) * 2.8f) * 0.065f * env + detail * 0.60f);\n"
"        }\n"
"        if (delta < 0.0f) delta *= pc_smoothstep(0.03f, 0.24f, l);\n"
"        float nl = clamp(l + clamp(delta, -0.11f, 0.14f), 0.0f, 1.0f);\n"
"        if (l > 1e-4f) {\n"
"            float gain = clamp(nl / l, 0.62f, 2.0f);\n"
"            r = clamp(r * gain, 0.0f, 1.0f); g = clamp(g * gain, 0.0f, 1.0f); b = clamp(b * gain, 0.0f, 1.0f);\n"
"        }\n"
"    }\n"
"    if ((f & S2_ENHANCE) != 0u) {\n"
"        if (u.accent_n > 1e-4f) {\n"
"            float l = pc_luma(r, g, b);\n"
"            float gl = u.has_g_large ? g_large[pi] : l;\n"
"            float span = max(0.35f, u.accent_p98 - u.accent_p02);\n"
"            float stretched = clamp((l - u.accent_p02 * 0.45f) / span, 0.0f, 1.0f);\n"
"            float lift_mid = (0.5f - u.accent_p50) * 0.18f * (1.0f - fabs(l - 0.5f) * 1.6f);\n"
"            float local_pop = tanh((l - gl) * 5.0f) * 0.10f;\n"
"            float nl = pc_lerpf(l, clamp(stretched + lift_mid + local_pop, 0.0f, 1.0f), u.accent_n * 0.52f);\n"
"            if (l > 1e-4f) {\n"
"                float gn = clamp(nl / l, 0.4f, 2.2f);\n"
"                r = clamp(r * gn, 0.0f, 1.0f); g = clamp(g * gn, 0.0f, 1.0f); b = clamp(b * gn, 0.0f, 1.0f);\n"
"            }\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"            float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"            float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));\n"
"            float c_mult = 1.0f + u.accent_n * 0.28f * (1.0f - clamp(C / 0.28f, 0.0f, 1.0f)) * skin_p;\n"
"            pc_oklab_gamut_clip(L, oa * c_mult, ob * c_mult, lr, lg, lb);\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        }\n"
"        if (u.sky_n > 1e-4f) {\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"            float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"            float blue_w = 1.0f - pc_smoothstep(22.0f, 58.0f, pc_hue_distance(hdeg, 258.0f));\n"
"            float top_w = 1.0f - pc_smoothstep(0.35f, 0.78f, ny);\n"
"            float lum_w = pc_smoothstep(0.28f, 0.55f, L);\n"
"            float mask = u.sky_n * blue_w * top_w * lum_w;\n"
"            if (mask > 0.001f) {\n"
"                float l = pc_luma(r, g, b);\n"
"                float gm = u.has_g_med ? g_med[pi] : l;\n"
"                float cloud_pop = tanh((l - gm) * 6.0f) * 0.08f * mask;\n"
"                L = clamp(L - mask * 0.09f + cloud_pop, 0.0f, 1.0f);\n"
"                float c_mult = 1.0f + mask * 0.48f;\n"
"                pc_oklab_gamut_clip(L, oa * c_mult, ob * c_mult, lr, lg, lb);\n"
"                r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"            }\n"
"        }\n"
"    }\n"
"    if ((f & S2_STRUCTURE) != 0u && u.has_g_med != 0) {\n"
"        float l = pc_luma(r, g, b);\n"
"        float d = l - g_med[pi];\n"
"        if (fabs(d) > 1e-4f && l > 1e-4f) {\n"
"            float skin_p = 1.0f;\n"
"            if (u.struct_n > 0.0f) {\n"
"                float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"                float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"                float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"                skin_p = 1.0f - 0.35f * (1.0f - pc_smoothstep(12.0f, 30.0f, pc_hue_distance(hdeg, 54.0f))) * pc_smoothstep(0.03f, 0.14f, C);\n"
"            }\n"
"            float shaped = tanh(d * 7.5f) / 7.5f;\n"
"            float mid_w = 0.35f + 0.65f * clamp(l * (1.0f - l) * 3.8f, 0.0f, 1.0f);\n"
"            float dl = shaped * u.struct_n * u.struct_boost * 1.15f * mid_w * skin_p;\n"
"            if (dl < 0.0f) dl *= pc_smoothstep(0.03f, 0.22f, l);\n"
"            float nl = clamp(l + dl, 0.0f, 1.0f);\n"
"            float gain = clamp(nl / l, 0.62f, 1.85f);\n"
"            r = clamp(r * gain, 0.0f, 1.0f); g = clamp(g * gain, 0.0f, 1.0f); b = clamp(b * gain, 0.0f, 1.0f);\n"
"        }\n"
"    }\n"
"    if ((f & S2_DETAILS) != 0u) {\n"
"        float l = pc_luma(r, g, b);\n"
"        float gs = u.has_g_small ? g_small[pi] : l;\n"
"        float gm = u.has_g_med ? g_med[pi] : gs;\n"
"        float gl = u.has_g_large ? g_large[pi] : gm;\n"
"        float dl = 0.0f;\n"
"        if (u.has_g_small && (fabs(u.det_s) > 1e-4f || u.sharp_n > 1e-4f)) {\n"
"            float d_s = l - gs;\n"
"            float edge = fabs(d_s);\n"
"            float sm_w = (u.sharp_mask > 0.01f) ? pc_smoothstep(u.sharp_mask * 0.015f, u.sharp_mask * 0.06f + 0.008f, edge) : 1.0f;\n"
"            float dm_w = (u.det_mask > 0.01f) ? pc_smoothstep(u.det_mask * 0.015f, u.det_mask * 0.06f + 0.008f, edge) : 1.0f;\n"
"            dl += tanh(d_s * 10.0f) / 10.0f * (u.det_s * 1.45f * dm_w + u.sharp_n * 1.90f * sm_w);\n"
"        }\n"
"        if (u.has_g_med && fabs(u.det_m) > 1e-4f) {\n"
"            float d_m = gs - gm;\n"
"            float dm_w = (u.det_mask > 0.01f) ? pc_smoothstep(u.det_mask * 0.015f, u.det_mask * 0.07f + 0.008f, fabs(d_m)) : 1.0f;\n"
"            dl += tanh(d_m * 7.5f) / 7.5f * (u.det_m * 1.25f * dm_w);\n"
"        }\n"
"        if (u.has_g_large && fabs(u.det_l) > 1e-4f) {\n"
"            dl += tanh((gm - gl) * 5.5f) / 5.5f * (u.det_l * 1.05f);\n"
"        }\n"
"        dl = clamp(dl, -0.20f, 0.20f);\n"
"        float nl = clamp(l + dl, 0.0f, 1.0f);\n"
"        if (l > 1e-4f) {\n"
"            float gain = clamp(nl / l, 0.5f, 2.0f);\n"
"            r = clamp(r * gain, 0.0f, 1.0f); g = clamp(g * gain, 0.0f, 1.0f); b = clamp(b * gain, 0.0f, 1.0f);\n"
"        }\n"
"    }\n"
"    if ((f & S2_LANDSCAPE) != 0u) {\n"
"        if (u.dehaze_n > 1e-4f && u.has_dehaze != 0) {\n"
"            float t_map = max(0.22f, dehaze_t[pi]);\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            float dr = (lr - u.air_r) / t_map + u.air_r;\n"
"            float dg = (lg - u.air_g) / t_map + u.air_g;\n"
"            float db = (lb - u.air_b) / t_map + u.air_b;\n"
"            float y = pc_luma(lr, lg, lb);\n"
"            float prot = pc_smoothstep(0.02f, 0.14f, y);\n"
"            lr = max(0.0f, pc_lerpf(lr, dr, prot)); lg = max(0.0f, pc_lerpf(lg, dg, prot)); lb = max(0.0f, pc_lerpf(lb, db, prot));\n"
"            float y_d = pc_luma(lr, lg, lb);\n"
"            float ch_k = 1.0f + 0.14f * u.dehaze_n * prot;\n"
"            lr = max(0.0f, pc_lerpf(y_d, lr, ch_k)); lg = max(0.0f, pc_lerpf(y_d, lg, ch_k)); lb = max(0.0f, pc_lerpf(y_d, lb, ch_k));\n"
"            pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        }\n"
"        if (u.gold_n > 1e-4f) {\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            float y = pc_luma(lr, lg, lb);\n"
"            float hi_w = 0.25f + 0.75f * pc_smoothstep(0.06f, 0.65f, y);\n"
"            lr *= (1.0f + 0.24f * u.gold_n * hi_w);\n"
"            lg *= (1.0f + 0.12f * u.gold_n * hi_w);\n"
"            lb *= (1.0f - 0.11f * u.gold_n * hi_w);\n"
"            if (u.has_blur_glow != 0) {\n"
"                uint gi = pi * 3u;\n"
"                float bloom = u.gold_n * 0.18f * hi_w;\n"
"                lr += blur_glow[gi + 0] * 1.15f * bloom;\n"
"                lg += blur_glow[gi + 1] * 0.84f * bloom;\n"
"                lb += blur_glow[gi + 2] * 0.38f * bloom;\n"
"            }\n"
"            float L, oa, ob; pc_lin_to_oklab(max(0.0f, lr), max(0.0f, lg), max(0.0f, lb), L, oa, ob);\n"
"            float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"            float gy_w = (1.0f - pc_smoothstep(22.0f, 52.0f, pc_hue_distance(hdeg, 118.0f))) * pc_smoothstep(0.02f, 0.12f, C);\n"
"            hdeg = fmod(hdeg - u.gold_n * 18.0f * gy_w + 360.0f, 360.0f);\n"
"            C *= (1.0f + u.gold_n * 0.18f * (0.3f + 0.7f * hi_w));\n"
"            pc_lch_to_oklab(C, hdeg, oa, ob);\n"
"            pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"            pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        }\n"
"        if (u.foliage_n > 1e-4f || fabs(u.foliage_hue) > 1e-4f) {\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"            float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"            float g_mask = (1.0f - pc_smoothstep(20.0f, 52.0f, pc_hue_distance(hdeg, 138.0f))) * pc_smoothstep(0.025f, 0.085f, C);\n"
"            if (g_mask > 0.001f) {\n"
"                hdeg = fmod(hdeg + u.foliage_hue * 38.0f * g_mask + 360.0f, 360.0f);\n"
"                C *= (1.0f + u.foliage_n * 0.58f * g_mask);\n"
"                L = clamp(L - u.foliage_n * 0.035f * g_mask, 0.0f, 1.0f);\n"
"                pc_lch_to_oklab(C, hdeg, oa, ob);\n"
"                pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"                r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"            }\n"
"        }\n"
"    }\n"
"    if ((f & S2_COLOR) != 0u) {\n"
"        float vib = ((f & S2_SKIP_SAT_VIB) != 0u) ? 0.0f : u.vib_n;\n"
"        float sat = ((f & S2_SKIP_SAT_VIB) != 0u) ? 0.0f : u.sat_n;\n"
"        if (u.cast_n > 1e-4f || fabs(vib) > 1e-4f || fabs(sat) > 1e-4f || u.any_hsl != 0) {\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            if (u.cast_n > 1e-4f) {\n"
"                float nr = u.cast_m[0] * lr + u.cast_m[1] * lg + u.cast_m[2] * lb;\n"
"                float ng = u.cast_m[3] * lr + u.cast_m[4] * lg + u.cast_m[5] * lb;\n"
"                float nb = u.cast_m[6] * lr + u.cast_m[7] * lg + u.cast_m[8] * lb;\n"
"                lr = max(0.0f, pc_lerpf(lr, nr, u.cast_n));\n"
"                lg = max(0.0f, pc_lerpf(lg, ng, u.cast_n));\n"
"                lb = max(0.0f, pc_lerpf(lb, nb, u.cast_n));\n"
"            }\n"
"            if (fabs(vib) > 1e-4f || fabs(sat) > 1e-4f || u.any_hsl != 0) {\n"
"                float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"                float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"                if (fabs(vib) > 1e-4f) {\n"
"                    float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));\n"
"                    float low_c = 1.0f - clamp(C / 0.28f, 0.0f, 1.0f);\n"
"                    C *= max(0.0f, 1.0f + vib * low_c * skin_p * 0.90f);\n"
"                }\n"
"                if (fabs(sat) > 1e-4f) C *= max(0.0f, 1.0f + sat);\n"
"                if (u.any_hsl != 0 && C > 0.008f) {\n"
"                    float dh = 0.0f, ds = 0.0f, dl = 0.0f;\n"
"                    for (int i = 0; i < 8; i++) {\n"
"                        if (fabs(u.hsl_hue[i]) < 0.01f && fabs(u.hsl_sat[i]) < 0.01f && fabs(u.hsl_lum[i]) < 0.01f) continue;\n"
"                        float wt = 1.0f - pc_smoothstep(0.0f, k_oklch_widths[i], pc_hue_distance(hdeg, k_oklch_centers[i]));\n"
"                        if (wt > 0.001f) {\n"
"                            dh += (u.hsl_hue[i] * 0.01f) * 32.0f * wt;\n"
"                            ds += (u.hsl_sat[i] * 0.01f) * wt;\n"
"                            dl += (u.hsl_lum[i] * 0.01f) * 0.22f * wt;\n"
"                        }\n"
"                    }\n"
"                    hdeg = fmod(hdeg + dh + 360.0f, 360.0f);\n"
"                    C *= max(0.0f, 1.0f + ds);\n"
"                    L = clamp(L + dl * clamp(C / 0.12f, 0.0f, 1.0f), 0.0f, 1.0f);\n"
"                }\n"
"                pc_lch_to_oklab(C, hdeg, oa, ob);\n"
"                pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"            }\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        }\n"
"    }\n"
"    if ((f & S2_COLOR_HARMONY) != 0u) {\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"        float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"        if (u.ch_bril > 1e-4f) {\n"
"            C *= (1.0f + (1.0f - clamp(C / 0.26f, 0.0f, 1.0f)) * u.ch_bril * 0.55f);\n"
"            L = clamp(L + u.ch_bril * 0.025f * (1.0f - fabs(L - 0.55f)), 0.0f, 1.0f);\n"
"        }\n"
"        if (u.ch_con_a > 1e-4f && C > 0.01f) {\n"
"            float align = cos(pc_hue_distance(hdeg, u.ch_con_h) * (3.14159265f / 180.0f));\n"
"            L = clamp(L + align * u.ch_con_a * 0.14f * clamp(C / 0.14f, 0.0f, 1.0f), 0.0f, 1.0f);\n"
"        }\n"
"        pc_lch_to_oklab(C, hdeg, oa, ob);\n"
"        if (fabs(u.ch_warm) > 1e-4f) { oa += u.ch_warm * 0.024f; ob += u.ch_warm * 0.045f; }\n"
"        if (fabs(u.ch_sw) > 1e-4f) {\n"
"            float wm = (1.0f - pc_smoothstep(28.0f, 82.0f, pc_hue_distance(hdeg, 56.0f))) * clamp(C / 0.10f, 0.0f, 1.0f);\n"
"            oa += u.ch_sw * 0.030f * wm; ob += u.ch_sw * 0.042f * wm;\n"
"        }\n"
"        if (fabs(u.ch_sc) > 1e-4f) {\n"
"            float cm = (1.0f - pc_smoothstep(28.0f, 82.0f, pc_hue_distance(hdeg, 240.0f))) * clamp(C / 0.10f, 0.0f, 1.0f);\n"
"            oa -= u.ch_sc * 0.018f * cm; ob -= u.ch_sc * 0.045f * cm;\n"
"        }\n"
"        if (u.any_ch_bal != 0) {\n"
"            float ws = pow(clamp(1.0f - L, 0.0f, 1.0f), 1.8f);\n"
"            float wh = pow(clamp(L, 0.0f, 1.0f), 1.8f);\n"
"            float wm = clamp(1.0f - ws * 0.8f - wh * 0.8f, 0.0f, 1.0f);\n"
"            float cr = (ws * u.ch_bal_sh[0] + wm * u.ch_bal_mid[0] + wh * u.ch_bal_hi[0]) * 0.01f;\n"
"            float cg = (ws * u.ch_bal_sh[1] + wm * u.ch_bal_mid[1] + wh * u.ch_bal_hi[1]) * 0.01f;\n"
"            float cb = (ws * u.ch_bal_sh[2] + wm * u.ch_bal_mid[2] + wh * u.ch_bal_hi[2]) * 0.01f;\n"
"            oa += (cr * 0.065f - cg * 0.055f);\n"
"            ob += (cg * 0.030f + cr * 0.025f - cb * 0.075f);\n"
"        }\n"
"        pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_BW) != 0u) {\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"        float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"        float adj = 0.0f, sat_keep = 0.0f;\n"
"        for (int i = 0; i < 8; i++) {\n"
"            float wt = 1.0f - pc_smoothstep(0.0f, k_oklch_widths[i], pc_hue_distance(hdeg, k_oklch_centers[i]));\n"
"            if (wt > 0.001f) {\n"
"                adj += (u.bw_lum[i] * 0.01f) * 0.28f * wt * clamp(C / 0.14f, 0.0f, 1.0f);\n"
"                sat_keep += (u.bw_sat[i] * 0.01f) * wt;\n"
"            }\n"
"        }\n"
"        float L_mono = clamp(L + adj, 0.0f, 1.0f);\n"
"        if (sat_keep > 0.001f) {\n"
"            float k = clamp(sat_keep, 0.0f, 1.0f);\n"
"            pc_oklab_gamut_clip(L_mono, oa * k, ob * k, lr, lg, lb);\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        } else {\n"
"            float mono = pc_lin_to_srgb(clamp(L_mono * L_mono * L_mono, 0.0f, 1.0f));\n"
"            r = g = b = mono;\n"
"        }\n"
"    }\n"
"    if ((f & S2_RELIGHT) != 0u) {\n"
"        float depth = u.has_depth ? depth_map[pi] : clamp((1.0f - ny) * 0.65f + pc_luma(r, g, b) * 0.35f, 0.0f, 1.0f);\n"
"        float far_w = pc_smoothstep(u.rel_depth - 0.28f, u.rel_depth + 0.28f, depth);\n"
"        float near_w = 1.0f - far_w;\n"
"        float gain = pow(2.0f, near_w * u.rel_near * 1.15f + far_w * u.rel_far * 1.15f);\n"
"        float warm = near_w * u.rel_wn * 0.22f + far_w * u.rel_wf * 0.22f;\n"
"        float lr = pc_srgb_to_lin(r) * gain * (1.0f + warm);\n"
"        float lg = pc_srgb_to_lin(g) * gain * (1.0f + warm * 0.25f);\n"
"        float lb = pc_srgb_to_lin(b) * gain * max(0.25f, 1.0f - warm);\n"
"        pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_ATMO) != 0u) {\n"
"        float depth = u.has_depth ? depth_map[pi] : clamp((1.0f - ny) * 0.72f + pc_luma(r, g, b) * 0.28f, 0.0f, 1.0f);\n"
"        float mask = 0.0f;\n"
"        if (u.atmosphere_mode == ATMO_FOG) {\n"
"            mask = pc_smoothstep(1.0f - u.atmo_depth, 1.0f, depth);\n"
"        } else if (u.atmosphere_mode == ATMO_LAYERED_FOG) {\n"
"            float band = 1.0f - pc_smoothstep(0.0f, 0.28f, fabs(ny - (0.55f - u.atmo_depth * 0.25f)));\n"
"            mask = band * (0.4f + 0.6f * depth);\n"
"        } else if (u.atmosphere_mode == ATMO_MIST) {\n"
"            float l = pc_luma(r, g, b);\n"
"            mask = 0.55f * (1.0f - l * 0.35f) * pc_smoothstep(0.0f, u.atmo_depth + 0.2f, 1.0f - ny * 0.65f);\n"
"        } else {\n"
"            mask = 0.35f + 0.65f * depth * u.atmo_depth;\n"
"        }\n"
"        float trans = exp(-mask * u.atmo_amt * 1.45f);\n"
"        float air = pc_srgb_to_lin(u.atmo_light);\n"
"        float lr = pc_srgb_to_lin(r) * trans + air * 0.96f * (1.0f - trans);\n"
"        float lg = pc_srgb_to_lin(g) * trans + air * 0.98f * (1.0f - trans);\n"
"        float lb = pc_srgb_to_lin(b) * trans + air * 1.02f * (1.0f - trans);\n"
"        pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_SUNRAYS) != 0u) {\n"
"        float dx = (nx - u.sun_cx) * u.aspect;\n"
"        float dy = (ny - u.sun_cy);\n"
"        float dist = sqrt(dx * dx + dy * dy);\n"
"        float core = exp(-(dist * dist) / max(0.0005f, u.sun_rad * u.sun_rad * 0.45f));\n"
"        float halo = exp(-dist / max(0.06f, u.sun_glow_r)) * u.sun_glow_a * 0.65f;\n"
"        float rays = u.has_sun_buf ? pc_sample_scalar_bilinear(sun_buf, u.sun_w, u.sun_h, nx * (float)(u.sun_w - 1), ny * (float)(u.sun_h - 1)) : 0.0f;\n"
"        rays *= (0.50f + 0.70f * u.sun_look);\n"
"        float lc = (core * 1.15f + halo * 0.65f) * u.sun_amt;\n"
"        float lray = rays * u.sun_amt * 0.95f;\n"
"        float lr = pc_srgb_to_lin(r) + lc + lray;\n"
"        float lg = pc_srgb_to_lin(g) + pc_lerpf(0.92f, 0.56f, u.sun_warm) * lc + pc_lerpf(0.90f, 0.52f, u.sun_rwarm) * lray;\n"
"        float lb = pc_srgb_to_lin(b) + pc_lerpf(0.82f, 0.14f, u.sun_warm) * lc + pc_lerpf(0.78f, 0.12f, u.sun_rwarm) * lray;\n"
"        pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_DRAMATIC) != 0u) {\n"
"        float l = pc_luma(r, g, b);\n"
"        float gm = u.has_g_med ? g_med[pi] : l;\n"
"        float lc_add = tanh((l - gm) * 6.5f) / 6.5f * u.dram_amt * u.dram_lc * 1.35f;\n"
"        float l_sl = l * l * (3.0f - 2.0f * l);\n"
"        float nl = clamp(pc_lerpf(l, l_sl, u.dram_amt * 0.65f) + lc_add + u.dram_br * 0.14f * u.dram_amt, 0.0f, 1.0f);\n"
"        if (l > 1e-4f) {\n"
"            float gain = clamp(nl / l, 0.35f, 2.2f);\n"
"            r = clamp(r * gain, 0.0f, 1.0f); g = clamp(g * gain, 0.0f, 1.0f); b = clamp(b * gain, 0.0f, 1.0f);\n"
"        }\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"        float sat_f = max(0.0f, (1.0f - 0.28f * u.dram_amt) * (1.0f + u.dram_sat * 0.55f * u.dram_amt));\n"
"        pc_oklab_gamut_clip(L, oa * sat_f, ob * sat_f, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_GLOW) != 0u && u.has_blur_glow != 0) {\n"
"        uint gi = pi * 3u;\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float gbr = pow(2.0f, u.glow_br * 0.85f);\n"
"        float gr = blur_glow[gi + 0] * gbr * (1.0f + u.glow_warm * 0.28f);\n"
"        float gg = blur_glow[gi + 1] * gbr * (1.0f + u.glow_warm * 0.08f);\n"
"        float gb = blur_glow[gi + 2] * gbr * max(0.35f, 1.0f - u.glow_warm * 0.22f);\n"
"        if (fabs(u.glow_con) > 1e-4f) {\n"
"            float k = 1.0f + u.glow_con * 0.65f;\n"
"            gr = max(0.0f, 0.18f * pow(max(gr / 0.18f, 1e-4f), k));\n"
"            gg = max(0.0f, 0.18f * pow(max(gg / 0.18f, 1e-4f), k));\n"
"            gb = max(0.0f, 0.18f * pow(max(gb / 0.18f, 1e-4f), k));\n"
"        }\n"
"        float gl = pc_luma(gr, gg, gb);\n"
"        float nr = lr, ng = lg, nb = lb;\n"
"        if (u.glow_type == GLOW_SOFT_FOCUS) {\n"
"            nr = pc_lerpf(lr, gr, u.glow_amt * 0.62f);\n"
"            ng = pc_lerpf(lg, gg, u.glow_amt * 0.62f);\n"
"            nb = pc_lerpf(lb, gb, u.glow_amt * 0.62f);\n"
"        } else if (u.glow_type == GLOW_GLOW) {\n"
"            float bp = pc_smoothstep(0.22f, 0.90f, gl) * u.glow_amt * 0.85f;\n"
"            nr = lr + gr * bp; ng = lg + gg * bp; nb = lb + gb * bp;\n"
"        } else if (u.glow_type == GLOW_ORTON) {\n"
"            float sr = max(0.0f, gr * 1.25f), sg = max(0.0f, gg * 1.25f), sb = max(0.0f, gb * 1.25f);\n"
"            float sh_rich = pc_lerpf(0.92f, 1.05f, pc_smoothstep(0.10f, 0.65f, gl));\n"
"            nr = pc_lerpf(lr, lr * sh_rich + sr * (1.0f - clamp(lr, 0.0f, 1.0f)) * 0.68f, u.glow_amt * 0.72f);\n"
"            ng = pc_lerpf(lg, lg * sh_rich + sg * (1.0f - clamp(lg, 0.0f, 1.0f)) * 0.68f, u.glow_amt * 0.72f);\n"
"            nb = pc_lerpf(lb, lb * sh_rich + sb * (1.0f - clamp(lb, 0.0f, 1.0f)) * 0.68f, u.glow_amt * 0.72f);\n"
"        } else {\n"
"            float hi = pc_smoothstep(0.12f, 0.85f, gl);\n"
"            nr = pc_lerpf(lr, lr * (0.94f + 0.12f * hi) + gr * (0.24f + 0.36f * hi), u.glow_amt * 0.65f);\n"
"            ng = pc_lerpf(lg, lg * (0.94f + 0.12f * hi) + gg * (0.24f + 0.36f * hi), u.glow_amt * 0.65f);\n"
"            nb = pc_lerpf(lb, lb * (0.94f + 0.12f * hi) + gb * (0.24f + 0.36f * hi), u.glow_amt * 0.65f);\n"
"        }\n"
"        pc_filmic_shoulder(nr, ng, nb, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_HIGHKEY) != 0u) {\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float y = pc_luma(lr, lg, lb);\n"
"        float gl = u.has_g_large ? pc_srgb_to_lin(g_large[pi]) : y;\n"
"        float gain = pow(2.0f, u.hk_std * 1.10f + u.hk_dyn * (1.0f - pc_smoothstep(0.05f, 0.55f, gl)) * 1.30f);\n"
"        float hr = lr * gain, hg = lg * gain, hb = lb * gain;\n"
"        if (u.has_blur_glow != 0 && u.hk_glow > 1e-4f) {\n"
"            uint gi = pi * 3u; float gm = u.hk_glow * 0.42f;\n"
"            hr += blur_glow[gi + 0] * gm; hg += blur_glow[gi + 1] * gm; hb += blur_glow[gi + 2] * gm;\n"
"        }\n"
"        if (fabs(u.hk_bl) > 1e-4f) {\n"
"            float bg = exp2(u.hk_bl * 0.90f * pow(clamp(1.0f - pc_luma(r, g, b), 0.0f, 1.0f), 3.5f));\n"
"            hr *= bg; hg *= bg; hb *= bg;\n"
"        }\n"
"        pc_filmic_shoulder(hr, hg, hb, hr, hg, hb);\n"
"        float sr = pc_lin_to_srgb(hr), sg = pc_lin_to_srgb(hg), sb = pc_lin_to_srgb(hb);\n"
"        if (fabs(u.hk_con) > 1e-4f) {\n"
"            float k = 1.0f + u.hk_con * 0.45f;\n"
"            sr = clamp((sr - 0.5f) * k + 0.5f, 0.0f, 1.0f);\n"
"            sg = clamp((sg - 0.5f) * k + 0.5f, 0.0f, 1.0f);\n"
"            sb = clamp((sb - 0.5f) * k + 0.5f, 0.0f, 1.0f);\n"
"        }\n"
"        if (fabs(u.hk_sat) > 1e-4f) {\n"
"            float l2 = pc_luma(sr, sg, sb), sf = 1.0f + u.hk_sat * 0.55f;\n"
"            sr = clamp(pc_lerpf(l2, sr, sf), 0.0f, 1.0f);\n"
"            sg = clamp(pc_lerpf(l2, sg, sf), 0.0f, 1.0f);\n"
"            sb = clamp(pc_lerpf(l2, sb, sf), 0.0f, 1.0f);\n"
"        }\n"
"        r = pc_lerpf(r, sr, u.hk_amt); g = pc_lerpf(g, sg, u.hk_amt); b = pc_lerpf(b, sb, u.hk_amt);\n"
"    }\n"
"    if ((f & S2_MATTE) != 0u) {\n"
"        float k = 1.0f + u.matte_con * 0.50f;\n"
"        float mr = u.matte_fade + clamp((r - 0.5f) * k + 0.5f, 0.0f, 1.0f) * (1.0f - u.matte_fade * 1.25f);\n"
"        float mg = u.matte_fade + clamp((g - 0.5f) * k + 0.5f, 0.0f, 1.0f) * (1.0f - u.matte_fade * 1.25f);\n"
"        float mb = u.matte_fade + clamp((b - 0.5f) * k + 0.5f, 0.0f, 1.0f) * (1.0f - u.matte_fade * 1.25f);\n"
"        float lr = pc_srgb_to_lin(mr), lg = pc_srgb_to_lin(mg), lb = pc_srgb_to_lin(mb);\n"
"        float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"        float vf = max(0.0f, 1.0f + u.matte_viv * 0.85f);\n"
"        oa *= vf; ob *= vf;\n"
"        if (u.matte_tsat > 1e-4f) {\n"
"            float tw = 1.0f - pc_smoothstep(0.0f, u.matte_range, L);\n"
"            oa += u.matte_tint_a * tw * u.matte_tsat; ob += u.matte_tint_b * tw * u.matte_tsat;\n"
"        }\n"
"        pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"        r = pc_lerpf(r, pc_lin_to_srgb(lr), u.matte_amt);\n"
"        g = pc_lerpf(g, pc_lin_to_srgb(lg), u.matte_amt);\n"
"        b = pc_lerpf(b, pc_lin_to_srgb(lb), u.matte_amt);\n"
"    }\n"
"    if ((f & S2_MOOD) != 0u && u.has_lut != 0) {\n"
"        float lr, lg, lb;\n"
"        pc_lut_eval_rgb(lut_data, u.lut_size, u.lut_dmin, u.lut_dmax, r, g, b, lr, lg, lb);\n"
"        if (fabs(u.lut_con) > 1e-4f) {\n"
"            float k = 1.0f + u.lut_con * 0.55f;\n"
"            lr = clamp((lr - 0.5f) * k + 0.5f, 0.0f, 1.0f);\n"
"            lg = clamp((lg - 0.5f) * k + 0.5f, 0.0f, 1.0f);\n"
"            lb = clamp((lb - 0.5f) * k + 0.5f, 0.0f, 1.0f);\n"
"        }\n"
"        if (fabs(u.lut_sat) > 1e-4f) {\n"
"            float lin_r = pc_srgb_to_lin(lr), lin_g = pc_srgb_to_lin(lg), lin_b = pc_srgb_to_lin(lb);\n"
"            float L, oa, ob; pc_lin_to_oklab(lin_r, lin_g, lin_b, L, oa, ob);\n"
"            float sf = max(0.0f, 1.0f + u.lut_sat);\n"
"            pc_oklab_gamut_clip(L, oa * sf, ob * sf, lin_r, lin_g, lin_b);\n"
"            lr = pc_lin_to_srgb(lin_r); lg = pc_lin_to_srgb(lin_g); lb = pc_lin_to_srgb(lin_b);\n"
"        }\n"
"        r = clamp(pc_lerpf(r, lr, u.lut_amt), 0.0f, 1.0f);\n"
"        g = clamp(pc_lerpf(g, lg, u.lut_amt), 0.0f, 1.0f);\n"
"        b = clamp(pc_lerpf(b, lb, u.lut_amt), 0.0f, 1.0f);\n"
"    }\n"
"    if ((f & S2_TONING) != 0u) {\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"        float pivot = 0.56f - u.tone_bal * 0.28f;\n"
"        float hw = pc_smoothstep(pivot - 0.18f, 0.96f, L) * u.tone_hi_s * 0.11f;\n"
"        float sw = (1.0f - pc_smoothstep(0.04f, pivot + 0.18f, L)) * u.tone_sh_s * 0.11f;\n"
"        float ext = pc_smoothstep(0.02f, 0.12f, L) * (1.0f - pc_smoothstep(0.92f, 1.0f, L));\n"
"        oa += (u.tone_hi_a * hw + u.tone_sh_a * sw) * ext;\n"
"        ob += (u.tone_hi_b * hw + u.tone_sh_b * sw) * ext;\n"
"        pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    if ((f & S2_DODGE_BURN) != 0u && u.db_count > 0 && u.db_amt > 1e-4f) {\n"
"        float ev = 0.0f;\n"
"        int cnt = min(u.db_count, MAX_DB_STROKES);\n"
"        for (int i = 0; i < cnt; i++) {\n"
"            float dx = (nx - u.db_x[i]) * u.aspect;\n"
"            float dy = (ny - u.db_y[i]);\n"
"            float rad = max(0.002f, u.db_r[i]);\n"
"            float d2 = (dx * dx + dy * dy) / (rad * rad);\n"
"            if (d2 < 3.5f) ev += u.db_s[i] * exp(-d2 * 1.6f);\n"
"        }\n"
"        if (fabs(ev) > 1e-4f) {\n"
"            float gain = pow(2.0f, clamp(ev * u.db_amt * 1.35f, -2.5f, 2.5f));\n"
"            float lr = pc_srgb_to_lin(r) * gain, lg = pc_srgb_to_lin(g) * gain, lb = pc_srgb_to_lin(b) * gain;\n"
"            pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        }\n"
"    }\n"
"    if ((f & S2_GRAIN) != 0u) {\n"
"        float l = pc_luma(r, g, b);\n"
"        float mid_w = clamp(l * (1.0f - l) * 4.0f, 0.08f, 1.0f);\n"
"        float n_crisp = pc_hash_u32(x, y, 17u);\n"
"        float n_smooth = pc_value_noise_2d((float)x * u.grain_freq, (float)y * u.grain_freq, 97u);\n"
"        float nv = (n_smooth * (1.0f - u.grain_rough * 0.55f) + n_crisp * (u.grain_rough * 0.55f + 0.25f)) * u.grain_amt * mid_w;\n"
"        r = clamp(r + nv, 0.0f, 1.0f); g = clamp(g + nv, 0.0f, 1.0f); b = clamp(b + nv, 0.0f, 1.0f);\n"
"    }\n"
"    if ((f & S2_VIGNETTE) != 0u) {\n"
"        float dx = (nx - u.vig_cx) * 2.0f, dy = (ny - u.vig_cy) * 2.0f;\n"
"        float ax = dx * pc_lerpf(1.0f, u.aspect, clamp(u.vig_round, 0.0f, 1.0f));\n"
"        float ay = dy * pc_lerpf(1.0f, 1.0f / max(0.5f, u.aspect), clamp(-u.vig_round, 0.0f, 1.0f));\n"
"        float dist = sqrt(ax * ax + ay * ay) * 0.72f;\n"
"        float vig_mask = pc_smoothstep(u.vig_size - u.vig_feather * 0.5f, u.vig_size + u.vig_feather * 0.5f, dist);\n"
"        if (fabs(u.vig_amt) > 1e-4f || u.vig_inner > 1e-4f) {\n"
"            float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"            if (u.vig_amt < -1e-4f) { float mult = pow(2.0f, u.vig_amt * vig_mask * 2.4f); lr *= mult; lg *= mult; lb *= mult; }\n"
"            else if (u.vig_amt > 1e-4f) { float t = u.vig_amt * vig_mask * 0.75f; lr = pc_lerpf(lr, 1.0f, t); lg = pc_lerpf(lg, 1.0f, t); lb = pc_lerpf(lb, 1.0f, t); }\n"
"            if (u.vig_inner > 1e-4f) { float gain = pow(2.0f, (1.0f - vig_mask) * u.vig_inner * 0.72f); lr *= gain; lg *= gain; lb *= gain; }\n"
"            pc_filmic_shoulder(lr, lg, lb, lr, lg, lb);\n"
"            r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"        }\n"
"    }\n"
"    pixels[pi] = float4(clamp(r, 0.0f, 1.0f), clamp(g, 0.0f, 1.0f), clamp(b, 0.0f, 1.0f), a);\n"
"}\n"
"\n"
"struct To8Uniforms { int width; int height; int is_linear; int highlight_clip; int focus_mask; float focus_thresh; int pad0; int pad1; };\n"
"static inline float pc_to8_luma(float4 s, int is_lin) {\n"
"    float r = s.x, g = s.y, b = s.z;\n"
"    if (is_lin != 0) { pc_filmic_shoulder(r, g, b, r, g, b); r = pc_lin_to_srgb(r); g = pc_lin_to_srgb(g); b = pc_lin_to_srgb(b); }\n"
"    else { r = clamp(r, 0.0f, 1.0f); g = clamp(g, 0.0f, 1.0f); b = clamp(b, 0.0f, 1.0f); }\n"
"    return pc_luma(r, g, b);\n"
"}\n"
"kernel void k_to_rgba8(\n"
"    device const float4 *src  [[buffer(0)]],\n"
"    device uchar4 *dst        [[buffer(1)]],\n"
"    constant To8Uniforms &u   [[buffer(2)]],\n"
"    uint2 gid                 [[thread_position_in_grid]]\n"
") {\n"
"    int x = (int)gid.x, y = (int)gid.y;\n"
"    if (x >= u.width || y >= u.height) return;\n"
"    uint idx = (uint)y * (uint)u.width + (uint)x;\n"
"    float4 s = src[idx];\n"
"    float r = s.x, g = s.y, b = s.z;\n"
"    if (u.is_linear != 0) { pc_filmic_shoulder(r, g, b, r, g, b); r = pc_lin_to_srgb(r); g = pc_lin_to_srgb(g); b = pc_lin_to_srgb(b); }\n"
"    else { r = clamp(r, 0.0f, 1.0f); g = clamp(g, 0.0f, 1.0f); b = clamp(b, 0.0f, 1.0f); }\n"
"    float a = clamp(s.w, 0.0f, 1.0f);\n"
"    if (u.highlight_clip != 0 && r >= 0.992f && g >= 0.992f && b >= 0.992f) { r = 1.0f; g = 42.0f / 255.0f; b = 42.0f / 255.0f; }\n"
"    else if (u.highlight_clip != 0 && r <= 0.008f && g <= 0.008f && b <= 0.008f) { r = 36.0f / 255.0f; g = 118.0f / 255.0f; b = 1.0f; }\n"
"    if (u.focus_mask != 0 && x > 0 && x < u.width - 1 && y > 0 && y < u.height - 1) {\n"
"        uint w = (uint)u.width;\n"
"        float tl = pc_to8_luma(src[idx - w - 1], u.is_linear);\n"
"        float tc = pc_to8_luma(src[idx - w],     u.is_linear);\n"
"        float tr = pc_to8_luma(src[idx - w + 1], u.is_linear);\n"
"        float ml = pc_to8_luma(src[idx - 1],     u.is_linear);\n"
"        float mr = pc_to8_luma(src[idx + 1],     u.is_linear);\n"
"        float bl = pc_to8_luma(src[idx + w - 1], u.is_linear);\n"
"        float bc = pc_to8_luma(src[idx + w],     u.is_linear);\n"
"        float br = pc_to8_luma(src[idx + w + 1], u.is_linear);\n"
"        float gx = -tl + tr - 2.0f * ml + 2.0f * mr - bl + br;\n"
"        float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;\n"
"        float mag = sqrt(gx * gx + gy * gy) * 0.25f;\n"
"        if (mag > u.focus_thresh) {\n"
"            float fa = clamp((mag - u.focus_thresh) / 0.22f, 0.0f, 0.82f);\n"
"            r = r * (1.0f - fa) + 0.10f * fa; g = g * (1.0f - fa) + 0.94f * fa; b = b * (1.0f - fa) + 0.46f * fa;\n"
"        }\n"
"    }\n"
"    dst[idx] = uchar4((uchar)(clamp(r, 0.0f, 1.0f) * 255.0f + 0.5f),\n"
"                      (uchar)(clamp(g, 0.0f, 1.0f) * 255.0f + 0.5f),\n"
"                      (uchar)(clamp(b, 0.0f, 1.0f) * 255.0f + 0.5f),\n"
"                      (uchar)(a * 255.0f + 0.5f));\n"
"}\n"
"\n"
"struct ResizeUniforms { int sw; int sh; int dw; int dh; float sx_scale; float sy_scale; int pad0; int pad1; };\n"
"kernel void k_resize_area(\n"
"    device const float4 *src  [[buffer(0)]],\n"
"    device float4 *dst        [[buffer(1)]],\n"
"    constant ResizeUniforms &u[[buffer(2)]],\n"
"    uint2 gid                 [[thread_position_in_grid]]\n"
") {\n"
"    int dx = (int)gid.x, dy = (int)gid.y;\n"
"    if (dx >= u.dw || dy >= u.dh) return;\n"
"    float fy0 = (float)dy * u.sy_scale, fy1 = (float)(dy + 1) * u.sy_scale;\n"
"    float fx0 = (float)dx * u.sx_scale, fx1 = (float)(dx + 1) * u.sx_scale;\n"
"    int iy0 = clamp((int)floor(fy0), 0, u.sh - 1), iy1 = clamp((int)ceil(fy1), iy0 + 1, u.sh);\n"
"    int ix0 = clamp((int)floor(fx0), 0, u.sw - 1), ix1 = clamp((int)ceil(fx1), ix0 + 1, u.sw);\n"
"    float4 acc = float4(0.0f); float wsum = 0.0f;\n"
"    for (int sy = iy0; sy < iy1; sy++) {\n"
"        float wy = min((float)(sy + 1), fy1) - max((float)sy, fy0);\n"
"        if (wy <= 0.0f) continue;\n"
"        uint row = (uint)sy * (uint)u.sw;\n"
"        for (int sx = ix0; sx < ix1; sx++) {\n"
"            float wx = min((float)(sx + 1), fx1) - max((float)sx, fx0);\n"
"            if (wx <= 0.0f) continue;\n"
"            float wt = wx * wy;\n"
"            acc += src[row + (uint)sx] * wt; wsum += wt;\n"
"        }\n"
"    }\n"
"    dst[(uint)dy * (uint)u.dw + (uint)dx] = (wsum > 1e-6f) ? (acc / wsum) : float4(0.0f);\n"
"}\n"
"kernel void k_resize_bilinear(\n"
"    device const float4 *src  [[buffer(0)]],\n"
"    device float4 *dst        [[buffer(1)]],\n"
"    constant ResizeUniforms &u[[buffer(2)]],\n"
"    uint2 gid                 [[thread_position_in_grid]]\n"
") {\n"
"    int dx = (int)gid.x, dy = (int)gid.y;\n"
"    if (dx >= u.dw || dy >= u.dh) return;\n"
"    float fy = ((float)dy + 0.5f) * u.sy_scale - 0.5f;\n"
"    float fx = ((float)dx + 0.5f) * u.sx_scale - 0.5f;\n"
"    int iy0 = clamp((int)floor(fy), 0, u.sh - 1), iy1 = min(iy0 + 1, u.sh - 1);\n"
"    int ix0 = clamp((int)floor(fx), 0, u.sw - 1), ix1 = min(ix0 + 1, u.sw - 1);\n"
"    float tx = clamp(fx - (float)ix0, 0.0f, 1.0f), ty = clamp(fy - (float)iy0, 0.0f, 1.0f);\n"
"    float4 p00 = src[(uint)iy0 * (uint)u.sw + (uint)ix0];\n"
"    float4 p10 = src[(uint)iy0 * (uint)u.sw + (uint)ix1];\n"
"    float4 p01 = src[(uint)iy1 * (uint)u.sw + (uint)ix0];\n"
"    float4 p11 = src[(uint)iy1 * (uint)u.sw + (uint)ix1];\n"
"    dst[(uint)dy * (uint)u.dw + (uint)dx] = mix(mix(p00, p10, tx), mix(p01, p11, tx), ty);\n"
"}\n"
"\n"
"struct BlurUniforms { int width; int height; int radius; int count; float inv; float eps; int self_guided; int pad0; };\n"
"kernel void k_box_blur_h_f1(\n"
"    device const float *src [[buffer(0)]], device float *dst [[buffer(1)]],\n"
"    constant BlurUniforms &u[[buffer(2)]], uint y [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)y >= u.height) return;\n"
"    int w = u.width, r = u.radius;\n"
"    device const float *srow = src + y * (uint)w;\n"
"    device float *drow = dst + y * (uint)w;\n"
"    float sum = srow[0] * (float)(r + 1);\n"
"    for (int i = 1; i <= r; i++) sum += srow[min(i, w - 1)];\n"
"    for (int x = 0; x < w; x++) {\n"
"        drow[x] = sum * u.inv;\n"
"        sum += srow[min(x + r + 1, w - 1)] - srow[max(x - r, 0)];\n"
"    }\n"
"}\n"
"kernel void k_box_blur_v_f1(\n"
"    device const float *src [[buffer(0)]], device float *dst [[buffer(1)]],\n"
"    constant BlurUniforms &u[[buffer(2)]], uint x [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)x >= u.width) return;\n"
"    int w = u.width, h = u.height, r = u.radius;\n"
"    float sum = src[x] * (float)(r + 1);\n"
"    for (int i = 1; i <= r; i++) sum += src[(uint)min(i, h - 1) * (uint)w + x];\n"
"    for (int y = 0; y < h; y++) {\n"
"        dst[(uint)y * (uint)w + x] = sum * u.inv;\n"
"        sum += src[(uint)min(y + r + 1, h - 1) * (uint)w + x] - src[(uint)max(y - r, 0) * (uint)w + x];\n"
"    }\n"
"}\n"
"kernel void k_mul_f1(\n"
"    device const float *a [[buffer(0)]], device const float *b [[buffer(1)]],\n"
"    device float *out [[buffer(2)]], constant BlurUniforms &u [[buffer(3)]], uint gid [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)gid >= u.count) return;\n"
"    out[gid] = a[gid] * b[gid];\n"
"}\n"
"kernel void k_guided_ab(\n"
"    device const float *mean_I [[buffer(0)]], device const float *mean_p [[buffer(1)]],\n"
"    device const float *corr_I [[buffer(2)]], device const float *corr_Ip [[buffer(3)]],\n"
"    device float *a_buf [[buffer(4)]], device float *b_buf [[buffer(5)]],\n"
"    constant BlurUniforms &u [[buffer(6)]], uint gid [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)gid >= u.count) return;\n"
"    float mi = mean_I[gid], mp = mean_p[gid];\n"
"    float var_I = max(0.0f, corr_I[gid] - mi * mi);\n"
"    float cov_Ip = (u.self_guided != 0) ? var_I : (corr_Ip[gid] - mi * mp);\n"
"    float av = cov_Ip / (var_I + u.eps);\n"
"    a_buf[gid] = av;\n"
"    b_buf[gid] = mp - av * mi;\n"
"}\n"
"kernel void k_guided_apply(\n"
"    device const float *guide [[buffer(0)]], device const float *mean_a [[buffer(1)]],\n"
"    device const float *mean_b [[buffer(2)]], device float *dst [[buffer(3)]],\n"
"    constant BlurUniforms &u [[buffer(4)]], uint gid [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)gid >= u.count) return;\n"
"    dst[gid] = mean_a[gid] * guide[gid] + mean_b[gid];\n"
"}\n"
"kernel void k_blur_rgb_from_rgba_h(\n"
"    device const float4 *src [[buffer(0)]], device float *dst [[buffer(1)]],\n"
"    constant BlurUniforms &u [[buffer(2)]], uint y [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)y >= u.height) return;\n"
"    int w = u.width, r = u.radius;\n"
"    device const float4 *srow = src + y * (uint)w;\n"
"    device float *drow = dst + y * (uint)w * 3u;\n"
"    float3 sum = srow[0].xyz * (float)(r + 1);\n"
"    for (int i = 1; i <= r; i++) sum += srow[min(i, w - 1)].xyz;\n"
"    for (int x = 0; x < w; x++) {\n"
"        float3 v = sum * u.inv;\n"
"        drow[x * 3 + 0] = v.x; drow[x * 3 + 1] = v.y; drow[x * 3 + 2] = v.z;\n"
"        sum += srow[min(x + r + 1, w - 1)].xyz - srow[max(x - r, 0)].xyz;\n"
"    }\n"
"}\n"
"kernel void k_blur_rgb_h(\n"
"    device const float *src [[buffer(0)]], device float *dst [[buffer(1)]],\n"
"    constant BlurUniforms &u [[buffer(2)]], uint y [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)y >= u.height) return;\n"
"    int w = u.width, r = u.radius;\n"
"    device const float *srow = src + y * (uint)w * 3u;\n"
"    device float *drow = dst + y * (uint)w * 3u;\n"
"    float sr = srow[0] * (float)(r + 1), sg = srow[1] * (float)(r + 1), sb = srow[2] * (float)(r + 1);\n"
"    for (int i = 1; i <= r; i++) { int ix = min(i, w - 1) * 3; sr += srow[ix]; sg += srow[ix + 1]; sb += srow[ix + 2]; }\n"
"    for (int x = 0; x < w; x++) {\n"
"        drow[x * 3 + 0] = sr * u.inv; drow[x * 3 + 1] = sg * u.inv; drow[x * 3 + 2] = sb * u.inv;\n"
"        int xa = min(x + r + 1, w - 1) * 3, xs = max(x - r, 0) * 3;\n"
"        sr += srow[xa] - srow[xs]; sg += srow[xa + 1] - srow[xs + 1]; sb += srow[xa + 2] - srow[xs + 2];\n"
"    }\n"
"}\n"
"kernel void k_blur_rgb_v(\n"
"    device const float *src [[buffer(0)]], device float *dst [[buffer(1)]],\n"
"    constant BlurUniforms &u [[buffer(2)]], uint x [[thread_position_in_grid]]\n"
") {\n"
"    if ((int)x >= u.width) return;\n"
"    int w = u.width, h = u.height, r = u.radius;\n"
"    uint st = (uint)w * 3u, xo = x * 3u;\n"
"    float sr = src[xo] * (float)(r + 1), sg = src[xo + 1] * (float)(r + 1), sb = src[xo + 2] * (float)(r + 1);\n"
"    for (int i = 1; i <= r; i++) { uint ii = (uint)min(i, h - 1) * st + xo; sr += src[ii]; sg += src[ii + 1]; sb += src[ii + 2]; }\n"
"    for (int y = 0; y < h; y++) {\n"
"        uint di = (uint)y * st + xo;\n"
"        dst[di] = sr * u.inv; dst[di + 1] = sg * u.inv; dst[di + 2] = sb * u.inv;\n"
"        uint ya = (uint)min(y + r + 1, h - 1) * st + xo;\n"
"        uint ys = (uint)max(y - r, 0) * st + xo;\n"
"        sr += src[ya] - src[ys]; sg += src[ya + 1] - src[ys + 1]; sb += src[ya + 2] - src[ys + 2];\n"
"    }\n"
"}\n"
"\n"
"struct RsfnetUniforms {\n"
"    int width; int height; int k_ch; int hm; int wm;\n"
"    float sx; float sy; float ox; float oy;\n"
"    float s0; float s1; float s2; float mean_val; float amount; int pad0; int pad1;\n"
"};\n"
"static inline float pc_leaky_relu(float x, float neg_slope) { return x >= 0.0f ? x : x * neg_slope; }\n"
"static inline float pc_rsfnet_lab_l01(float r, float g, float b) {\n"
"    float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"    float Y = 0.2126729f * lr + 0.7151522f * lg + 0.0721750f * lb;\n"
"    float fy = (Y > 0.008856f) ? pc_cbrtf(Y) : (7.787f * Y + 16.0f / 116.0f);\n"
"    return (116.0f * fy - 16.0f) * 0.01f;\n"
"}\n"
"kernel void k_rsfnet_apply(\n"
"    device const float4 *src    [[buffer(0)]],\n"
"    device float4 *dst          [[buffer(1)]],\n"
"    device const float *masks   [[buffer(2)]],\n"
"    constant RsfnetUniforms &u  [[buffer(3)]],\n"
"    uint2 gid                   [[thread_position_in_grid]]\n"
") {\n"
"    int x = (int)gid.x, y = (int)gid.y;\n"
"    if (x >= u.width || y >= u.height) return;\n"
"    uint idx = (uint)y * (uint)u.width + (uint)x;\n"
"    float4 s = src[idx];\n"
"    float r = s.x, g = s.y, b = s.z;\n"
"    float fx = ((float)x + 0.5f) * u.sx + u.ox;\n"
"    float fy = ((float)y + 0.5f) * u.sy + u.oy;\n"
"    uint plane_sz = (uint)u.wm * (uint)u.hm;\n"
"    float kp[13];\n"
"    for (int k = 0; k < u.k_ch; k++) kp[k] = pc_sample_scalar_bilinear(masks + (uint)k * plane_sz, u.wm, u.hm, fx, fy);\n"
"    float contrast = kp[0];\n"
"    float saturation = (kp[1] + 1.0f) * 0.5f;\n"
"    float hue = (kp[2] + 1.0f) * 0.5f;\n"
"    float temp = (kp[3] + 1.0f) * 0.5f;\n"
"    float L01 = pc_rsfnet_lab_l01(r, g, b);\n"
"    float dr = contrast * (r - u.mean_val) + (2.0f * saturation - 1.0f) * (r - L01);\n"
"    float dg = contrast * (g - u.mean_val) + (2.0f * saturation - 1.0f) * (g - L01);\n"
"    float db = contrast * (b - u.mean_val) + (2.0f * saturation - 1.0f) * (b - L01);\n"
"    float h_d = (hue - 0.5f) * 2.0f;\n"
"    dr += r * h_d * 0.10f; db += b * h_d * 0.10f; dg += g * (-h_d) * 0.05f;\n"
"    float t_d = (temp - 0.5f) * 2.0f;\n"
"    const float krp = (253.0f - 128.0f) / 128.0f, krn = (128.0f - 104.0f) / (253.0f - 128.0f);\n"
"    const float kgp = (99.0f - 128.0f) / 128.0f, kbp = (16.0f - 128.0f) / 128.0f, kbn = (128.0f - 180.0f) / (16.0f - 128.0f);\n"
"    dr += r * pc_leaky_relu(t_d * krp, krn);\n"
"    dg += g * pc_leaky_relu(t_d * kgp, 0.0f);\n"
"    db += b * pc_leaky_relu(t_d * kbp, kbn);\n"
"    float mr = 0.25f - (r - 0.5f) * (r - 0.5f), mg = 0.25f - (g - 0.5f) * (g - 0.5f), mb = 0.25f - (b - 0.5f) * (b - 0.5f);\n"
"    if (u.k_ch == 13) {\n"
"        dr += 2.0f * kp[4] * (1.0f - r) + kp[7]  * 7.2f * mr + 2.0f * kp[10] * r;\n"
"        dg += 2.0f * kp[5] * (1.0f - g) + kp[8]  * 7.2f * mg + 2.0f * kp[11] * g;\n"
"        db += 2.0f * kp[6] * (1.0f - b) + kp[9]  * 7.2f * mb + 2.0f * kp[12] * b;\n"
"    } else {\n"
"        dr += 2.0f * kp[4] * (1.0f - r) + kp[5] * 7.2f * mr + 2.0f * kp[6] * r;\n"
"        dg += 2.0f * kp[4] * (1.0f - g) + kp[5] * 7.2f * mg + 2.0f * kp[6] * g;\n"
"        db += 2.0f * kp[4] * (1.0f - b) + kp[5] * 7.2f * mb + 2.0f * kp[6] * b;\n"
"    }\n"
"    dr += u.s0; dg += u.s1; db += u.s2;\n"
"    dst[idx] = float4(clamp(r + u.amount * dr, 0.0f, 1.0f), clamp(g + u.amount * dg, 0.0f, 1.0f), clamp(b + u.amount * db, 0.0f, 1.0f), s.w);\n"
"}\n"
"\n"
"struct LutRetouchUniforms { int width; int height; int is_adaint; int d1; int d3; float amount; int pad0; int pad1; };\n"
"static inline float pc_ai_soft_clip(float v) { return (v <= 0.0f) ? 0.0f : ((v <= 0.86f) ? v : (0.86f + 0.14f * tanh((v - 0.86f) / 0.14f))); }\n"
"static inline float pc_sample_1d_lut(device const float *lut, int d, float v) {\n"
"    float x = clamp(v, 0.0f, 1.0f) * (float)(d - 1);\n"
"    int i0 = clamp((int)floor(x), 0, d - 1), i1 = min(i0 + 1, d - 1);\n"
"    float t = x - (float)i0;\n"
"    return lut[i0] + (lut[i1] - lut[i0]) * t;\n"
"}\n"
"static inline float pc_remap_adaint(device const float *verts, int n, float v) {\n"
"    float cv = clamp(v, 0.0f, 1.0f);\n"
"    if (cv <= verts[0]) return 0.0f;\n"
"    if (cv >= verts[n - 1]) return 1.0f;\n"
"    int lo = 0, hi = n - 1;\n"
"    while (hi - lo > 1) { int mid = (lo + hi) >> 1; if (verts[mid] <= cv) lo = mid; else hi = mid; }\n"
"    float span = verts[hi] - verts[lo];\n"
"    float t = (span > 1e-6f) ? ((cv - verts[lo]) / span) : 0.0f;\n"
"    return ((float)lo + t) / (float)(n - 1);\n"
"}\n"
"kernel void k_lut_retouch_apply(\n"
"    device const float4 *src       [[buffer(0)]],\n"
"    device float4 *dst             [[buffer(1)]],\n"
"    device const float *aux        [[buffer(2)]],\n"
"    device const float *lut3d      [[buffer(3)]],\n"
"    constant LutRetouchUniforms &u [[buffer(4)]],\n"
"    uint2 gid                      [[thread_position_in_grid]]\n"
") {\n"
"    int x = (int)gid.x, y = (int)gid.y;\n"
"    if (x >= u.width || y >= u.height) return;\n"
"    uint idx = (uint)y * (uint)u.width + (uint)x;\n"
"    float4 s = src[idx];\n"
"    float r = s.x, g = s.y, b = s.z;\n"
"    device const float *a0 = aux, *a1 = aux + (uint)u.d1, *a2 = aux + (uint)u.d1 * 2u;\n"
"    float mr = u.is_adaint ? pc_remap_adaint(a0, u.d1, r) : pc_sample_1d_lut(a0, u.d1, r);\n"
"    float mg = u.is_adaint ? pc_remap_adaint(a1, u.d1, g) : pc_sample_1d_lut(a1, u.d1, g);\n"
"    float mb = u.is_adaint ? pc_remap_adaint(a2, u.d1, b) : pc_sample_1d_lut(a2, u.d1, b);\n"
"    int d = u.d3; uint d2 = (uint)d * (uint)d; uint plane = d2 * (uint)d;\n"
"    float rx = clamp(mr, 0.0f, 1.0f) * (float)(d - 1);\n"
"    float gx = clamp(mg, 0.0f, 1.0f) * (float)(d - 1);\n"
"    float bx = clamp(mb, 0.0f, 1.0f) * (float)(d - 1);\n"
"    int r0 = clamp((int)floor(rx), 0, d - 1), r1 = min(r0 + 1, d - 1);\n"
"    int g0 = clamp((int)floor(gx), 0, d - 1), g1 = min(g0 + 1, d - 1);\n"
"    int b0 = clamp((int)floor(bx), 0, d - 1), b1 = min(b0 + 1, d - 1);\n"
"    float dr = rx - (float)r0, dg = gx - (float)g0, db = bx - (float)b0;\n"
"    float out_c[3];\n"
"    for (int c = 0; c < 3; c++) {\n"
"        device const float *L = lut3d + (uint)c * plane;\n"
"        float c000 = L[(uint)b0 * d2 + (uint)g0 * (uint)d + (uint)r0], c001 = L[(uint)b0 * d2 + (uint)g0 * (uint)d + (uint)r1];\n"
"        float c010 = L[(uint)b0 * d2 + (uint)g1 * (uint)d + (uint)r0], c011 = L[(uint)b0 * d2 + (uint)g1 * (uint)d + (uint)r1];\n"
"        float c100 = L[(uint)b1 * d2 + (uint)g0 * (uint)d + (uint)r0], c101 = L[(uint)b1 * d2 + (uint)g0 * (uint)d + (uint)r1];\n"
"        float c110 = L[(uint)b1 * d2 + (uint)g1 * (uint)d + (uint)r0], c111 = L[(uint)b1 * d2 + (uint)g1 * (uint)d + (uint)r1];\n"
"        float c0 = mix(mix(c000, c001, dr), mix(c010, c011, dr), dg);\n"
"        float c1 = mix(mix(c100, c101, dr), mix(c110, c111, dr), dg);\n"
"        out_c[c] = pc_ai_soft_clip(mix(c0, c1, db));\n"
"    }\n"
"    dst[idx] = float4(clamp(r + u.amount * (out_c[0] - r), 0.0f, 1.0f),\n"
"                      clamp(g + u.amount * (out_c[1] - g), 0.0f, 1.0f),\n"
"                      clamp(b + u.amount * (out_c[2] - b), 0.0f, 1.0f), s.w);\n"
"}\n"
"\n"
"struct MaskDisplayUniforms {\n"
"    int width; int height; int has_blur_luma; int apply_linear_fallback;\n"
"    int use_wb; float opac; float con; float wh;\n"
"    float bl; float dh; float sat; float vib;\n"
"    float struc; float den; float hi; float sh;\n"
"    float exp_mult; float pad0;\n"
"    float wb_m[9]; float pad1;\n"
"};\n"
"kernel void k_mask_display_apply(\n"
"    device float4 *img                [[buffer(0)]],\n"
"    device const float *alpha         [[buffer(1)]],\n"
"    device const float *blur_luma     [[buffer(2)]],\n"
"    constant MaskDisplayUniforms &u   [[buffer(3)]],\n"
"    uint2 gid                         [[thread_position_in_grid]]\n"
") {\n"
"    int x = (int)gid.x, y = (int)gid.y;\n"
"    if (x >= u.width || y >= u.height) return;\n"
"    uint idx = (uint)y * (uint)u.width + (uint)x;\n"
"    float wt = alpha[idx] * u.opac;\n"
"    if (wt <= 1e-4f) return;\n"
"    float4 px = img[idx];\n"
"    float r0 = clamp(px.x, 0.0f, 1.0f);\n"
"    float g0 = clamp(px.y, 0.0f, 1.0f);\n"
"    float b0 = clamp(px.z, 0.0f, 1.0f);\n"
"    float r = r0, g = g0, b = b0;\n"
"    if (u.apply_linear_fallback != 0 && (u.exp_mult != 1.0f || u.use_wb != 0)) {\n"
"        float lr = pc_srgb_to_lin(r0), lg = pc_srgb_to_lin(g0), lb = pc_srgb_to_lin(b0);\n"
"        if (u.exp_mult != 1.0f) { lr *= u.exp_mult; lg *= u.exp_mult; lb *= u.exp_mult; }\n"
"        if (u.use_wb != 0) {\n"
"            float tr = u.wb_m[0] * lr + u.wb_m[1] * lg + u.wb_m[2] * lb;\n"
"            float tg = u.wb_m[3] * lr + u.wb_m[4] * lg + u.wb_m[5] * lb;\n"
"            float tb = u.wb_m[6] * lr + u.wb_m[7] * lg + u.wb_m[8] * lb;\n"
"            lr = max(0.0f, tr); lg = max(0.0f, tg); lb = max(0.0f, tb);\n"
"        }\n"
"        r = pc_lin_to_srgb(clamp(lr, 0.0f, 1.0f));\n"
"        g = pc_lin_to_srgb(clamp(lg, 0.0f, 1.0f));\n"
"        b = pc_lin_to_srgb(clamp(lb, 0.0f, 1.0f));\n"
"    }\n"
"    float lv = pc_luma(r, g, b);\n"
"    if (fabs(u.con) > 1e-4f) {\n"
"        float cg = 1.0f + u.con * 0.55f;\n"
"        r = clamp((r - 0.5f) * cg + 0.5f, 0.0f, 1.0f);\n"
"        g = clamp((g - 0.5f) * cg + 0.5f, 0.0f, 1.0f);\n"
"        b = clamp((b - 0.5f) * cg + 0.5f, 0.0f, 1.0f);\n"
"    }\n"
"    if (u.apply_linear_fallback != 0) {\n"
"        if (fabs(u.hi) > 1e-4f) {\n"
"            float d = u.hi * 0.28f * pc_smoothstep(0.45f, 1.0f, lv);\n"
"            r = clamp(r + d, 0.0f, 1.0f); g = clamp(g + d, 0.0f, 1.0f); b = clamp(b + d, 0.0f, 1.0f);\n"
"        }\n"
"        if (fabs(u.sh) > 1e-4f) {\n"
"            float d = u.sh * 0.30f * (1.0f - pc_smoothstep(0.0f, 0.55f, lv));\n"
"            r = clamp(r + d, 0.0f, 1.0f); g = clamp(g + d, 0.0f, 1.0f); b = clamp(b + d, 0.0f, 1.0f);\n"
"        }\n"
"    }\n"
"    if (fabs(u.bl) > 1e-4f || fabs(u.wh) > 1e-4f) {\n"
"        r = pc_remap_bw(r, u.bl, u.wh);\n"
"        g = pc_remap_bw(g, u.bl, u.wh);\n"
"        b = pc_remap_bw(b, u.bl, u.wh);\n"
"    }\n"
"    if (u.dh > 1e-4f) {\n"
"        float air = 0.90f;\n"
"        float k = u.dh * 0.42f;\n"
"        float minc = min(r, min(g, b));\n"
"        float t = clamp(1.0f - k * (minc / air), 0.35f, 1.0f);\n"
"        r = clamp((r - air) / t + air, 0.0f, 1.0f);\n"
"        g = clamp((g - air) / t + air, 0.0f, 1.0f);\n"
"        b = clamp((b - air) / t + air, 0.0f, 1.0f);\n"
"        float yl = pc_luma(r, g, b);\n"
"        if (u.has_blur_luma != 0) {\n"
"            float ld = (yl - blur_luma[idx]) * u.dh * 0.45f;\n"
"            r = clamp(r + ld, 0.0f, 1.0f); g = clamp(g + ld, 0.0f, 1.0f); b = clamp(b + ld, 0.0f, 1.0f);\n"
"        }\n"
"        float sm = 1.0f + u.dh * 0.25f;\n"
"        r = clamp(yl + (r - yl) * sm, 0.0f, 1.0f);\n"
"        g = clamp(yl + (g - yl) * sm, 0.0f, 1.0f);\n"
"        b = clamp(yl + (b - yl) * sm, 0.0f, 1.0f);\n"
"    }\n"
"    if (u.has_blur_luma != 0 && (fabs(u.struc) > 1e-4f || u.den > 1e-4f)) {\n"
"        float detail = lv - blur_luma[idx];\n"
"        float delta = detail * (u.struc * 0.75f - u.den * 0.65f);\n"
"        r = clamp(r + delta, 0.0f, 1.0f); g = clamp(g + delta, 0.0f, 1.0f); b = clamp(b + delta, 0.0f, 1.0f);\n"
"    }\n"
"    if (fabs(u.sat) > 1e-4f || fabs(u.vib) > 1e-4f) {\n"
"        float lr = pc_srgb_to_lin(r), lg = pc_srgb_to_lin(g), lb = pc_srgb_to_lin(b);\n"
"        float L, oa, ob; pc_lin_to_oklab(lr, lg, lb, L, oa, ob);\n"
"        float C, hdeg; pc_oklab_to_lch(oa, ob, C, hdeg);\n"
"        float cn = C;\n"
"        if (fabs(u.vib) > 1e-4f) {\n"
"            float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));\n"
"            float low_c = 1.0f - clamp(C / 0.28f, 0.0f, 1.0f);\n"
"            cn *= max(0.0f, 1.0f + u.vib * low_c * skin_p * 0.90f);\n"
"        }\n"
"        if (fabs(u.sat) > 1e-4f) cn *= max(0.0f, 1.0f + u.sat);\n"
"        if (C > 1e-6f) { float s = cn / C; oa *= s; ob *= s; }\n"
"        pc_oklab_gamut_clip(L, oa, ob, lr, lg, lb);\n"
"        r = pc_lin_to_srgb(lr); g = pc_lin_to_srgb(lg); b = pc_lin_to_srgb(lb);\n"
"    }\n"
"    img[idx] = float4(pc_lerpf(r0, r, wt), pc_lerpf(g0, g, wt), pc_lerpf(b0, b, wt), px.w);\n"
"}\n";

/* ============================================================================
 * Singleton Metal Context
 * ============================================================================ */

typedef struct {
    int ready;
    char device_name[128];
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLBuffer> dummy;
    id<MTLComputePipelineState> p_stage1;
    id<MTLComputePipelineState> p_stage2;
    id<MTLComputePipelineState> p_to8;
    id<MTLComputePipelineState> p_resize_area;
    id<MTLComputePipelineState> p_resize_bilinear;
    id<MTLComputePipelineState> p_blur_h_f1;
    id<MTLComputePipelineState> p_blur_v_f1;
    id<MTLComputePipelineState> p_mul_f1;
    id<MTLComputePipelineState> p_guided_ab;
    id<MTLComputePipelineState> p_guided_apply;
    id<MTLComputePipelineState> p_blur_rgb_from_rgba_h;
    id<MTLComputePipelineState> p_blur_rgb_h;
    id<MTLComputePipelineState> p_blur_rgb_v;
    id<MTLComputePipelineState> p_rsfnet;
    id<MTLComputePipelineState> p_lut_retouch;
    id<MTLComputePipelineState> p_mask_display;
} PCMetalCtx;

static PCMetalCtx g_metal;
static dispatch_once_t g_metal_once;
static _Atomic int g_gpu_enabled = 1;

static id<MTLComputePipelineState> pc_make_pso(id<MTLDevice> dev, id<MTLLibrary> lib, NSString *name) {
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    if (!fn) {
        fprintf(stderr, "PhotoCat Metal: missing kernel %s\n", [name UTF8String]);
        return nil;
    }
    NSError *err = nil;
    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&err];
    if (!pso) {
        fprintf(stderr, "PhotoCat Metal: PSO failed for %s: %s\n",
                [name UTF8String], err ? [[err localizedDescription] UTF8String] : "unknown");
    }
    return pso;
}

static PCMetalCtx *pc_metal_ctx(void) {
    dispatch_once(&g_metal_once, ^{
        @autoreleasepool {
            id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
            if (!dev) return;
            id<MTLCommandQueue> q = [dev newCommandQueue];
            if (!q) return;

            MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
            NSError *err = nil;
            id<MTLLibrary> lib = [dev newLibraryWithSource:kPhotoCatMSLSource options:opts error:&err];
            if (!lib) {
                fprintf(stderr, "PhotoCat Metal: library compile failed: %s\n",
                        err ? [[err localizedDescription] UTF8String] : "unknown");
                return;
            }

            g_metal.device = dev;
            g_metal.queue = q;
            g_metal.dummy = [dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
            if (g_metal.dummy) memset(g_metal.dummy.contents, 0, 16);

            g_metal.p_stage1 = pc_make_pso(dev, lib, @"k_stage1_develop");
            g_metal.p_stage2 = pc_make_pso(dev, lib, @"k_stage2_filters");
            g_metal.p_to8 = pc_make_pso(dev, lib, @"k_to_rgba8");
            g_metal.p_resize_area = pc_make_pso(dev, lib, @"k_resize_area");
            g_metal.p_resize_bilinear = pc_make_pso(dev, lib, @"k_resize_bilinear");
            g_metal.p_blur_h_f1 = pc_make_pso(dev, lib, @"k_box_blur_h_f1");
            g_metal.p_blur_v_f1 = pc_make_pso(dev, lib, @"k_box_blur_v_f1");
            g_metal.p_mul_f1 = pc_make_pso(dev, lib, @"k_mul_f1");
            g_metal.p_guided_ab = pc_make_pso(dev, lib, @"k_guided_ab");
            g_metal.p_guided_apply = pc_make_pso(dev, lib, @"k_guided_apply");
            g_metal.p_blur_rgb_from_rgba_h = pc_make_pso(dev, lib, @"k_blur_rgb_from_rgba_h");
            g_metal.p_blur_rgb_h = pc_make_pso(dev, lib, @"k_blur_rgb_h");
            g_metal.p_blur_rgb_v = pc_make_pso(dev, lib, @"k_blur_rgb_v");
            g_metal.p_rsfnet = pc_make_pso(dev, lib, @"k_rsfnet_apply");
            g_metal.p_lut_retouch = pc_make_pso(dev, lib, @"k_lut_retouch_apply");
            g_metal.p_mask_display = pc_make_pso(dev, lib, @"k_mask_display_apply");

            const char *name = [[dev name] UTF8String];
            pc_copy_str(g_metal.device_name, sizeof(g_metal.device_name), name ? name : "Metal GPU");

            g_metal.ready = (g_metal.dummy && g_metal.p_stage1 && g_metal.p_stage2 && g_metal.p_to8 &&
                             g_metal.p_resize_area && g_metal.p_resize_bilinear &&
                             g_metal.p_blur_h_f1 && g_metal.p_blur_v_f1 &&
                             g_metal.p_mul_f1 && g_metal.p_guided_ab && g_metal.p_guided_apply &&
                             g_metal.p_blur_rgb_from_rgba_h && g_metal.p_blur_rgb_h && g_metal.p_blur_rgb_v &&
                             g_metal.p_rsfnet && g_metal.p_lut_retouch && g_metal.p_mask_display) ? 1 : 0;
        }
    });
    return g_metal.ready ? &g_metal : NULL;
}

static inline int pc_gpu_active(PCMetalCtx **out_ctx) {
    if (!atomic_load_explicit(&g_gpu_enabled, memory_order_relaxed)) return 0;
    PCMetalCtx *c = pc_metal_ctx();
    if (!c) return 0;
    *out_ctx = c;
    return 1;
}

static inline void pc_dispatch_1d(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> pso, NSUInteger count) {
    NSUInteger tg = MIN((NSUInteger)256, pso.maxTotalThreadsPerThreadgroup);
    if (tg == 0) tg = 64;
    [enc setComputePipelineState:pso];
    [enc dispatchThreads:MTLSizeMake(count, 1, 1) threadsPerThreadgroup:MTLSizeMake(tg, 1, 1)];
}

static inline void pc_dispatch_2d(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> pso, NSUInteger w, NSUInteger h) {
    NSUInteger tw = MIN((NSUInteger)16, pso.threadExecutionWidth ? pso.threadExecutionWidth : 16);
    NSUInteger th = MIN((NSUInteger)16, pso.maxTotalThreadsPerThreadgroup / tw);
    if (tw == 0) tw = 8;
    if (th == 0) th = 8;
    [enc setComputePipelineState:pso];
    [enc dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(tw, th, 1)];
}

static id<MTLBuffer> pc_buf_copy(PCMetalCtx *ctx, const void *data, size_t bytes) {
    if (!data || bytes == 0 || bytes > ctx->device.maxBufferLength) return nil;
    return [ctx->device newBufferWithBytes:data length:bytes options:MTLResourceStorageModeShared];
}

static id<MTLBuffer> pc_buf_alloc(PCMetalCtx *ctx, size_t bytes) {
    if (bytes == 0 || bytes > ctx->device.maxBufferLength) return nil;
    return [ctx->device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
}

/* ============================================================================
 * Public GPU Info / Control API
 * ============================================================================ */

int pc_gpu_is_available(void) {
    return pc_metal_ctx() != NULL ? 1 : 0;
}

const char *pc_gpu_device_name(void) {
    PCMetalCtx *c = pc_metal_ctx();
    return c ? c->device_name : "CPU";
}

void pc_gpu_set_enabled(int enabled) {
    atomic_store_explicit(&g_gpu_enabled, enabled ? 1 : 0, memory_order_release);
}

/* ============================================================================
 * GPU Kernels: Stage 1 Develop
 * ============================================================================ */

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
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !base || !dst || !base->pixels || !dst->pixels || !p) return 0;

    int w = base->width, h = base->height;
    size_t n = (size_t)w * (size_t)h;
    size_t rgba_bytes = n * 4 * sizeof(float);
    if (rgba_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_src = pc_buf_copy(ctx, base->pixels, rgba_bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, rgba_bytes);
        id<MTLBuffer> b_lin = lin_buf_opt ? pc_buf_copy(ctx, lin_buf_opt, n * 3 * sizeof(float)) : nil;
        id<MTLBuffer> b_tlog = tone_logY_opt ? pc_buf_copy(ctx, tone_logY_opt, n * sizeof(float)) : nil;
        id<MTLBuffer> b_tbas = tone_base_opt ? pc_buf_copy(ctx, tone_base_opt, n * sizeof(float)) : nil;
        id<MTLBuffer> b_crgb = (has_curve_rgb && lut_rgb) ? pc_buf_copy(ctx, lut_rgb, 1024 * sizeof(float)) : nil;
        id<MTLBuffer> b_cr = (has_curve_r && lut_r) ? pc_buf_copy(ctx, lut_r, 1024 * sizeof(float)) : nil;
        id<MTLBuffer> b_cg = (has_curve_g && lut_g) ? pc_buf_copy(ctx, lut_g, 1024 * sizeof(float)) : nil;
        id<MTLBuffer> b_cb = (has_curve_b && lut_b) ? pc_buf_copy(ctx, lut_b, 1024 * sizeof(float)) : nil;

        if (b_src && b_dst && (!lin_buf_opt || b_lin) && (!(tone_logY_opt && tone_base_opt) || (b_tlog && b_tbas))) {
            PCStage1Uniforms u;
            memset(&u, 0, sizeof(u));
            u.width = w; u.height = h; u.is_linear = base->is_linear;
            u.has_lin_buf = (b_lin != nil) ? 1 : 0;
            u.has_tone = (b_tlog && b_tbas) ? 1 : 0;
            u.use_develop = use_develop ? 1 : 0;
            u.has_curve_rgb = b_crgb ? 1 : 0;
            u.has_curve_r = b_cr ? 1 : 0;
            u.has_curve_g = b_cg ? 1 : 0;
            u.has_curve_b = b_cb ? 1 : 0;
            u.exp_mult = powf(2.0f, p->exposure);
            u.hi_n = p->highlights / 100.0f;
            u.sh_n = p->shadows / 100.0f;
            u.wh_n = p->whites / 100.0f;
            u.bl_n = p->blacks / 100.0f;
            u.contrast_n = p->contrast / 100.0f;
            u.log_pivot = log2f(pc_clampf(pivot_lin, 0.12f, 0.28f));
            u.has_wb = (fabsf(p->temperature) > 1e-4f || fabsf(p->tint) > 1e-4f) ? 1.0f : 0.0f;
            if (wb_m) memcpy(u.wb_m, wb_m, sizeof(u.wb_m));

            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setBuffer:b_src offset:0 atIndex:0];
            [enc setBuffer:b_dst offset:0 atIndex:1];
            [enc setBuffer:b_lin ? b_lin : ctx->dummy offset:0 atIndex:2];
            [enc setBuffer:b_tlog ? b_tlog : ctx->dummy offset:0 atIndex:3];
            [enc setBuffer:b_tbas ? b_tbas : ctx->dummy offset:0 atIndex:4];
            [enc setBuffer:b_crgb ? b_crgb : ctx->dummy offset:0 atIndex:5];
            [enc setBuffer:b_cr ? b_cr : ctx->dummy offset:0 atIndex:6];
            [enc setBuffer:b_cg ? b_cg : ctx->dummy offset:0 atIndex:7];
            [enc setBuffer:b_cb ? b_cb : ctx->dummy offset:0 atIndex:8];
            [enc setBytes:&u length:sizeof(u) atIndex:9];
            pc_dispatch_1d(enc, ctx->p_stage1, (NSUInteger)n);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst->pixels, b_dst.contents, rgba_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

/* ============================================================================
 * GPU Kernels: Stage 2 (All 21 Luminar Neo Tools)
 * ============================================================================ */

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
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !dev || !dst || !dev->pixels || !dst->pixels || !p) return 0;

    int w = dev->width, h = dev->height;
    size_t n = (size_t)w * (size_t)h;
    size_t rgba_bytes = n * 4 * sizeof(float);
    size_t f1_bytes = n * sizeof(float);
    if (rgba_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_px = pc_buf_copy(ctx, dev->pixels, rgba_bytes);
        id<MTLBuffer> b_gs = g_small ? pc_buf_copy(ctx, g_small, f1_bytes) : nil;
        id<MTLBuffer> b_gm = g_med ? pc_buf_copy(ctx, g_med, f1_bytes) : nil;
        id<MTLBuffer> b_gl = g_large ? pc_buf_copy(ctx, g_large, f1_bytes) : nil;
        id<MTLBuffer> b_bg = blur_glow_lin ? pc_buf_copy(ctx, blur_glow_lin, n * 3 * sizeof(float)) : nil;
        id<MTLBuffer> b_dh = dehaze_t ? pc_buf_copy(ctx, dehaze_t, f1_bytes) : nil;
        id<MTLBuffer> b_dp = depth_map ? pc_buf_copy(ctx, depth_map, f1_bytes) : nil;
        id<MTLBuffer> b_sb = (sun_buf && sun_w > 0 && sun_h > 0) ? pc_buf_copy(ctx, sun_buf, (size_t)sun_w * (size_t)sun_h * sizeof(float)) : nil;
        size_t lut_bytes = (lut && lut->data && lut->size > 1) ? ((size_t)lut->size * (size_t)lut->size * (size_t)lut->size * 3 * sizeof(float)) : 0;
        id<MTLBuffer> b_lut = lut_bytes > 0 ? pc_buf_copy(ctx, lut->data, lut_bytes) : nil;

        if (b_px) {
            PCStage2Uniforms u;
            memset(&u, 0, sizeof(u));
            u.width = w; u.height = h; u.flags = stage2_flags;
            u.has_g_small = b_gs ? 1 : 0;
            u.has_g_med = b_gm ? 1 : 0;
            u.has_g_large = b_gl ? 1 : 0;
            u.has_blur_glow = b_bg ? 1 : 0;
            u.has_dehaze = b_dh ? 1 : 0;
            u.has_depth = b_dp ? 1 : 0;
            u.has_sun_buf = b_sb ? 1 : 0;
            u.sun_w = sun_w; u.sun_h = sun_h;
            u.has_lut = b_lut ? 1 : 0;
            u.lut_size = b_lut ? lut->size : 0;
            u.glow_type = p->glow_type;
            u.atmosphere_mode = p->atmosphere_mode;
            u.db_count = pc_clampi(p->dodge_burn_count, 0, PC_MAX_DB_STROKES);

            if (stage2_flags & PC_GPU_S2_COLOR) {
                for (int i = 0; i < 8; i++) {
                    if (fabsf(p->hsl_hue[i]) > 0.01f || fabsf(p->hsl_sat[i]) > 0.01f || fabsf(p->hsl_lum[i]) > 0.01f) {
                        u.any_hsl = 1; break;
                    }
                }
            }
            if (stage2_flags & PC_GPU_S2_COLOR_HARMONY) {
                for (int i = 0; i < 3; i++) {
                    if (fabsf(p->ch_bal_sh[i]) > 0.01f || fabsf(p->ch_bal_mid[i]) > 0.01f || fabsf(p->ch_bal_hi[i]) > 0.01f) {
                        u.any_ch_bal = 1; break;
                    }
                }
            }

            u.aspect = (float)w / fmaxf(1.0f, (float)h);
            u.accent_n = p->accent / 100.0f;
            u.sky_n = p->sky_enhancer / 100.0f;
            u.accent_p02 = accent_p02; u.accent_p50 = accent_p50; u.accent_p98 = accent_p98;
            u.struct_n = p->structure_amount / 100.0f;
            u.struct_boost = 1.0f + (p->structure_boost / 100.0f) * 0.85f;
            u.det_s = p->details_small / 100.0f;
            u.det_m = p->details_medium / 100.0f;
            u.det_l = p->details_large / 100.0f;
            u.det_mask = p->details_masking / 100.0f;
            u.sharp_n = (p->sharpen_amount + p->dev_sharpen) / 100.0f;
            u.sharp_mask = fmaxf(p->sharpen_masking, p->dev_sharpen_masking) / 100.0f;
            u.sat_n = p->saturation / 100.0f;
            u.vib_n = p->vibrance / 100.0f;
            u.cast_n = p->remove_color_cast / 100.0f;
            if (cast_m) memcpy(u.cast_m, cast_m, sizeof(u.cast_m));
            u.dehaze_n = p->dehaze / 100.0f;
            u.air_r = air_r; u.air_g = air_g; u.air_b = air_b;
            u.gold_n = p->golden_hour / 100.0f;
            u.foliage_n = p->foliage_enhancer / 100.0f;
            u.foliage_hue = p->foliage_hue / 100.0f;
            u.vig_amt = p->vignette_amount / 100.0f;
            u.vig_size = 0.25f + (p->vignette_size / 100.0f) * 0.95f;
            u.vig_feather = fmaxf(0.10f, (p->vignette_feather / 100.0f) * 0.95f);
            u.vig_round = p->vignette_roundness / 100.0f;
            u.vig_inner = p->vignette_inner_light / 100.0f;
            u.vig_cx = pc_clampf(p->vignette_center_x, 0.0f, 1.0f);
            u.vig_cy = pc_clampf(p->vignette_center_y, 0.0f, 1.0f);
            u.rel_near = p->relight_near / 100.0f;
            u.rel_far = p->relight_far / 100.0f;
            u.rel_depth = pc_clampf(p->relight_depth / 100.0f, 0.1f, 0.95f);
            u.rel_wn = p->relight_warmth_near / 100.0f;
            u.rel_wf = p->relight_warmth_far / 100.0f;
            u.atmo_amt = p->atmosphere_amount / 100.0f;
            u.atmo_depth = pc_clampf(p->atmosphere_depth / 100.0f, 0.05f, 1.0f);
            u.atmo_light = pc_clampf(p->atmosphere_lightness / 100.0f, 0.1f, 1.0f);
            u.sun_amt = p->sun_amount / 100.0f;
            u.sun_look = p->sun_look / 100.0f;
            u.sun_rad = 0.03f + (p->sun_radius / 100.0f) * 0.16f;
            u.sun_glow_r = 0.10f + (p->sun_glow_radius / 100.0f) * 0.50f;
            u.sun_glow_a = p->sun_glow_amount / 100.0f;
            u.sun_warm = p->sun_warmth / 100.0f;
            u.sun_rwarm = p->sun_rays_warmth / 100.0f;
            u.sun_cx = p->sun_center_x; u.sun_cy = p->sun_center_y;
            u.dram_amt = p->dramatic_amount / 100.0f;
            u.dram_lc = p->dramatic_local_contrast / 100.0f;
            u.dram_br = p->dramatic_brightness / 100.0f;
            u.dram_sat = p->dramatic_saturation / 100.0f;
            u.glow_amt = p->glow_amount / 100.0f;
            u.glow_br = p->glow_brightness / 100.0f;
            u.glow_con = p->glow_contrast / 100.0f;
            u.glow_warm = p->glow_warmth / 100.0f;
            u.matte_amt = p->matte_amount / 100.0f;
            u.matte_fade = (p->matte_fade / 100.0f) * 0.22f;
            u.matte_con = p->matte_contrast / 100.0f;
            u.matte_viv = (p->matte_vividness / 100.0f) - 0.5f;
            u.matte_range = 0.20f + (p->matte_tone_range / 100.0f) * 0.65f;
            u.matte_tsat = (p->matte_tone_sat / 100.0f) * 0.14f;
            u.matte_tint_a = matte_tint_a; u.matte_tint_b = matte_tint_b;
            u.hk_amt = p->highkey_amount / 100.0f;
            u.hk_std = p->highkey_standard / 100.0f;
            u.hk_dyn = p->highkey_dynamic / 100.0f;
            u.hk_bl = p->highkey_blacks / 100.0f;
            u.hk_glow = p->highkey_glow / 100.0f;
            u.hk_sat = p->highkey_saturation / 100.0f;
            u.hk_con = p->highkey_contrast / 100.0f;
            u.lut_amt = p->lut_amount / 100.0f;
            u.lut_con = p->lut_contrast / 100.0f;
            u.lut_sat = p->lut_saturation / 100.0f;
            if (b_lut) {
                memcpy(u.lut_dmin, lut->domain_min, sizeof(u.lut_dmin));
                memcpy(u.lut_dmax, lut->domain_max, sizeof(u.lut_dmax));
            }
            float tone_master = p->toning_amount / 100.0f;
            u.tone_hi_s = (p->toning_highlights_sat / 100.0f) * tone_master;
            u.tone_sh_s = (p->toning_shadows_sat / 100.0f) * tone_master;
            u.tone_bal = p->toning_balance / 100.0f;
            u.tone_hi_a = tone_hi_a; u.tone_hi_b = tone_hi_b;
            u.tone_sh_a = tone_sh_a; u.tone_sh_b = tone_sh_b;
            u.grain_amt = (p->grain_amount / 100.0f) * 0.058f;
            u.grain_freq = 1.0f / (0.45f + (p->grain_size / 100.0f) * 1.45f);
            u.grain_rough = p->grain_roughness / 100.0f;
            u.sc_hi = p->sc_highlights / 100.0f;
            u.sc_hi_c = 0.78f + (p->sc_highlights_balance / 100.0f) * 0.14f;
            u.sc_mid = p->sc_midtones / 100.0f;
            u.sc_mid_c = 0.50f + (p->sc_midtones_balance / 100.0f) * 0.18f;
            u.sc_sh = p->sc_shadows / 100.0f;
            u.sc_sh_c = 0.22f + (p->sc_shadows_balance / 100.0f) * 0.14f;
            u.ch_bril = p->ch_brilliance / 100.0f;
            u.ch_warm = p->ch_warmth / 100.0f;
            u.ch_con_a = p->ch_contrast_amount / 100.0f;
            u.ch_con_h = p->ch_contrast_hue;
            u.ch_sw = p->ch_split_warm / 100.0f;
            u.ch_sc = p->ch_split_cool / 100.0f;
            memcpy(u.ch_bal_sh, p->ch_bal_sh, sizeof(u.ch_bal_sh));
            memcpy(u.ch_bal_mid, p->ch_bal_mid, sizeof(u.ch_bal_mid));
            memcpy(u.ch_bal_hi, p->ch_bal_hi, sizeof(u.ch_bal_hi));
            u.db_amt = p->dodge_burn_amount / 100.0f;
            memcpy(u.hsl_hue, p->hsl_hue, sizeof(u.hsl_hue));
            memcpy(u.hsl_sat, p->hsl_sat, sizeof(u.hsl_sat));
            memcpy(u.hsl_lum, p->hsl_lum, sizeof(u.hsl_lum));
            memcpy(u.bw_lum, p->bw_lum, sizeof(u.bw_lum));
            memcpy(u.bw_sat, p->bw_sat, sizeof(u.bw_sat));
            for (int i = 0; i < u.db_count; i++) {
                u.db_x[i] = p->dodge_burn_strokes[i].x;
                u.db_y[i] = p->dodge_burn_strokes[i].y;
                u.db_r[i] = p->dodge_burn_strokes[i].radius;
                u.db_s[i] = p->dodge_burn_strokes[i].strength;
            }

            id<MTLBuffer> b_u = pc_buf_copy(ctx, &u, sizeof(u));
            if (b_u) {
                id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
                id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
                [enc setBuffer:b_px offset:0 atIndex:0];
                [enc setBuffer:b_gs ? b_gs : ctx->dummy offset:0 atIndex:1];
                [enc setBuffer:b_gm ? b_gm : ctx->dummy offset:0 atIndex:2];
                [enc setBuffer:b_gl ? b_gl : ctx->dummy offset:0 atIndex:3];
                [enc setBuffer:b_bg ? b_bg : ctx->dummy offset:0 atIndex:4];
                [enc setBuffer:b_dh ? b_dh : ctx->dummy offset:0 atIndex:5];
                [enc setBuffer:b_dp ? b_dp : ctx->dummy offset:0 atIndex:6];
                [enc setBuffer:b_sb ? b_sb : ctx->dummy offset:0 atIndex:7];
                [enc setBuffer:b_lut ? b_lut : ctx->dummy offset:0 atIndex:8];
                [enc setBuffer:b_u offset:0 atIndex:9];
                pc_dispatch_2d(enc, ctx->p_stage2, (NSUInteger)w, (NSUInteger)h);
                [enc endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
                if (cb.status == MTLCommandBufferStatusCompleted) {
                    memcpy(dst->pixels, b_px.contents, rgba_bytes);
                    ok = 1;
                }
            }
        }
    }
    return ok;
}

/* ============================================================================
 * GPU Kernels: Display Convert (float4 -> uint8 RGBA + Clipping + Focus Mask)
 * ============================================================================ */

int pc_gpu_to_rgba8(const pc_image_t *src, int highlight_clip,
                    int focus_mask, float focus_threshold, uint8_t *dst_rgba8) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !src || !src->pixels || !dst_rgba8) return 0;

    int w = src->width, h = src->height;
    size_t n = (size_t)w * (size_t)h;
    size_t in_bytes = n * 4 * sizeof(float);
    size_t out_bytes = n * 4;
    if (in_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_src = pc_buf_copy(ctx, src->pixels, in_bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, out_bytes);
        if (b_src && b_dst) {
            PCTo8Uniforms u = { w, h, src->is_linear, highlight_clip ? 1 : 0, focus_mask ? 1 : 0,
                                (focus_threshold > 0.0f) ? focus_threshold : 0.14f, 0, 0 };
            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setBuffer:b_src offset:0 atIndex:0];
            [enc setBuffer:b_dst offset:0 atIndex:1];
            [enc setBytes:&u length:sizeof(u) atIndex:2];
            pc_dispatch_2d(enc, ctx->p_to8, (NSUInteger)w, (NSUInteger)h);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst_rgba8, b_dst.contents, out_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

/* ============================================================================
 * GPU Kernels: Area-Downsample & Bilinear-Upsample Resize
 * ============================================================================ */

int pc_gpu_resize(const pc_image_t *src, pc_image_t *dst) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !src || !dst || !src->pixels || !dst->pixels) return 0;

    size_t in_bytes = (size_t)src->width * (size_t)src->height * 4 * sizeof(float);
    size_t out_bytes = (size_t)dst->width * (size_t)dst->height * 4 * sizeof(float);
    if (in_bytes > ctx->device.maxBufferLength || out_bytes > ctx->device.maxBufferLength) return 0;

    int downsample = (dst->width < src->width || dst->height < src->height) ? 1 : 0;
    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_src = pc_buf_copy(ctx, src->pixels, in_bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, out_bytes);
        if (b_src && b_dst) {
            PCResizeUniforms u = {
                src->width, src->height, dst->width, dst->height,
                (float)src->width / (float)dst->width,
                (float)src->height / (float)dst->height, 0, 0
            };
            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setBuffer:b_src offset:0 atIndex:0];
            [enc setBuffer:b_dst offset:0 atIndex:1];
            [enc setBytes:&u length:sizeof(u) atIndex:2];
            pc_dispatch_2d(enc, downsample ? ctx->p_resize_area : ctx->p_resize_bilinear,
                           (NSUInteger)dst->width, (NSUInteger)dst->height);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst->pixels, b_dst.contents, out_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

/* ============================================================================
 * GPU Kernels: Fast O(1)/pixel Separable RGB Blur & Guided Filter
 * ============================================================================ */

int pc_gpu_blur_rgb_plane(const float *src_rgba, float *dst_rgb,
                          int w, int h, int radius, int passes) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !src_rgba || !dst_rgb || w <= 1 || h <= 1) return 0;
    if (radius <= 0 || passes <= 0) return 0;
    if (radius > w - 1) radius = w - 1;
    if (radius > h - 1) radius = h - 1;
    if (radius <= 0) return 0;

    size_t n = (size_t)w * (size_t)h;
    size_t rgba_bytes = n * 4 * sizeof(float);
    size_t rgb_bytes = n * 3 * sizeof(float);
    if (rgba_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_src = pc_buf_copy(ctx, src_rgba, rgba_bytes);
        id<MTLBuffer> b_tmp = pc_buf_alloc(ctx, rgb_bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, rgb_bytes);
        if (b_src && b_tmp && b_dst) {
            PCBlurUniforms u = { w, h, radius, (int)n, 1.0f / (float)(2 * radius + 1), 0.0f, 0, 0 };
            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];

            /* First pass reads float4 directly */
            [enc setBuffer:b_src offset:0 atIndex:0];
            [enc setBuffer:b_tmp offset:0 atIndex:1];
            [enc setBytes:&u length:sizeof(u) atIndex:2];
            pc_dispatch_1d(enc, ctx->p_blur_rgb_from_rgba_h, (NSUInteger)h);

            [enc setBuffer:b_tmp offset:0 atIndex:0];
            [enc setBuffer:b_dst offset:0 atIndex:1];
            [enc setBytes:&u length:sizeof(u) atIndex:2];
            pc_dispatch_1d(enc, ctx->p_blur_rgb_v, (NSUInteger)w);

            for (int p = 1; p < passes; p++) {
                [enc setBuffer:b_dst offset:0 atIndex:0];
                [enc setBuffer:b_tmp offset:0 atIndex:1];
                [enc setBytes:&u length:sizeof(u) atIndex:2];
                pc_dispatch_1d(enc, ctx->p_blur_rgb_h, (NSUInteger)h);

                [enc setBuffer:b_tmp offset:0 atIndex:0];
                [enc setBuffer:b_dst offset:0 atIndex:1];
                [enc setBytes:&u length:sizeof(u) atIndex:2];
                pc_dispatch_1d(enc, ctx->p_blur_rgb_v, (NSUInteger)w);
            }
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst_rgb, b_dst.contents, rgb_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

static void pc_enc_box_f1(id<MTLComputeCommandEncoder> enc, PCMetalCtx *ctx,
                          id<MTLBuffer> src, id<MTLBuffer> dst, id<MTLBuffer> tmp,
                          const PCBlurUniforms *u) {
    [enc setBuffer:src offset:0 atIndex:0];
    [enc setBuffer:tmp offset:0 atIndex:1];
    [enc setBytes:u length:sizeof(*u) atIndex:2];
    pc_dispatch_1d(enc, ctx->p_blur_h_f1, (NSUInteger)u->height);

    [enc setBuffer:tmp offset:0 atIndex:0];
    [enc setBuffer:dst offset:0 atIndex:1];
    [enc setBytes:u length:sizeof(*u) atIndex:2];
    pc_dispatch_1d(enc, ctx->p_blur_v_f1, (NSUInteger)u->width);
}

int pc_gpu_guided_filter_scalar(const float *guide, const float *src, float *dst,
                                int w, int h, int radius, float eps) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !guide || !src || !dst || w < 4 || h < 4) return 0;
    if (radius <= 0) return 0;
    /* Let CPU handle very large radii that use He & Sun 2015 fast downsampling */
    if (radius >= 8) return 0;

    int rr = radius;
    if (rr > w - 1) rr = w - 1;
    if (rr > h - 1) rr = h - 1;
    if (rr <= 0) return 0;

    size_t n = (size_t)w * (size_t)h;
    size_t bytes = n * sizeof(float);
    if (bytes > ctx->device.maxBufferLength) return 0;

    int self_guided = (guide == src) ? 1 : 0;
    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_I = pc_buf_copy(ctx, guide, bytes);
        id<MTLBuffer> b_p = self_guided ? nil : pc_buf_copy(ctx, src, bytes);
        id<MTLBuffer> b_tmp = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_mI = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_mp = self_guided ? nil : pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_II = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_Ip = self_guided ? nil : pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_cI = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_cIp = self_guided ? nil : pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_a = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_b = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_ma = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_mb = pc_buf_alloc(ctx, bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, bytes);

        int ready = (b_I && b_tmp && b_mI && b_II && b_cI && b_a && b_b && b_ma && b_mb && b_dst &&
                     (self_guided || (b_p && b_mp && b_Ip && b_cIp)));
        if (ready) {
            PCBlurUniforms u = { w, h, rr, (int)n, 1.0f / (float)(2 * rr + 1), eps, self_guided, 0 };
            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];

            pc_enc_box_f1(enc, ctx, b_I, b_mI, b_tmp, &u);
            if (!self_guided) pc_enc_box_f1(enc, ctx, b_p, b_mp, b_tmp, &u);

            [enc setBuffer:b_I offset:0 atIndex:0];
            [enc setBuffer:b_I offset:0 atIndex:1];
            [enc setBuffer:b_II offset:0 atIndex:2];
            [enc setBytes:&u length:sizeof(u) atIndex:3];
            pc_dispatch_1d(enc, ctx->p_mul_f1, (NSUInteger)n);
            pc_enc_box_f1(enc, ctx, b_II, b_cI, b_tmp, &u);

            if (!self_guided) {
                [enc setBuffer:b_I offset:0 atIndex:0];
                [enc setBuffer:b_p offset:0 atIndex:1];
                [enc setBuffer:b_Ip offset:0 atIndex:2];
                [enc setBytes:&u length:sizeof(u) atIndex:3];
                pc_dispatch_1d(enc, ctx->p_mul_f1, (NSUInteger)n);
                pc_enc_box_f1(enc, ctx, b_Ip, b_cIp, b_tmp, &u);
            }

            [enc setBuffer:b_mI offset:0 atIndex:0];
            [enc setBuffer:self_guided ? b_mI : b_mp offset:0 atIndex:1];
            [enc setBuffer:b_cI offset:0 atIndex:2];
            [enc setBuffer:self_guided ? b_cI : b_cIp offset:0 atIndex:3];
            [enc setBuffer:b_a offset:0 atIndex:4];
            [enc setBuffer:b_b offset:0 atIndex:5];
            [enc setBytes:&u length:sizeof(u) atIndex:6];
            pc_dispatch_1d(enc, ctx->p_guided_ab, (NSUInteger)n);

            pc_enc_box_f1(enc, ctx, b_a, b_ma, b_tmp, &u);
            pc_enc_box_f1(enc, ctx, b_b, b_mb, b_tmp, &u);

            [enc setBuffer:b_I offset:0 atIndex:0];
            [enc setBuffer:b_ma offset:0 atIndex:1];
            [enc setBuffer:b_mb offset:0 atIndex:2];
            [enc setBuffer:b_dst offset:0 atIndex:3];
            [enc setBytes:&u length:sizeof(u) atIndex:4];
            pc_dispatch_1d(enc, ctx->p_guided_apply, (NSUInteger)n);

            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst, b_dst.contents, bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

/* ============================================================================
 * GPU Kernels: Neural White-Box RSFNet & SepLUT/AdaInt Retouch Rendering
 * ============================================================================ */

int pc_gpu_apply_rsfnet(const pc_image_t *src, pc_image_t *dst,
                        const float *pix_masks, int k_ch, int hm, int wm,
                        int ww, int hh, int pad_left, int pad_top,
                        int eff_w, int eff_h, const float shift[3],
                        float mean_val, float amount) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !src || !dst || !src->pixels || !dst->pixels || !pix_masks) return 0;
    if (k_ch != 7 && k_ch != 13) return 0;

    int w = src->width, h = src->height;
    size_t rgba_bytes = (size_t)w * (size_t)h * 4 * sizeof(float);
    size_t mask_bytes = (size_t)k_ch * (size_t)hm * (size_t)wm * sizeof(float);
    if (rgba_bytes > ctx->device.maxBufferLength || mask_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_src = pc_buf_copy(ctx, src->pixels, rgba_bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, rgba_bytes);
        id<MTLBuffer> b_msk = pc_buf_copy(ctx, pix_masks, mask_bytes);
        if (b_src && b_dst && b_msk) {
            PCRsfnetUniforms u;
            memset(&u, 0, sizeof(u));
            u.width = w; u.height = h; u.k_ch = k_ch; u.hm = hm; u.wm = wm;
            u.sx = (float)eff_w / (float)w * ((float)wm / (float)ww);
            u.sy = (float)eff_h / (float)h * ((float)hm / (float)hh);
            u.ox = (float)pad_left * ((float)wm / (float)ww) - 0.5f;
            u.oy = (float)pad_top * ((float)hm / (float)hh) - 0.5f;
            u.s0 = shift[0]; u.s1 = shift[1]; u.s2 = shift[2];
            u.mean_val = mean_val; u.amount = amount;

            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setBuffer:b_src offset:0 atIndex:0];
            [enc setBuffer:b_dst offset:0 atIndex:1];
            [enc setBuffer:b_msk offset:0 atIndex:2];
            [enc setBytes:&u length:sizeof(u) atIndex:3];
            pc_dispatch_2d(enc, ctx->p_rsfnet, (NSUInteger)w, (NSUInteger)h);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst->pixels, b_dst.contents, rgba_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

int pc_gpu_apply_lut_retouch(const pc_image_t *src, pc_image_t *dst,
                             int is_adaint, int d1, int d3,
                             const float *aux, const float *lut3d,
                             float amount) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !src || !dst || !src->pixels || !dst->pixels || !aux || !lut3d) return 0;

    int w = src->width, h = src->height;
    size_t rgba_bytes = (size_t)w * (size_t)h * 4 * sizeof(float);
    size_t aux_bytes = (size_t)3 * (size_t)d1 * sizeof(float);
    size_t lut_bytes = (size_t)3 * (size_t)d3 * (size_t)d3 * (size_t)d3 * sizeof(float);
    if (rgba_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_src = pc_buf_copy(ctx, src->pixels, rgba_bytes);
        id<MTLBuffer> b_dst = pc_buf_alloc(ctx, rgba_bytes);
        id<MTLBuffer> b_aux = pc_buf_copy(ctx, aux, aux_bytes);
        id<MTLBuffer> b_lut = pc_buf_copy(ctx, lut3d, lut_bytes);
        if (b_src && b_dst && b_aux && b_lut) {
            PCLutRetouchUniforms u = { w, h, is_adaint ? 1 : 0, d1, d3, amount, 0, 0 };
            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setBuffer:b_src offset:0 atIndex:0];
            [enc setBuffer:b_dst offset:0 atIndex:1];
            [enc setBuffer:b_aux offset:0 atIndex:2];
            [enc setBuffer:b_lut offset:0 atIndex:3];
            [enc setBytes:&u length:sizeof(u) atIndex:4];
            pc_dispatch_2d(enc, ctx->p_lut_retouch, (NSUInteger)w, (NSUInteger)h);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(dst->pixels, b_dst.contents, rgba_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}

int pc_gpu_apply_mask_display(pc_image_t *img, const float *alpha,
                              const float *blur_luma_opt,
                              const pc_mask_layer_t *m,
                              int apply_linear_fallback,
                              const float wb_m[9], float exp_mult) {
    PCMetalCtx *ctx = NULL;
    if (!pc_gpu_active(&ctx) || !img || !img->pixels || !alpha || !m) return 0;

    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    size_t rgba_bytes = n * 4 * sizeof(float);
    size_t f1_bytes = n * sizeof(float);
    if (rgba_bytes > ctx->device.maxBufferLength) return 0;

    int ok = 0;
    @autoreleasepool {
        id<MTLBuffer> b_img = pc_buf_copy(ctx, img->pixels, rgba_bytes);
        id<MTLBuffer> b_alpha = pc_buf_copy(ctx, alpha, f1_bytes);
        id<MTLBuffer> b_blur = blur_luma_opt ? pc_buf_copy(ctx, blur_luma_opt, f1_bytes) : ctx->dummy;
        if (b_img && b_alpha && b_blur) {
            PCMaskDisplayUniforms u;
            memset(&u, 0, sizeof(u));
            u.width = w;
            u.height = h;
            u.has_blur_luma = blur_luma_opt ? 1 : 0;
            u.apply_linear_fallback = apply_linear_fallback ? 1 : 0;
            u.use_wb = (apply_linear_fallback && (fabsf(m->temperature) > 0.01f || fabsf(m->tint) > 0.01f)) ? 1 : 0;
            u.opac = pc_clampf(m->opacity / 100.0f, 0.0f, 1.0f);
            u.con = m->contrast / 100.0f;
            u.wh = m->whites / 100.0f;
            u.bl = m->blacks / 100.0f;
            u.dh = m->dehaze / 100.0f;
            u.sat = m->saturation / 100.0f;
            u.vib = m->vibrance / 100.0f;
            u.struc = (m->structure + m->sharpen * 0.6f) / 100.0f;
            u.den = m->denoise / 100.0f;
            u.hi = apply_linear_fallback ? (m->highlights / 100.0f) : 0.0f;
            u.sh = apply_linear_fallback ? (m->shadows / 100.0f) : 0.0f;
            u.exp_mult = apply_linear_fallback ? exp_mult : 1.0f;
            if (wb_m) memcpy(u.wb_m, wb_m, sizeof(u.wb_m));

            id<MTLCommandBuffer> cb = [ctx->queue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setBuffer:b_img offset:0 atIndex:0];
            [enc setBuffer:b_alpha offset:0 atIndex:1];
            [enc setBuffer:b_blur offset:0 atIndex:2];
            [enc setBytes:&u length:sizeof(u) atIndex:3];
            pc_dispatch_2d(enc, ctx->p_mask_display, (NSUInteger)w, (NSUInteger)h);
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status == MTLCommandBufferStatusCompleted) {
                memcpy(img->pixels, b_img.contents, rgba_bytes);
                ok = 1;
            }
        }
    }
    return ok;
}
