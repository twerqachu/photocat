#include "pc_internal.h"

#include <pthread.h>

/* ============================================================================
 * External AI Alpha Mask Registry (populated by Apple Vision Select Subject)
 * ============================================================================ */

#define PC_MAX_AI_ALPHAS 16

typedef struct pc_ai_alpha_entry {
    int valid;
    uint32_t mask_id;
    int w, h;
    uint8_t *alpha;
} pc_ai_alpha_entry_t;

static pthread_mutex_t g_alpha_mu = PTHREAD_MUTEX_INITIALIZER;
static pc_ai_alpha_entry_t g_ai_alphas[PC_MAX_AI_ALPHAS];

void pc_mask_set_ai_alpha(uint32_t mask_id, const uint8_t *alpha, int w, int h) {
    if (!alpha || w <= 0 || h <= 0) return;
    size_t n = (size_t)w * (size_t)h;
    uint8_t *copy = (uint8_t *)malloc(n);
    if (!copy) return;
    memcpy(copy, alpha, n);

    pthread_mutex_lock(&g_alpha_mu);
    int slot = -1;
    for (int i = 0; i < PC_MAX_AI_ALPHAS; i++) {
        if (g_ai_alphas[i].valid && g_ai_alphas[i].mask_id == mask_id) { slot = i; break; }
        if (slot < 0 && !g_ai_alphas[i].valid) slot = i;
    }
    if (slot < 0) slot = 0;
    free(g_ai_alphas[slot].alpha);
    g_ai_alphas[slot].valid = 1;
    g_ai_alphas[slot].mask_id = mask_id;
    g_ai_alphas[slot].w = w;
    g_ai_alphas[slot].h = h;
    g_ai_alphas[slot].alpha = copy;
    pthread_mutex_unlock(&g_alpha_mu);
}

void pc_mask_clear_ai_alphas(void) {
    pthread_mutex_lock(&g_alpha_mu);
    for (int i = 0; i < PC_MAX_AI_ALPHAS; i++) {
        free(g_ai_alphas[i].alpha);
        memset(&g_ai_alphas[i], 0, sizeof(g_ai_alphas[i]));
    }
    pthread_mutex_unlock(&g_alpha_mu);
}

static int pc_lookup_ai_alpha_bilinear(uint32_t mask_id, int dst_w, int dst_h, float *out_buf) {
    pthread_mutex_lock(&g_alpha_mu);
    const pc_ai_alpha_entry_t *found = NULL;
    for (int i = 0; i < PC_MAX_AI_ALPHAS; i++) {
        if (g_ai_alphas[i].valid && g_ai_alphas[i].mask_id == mask_id && g_ai_alphas[i].alpha) {
            found = &g_ai_alphas[i];
            break;
        }
    }
    if (!found) {
        pthread_mutex_unlock(&g_alpha_mu);
        return 0;
    }
    int sw = found->w, sh = found->h;
    const uint8_t *src = found->alpha;
    for (int y = 0; y < dst_h; y++) {
        float sy = ((float)y + 0.5f) / (float)dst_h * (float)sh - 0.5f;
        int y0 = pc_clampi((int)floorf(sy), 0, sh - 1);
        int y1 = y0 + 1 < sh ? y0 + 1 : y0;
        float fy = pc_clampf(sy - (float)y0, 0.0f, 1.0f);
        for (int x = 0; x < dst_w; x++) {
            float sx = ((float)x + 0.5f) / (float)dst_w * (float)sw - 0.5f;
            int x0 = pc_clampi((int)floorf(sx), 0, sw - 1);
            int x1 = x0 + 1 < sw ? x0 + 1 : x0;
            float fx = pc_clampf(sx - (float)x0, 0.0f, 1.0f);
            float v00 = (float)src[(size_t)y0 * (size_t)sw + (size_t)x0];
            float v10 = (float)src[(size_t)y0 * (size_t)sw + (size_t)x1];
            float v01 = (float)src[(size_t)y1 * (size_t)sw + (size_t)x0];
            float v11 = (float)src[(size_t)y1 * (size_t)sw + (size_t)x1];
            float top = v00 + (v10 - v00) * fx;
            float bot = v01 + (v11 - v01) * fx;
            out_buf[(size_t)y * (size_t)dst_w + (size_t)x] = (top + (bot - top) * fy) / 255.0f;
        }
    }
    pthread_mutex_unlock(&g_alpha_mu);
    return 1;
}

/* ============================================================================
 * Mask Rasterization (Brush, Linear, Radial, Luma, Color, AI Subject/Sky/Depth)
 * ============================================================================ */

