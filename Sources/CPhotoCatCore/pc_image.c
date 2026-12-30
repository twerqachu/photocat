#include "pc_internal.h"

const char *pc_status_string(pc_status_t status) {
    switch (status) {
        case PC_OK: return "OK";
        case PC_ERR_IO: return "I/O error";
        case PC_ERR_UNSUPPORTED: return "Unsupported format";
        case PC_ERR_DECODE: return "Image decode error";
        case PC_ERR_ENCODE: return "Image encode error";
        case PC_ERR_DB: return "Catalog database error";
        case PC_ERR_MEMORY: return "Out of memory";
        case PC_ERR_INVALID_ARG: return "Invalid argument";
        default: return "Unknown error";
    }
}

pc_status_t pc_image_create(int width, int height, pc_image_t **out_img) {
    if (!out_img || width <= 0 || height <= 0) return PC_ERR_INVALID_ARG;
    *out_img = NULL;

    size_t count = (size_t)width * (size_t)height * 4;
    pc_image_t *img = (pc_image_t *)malloc(sizeof(pc_image_t));
    if (!img) return PC_ERR_MEMORY;

    img->pixels = (float *)calloc(count, sizeof(float));
    if (!img->pixels) {
        free(img);
        return PC_ERR_MEMORY;
    }
    img->width = width;
    img->height = height;
    img->is_linear = 0;
    *out_img = img;
    return PC_OK;
}

pc_status_t pc_image_clone(const pc_image_t *src, pc_image_t **out_img) {
    if (!src || !src->pixels || !out_img) return PC_ERR_INVALID_ARG;
    pc_image_t *dst = NULL;
    pc_status_t st = pc_image_create(src->width, src->height, &dst);
    if (st != PC_OK) return st;
    size_t bytes = (size_t)src->width * (size_t)src->height * 4 * sizeof(float);
    memcpy(dst->pixels, src->pixels, bytes);
    dst->is_linear = src->is_linear;
    *out_img = dst;
    return PC_OK;
}

void pc_image_free(pc_image_t *img) {
    if (!img) return;
    free(img->pixels);
    free(img);
}

void pc_rgba8_free(pc_rgba8_t *img) {
    if (!img) return;
    free(img->pixels);
    free(img);
}

/* ============================================================================
 * Multi-threaded image resizing (box-area downsample + bilinear upsample)
 * ============================================================================ */

typedef struct {
    const pc_image_t *src;
    pc_image_t *dst;
    int downsample;
} pc_resize_ctx_t;

static void pc_resize_rows(int y0, int y1, void *arg) {
    pc_resize_ctx_t *ctx = (pc_resize_ctx_t *)arg;
    const pc_image_t *src = ctx->src;
    pc_image_t *dst = ctx->dst;
    int sw = src->width, sh = src->height;
    int dw = dst->width, dh = dst->height;
    float sx_scale = (float)sw / (float)dw;
    float sy_scale = (float)sh / (float)dh;

    for (int dy = y0; dy < y1; dy++) {
        float *drow = dst->pixels + (size_t)dy * (size_t)dw * 4;
        if (ctx->downsample) {
            float fy0 = (float)dy * sy_scale;
            float fy1 = (float)(dy + 1) * sy_scale;
            int iy0 = pc_clampi((int)floorf(fy0), 0, sh - 1);
            int iy1 = pc_clampi((int)ceilf(fy1), iy0 + 1, sh);

            for (int dx = 0; dx < dw; dx++) {
                float fx0 = (float)dx * sx_scale;
                float fx1 = (float)(dx + 1) * sx_scale;
                int ix0 = pc_clampi((int)floorf(fx0), 0, sw - 1);
                int ix1 = pc_clampi((int)ceilf(fx1), ix0 + 1, sw);

                float r = 0, g = 0, b = 0, a = 0, wsum = 0;
                for (int sy = iy0; sy < iy1; sy++) {
                    float wy = fminf((float)(sy + 1), fy1) - fmaxf((float)sy, fy0);
                    if (wy <= 0.0f) continue;
                    const float *srow = src->pixels + (size_t)sy * (size_t)sw * 4;
                    for (int sx = ix0; sx < ix1; sx++) {
                        float wx = fminf((float)(sx + 1), fx1) - fmaxf((float)sx, fx0);
                        if (wx <= 0.0f) continue;
                        float wt = wx * wy;
                        const float *p = srow + (size_t)sx * 4;
                        r += p[0] * wt;
                        g += p[1] * wt;
                        b += p[2] * wt;
                        a += p[3] * wt;
                        wsum += wt;
                    }
                }
                if (wsum > 1e-6f) {
                    float inv = 1.0f / wsum;
                    drow[dx * 4 + 0] = r * inv;
                    drow[dx * 4 + 1] = g * inv;
                    drow[dx * 4 + 2] = b * inv;
                    drow[dx * 4 + 3] = a * inv;
                }
            }
        } else {
            float fy = ((float)dy + 0.5f) * sy_scale - 0.5f;
            int iy0 = pc_clampi((int)floorf(fy), 0, sh - 1);
            int iy1 = pc_clampi(iy0 + 1, 0, sh - 1);
            float ty = pc_clampf(fy - (float)iy0, 0.0f, 1.0f);
            const float *r0 = src->pixels + (size_t)iy0 * (size_t)sw * 4;
            const float *r1 = src->pixels + (size_t)iy1 * (size_t)sw * 4;

            for (int dx = 0; dx < dw; dx++) {
                float fx = ((float)dx + 0.5f) * sx_scale - 0.5f;
                int ix0 = pc_clampi((int)floorf(fx), 0, sw - 1);
                int ix1 = pc_clampi(ix0 + 1, 0, sw - 1);
                float tx = pc_clampf(fx - (float)ix0, 0.0f, 1.0f);

                const float *p00 = r0 + (size_t)ix0 * 4;
                const float *p10 = r0 + (size_t)ix1 * 4;
                const float *p01 = r1 + (size_t)ix0 * 4;
                const float *p11 = r1 + (size_t)ix1 * 4;

                for (int c = 0; c < 4; c++) {
                    float top = pc_lerpf(p00[c], p10[c], tx);
                    float bot = pc_lerpf(p01[c], p11[c], tx);
                    drow[dx * 4 + c] = pc_lerpf(top, bot, ty);
                }
            }
        }
    }
}

pc_status_t pc_image_resize(const pc_image_t *src, int dst_w, int dst_h, pc_image_t **out_dst) {
    if (!src || !src->pixels || !out_dst || dst_w <= 0 || dst_h <= 0) return PC_ERR_INVALID_ARG;
    if (src->width == dst_w && src->height == dst_h) {
        return pc_image_clone(src, out_dst);
    }

    pc_image_t *dst = NULL;
    pc_status_t st = pc_image_create(dst_w, dst_h, &dst);
    if (st != PC_OK) return st;

    if (((size_t)src->width * (size_t)src->height >= 65536 ||
         (size_t)dst_w * (size_t)dst_h >= 65536) &&
        pc_gpu_resize(src, dst)) {
        dst->is_linear = src->is_linear;
        *out_dst = dst;
        return PC_OK;
    }

    pc_resize_ctx_t ctx = {
        .src = src,
        .dst = dst,
        .downsample = (dst_w < src->width || dst_h < src->height) ? 1 : 0
    };
    pc_parallel_rows(dst_h, pc_resize_rows, &ctx);
    dst->is_linear = src->is_linear;
    *out_dst = dst;
    return PC_OK;
}

/* ============================================================================
 * Convert float32 RGBA to uint8 RGBA for CGImage display
 * ============================================================================ */

typedef struct {
    const pc_image_t *src;
    pc_rgba8_t *dst;
    int highlight_clip;
    int focus_mask;
    float focus_thresh;
    float *luma;
} pc_to8_ctx_t;

static void pc_luma_rows(int y0, int y1, void *arg) {
    pc_to8_ctx_t *ctx = (pc_to8_ctx_t *)arg;
    int w = ctx->src->width;
    int is_lin = ctx->src->is_linear;
    for (int y = y0; y < y1; y++) {
        const float *s = ctx->src->pixels + (size_t)y * (size_t)w * 4;
        float *l = ctx->luma + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            float r = s[0], g = s[1], b = s[2];
            if (is_lin) {
                pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
                r = pc_linear_to_srgb_fast(r);
                g = pc_linear_to_srgb_fast(g);
                b = pc_linear_to_srgb_fast(b);
            } else {
                r = pc_clampf(r, 0.0f, 1.0f);
                g = pc_clampf(g, 0.0f, 1.0f);
                b = pc_clampf(b, 0.0f, 1.0f);
            }
            l[x] = 0.2126f * r + 0.7152f * g + 0.0722f * b;
            s += 4;
        }
    }
}