static void pc_blur_mask_separable(float *mask, int w, int h, int radius) {
    if (radius <= 0 || w <= 2 || h <= 2) return;
    size_t n = (size_t)w * (size_t)h;
    float *tmp = (float *)malloc(n * sizeof(float));
    if (!tmp) return;

    float inv = 1.0f / (float)(2 * radius + 1);
    for (int y = 0; y < h; y++) {
        const float *row = mask + (size_t)y * (size_t)w;
        float *dst = tmp + (size_t)y * (size_t)w;
        float sum = 0.0f;
        for (int k = -radius; k <= radius; k++) {
            sum += row[pc_clampi(k, 0, w - 1)];
        }
        dst[0] = sum * inv;
        for (int x = 1; x < w; x++) {
            sum += row[pc_clampi(x + radius, 0, w - 1)];
            sum -= row[pc_clampi(x - radius - 1, 0, w - 1)];
            dst[x] = sum * inv;
        }
    }
    for (int x = 0; x < w; x++) {
        float sum = 0.0f;
        for (int k = -radius; k <= radius; k++) {
            sum += tmp[(size_t)pc_clampi(k, 0, h - 1) * (size_t)w + (size_t)x];
        }
        mask[(size_t)x] = sum * inv;
        for (int y = 1; y < h; y++) {
            sum += tmp[(size_t)pc_clampi(y + radius, 0, h - 1) * (size_t)w + (size_t)x];
            sum -= tmp[(size_t)pc_clampi(y - radius - 1, 0, h - 1) * (size_t)w + (size_t)x];
            mask[(size_t)y * (size_t)w + (size_t)x] = sum * inv;
        }
    }
    free(tmp);
}