static void pc_to8_rows(int y0, int y1, void *arg) {
    pc_to8_ctx_t *ctx = (pc_to8_ctx_t *)arg;
    int w = ctx->src->width;
    int h = ctx->src->height;
    int is_lin = ctx->src->is_linear;
    int clip = ctx->highlight_clip;
    int fmask = ctx->focus_mask && ctx->luma != NULL;
    float fthresh = ctx->focus_thresh;
    const float *luma = ctx->luma;

    for (int y = y0; y < y1; y++) {
        const float *s = ctx->src->pixels + (size_t)y * (size_t)w * 4;
        uint8_t *d = ctx->dst->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float r = s[0], g = s[1], b = s[2];
            if (is_lin) {
                pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
                r = pc_linear_to_srgb_fast(r);
                g = pc_linear_to_srgb_fast(g);
                b = pc_linear_to_srgb_fast(b);
            } else {
                r = pc_clampf(r, 0.0f, 1.0f);
                g = pc_clampf(g, 0.0f, 1.0f);
                b = pc_clampf(b, 0.0f, 1.0f);
            }
            float a = pc_clampf(s[3], 0.0f, 1.0f);
            if (clip && r >= 0.992f && g >= 0.992f && b >= 0.992f) {
                r = 1.0f; g = 42.0f / 255.0f; b = 42.0f / 255.0f;
            } else if (clip && r <= 0.008f && g <= 0.008f && b <= 0.008f) {
                r = 36.0f / 255.0f; g = 118.0f / 255.0f; b = 1.0f;
            }
            if (fmask && x > 0 && x < w - 1 && y > 0 && y < h - 1) {
                size_t row_prev = (size_t)(y - 1) * (size_t)w;
                size_t row_curr = (size_t)y * (size_t)w;
                size_t row_next = (size_t)(y + 1) * (size_t)w;
                float tl = luma[row_prev + x - 1];
                float tc = luma[row_prev + x];
                float tr = luma[row_prev + x + 1];
                float ml = luma[row_curr + x - 1];
                float mr = luma[row_curr + x + 1];
                float bl = luma[row_next + x - 1];
                float bc = luma[row_next + x];
                float br = luma[row_next + x + 1];
                float gx = -tl + tr - 2.0f * ml + 2.0f * mr - bl + br;
                float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;
                float mag = sqrtf(gx * gx + gy * gy) * 0.25f;
                if (mag > fthresh) {
                    float fa = pc_clampf((mag - fthresh) / 0.22f, 0.0f, 0.82f);
                    r = r * (1.0f - fa) + 0.10f * fa;
                    g = g * (1.0f - fa) + 0.94f * fa;
                    b = b * (1.0f - fa) + 0.46f * fa;
                }
            }
            d[0] = (uint8_t)(pc_clampf(r, 0.0f, 1.0f) * 255.0f + 0.5f);
            d[1] = (uint8_t)(pc_clampf(g, 0.0f, 1.0f) * 255.0f + 0.5f);
            d[2] = (uint8_t)(pc_clampf(b, 0.0f, 1.0f) * 255.0f + 0.5f);
            d[3] = (uint8_t)(a * 255.0f + 0.5f);
            s += 4;
            d += 4;
        }
    }
}

pc_status_t pc_image_to_rgba8_ex(const pc_image_t *src, int highlight_clip,
                                 int focus_mask, float focus_threshold,
                                 pc_rgba8_t **out_rgba8) {
    if (!src || !src->pixels || !out_rgba8) return PC_ERR_INVALID_ARG;
    *out_rgba8 = NULL;
    pc_init_fast_luts();

    pc_rgba8_t *dst = (pc_rgba8_t *)malloc(sizeof(pc_rgba8_t));
    if (!dst) return PC_ERR_MEMORY;
    size_t bytes = (size_t)src->width * (size_t)src->height * 4;
    dst->pixels = (uint8_t *)malloc(bytes);
    if (!dst->pixels) {
        free(dst);
        return PC_ERR_MEMORY;
    }
    dst->width = src->width;
    dst->height = src->height;

    float thresh = (focus_threshold > 0.0f) ? focus_threshold : 0.14f;
    if ((size_t)src->width * (size_t)src->height >= 48000 &&
        pc_gpu_to_rgba8(src, highlight_clip ? 1 : 0, focus_mask ? 1 : 0, thresh, dst->pixels)) {
        *out_rgba8 = dst;
        return PC_OK;
    }

    float *luma = NULL;
    if (focus_mask && src->width >= 3 && src->height >= 3) {
        luma = (float *)malloc((size_t)src->width * (size_t)src->height * sizeof(float));
    }

    pc_to8_ctx_t ctx = { src, dst, highlight_clip ? 1 : 0, (luma != NULL) ? 1 : 0, thresh, luma };
    if (luma) {
        pc_parallel_rows(src->height, pc_luma_rows, &ctx);
    }
    pc_parallel_rows(src->height, pc_to8_rows, &ctx);
    free(luma);
    *out_rgba8 = dst;
    return PC_OK;
}

pc_status_t pc_image_to_rgba8_clipping(const pc_image_t *src, int highlight_clip, pc_rgba8_t **out_rgba8) {
    return pc_image_to_rgba8_ex(src, highlight_clip, 0, 0.0f, out_rgba8);
}

pc_status_t pc_image_to_rgba8(const pc_image_t *src, pc_rgba8_t **out_rgba8) {
    return pc_image_to_rgba8_clipping(src, 0, out_rgba8);
}

/* ============================================================================
 * Histogram & Scene Analysis
 * ============================================================================ */