static void pc_rasterize_single_mask(const pc_image_t *img,
                                     const pc_mask_layer_t *m,
                                     const float *opt_depth,
                                     float *out_alpha) {
    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    memset(out_alpha, 0, n * sizeof(float));

    float min_dim = (float)(w < h ? w : h);
    float feather_n = pc_clampf(m->feather / 100.0f, 0.0f, 1.0f);

    switch (m->type) {
        case PC_MASK_BRUSH: {
            int sc = pc_clampi(m->stroke_count, 0, PC_MAX_MASK_STROKES);
            for (int i = 0; i < sc; i++) {
                const pc_mask_stroke_t *s = &m->strokes[i];
                float cx = s->x * (float)w;
                float cy = s->y * (float)h;
                float rad = fmaxf(2.0f, s->radius * min_dim);
                float soft = pc_clampf(s->feather > 0.01f ? s->feather : feather_n, 0.05f, 1.0f);
                int x0 = pc_clampi((int)floorf(cx - rad), 0, w - 1);
                int x1 = pc_clampi((int)ceilf(cx + rad), 0, w - 1);
                int y0 = pc_clampi((int)floorf(cy - rad), 0, h - 1);
                int y1 = pc_clampi((int)ceilf(cy + rad), 0, h - 1);
                float inner = rad * (1.0f - soft * 0.85f);
                for (int y = y0; y <= y1; y++) {
                    float dy = (float)y - cy;
                    for (int x = x0; x <= x1; x++) {
                        float dx = (float)x - cx;
                        float d = sqrtf(dx * dx + dy * dy);
                        if (d >= rad) continue;
                        float v = 1.0f - pc_smoothstep(inner, rad, d);
                        size_t idx = (size_t)y * (size_t)w + (size_t)x;
                        if (s->erase) {
                            out_alpha[idx] *= (1.0f - v);
                        } else {
                            out_alpha[idx] = fmaxf(out_alpha[idx], v);
                        }
                    }
                }
            }
            break;
        }
        case PC_MASK_LINEAR: {
            float dx = m->x1 - m->x0;
            float dy = m->y1 - m->y0;
            float len2 = dx * dx + dy * dy;
            if (len2 < 1e-6f) { dx = 0.0f; dy = 0.5f; len2 = 0.25f; }
            for (int y = 0; y < h; y++) {
                float ny = ((float)y + 0.5f) / (float)h;
                for (int x = 0; x < w; x++) {
                    float nx = ((float)x + 0.5f) / (float)w;
                    float t = ((nx - m->x0) * dx + (ny - m->y0) * dy) / len2;
                    out_alpha[(size_t)y * (size_t)w + (size_t)x] = 1.0f - pc_smoothstep(0.0f, 1.0f, t);
                }
            }
            break;
        }
        case PC_MASK_RADIAL: {
            float rx = fmaxf(0.02f, m->rx > 0.005f ? m->rx : 0.35f);
            float ry = fmaxf(0.02f, m->ry > 0.005f ? m->ry : 0.35f);
            float cx = (m->x0 > 0.0f || m->y0 > 0.0f) ? m->x0 : 0.5f;
            float cy = (m->x0 > 0.0f || m->y0 > 0.0f) ? m->y0 : 0.5f;
            float inner = 1.0f - fmaxf(0.08f, feather_n);
            for (int y = 0; y < h; y++) {
                float dy = (((float)y + 0.5f) / (float)h - cy) / ry;
                for (int x = 0; x < w; x++) {
                    float dx = (((float)x + 0.5f) / (float)w - cx) / rx;
                    float d = sqrtf(dx * dx + dy * dy);
                    out_alpha[(size_t)y * (size_t)w + (size_t)x] = 1.0f - pc_smoothstep(inner, 1.0f, d);
                }
            }
            break;
        }
        case PC_MASK_LUMA_RANGE: {
            float rmin = pc_clampf(m->range_min, 0.0f, 1.0f);
            float rmax = pc_clampf(m->range_max > rmin ? m->range_max : 1.0f, rmin + 0.01f, 1.0f);
            float fall = 0.04f + feather_n * 0.22f;
            for (size_t i = 0; i < n; i++) {
                const float *px = img->pixels + i * 4;
                float lv = pc_luma(px[0], px[1], px[2]);
                float lo = pc_smoothstep(rmin - fall, rmin + fall * 0.25f, lv);
                float hi = 1.0f - pc_smoothstep(rmax - fall * 0.25f, rmax + fall, lv);
                out_alpha[i] = lo * hi;
            }
            break;
        }
        case PC_MASK_COLOR_RANGE: {
            float target_h = m->range_hue;
            float hw = fmaxf(8.0f, m->range_hue_width > 1.0f ? m->range_hue_width : 35.0f);
            float fall = hw * (0.25f + feather_n * 0.9f);
            for (size_t i = 0; i < n; i++) {
                const float *px = img->pixels + i * 4;
                float h_, s_, l_;
                pc_rgb_to_hsl(pc_clampf(px[0], 0, 1), pc_clampf(px[1], 0, 1), pc_clampf(px[2], 0, 1), &h_, &s_, &l_);
                float d = pc_hue_distance(h_, target_h);
                float hw_w = 1.0f - pc_smoothstep(hw * 0.4f, hw + fall, d);
                out_alpha[i] = hw_w * pc_smoothstep(0.03f, 0.14f, s_);
            }
            break;
        }
        case PC_MASK_AI_SUBJECT: {
            if (!pc_lookup_ai_alpha_bilinear(m->id, w, h, out_alpha)) {
                /* Fallback soft center-weighted oval if Vision alpha wasn't uploaded yet */
                for (int y = 0; y < h; y++) {
                    float dy = (((float)y + 0.5f) / (float)h - 0.5f) / 0.42f;
                    for (int x = 0; x < w; x++) {
                        float dx = (((float)x + 0.5f) / (float)w - 0.5f) / 0.34f;
                        out_alpha[(size_t)y * (size_t)w + (size_t)x] = 1.0f - pc_smoothstep(0.55f, 1.0f, sqrtf(dx * dx + dy * dy));
                    }
                }
            }
            break;
        }
        case PC_MASK_AI_SKY: {
            for (int y = 0; y < h; y++) {
                float ny = ((float)y + 0.5f) / (float)h;
                float y_prior = 1.0f - pc_smoothstep(0.32f, 0.72f, ny);
                for (int x = 0; x < w; x++) {
                    size_t idx = (size_t)y * (size_t)w + (size_t)x;
                    const float *px = img->pixels + idx * 4;
                    float r = px[0], g = px[1], b = px[2];
                    float lv = pc_luma(r, g, b);
                    float blue_dom = pc_clampf((b - r * 0.7f) * 3.0f, 0.0f, 1.0f);
                    float bright_sky = pc_smoothstep(0.38f, 0.85f, lv);
                    float depth_w = opt_depth ? (1.0f - pc_smoothstep(0.28f, 0.62f, opt_depth[idx])) : 1.0f;
                    float sky = y_prior * depth_w * fmaxf(blue_dom, bright_sky * 0.85f);
                    out_alpha[idx] = pc_clampf(sky, 0.0f, 1.0f);
                }
            }
            pc_blur_mask_separable(out_alpha, w, h, pc_clampi((int)(min_dim * 0.008f), 1, 6));
            break;
        }
        case PC_MASK_AI_DEPTH: {
            float rmin = pc_clampf(m->range_min, 0.0f, 1.0f);
            float rmax = pc_clampf(m->range_max > rmin ? m->range_max : 1.0f, rmin + 0.01f, 1.0f);
            float fall = 0.05f + feather_n * 0.20f;
            for (int y = 0; y < h; y++) {
                float ny = ((float)y + 0.5f) / (float)h;
                for (int x = 0; x < w; x++) {
                    size_t idx = (size_t)y * (size_t)w + (size_t)x;
                    float d = opt_depth ? opt_depth[idx] : ny;
                    float lo = pc_smoothstep(rmin - fall, rmin + fall * 0.25f, d);
                    float hi = 1.0f - pc_smoothstep(rmax - fall * 0.25f, rmax + fall, d);
                    out_alpha[idx] = lo * hi;
                }
            }
            break;
        }
        default:
            break;
    }

    if (m->inverted) {
        for (size_t i = 0; i < n; i++) out_alpha[i] = 1.0f - out_alpha[i];
    }
    if (m->type != PC_MASK_BRUSH && m->type != PC_MASK_LINEAR && m->type != PC_MASK_RADIAL && feather_n > 0.05f) {
        int rad = pc_clampi((int)(feather_n * min_dim * 0.012f), 1, 10);
        pc_blur_mask_separable(out_alpha, w, h, rad);
    }
}