pc_status_t pc_compute_histogram(const pc_image_t *img, pc_histogram_t *out_hist) {
    if (!img || !img->pixels || !out_hist) return PC_ERR_INVALID_ARG;
    memset(out_hist, 0, sizeof(*out_hist));

    size_t total = (size_t)img->width * (size_t)img->height;
    size_t step = total > 300000 ? (total / 150000) : 1;
    if (step < 1) step = 1;

    uint64_t sampled = 0;
    uint64_t shadow_clip = 0;
    uint64_t high_clip = 0;

    int is_lin = img->is_linear;
    if (is_lin) pc_init_fast_luts();
    for (size_t i = 0; i < total; i += step) {
        const float *p = img->pixels + i * 4;
        float r = p[0], g = p[1], b = p[2];
        if (is_lin) {
            pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
            r = pc_linear_to_srgb_fast(r);
            g = pc_linear_to_srgb_fast(g);
            b = pc_linear_to_srgb_fast(b);
        }
        int ri = pc_clampi((int)(pc_clampf(r, 0.0f, 1.0f) * 255.0f + 0.5f), 0, 255);
        int gi = pc_clampi((int)(pc_clampf(g, 0.0f, 1.0f) * 255.0f + 0.5f), 0, 255);
        int bi = pc_clampi((int)(pc_clampf(b, 0.0f, 1.0f) * 255.0f + 0.5f), 0, 255);
        float lv = pc_luma(r, g, b);
        int li = pc_clampi((int)(pc_clampf(lv, 0.0f, 1.0f) * 255.0f + 0.5f), 0, 255);

        out_hist->r[ri]++;
        out_hist->g[gi]++;
        out_hist->b[bi]++;
        out_hist->luma[li]++;

        if (ri <= 2 && gi <= 2 && bi <= 2) shadow_clip++;
        if (ri >= 253 && gi >= 253 && bi >= 253) high_clip++;
        sampled++;
    }

    uint32_t max_c = 1;
    /* Ignore extreme spike bins 0 and 255 when scaling display height so midtones remain readable */
    for (int i = 2; i < 254; i++) {
        if (out_hist->r[i] > max_c) max_c = out_hist->r[i];
        if (out_hist->g[i] > max_c) max_c = out_hist->g[i];
        if (out_hist->b[i] > max_c) max_c = out_hist->b[i];
        if (out_hist->luma[i] > max_c) max_c = out_hist->luma[i];
    }
    if (max_c <= 1) {
        for (int i = 0; i < 256; i++) {
            if (out_hist->luma[i] > max_c) max_c = out_hist->luma[i];
        }
    }
    out_hist->max_count = max_c;

    if (sampled > 0) {
        out_hist->shadow_clip_pct = 100.0f * (float)shadow_clip / (float)sampled;
        out_hist->highlight_clip_pct = 100.0f * (float)high_clip / (float)sampled;
    }
    return PC_OK;
}

pc_status_t pc_analyze_scene(const pc_image_t *img, pc_scene_analysis_t *out_scene) {
    if (!img || !img->pixels || !out_scene) return PC_ERR_INVALID_ARG;
    memset(out_scene, 0, sizeof(*out_scene));

    int w = img->width, h = img->height;
    int step_x = w > 160 ? w / 160 : 1;
    int step_y = h > 160 ? h / 160 : 1;

    uint32_t bins[64] = {0};
    double sum_l = 0, sum_warm = 0, sum_sat = 0;
    uint64_t count = 0, upper_count = 0;
    uint64_t sky_cnt = 0, foliage_cnt = 0, skin_cnt = 0;

    if (img->is_linear) pc_init_fast_luts();
    for (int y = 0; y < h; y += step_y) {
        int is_upper = (y < h / 2);
        const float *row = img->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x += step_x) {
            const float *p = row + (size_t)x * 4;
            float r = p[0], g = p[1], b = p[2];
            if (img->is_linear) {
                pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
                r = pc_linear_to_srgb_fast(r);
                g = pc_linear_to_srgb_fast(g);
                b = pc_linear_to_srgb_fast(b);
            } else {
                r = pc_clampf(r, 0.0f, 1.0f);
                g = pc_clampf(g, 0.0f, 1.0f);
                b = pc_clampf(b, 0.0f, 1.0f);
            }
            float lv = pc_luma(r, g, b);
            float hh, ss, ll;
            pc_rgb_to_hsl(r, g, b, &hh, &ss, &ll);

            sum_l += lv;
            sum_warm += (r - b);
            sum_sat += ss;
            int bi = pc_clampi((int)(lv * 63.0f), 0, 63);
            bins[bi]++;
            count++;

            if (is_upper) {
                upper_count++;
                if (hh >= 185.0f && hh <= 250.0f && ss > 0.14f && lv > 0.25f) {
                    sky_cnt++;
                }
            }
            if (hh >= 65.0f && hh <= 160.0f && ss > 0.14f && lv > 0.12f && lv < 0.85f) {
                foliage_cnt++;
            }
            if (hh >= 8.0f && hh <= 42.0f && ss >= 0.15f && ss <= 0.72f && lv >= 0.22f && lv <= 0.85f) {
                skin_cnt++;
            }
        }
    }

    if (count == 0) return PC_OK;

    out_scene->mean_luma = (float)(sum_l / (double)count);
    out_scene->warmth = (float)(sum_warm / (double)count);
    out_scene->saturation = (float)(sum_sat / (double)count);
    out_scene->sky_ratio = upper_count > 0 ? (float)sky_cnt / (float)upper_count : 0.0f;
    out_scene->foliage_ratio = (float)foliage_cnt / (float)count;
    out_scene->skin_ratio = (float)skin_cnt / (float)count;

    uint64_t p5_target = count / 20;
    uint64_t p95_target = (count * 19) / 20;
    uint64_t acc = 0;
    float p5 = 0.0f, p95 = 1.0f;
    int got_p5 = 0;
    for (int i = 0; i < 64; i++) {
        acc += bins[i];
        if (!got_p5 && acc >= p5_target) {
            p5 = (float)i / 63.0f;
            got_p5 = 1;
        }
        if (acc >= p95_target) {
            p95 = (float)i / 63.0f;
            break;
        }
    }
    out_scene->dynamic_range = pc_clampf(p95 - p5, 0.0f, 1.0f);
    out_scene->is_low_key = (out_scene->mean_luma < 0.34f) ? 1 : 0;
    out_scene->is_high_key = (out_scene->mean_luma > 0.66f) ? 1 : 0;
    out_scene->is_landscape_like = (out_scene->sky_ratio > 0.22f || out_scene->foliage_ratio > 0.18f) ? 1 : 0;
    out_scene->is_portrait_like = (out_scene->skin_ratio > 0.18f && out_scene->sky_ratio < 0.25f) ? 1 : 0;

    /* Build concise summary string */
    char *s = out_scene->summary;
    size_t cap = sizeof(out_scene->summary);
    s[0] = '\0';
    const char *kind = out_scene->is_landscape_like ? "Landscape" :
                       (out_scene->is_portrait_like ? "Portrait" :
                       (out_scene->is_low_key ? "Low-Key" :
                       (out_scene->is_high_key ? "High-Key" : "Balanced")));
    const char *contrast = out_scene->dynamic_range > 0.62f ? "High Contrast" :
                           (out_scene->dynamic_range < 0.36f ? "Soft Contrast" : "Natural Contrast");
    const char *tone = out_scene->warmth > 0.07f ? "Warm" :
                       (out_scene->warmth < -0.05f ? "Cool" : "Neutral");
    snprintf(s, cap, "%s · %s · %s", kind, contrast, tone);
    return PC_OK;
}

int pc_recommend_presets(const pc_scene_analysis_t *scene,
                         const pc_preset_record_t *presets,
                         int preset_count,
                         int64_t *out_ids,
                         int max_out) {
    if (!scene || !presets || preset_count <= 0 || !out_ids || max_out <= 0) return 0;

    typedef struct { int64_t id; float score; } scored_t;
    scored_t *scores = (scored_t *)malloc((size_t)preset_count * sizeof(scored_t));
    if (!scores) return 0;

    for (int i = 0; i < preset_count; i++) {
        const pc_preset_record_t *p = &presets[i];
        float sc = 1.0f;
        if (p->is_favorite) sc += 0.5f;

        if (scene->is_landscape_like && pc_strcasestr_match(p->category, "Landscape")) sc += 4.0f;
        if (scene->sky_ratio > 0.25f && pc_strcasestr_match(p->tags, "sky")) sc += 2.2f;
        if (scene->foliage_ratio > 0.16f && pc_strcasestr_match(p->tags, "forest")) sc += 2.0f;
        if (scene->is_portrait_like && pc_strcasestr_match(p->category, "Portrait")) sc += 4.2f;
        if (scene->is_low_key && (pc_strcasestr_match(p->category, "Cinematic") || pc_strcasestr_match(p->tags, "night") || pc_strcasestr_match(p->tags, "moody"))) sc += 3.5f;
        if (scene->is_high_key && (pc_strcasestr_match(p->tags, "bright") || pc_strcasestr_match(p->tags, "airy") || pc_strcasestr_match(p->tags, "soft"))) sc += 2.8f;
        if (scene->dynamic_range > 0.65f && pc_strcasestr_match(p->category, "Monochrome")) sc += 2.1f;
        if (scene->saturation < 0.22f && pc_strcasestr_match(p->category, "Film")) sc += 2.0f;
        if (scene->warmth > 0.08f && pc_strcasestr_match(p->tags, "golden")) sc += 2.0f;
        if (scene->warmth < -0.04f && pc_strcasestr_match(p->tags, "cool")) sc += 1.8f;
        if (pc_strcasestr_match(p->category, "Essentials")) sc += 1.4f;
        if (pc_strcasestr_match(p->name, "Auto Enhance")) sc += 1.8f;

        scores[i].id = p->id;
        scores[i].score = sc;
    }

    /* Simple partial selection sort for top max_out */
    int n = preset_count < max_out ? preset_count : max_out;
    for (int i = 0; i < n; i++) {
        int best = i;
        for (int j = i + 1; j < preset_count; j++) {
            if (scores[j].score > scores[best].score) best = j;
        }
        if (best != i) {
            scored_t tmp = scores[i];
            scores[i] = scores[best];
            scores[best] = tmp;
        }
        out_ids[i] = scores[i].id;
    }

    free(scores);
    return n;
}

/* ============================================================================
 * White Balance Eyedropper, Auto WB & Oklab Dominant Palette Extraction
 * ============================================================================ */