typedef struct pc_mask_apply_ctx {
    pc_image_t *img;
    const pc_mask_layer_t *m;
    const float *alpha;
    const float *blur_luma;
    float wb_m[9];
    float exp_mult;
} pc_mask_apply_ctx_t;

static void pc_mask_apply_rows(int y0, int y1, void *arg) {
    pc_mask_apply_ctx_t *ctx = (pc_mask_apply_ctx_t *)arg;
    int w = ctx->img->width;
    const pc_mask_layer_t *m = ctx->m;
    float opac = pc_clampf(m->opacity / 100.0f, 0.0f, 1.0f);
    float con = m->contrast / 100.0f;
    float hi = m->highlights / 100.0f;
    float sh = m->shadows / 100.0f;
    float sat = m->saturation / 100.0f;
    float struc = (m->structure + m->sharpen * 0.6f) / 100.0f;
    float den = m->denoise / 100.0f;
    float exp_m = ctx->exp_mult;
    int use_wb = fabsf(m->temperature) > 0.01f || fabsf(m->tint) > 0.01f;

    for (int y = y0; y < y1; y++) {
        float *row = ctx->img->pixels + (size_t)y * (size_t)w * 4;
        const float *arow = ctx->alpha + (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            float wt = arow[x] * opac;
            if (wt <= 1e-4f) continue;
            float *px = row + (size_t)x * 4;
            float r0 = pc_clampf(px[0], 0.0f, 1.0f);
            float g0 = pc_clampf(px[1], 0.0f, 1.0f);
            float b0 = pc_clampf(px[2], 0.0f, 1.0f);
            float lr = pc_srgb_to_linear_fast(r0);
            float lg = pc_srgb_to_linear_fast(g0);
            float lb = pc_srgb_to_linear_fast(b0);

            if (exp_m != 1.0f) { lr *= exp_m; lg *= exp_m; lb *= exp_m; }
            if (use_wb) {
                const float *bm = ctx->wb_m;
                float tr = bm[0] * lr + bm[1] * lg + bm[2] * lb;
                float tg = bm[3] * lr + bm[4] * lg + bm[5] * lb;
                float tb = bm[6] * lr + bm[7] * lg + bm[8] * lb;
                lr = fmaxf(0.0f, tr); lg = fmaxf(0.0f, tg); lb = fmaxf(0.0f, tb);
            }
            float r = pc_linear_to_srgb_fast(pc_clampf(lr, 0.0f, 1.0f));
            float g = pc_linear_to_srgb_fast(pc_clampf(lg, 0.0f, 1.0f));
            float b = pc_linear_to_srgb_fast(pc_clampf(lb, 0.0f, 1.0f));
            float lv = pc_luma(r, g, b);

            if (fabsf(con) > 1e-4f) {
                float c_gain = 1.0f + con * 0.55f;
                r = pc_clampf((r - 0.5f) * c_gain + 0.5f, 0.0f, 1.0f);
                g = pc_clampf((g - 0.5f) * c_gain + 0.5f, 0.0f, 1.0f);
                b = pc_clampf((b - 0.5f) * c_gain + 0.5f, 0.0f, 1.0f);
            }
            if (fabsf(hi) > 1e-4f) {
                float hw = pc_smoothstep(0.45f, 1.0f, lv);
                float d = hi * 0.28f * hw;
                r = pc_clampf(r + d, 0.0f, 1.0f);
                g = pc_clampf(g + d, 0.0f, 1.0f);
                b = pc_clampf(b + d, 0.0f, 1.0f);
            }
            if (fabsf(sh) > 1e-4f) {
                float sw = 1.0f - pc_smoothstep(0.0f, 0.55f, lv);
                float d = sh * 0.30f * sw;
                r = pc_clampf(r + d, 0.0f, 1.0f);
                g = pc_clampf(g + d, 0.0f, 1.0f);
                b = pc_clampf(b + d, 0.0f, 1.0f);
            }
            if (ctx->blur_luma && (fabsf(struc) > 1e-4f || den > 1e-4f)) {
                float bl = ctx->blur_luma[(size_t)y * (size_t)w + (size_t)x];
                float detail = lv - bl;
                float delta = detail * (struc * 0.75f - den * 0.65f);
                r = pc_clampf(r + delta, 0.0f, 1.0f);
                g = pc_clampf(g + delta, 0.0f, 1.0f);
                b = pc_clampf(b + delta, 0.0f, 1.0f);
            }
            if (fabsf(sat) > 1e-4f) {
                float y2 = pc_luma(r, g, b);
                float sm = 1.0f + sat;
                r = pc_clampf(y2 + (r - y2) * sm, 0.0f, 1.0f);
                g = pc_clampf(y2 + (g - y2) * sm, 0.0f, 1.0f);
                b = pc_clampf(y2 + (b - y2) * sm, 0.0f, 1.0f);
            }
            px[0] = pc_lerpf(r0, r, wt);
            px[1] = pc_lerpf(g0, g, wt);
            px[2] = pc_lerpf(b0, b, wt);
        }
    }
}

void pc_apply_masks_in_place(pc_image_t *img, const pc_edit_params_t *p) {
    if (!img || !img->pixels || !p) return;
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    if (mcnt <= 0) return;

    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    int need_depth = 0;
    for (int i = 0; i < mcnt; i++) {
        if (p->masks[i].enabled && (p->masks[i].type == PC_MASK_AI_DEPTH || p->masks[i].type == PC_MASK_AI_SKY)) {
            need_depth = 1; break;
        }
    }
    float *depth = NULL;
    if (need_depth && pc_ai_has_depth_model()) {
        depth = (float *)malloc(n * sizeof(float));
        if (depth && pc_ai_predict_depth(img, depth, w, h) != PC_OK) {
            free(depth);
            depth = NULL;
        }
    }

    float *prev_alpha = (float *)malloc(n * sizeof(float));
    float *cur_alpha = (float *)malloc(n * sizeof(float));
    if (!prev_alpha || !cur_alpha) {
        free(prev_alpha); free(cur_alpha); free(depth);
        return;
    }
    int has_prev = 0;
    pc_init_fast_luts();

    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        if (!m->enabled) continue;

        pc_rasterize_single_mask(img, m, depth, cur_alpha);
        if (has_prev && m->combine_op == PC_MASK_OP_SUBTRACT) {
            for (size_t k = 0; k < n; k++) cur_alpha[k] = pc_clampf(prev_alpha[k] - cur_alpha[k], 0.0f, 1.0f);
        } else if (has_prev && m->combine_op == PC_MASK_OP_INTERSECT) {
            for (size_t k = 0; k < n; k++) cur_alpha[k] = prev_alpha[k] * cur_alpha[k];
        }
        memcpy(prev_alpha, cur_alpha, n * sizeof(float));
        has_prev = 1;

        int any_adj = fabsf(m->exposure) > 1e-4f || fabsf(m->contrast) > 1e-4f ||
                      fabsf(m->highlights) > 1e-4f || fabsf(m->shadows) > 1e-4f ||
                      fabsf(m->temperature) > 1e-4f || fabsf(m->tint) > 1e-4f ||
                      fabsf(m->saturation) > 1e-4f || fabsf(m->structure) > 1e-4f ||
                      m->sharpen > 1e-4f || m->denoise > 1e-4f;
        if (!any_adj || m->opacity <= 1e-4f) continue;

        float *blur_luma = NULL;
        if (fabsf(m->structure) > 1e-4f || m->sharpen > 1e-4f || m->denoise > 1e-4f) {
            blur_luma = (float *)malloc(n * sizeof(float));
            if (blur_luma) {
                for (size_t k = 0; k < n; k++) {
                    const float *px = img->pixels + k * 4;
                    blur_luma[k] = pc_luma(px[0], px[1], px[2]);
                }
                pc_blur_mask_separable(blur_luma, w, h, pc_clampi((w < h ? w : h) / 220, 2, 5));
            }
        }

        pc_mask_apply_ctx_t actx;
        actx.img = img;
        actx.m = m;
        actx.alpha = cur_alpha;
        actx.blur_luma = blur_luma;
        actx.exp_mult = powf(2.0f, m->exposure);
        pc_bradford_wb_matrix(m->temperature / 100.0f, m->tint / 100.0f, actx.wb_m);
        pc_parallel_rows(h, pc_mask_apply_rows, &actx);
        free(blur_luma);
    }

    free(prev_alpha);
    free(cur_alpha);
    free(depth);
}