pc_status_t pc_estimate_wb_from_point(const pc_image_t *img, float nx, float ny,
                                      float *out_temp, float *out_tint, float out_sample_rgb[3]) {
    if (!img || !img->pixels || !out_temp || !out_tint) return PC_ERR_INVALID_ARG;
    pc_init_fast_luts();

    int w = img->width, h = img->height;
    int cx = pc_clampi((int)roundf(pc_clampf(nx, 0.0f, 1.0f) * (float)(w - 1)), 0, w - 1);
    int cy = pc_clampi((int)roundf(pc_clampf(ny, 0.0f, 1.0f) * (float)(h - 1)), 0, h - 1);
    int rad = 3;

    double sr = 0.0, sg = 0.0, sb = 0.0;
    int cnt = 0;
    for (int dy = -rad; dy <= rad; dy++) {
        int y = pc_clampi(cy + dy, 0, h - 1);
        const float *row = img->pixels + (size_t)y * (size_t)w * 4;
        for (int dx = -rad; dx <= rad; dx++) {
            int x = pc_clampi(cx + dx, 0, w - 1);
            const float *p = row + (size_t)x * 4;
            if (img->is_linear) {
                sr += fmaxf(0.0f, p[0]);
                sg += fmaxf(0.0f, p[1]);
                sb += fmaxf(0.0f, p[2]);
            } else {
                sr += pc_srgb_to_linear_fast(p[0]);
                sg += pc_srgb_to_linear_fast(p[1]);
                sb += pc_srgb_to_linear_fast(p[2]);
            }
            cnt++;
        }
    }

    float r = fmaxf((float)(sr / (double)cnt), 1e-4f);
    float g = fmaxf((float)(sg / (double)cnt), 1e-4f);
    float b = fmaxf((float)(sb / (double)cnt), 1e-4f);

    if (out_sample_rgb) {
        float rr, gg, bb;
        pc_filmic_shoulder_rgb(r, g, b, &rr, &gg, &bb);
        out_sample_rgb[0] = pc_linear_to_srgb_fast(rr);
        out_sample_rgb[1] = pc_linear_to_srgb_fast(gg);
        out_sample_rgb[2] = pc_linear_to_srgb_fast(bb);
    }

    /* Calibrated to pc_bradford_wb_matrix: blue cast (b > r) -> positive temp (warmer) */
    float temp = log2f(b / r) * 116.0f;
    float tint = log2f(g / sqrtf(r * b)) * 160.0f;
    *out_temp = pc_clampf(temp, -100.0f, 100.0f);
    *out_tint = pc_clampf(tint, -100.0f, 100.0f);
    return PC_OK;
}

pc_status_t pc_estimate_auto_wb(const pc_image_t *img, float *out_temp, float *out_tint) {
    if (!img || !img->pixels || !out_temp || !out_tint) return PC_ERR_INVALID_ARG;
    pc_init_fast_luts();

    size_t n = (size_t)img->width * (size_t)img->height;
    size_t step = n > 20000 ? n / 10000 : 1;
    double sr = 0.0, sg = 0.0, sb = 0.0, wsum = 0.0;

    for (size_t i = 0; i < n; i += step) {
        const float *p = img->pixels + i * 4;
        float r = img->is_linear ? fmaxf(0.0f, p[0]) : pc_srgb_to_linear_fast(p[0]);
        float g = img->is_linear ? fmaxf(0.0f, p[1]) : pc_srgb_to_linear_fast(p[1]);
        float b = img->is_linear ? fmaxf(0.0f, p[2]) : pc_srgb_to_linear_fast(p[2]);
        float y = pc_luma(r, g, b);
        if (y < 0.04f || y > 0.92f) continue;
        float mx = fmaxf(r, fmaxf(g, b)), mn = fminf(r, fminf(g, b));
        float sat = mx > 1e-4f ? (mx - mn) / mx : 0.0f;
        float inv_sat = 1.0f - sat;
        float wt = 1.0f + inv_sat * inv_sat * 3.0f;
        sr += r * wt;
        sg += g * wt;
        sb += b * wt;
        wsum += wt;
    }

    if (wsum < 1e-3) {
        *out_temp = 0.0f;
        *out_tint = 0.0f;
        return PC_OK;
    }

    float ar = fmaxf((float)(sr / wsum), 1e-4f);
    float ag = fmaxf((float)(sg / wsum), 1e-4f);
    float ab = fmaxf((float)(sb / wsum), 1e-4f);
    *out_temp = pc_clampf(log2f(ab / ar) * 116.0f, -65.0f, 65.0f);
    *out_tint = pc_clampf(log2f(ag / sqrtf(ar * ab)) * 160.0f, -45.0f, 45.0f);
    return PC_OK;
}