pc_status_t pc_mask_render_overlay(const pc_image_t *img, const pc_edit_params_t *params,
                                   int active_mask_index, pc_rgba8_t **out_overlay) {
    if (!img || !params || !out_overlay) return PC_ERR_INVALID_ARG;
    *out_overlay = NULL;
    int mcnt = pc_clampi(params->mask_count, 0, PC_MAX_MASKS);
    if (active_mask_index < 0 || active_mask_index >= mcnt) return PC_ERR_INVALID_ARG;

    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    float *alpha = (float *)malloc(n * sizeof(float));
    if (!alpha) return PC_ERR_MEMORY;
    float *depth = NULL;
    const pc_mask_layer_t *m = &params->masks[active_mask_index];
    if ((m->type == PC_MASK_AI_DEPTH || m->type == PC_MASK_AI_SKY) && pc_ai_has_depth_model()) {
        depth = (float *)malloc(n * sizeof(float));
        if (depth && pc_ai_predict_depth(img, depth, w, h) != PC_OK) {
            free(depth); depth = NULL;
        }
    }
    pc_rasterize_single_mask(img, m, depth, alpha);
    free(depth);

    pc_rgba8_t *ov = (pc_rgba8_t *)malloc(sizeof(pc_rgba8_t));
    if (!ov) { free(alpha); return PC_ERR_MEMORY; }
    ov->width = w; ov->height = h;
    ov->pixels = (uint8_t *)malloc(n * 4);
    if (!ov->pixels) { free(ov); free(alpha); return PC_ERR_MEMORY; }
    for (size_t i = 0; i < n; i++) {
        uint8_t a = (uint8_t)pc_clampi((int)(alpha[i] * 135.0f + 0.5f), 0, 255);
        ov->pixels[i * 4 + 0] = 255;
        ov->pixels[i * 4 + 1] = 64;
        ov->pixels[i * 4 + 2] = 64;
        ov->pixels[i * 4 + 3] = a;
    }
    free(alpha);
    *out_overlay = ov;
    return PC_OK;
}

/* ============================================================================
 * AI Lens Blur / Bokeh (Depth Anything V2 + Golden-Angle Disk CoC)
 * ============================================================================ */

typedef struct pc_bokeh_ctx {
    const float *src;
    float *dst;
    const float *depth;
    int w, h;
    float focus_d;
    float focus_range;
    float max_rad;
    float bokeh_boost;
} pc_bokeh_ctx_t;

static void pc_lens_blur_rows(int y0, int y1, void *arg) {
    pc_bokeh_ctx_t *ctx = (pc_bokeh_ctx_t *)arg;
    int w = ctx->w, h = ctx->h;
    const float *src = ctx->src;
    const float *depth = ctx->depth;
    const float golden = 2.39996323f;
    const int taps = 20;

    for (int y = y0; y < y1; y++) {
        float *drow = ctx->dst + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            size_t idx = (size_t)y * (size_t)w + (size_t)x;
            float d0 = depth[idx];
            float coc = fmaxf(0.0f, fabsf(d0 - ctx->focus_d) - ctx->focus_range);
            float r_pix = pc_clampf(coc * ctx->max_rad * 2.2f, 0.0f, ctx->max_rad);
            if (r_pix < 0.75f) {
                memcpy(drow + (size_t)x * 4, src + idx * 4, 4 * sizeof(float));
                continue;
            }
            float sr = 0, sg = 0, sb = 0, wsum = 0;
            float c0r = src[idx * 4 + 0], c0g = src[idx * 4 + 1], c0b = src[idx * 4 + 2];
            sr += c0r; sg += c0g; sb += c0b; wsum += 1.0f;

            for (int k = 1; k <= taps; k++) {
                float frac = sqrtf((float)k / (float)taps);
                float ang = (float)k * golden;
                int sx = pc_clampi((int)lroundf((float)x + cosf(ang) * r_pix * frac), 0, w - 1);
                int sy = pc_clampi((int)lroundf((float)y + sinf(ang) * r_pix * frac), 0, h - 1);
                size_t si = (size_t)sy * (size_t)w + (size_t)sx;
                float sd = depth[si];
                /* Protect sharp foreground subject from background bleed */
                float leak_w = (sd > d0 + 0.14f && d0 < ctx->focus_d) ? 0.12f : 1.0f;
                float pr = src[si * 4 + 0], pg = src[si * 4 + 1], pb = src[si * 4 + 2];
                float lv = pc_luma(pr, pg, pb);
                float bk = 1.0f + ctx->bokeh_boost * pc_smoothstep(0.65f, 1.0f, lv) * 2.5f;
                float wt = leak_w * bk;
                sr += pr * wt; sg += pg * wt; sb += pb * wt;
                wsum += wt;
            }
            drow[(size_t)x * 4 + 0] = sr / wsum;
            drow[(size_t)x * 4 + 1] = sg / wsum;
            drow[(size_t)x * 4 + 2] = sb / wsum;
            drow[(size_t)x * 4 + 3] = 1.0f;
        }
    }
}

void pc_apply_lens_blur_in_place(pc_image_t *img, const pc_edit_params_t *p) {
    if (!img || !img->pixels || !p || p->lens_blur_amount <= 0.01f) return;
    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;

    float *depth = (float *)malloc(n * sizeof(float));
    if (!depth) return;
    if (!pc_ai_has_depth_model() || pc_ai_predict_depth(img, depth, w, h) != PC_OK) {
        /* Graceful radial focus fallback when Depth Anything V2 isn't available */
        float fx = p->lens_blur_focus_x, fy = p->lens_blur_focus_y;
        for (int y = 0; y < h; y++) {
            float dy = ((float)y + 0.5f) / (float)h - fy;
            for (int x = 0; x < w; x++) {
                float dx = ((float)x + 0.5f) / (float)w - fx;
                float dist = sqrtf(dx * dx + dy * dy);
                depth[(size_t)y * (size_t)w + (size_t)x] = pc_clampf(1.0f - dist * 1.4f, 0.0f, 1.0f);
            }
        }
    }

    float focus_d = p->lens_blur_focus_depth;
    if (focus_d < 0.0f) {
        int fx = pc_clampi((int)(p->lens_blur_focus_x * (float)(w - 1) + 0.5f), 0, w - 1);
        int fy = pc_clampi((int)(p->lens_blur_focus_y * (float)(h - 1) + 0.5f), 0, h - 1);
        focus_d = depth[(size_t)fy * (size_t)w + (size_t)fx];
    }

    float *src_copy = (float *)malloc(n * 4 * sizeof(float));
    if (!src_copy) { free(depth); return; }
    memcpy(src_copy, img->pixels, n * 4 * sizeof(float));

    float min_dim = (float)(w < h ? w : h);
    pc_bokeh_ctx_t bctx = {
        src_copy, img->pixels, depth, w, h,
        pc_clampf(focus_d, 0.0f, 1.0f),
        pc_clampf(p->lens_blur_focus_range / 100.0f * 0.45f, 0.02f, 0.5f),
        pc_clampf((p->lens_blur_amount / 100.0f) * min_dim * 0.026f, 1.0f, 34.0f),
        pc_clampf(p->lens_blur_bokeh_boost / 100.0f, 0.0f, 1.0f)
    };
    pc_parallel_rows(h, pc_lens_blur_rows, &bctx);

    free(src_copy);
    free(depth);
}

/* ============================================================================
 * GenErase Object Removal (LaMa ONNX with MI-GAN fallback)
 * ============================================================================ */