pc_status_t pc_extract_palette(const pc_image_t *img, int count, float *out_rgb_triplets) {
    if (!img || !img->pixels || !out_rgb_triplets || count < 1 || count > 8) return PC_ERR_INVALID_ARG;
    pc_init_fast_luts();

    int w = img->width, h = img->height;
    int gx = 32, gy = 28;
    int max_s = gx * gy;
    float *pts = (float *)malloc((size_t)max_s * 3 * sizeof(float));
    int *assign = (int *)calloc((size_t)max_s, sizeof(int));
    if (!pts || !assign) { free(pts); free(assign); return PC_ERR_MEMORY; }

    int ns = 0;
    for (int iy = 0; iy < gy; iy++) {
        int y = pc_clampi(((iy * 2 + 1) * h) / (gy * 2), 0, h - 1);
        const float *row = img->pixels + (size_t)y * (size_t)w * 4;
        for (int ix = 0; ix < gx; ix++) {
            int x = pc_clampi(((ix * 2 + 1) * w) / (gx * 2), 0, w - 1);
            const float *p = row + (size_t)x * 4;
            float r = img->is_linear ? p[0] : pc_srgb_to_linear_fast(p[0]);
            float g = img->is_linear ? p[1] : pc_srgb_to_linear_fast(p[1]);
            float b = img->is_linear ? p[2] : pc_srgb_to_linear_fast(p[2]);
            if (img->is_linear) pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
            float L, a, bb;
            pc_linear_rgb_to_oklab(r, g, b, &L, &a, &bb);
            pts[ns * 3 + 0] = L;
            pts[ns * 3 + 1] = a;
            pts[ns * 3 + 2] = bb;
            ns++;
        }
    }

    float cent[8][3];
    /* Seed 0: pick highest-chroma-balanced pixel so palette captures vivid scene colors */
    int seed0 = 0;
    float best_s = -1.0f;
    for (int i = 0; i < ns; i++) {
        float L = pts[i * 3 + 0], a = pts[i * 3 + 1], b = pts[i * 3 + 2];
        float c = sqrtf(a * a + b * b);
        float score = (0.15f + c * 2.5f) * (1.0f - fabsf(L - 0.55f) * 0.6f);
        if (score > best_s) { best_s = score; seed0 = i; }
    }
    cent[0][0] = pts[seed0 * 3 + 0];
    cent[0][1] = pts[seed0 * 3 + 1];
    cent[0][2] = pts[seed0 * 3 + 2];

    /* Deterministic farthest-point seeding */
    for (int k = 1; k < count; k++) {
        int best_i = 0;
        float best_d = -1.0f;
        for (int i = 0; i < ns; i++) {
            float min_d = 1e9f;
            for (int j = 0; j < k; j++) {
                float dl = pts[i * 3 + 0] - cent[j][0];
                float da = pts[i * 3 + 1] - cent[j][1];
                float db = pts[i * 3 + 2] - cent[j][2];
                float d2 = dl * dl + da * da + db * db;
                if (d2 < min_d) min_d = d2;
            }
            if (min_d > best_d) { best_d = min_d; best_i = i; }
        }
        cent[k][0] = pts[best_i * 3 + 0];
        cent[k][1] = pts[best_i * 3 + 1];
        cent[k][2] = pts[best_i * 3 + 2];
    }

    int counts[8] = {0};
    for (int iter = 0; iter < 8; iter++) {
        float sum[8][3] = {{0}};
        memset(counts, 0, sizeof(counts));
        for (int i = 0; i < ns; i++) {
            int best_k = 0;
            float best_d = 1e9f;
            for (int k = 0; k < count; k++) {
                float dl = pts[i * 3 + 0] - cent[k][0];
                float da = pts[i * 3 + 1] - cent[k][1];
                float db = pts[i * 3 + 2] - cent[k][2];
                float d2 = dl * dl + da * da + db * db;
                if (d2 < best_d) { best_d = d2; best_k = k; }
            }
            assign[i] = best_k;
            sum[best_k][0] += pts[i * 3 + 0];
            sum[best_k][1] += pts[i * 3 + 1];
            sum[best_k][2] += pts[i * 3 + 2];
            counts[best_k]++;
        }
        for (int k = 0; k < count; k++) {
            if (counts[k] > 0) {
                float inv = 1.0f / (float)counts[k];
                cent[k][0] = sum[k][0] * inv;
                cent[k][1] = sum[k][1] * inv;
                cent[k][2] = sum[k][2] * inv;
            }
        }
    }

    /* Sort clusters by prominence (weight * chroma boost) descending */
    int order[8];
    float scores[8];
    for (int k = 0; k < count; k++) {
        order[k] = k;
        float ch = sqrtf(cent[k][1] * cent[k][1] + cent[k][2] * cent[k][2]);
        scores[k] = (float)counts[k] * (0.4f + ch * 3.0f);
    }
    for (int i = 0; i < count; i++) {
        for (int j = i + 1; j < count; j++) {
            if (scores[order[j]] > scores[order[i]]) {
                int tmp = order[i]; order[i] = order[j]; order[j] = tmp;
            }
        }
    }

    for (int i = 0; i < count; i++) {
        int k = order[i];
        float r, g, b;
        pc_oklab_gamut_clip(cent[k][0], cent[k][1], cent[k][2], &r, &g, &b);
        out_rgb_triplets[i * 3 + 0] = pc_linear_to_srgb_fast(r);
        out_rgb_triplets[i * 3 + 1] = pc_linear_to_srgb_fast(g);
        out_rgb_triplets[i * 3 + 2] = pc_linear_to_srgb_fast(b);
    }

    free(pts);
    free(assign);
    return PC_OK;
}

/* ============================================================================
 * Vectorscope, HSL Point Sampling & HDR Float16 Conversion
 * ============================================================================ */

static uint16_t pc_float_to_half(float val) {
    uint32_t x;
    memcpy(&x, &val, sizeof(x));
    uint32_t sign = (x >> 16) & 0x8000u;
    int32_t exp = (int32_t)((x >> 23) & 0xFFu) - 127 + 15;
    uint32_t mant = x & 0x7FFFFFu;
    if (exp <= 0) {
        if (exp < -10) return (uint16_t)sign;
        mant = (mant | 0x800000u) >> (1 - exp);
        return (uint16_t)(sign | ((mant + 0x1000u) >> 13));
    } else if (exp >= 31) {
        if (((x >> 23) & 0xFFu) == 0xFFu && mant != 0) {
            return (uint16_t)(sign | 0x7E00u);
        }
        return (uint16_t)(sign | 0x7C00u);
    }
    return (uint16_t)(sign | ((uint32_t)exp << 10) | ((mant + 0x1000u) >> 13));
}