void pc_apply_gen_erase_in_place(pc_image_t *img, const pc_edit_params_t *p) {
    if (!img || !img->pixels || !p) return;
    int sc = pc_clampi(p->erase_stroke_count, 0, PC_MAX_ERASE_STROKES);
    if (sc <= 0) return;

    int w = img->width, h = img->height;
    float min_dim = (float)(w < h ? w : h);

    int bx0 = w, by0 = h, bx1 = -1, by1 = -1;
    for (int i = 0; i < sc; i++) {
        const pc_erase_stroke_t *s = &p->erase_strokes[i];
        float cx = s->x * (float)w, cy = s->y * (float)h;
        float r = fmaxf(4.0f, s->radius * min_dim);
        int x0 = pc_clampi((int)floorf(cx - r), 0, w - 1);
        int x1 = pc_clampi((int)ceilf(cx + r), 0, w - 1);
        int y0 = pc_clampi((int)floorf(cy - r), 0, h - 1);
        int y1 = pc_clampi((int)ceilf(cy + r), 0, h - 1);
        if (x0 < bx0) bx0 = x0;
        if (y0 < by0) by0 = y0;
        if (x1 > bx1) bx1 = x1;
        if (y1 > by1) by1 = y1;
    }
    if (bx1 < bx0 || by1 < by0) return;

    int bw = bx1 - bx0 + 1;
    int bh = by1 - by0 + 1;
    int side = bw > bh ? bw : bh;
    int ctx_side = pc_clampi((int)((float)side * 2.4f), 128, w > h ? w : h);
    int cx_mid = (bx0 + bx1) / 2;
    int cy_mid = (by0 + by1) / 2;
    int cx0 = pc_clampi(cx_mid - ctx_side / 2, 0, w - 1);
    int cy0 = pc_clampi(cy_mid - ctx_side / 2, 0, h - 1);
    int cw = (cx0 + ctx_side <= w) ? ctx_side : (w - cx0);
    int ch = (cy0 + ctx_side <= h) ? ctx_side : (h - cy0);
    if (cw < 16 || ch < 16) return;

    const int S = 512;
    size_t plane = (size_t)S * (size_t)S;
    uint8_t *rgb_chw = (uint8_t *)malloc(plane * 3);
    uint8_t *out_chw = (uint8_t *)malloc(plane * 3);
    uint8_t *mask = (uint8_t *)calloc(plane, 1);
    if (!rgb_chw || !out_chw || !mask) {
        free(rgb_chw); free(out_chw); free(mask);
        return;
    }

    for (int y = 0; y < S; y++) {
        int sy = pc_clampi(cy0 + (int)((float)y / (float)(S - 1) * (float)(ch - 1) + 0.5f), 0, h - 1);
        for (int x = 0; x < S; x++) {
            int sx = pc_clampi(cx0 + (int)((float)x / (float)(S - 1) * (float)(cw - 1) + 0.5f), 0, w - 1);
            const float *px = &img->pixels[((size_t)sy * (size_t)w + (size_t)sx) * 4];
            size_t idx = (size_t)y * (size_t)S + (size_t)x;
            rgb_chw[idx] = (uint8_t)pc_clampi((int)(pc_clampf(px[0], 0, 1) * 255.0f + 0.5f), 0, 255);
            rgb_chw[plane + idx] = (uint8_t)pc_clampi((int)(pc_clampf(px[1], 0, 1) * 255.0f + 0.5f), 0, 255);
            rgb_chw[2 * plane + idx] = (uint8_t)pc_clampi((int)(pc_clampf(px[2], 0, 1) * 255.0f + 0.5f), 0, 255);
        }
    }

    for (int i = 0; i < sc; i++) {
        const pc_erase_stroke_t *s = &p->erase_strokes[i];
        float sx_c = (s->x * (float)w - (float)cx0) / (float)cw * (float)S;
        float sy_c = (s->y * (float)h - (float)cy0) / (float)ch * (float)S;
        float rx = fmaxf(3.0f, s->radius * min_dim / (float)cw * (float)S);
        float ry = fmaxf(3.0f, s->radius * min_dim / (float)ch * (float)S);
        int x0 = pc_clampi((int)floorf(sx_c - rx), 0, S - 1);
        int x1 = pc_clampi((int)ceilf(sx_c + rx), 0, S - 1);
        int y0 = pc_clampi((int)floorf(sy_c - ry), 0, S - 1);
        int y1 = pc_clampi((int)ceilf(sy_c + ry), 0, S - 1);
        for (int y = y0; y <= y1; y++) {
            float dy = ((float)y - sy_c) / ry;
            for (int x = x0; x <= x1; x++) {
                float dx = ((float)x - sx_c) / rx;
                if (dx * dx + dy * dy <= 1.0f) {
                    mask[(size_t)y * (size_t)S + (size_t)x] = 255;
                }
            }
        }
    }

    pc_status_t st = PC_ERR_UNSUPPORTED;
    if (pc_ai_has_lama_model()) {
        st = pc_ai_inpaint_lama_rgb8(rgb_chw, mask, S, S, out_chw);
    }
    if (st != PC_OK && pc_ai_has_inpaint_model()) {
        st = pc_ai_inpaint_rgb8(rgb_chw, mask, S, S, out_chw);
    }
    if (st == PC_OK) {
        float *feather = (float *)malloc(plane * sizeof(float));
        if (feather) {
            for (size_t i = 0; i < plane; i++) feather[i] = mask[i] > 127 ? 1.0f : 0.0f;
            pc_blur_mask_separable(feather, S, S, 4);
            for (int y = cy0; y < cy0 + ch; y++) {
                float fy = (float)(y - cy0) / fmaxf(1.0f, (float)(ch - 1)) * (float)(S - 1);
                int my = pc_clampi((int)(fy + 0.5f), 0, S - 1);
                for (int x = cx0; x < cx0 + cw; x++) {
                    float fx = (float)(x - cx0) / fmaxf(1.0f, (float)(cw - 1)) * (float)(S - 1);
                    int mx = pc_clampi((int)(fx + 0.5f), 0, S - 1);
                    size_t mi = (size_t)my * (size_t)S + (size_t)mx;
                    float wt = pc_clampf(feather[mi] * 1.15f, 0.0f, 1.0f);
                    if (wt <= 1e-3f) continue;
                    float *px = &img->pixels[((size_t)y * (size_t)w + (size_t)x) * 4];
                    float nr = (float)out_chw[mi] / 255.0f;
                    float ng = (float)out_chw[plane + mi] / 255.0f;
                    float nb = (float)out_chw[2 * plane + mi] / 255.0f;
                    px[0] = pc_lerpf(px[0], nr, wt);
                    px[1] = pc_lerpf(px[1], ng, wt);
                    px[2] = pc_lerpf(px[2], nb, wt);
                }
            }
            free(feather);
        }
    }

    free(rgb_chw);
    free(out_chw);
    free(mask);
}