pc_status_t pc_compute_vectorscope(const pc_image_t *img, uint32_t out_grid64[64 * 64], uint32_t *out_max) {
    if (!img || !img->pixels || !out_grid64) return PC_ERR_INVALID_ARG;
    memset(out_grid64, 0, 64 * 64 * sizeof(uint32_t));
    if (out_max) *out_max = 0;

    size_t total = (size_t)img->width * (size_t)img->height;
    size_t step = total > 80000 ? (total / 40000) : 1;
    if (step < 1) step = 1;

    int is_lin = img->is_linear;
    if (is_lin) pc_init_fast_luts();
    uint32_t mx = 0;

    for (size_t i = 0; i < total; i += step) {
        const float *p = img->pixels + i * 4;
        float r = p[0], g = p[1], b = p[2];
        if (is_lin) {
            pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
            r = pc_linear_to_srgb_fast(r);
            g = pc_linear_to_srgb_fast(g);
            b = pc_linear_to_srgb_fast(b);
        }
        r = pc_clampf(r, 0.0f, 1.0f);
        g = pc_clampf(g, 0.0f, 1.0f);
        b = pc_clampf(b, 0.0f, 1.0f);
        /* BT.709 Cb / Cr chroma coordinates in [-0.5, 0.5] */
        float y = 0.2126f * r + 0.7152f * g + 0.0722f * b;
        float cb = (b - y) / 1.8556f;
        float cr = (r - y) / 1.5748f;
        int gx = pc_clampi((int)((cb + 0.5f) * 63.0f + 0.5f), 0, 63);
        int gy = pc_clampi((int)((0.5f - cr) * 63.0f + 0.5f), 0, 63);
        uint32_t v = ++out_grid64[gy * 64 + gx];
        if (v > mx) mx = v;
    }
    if (out_max) *out_max = mx;
    return PC_OK;
}

pc_status_t pc_sample_hsl_at(const pc_image_t *img, float nx, float ny, float *out_h, float *out_s, float *out_l) {
    if (!img || !img->pixels || !out_h || !out_s || !out_l) return PC_ERR_INVALID_ARG;
    int cx = pc_clampi((int)(nx * (float)(img->width - 1) + 0.5f), 0, img->width - 1);
    int cy = pc_clampi((int)(ny * (float)(img->height - 1) + 0.5f), 0, img->height - 1);
    int rad = 2;
    float sr = 0, sg = 0, sb = 0;
    int cnt = 0;
    for (int dy = -rad; dy <= rad; dy++) {
        int y = pc_clampi(cy + dy, 0, img->height - 1);
        for (int dx = -rad; dx <= rad; dx++) {
            int x = pc_clampi(cx + dx, 0, img->width - 1);
            const float *p = &img->pixels[((size_t)y * (size_t)img->width + (size_t)x) * 4];
            sr += p[0]; sg += p[1]; sb += p[2];
            cnt++;
        }
    }
    float r = sr / (float)cnt, g = sg / (float)cnt, b = sb / (float)cnt;
    if (img->is_linear) {
        pc_init_fast_luts();
        pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
        r = pc_linear_to_srgb_fast(r);
        g = pc_linear_to_srgb_fast(g);
        b = pc_linear_to_srgb_fast(b);
    }
    r = pc_clampf(r, 0.0f, 1.0f);
    g = pc_clampf(g, 0.0f, 1.0f);
    b = pc_clampf(b, 0.0f, 1.0f);
    pc_rgb_to_hsl(r, g, b, out_h, out_s, out_l);
    return PC_OK;
}

pc_status_t pc_image_to_rgba16f(const pc_image_t *src, uint16_t **out_rgba16f, int *out_w, int *out_h) {
    if (!src || !src->pixels || !out_rgba16f || !out_w || !out_h) return PC_ERR_INVALID_ARG;
    int w = src->width, h = src->height;
    size_t n = (size_t)w * (size_t)h;
    uint16_t *buf = (uint16_t *)malloc(n * 4 * sizeof(uint16_t));
    if (!buf) return PC_ERR_MEMORY;
    int is_lin = src->is_linear;
    if (!is_lin) pc_init_fast_luts();
    for (size_t i = 0; i < n; i++) {
        const float *p = src->pixels + i * 4;
        float r = p[0], g = p[1], b = p[2];
        if (!is_lin) {
            r = pc_srgb_to_linear_fast(r);
            g = pc_srgb_to_linear_fast(g);
            b = pc_srgb_to_linear_fast(b);
            /* Expand very bright highlights smoothly for EDR headroom when viewing HDR */
            float y = pc_luma(r, g, b);
            if (y > 0.85f) {
                float boost = 1.0f + (y - 0.85f) * 2.2f;
                r *= boost; g *= boost; b *= boost;
            }
        }
        buf[i * 4 + 0] = pc_float_to_half(fmaxf(0.0f, r));
        buf[i * 4 + 1] = pc_float_to_half(fmaxf(0.0f, g));
        buf[i * 4 + 2] = pc_float_to_half(fmaxf(0.0f, b));
        buf[i * 4 + 3] = pc_float_to_half(1.0f);
    }
    *out_rgba16f = buf;
    *out_w = w;
    *out_h = h;
    return PC_OK;
}
