#include "pc_internal.h"

#include <pthread.h>

/* ============================================================================
 * External AI Alpha Mask Registry (populated by Apple Vision Select Subject)
 * ============================================================================ */

#define PC_MAX_AI_ALPHAS 32

typedef struct pc_ai_alpha_entry {
    int valid;
    uint32_t mask_id;
    int w, h;
    uint64_t last_use;
    uint8_t *alpha;
} pc_ai_alpha_entry_t;

static pthread_mutex_t g_alpha_mu = PTHREAD_MUTEX_INITIALIZER;
static pc_ai_alpha_entry_t g_ai_alphas[PC_MAX_AI_ALPHAS];
static uint64_t g_alpha_clock;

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
    if (slot < 0) {
        slot = 0;
        for (int i = 1; i < PC_MAX_AI_ALPHAS; i++) {
            if (g_ai_alphas[i].last_use < g_ai_alphas[slot].last_use) slot = i;
        }
    }
    free(g_ai_alphas[slot].alpha);
    g_ai_alphas[slot].last_use = ++g_alpha_clock;
    g_ai_alphas[slot].valid = 1;
    g_ai_alphas[slot].mask_id = mask_id;
    g_ai_alphas[slot].w = w;
    g_ai_alphas[slot].h = h;
    g_ai_alphas[slot].alpha = copy;
    pthread_mutex_unlock(&g_alpha_mu);
}

int pc_mask_has_ai_alpha(uint32_t mask_id) {
    int found = 0;
    pthread_mutex_lock(&g_alpha_mu);
    for (int i = 0; i < PC_MAX_AI_ALPHAS && !found; i++) {
        if (g_ai_alphas[i].valid && g_ai_alphas[i].mask_id == mask_id) {
            g_ai_alphas[i].last_use = ++g_alpha_clock; /* about to be rendered: keep it */
            found = 1;
        }
    }
    pthread_mutex_unlock(&g_alpha_mu);
    return found;
}

void pc_mask_clear_ai_alphas(void) {
    pthread_mutex_lock(&g_alpha_mu);
    for (int i = 0; i < PC_MAX_AI_ALPHAS; i++) {
        free(g_ai_alphas[i].alpha);
        memset(&g_ai_alphas[i], 0, sizeof(g_ai_alphas[i]));
    }
    pthread_mutex_unlock(&g_alpha_mu);
}

/* `rect` (x, y, w, h in 0..1) picks a part of the alpha; NULL = all of it */
static int pc_lookup_ai_alpha_rect(uint32_t mask_id, const float *rect, int dst_w, int dst_h, float *out_buf) {
    float rx = rect ? rect[0] : 0.0f, ry = rect ? rect[1] : 0.0f;
    float rw = rect ? rect[2] : 1.0f, rh = rect ? rect[3] : 1.0f;
    pthread_mutex_lock(&g_alpha_mu);
    pc_ai_alpha_entry_t *found = NULL;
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
    found->last_use = ++g_alpha_clock;
    int sw = found->w, sh = found->h;
    const uint8_t *src = found->alpha;
    for (int y = 0; y < dst_h; y++) {
        float sy = (ry + ((float)y + 0.5f) / (float)dst_h * rh) * (float)sh - 0.5f;
        int y0 = pc_clampi((int)floorf(sy), 0, sh - 1);
        int y1 = y0 + 1 < sh ? y0 + 1 : y0;
        float fy = pc_clampf(sy - (float)y0, 0.0f, 1.0f);
        for (int x = 0; x < dst_w; x++) {
            float sx = (rx + ((float)x + 0.5f) / (float)dst_w * rw) * (float)sw - 0.5f;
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

static int pc_lookup_ai_alpha_bilinear(uint32_t mask_id, int dst_w, int dst_h, float *out_buf) {
    return pc_lookup_ai_alpha_rect(mask_id, NULL, dst_w, dst_h, out_buf);
}

int pc_mask_sample_ai_alpha(uint32_t mask_id, int dst_w, int dst_h, float *out_buf) {
    if (mask_id == 0 || !out_buf || dst_w <= 0 || dst_h <= 0) return 0;
    return pc_lookup_ai_alpha_bilinear(mask_id, dst_w, dst_h, out_buf);
}

/* ============================================================================
 * Guided Refinement & Upgraded AI Sky Segmentation (Top-Connected Flood Fill)
 * ============================================================================ */

static void pc_blur_mask_separable(float *mask, int w, int h, int radius);

static void pc_refine_mask_guided(const float *guide_luma, float *alpha, int w, int h, int rad, float eps) {
    if (!guide_luma || !alpha || w < 4 || h < 4 || rad <= 0) return;
    size_t n = (size_t)w * (size_t)h;
    float *refined = (float *)malloc(n * sizeof(float));
    if (!refined) return;
    pc_guided_filter_scalar(guide_luma, alpha, refined, w, h, rad, eps);
    for (size_t i = 0; i < n; i++) {
        alpha[i] = pc_clampf(refined[i], 0.0f, 1.0f);
    }
    free(refined);
}

static void pc_build_guide_luma_rgba(const float *rgba, int w, int h, float *out_luma) {
    size_t n = (size_t)w * (size_t)h;
    for (size_t i = 0; i < n; i++) {
        const float *px = rgba + i * 4;
        out_luma[i] = pc_luma(pc_clampf(px[0], 0.0f, 1.0f),
                              pc_clampf(px[1], 0.0f, 1.0f),
                              pc_clampf(px[2], 0.0f, 1.0f));
    }
}

static void pc_build_guide_luma_from_linear(const float *lin_rgb, int w, int h, float *out_luma) {
    size_t n = (size_t)w * (size_t)h;
    pc_init_fast_luts();
    for (size_t i = 0; i < n; i++) {
        float r, g, b;
        pc_filmic_shoulder_rgb(lin_rgb[i * 3 + 0], lin_rgb[i * 3 + 1], lin_rgb[i * 3 + 2], &r, &g, &b);
        r = pc_linear_to_srgb_fast(r);
        g = pc_linear_to_srgb_fast(g);
        b = pc_linear_to_srgb_fast(b);
        out_luma[i] = pc_luma(r, g, b);
    }
}

static void pc_build_base_luma(const float *guide_luma, int w, int h, const pc_mask_view_t *view, float *out_base) {
    int min_dim = view ? (int)fminf((float)w / view->w, (float)h / view->h) : (w < h ? w : h);
    int rad = pc_clampi(min_dim / 32, 6, 36);
    pc_guided_filter_scalar(guide_luma, guide_luma, out_base, w, h, rad, 0.04f);
}

static pc_image_t *pc_make_srgb_image_from_linear(const float *lin_rgb, int w, int h) {
    pc_image_t *tmp = NULL;
    if (pc_image_create(w, h, &tmp) != PC_OK || !tmp) return NULL;
    pc_init_fast_luts();
    size_t n = (size_t)w * (size_t)h;
    for (size_t i = 0; i < n; i++) {
        float r, g, b;
        pc_filmic_shoulder_rgb(lin_rgb[i * 3 + 0], lin_rgb[i * 3 + 1], lin_rgb[i * 3 + 2], &r, &g, &b);
        tmp->pixels[i * 4 + 0] = pc_linear_to_srgb_fast(r);
        tmp->pixels[i * 4 + 1] = pc_linear_to_srgb_fast(g);
        tmp->pixels[i * 4 + 2] = pc_linear_to_srgb_fast(b);
        tmp->pixels[i * 4 + 3] = 1.0f;
    }
    tmp->is_linear = 0;
    return tmp;
}

void pc_compute_sky_mask_rgba(const float *rgba, const float *guide_luma, const float *base_luma,
                              const float *opt_depth, int w, int h, float *out_alpha) {
    size_t n = (size_t)w * (size_t)h;
    float min_dim = (float)(w < h ? w : h);

    for (int y = 0; y < h; y++) {
        float ny = ((float)y + 0.5f) / (float)h;
        float y_prior = 1.0f - pc_smoothstep(0.42f, 0.85f, ny);
        for (int x = 0; x < w; x++) {
            size_t idx = (size_t)y * (size_t)w + (size_t)x;
            const float *px = rgba + idx * 4;
            float r = pc_clampf(px[0], 0.0f, 1.0f);
            float g = pc_clampf(px[1], 0.0f, 1.0f);
            float b = pc_clampf(px[2], 0.0f, 1.0f);
            float lv = guide_luma ? guide_luma[idx] : pc_luma(r, g, b);
            float blue_dom = pc_clampf((b - r * 0.72f) * 2.8f, 0.0f, 1.0f);
            float warm_sky = pc_smoothstep(0.42f, 0.85f, lv) * (1.0f - pc_smoothstep(0.18f, 0.55f, g - fminf(r, b)));
            float not_foliage = 1.0f - pc_smoothstep(0.06f, 0.22f, g - fmaxf(r, b));
            float smooth_w = base_luma ? (1.0f - pc_smoothstep(0.05f, 0.18f, fabsf(lv - base_luma[idx]))) : 1.0f;
            float depth_w = opt_depth ? (1.0f - pc_smoothstep(0.18f, 0.52f, opt_depth[idx])) : 1.0f;
            float sky = y_prior * depth_w * not_foliage * fmaxf(blue_dom, warm_sky * (0.70f + 0.30f * smooth_w));
            out_alpha[idx] = pc_clampf(sky, 0.0f, 1.0f);
        }
    }

    /* Top-border connected component BFS on a compact grid (rejects bright non-sky objects at bottom) */
    int gw = w < 128 ? w : 128;
    int gh = h < 128 ? h : 128;
    if (gw >= 4 && gh >= 4) {
        size_t gn = (size_t)gw * (size_t)gh;
        float *gscore = (float *)calloc(gn, sizeof(float));
        uint8_t *vis = (uint8_t *)calloc(gn, 1);
        int *queue = (int *)malloc(gn * sizeof(int));
        float *conn = (float *)calloc(gn, sizeof(float));
        if (gscore && vis && queue && conn) {
            for (int gy = 0; gy < gh; gy++) {
                int sy0 = (gy * h) / gh;
                int sy1 = ((gy + 1) * h) / gh;
                if (sy1 <= sy0) sy1 = sy0 + 1;
                for (int gx = 0; gx < gw; gx++) {
                    int sx0 = (gx * w) / gw;
                    int sx1 = ((gx + 1) * w) / gw;
                    if (sx1 <= sx0) sx1 = sx0 + 1;
                    float sum = 0.0f, mx = 0.0f;
                    int cnt = 0;
                    for (int sy = sy0; sy < sy1; sy++) {
                        const float *ar = out_alpha + (size_t)sy * (size_t)w;
                        for (int sx = sx0; sx < sx1; sx++) {
                            float v = ar[sx];
                            sum += v;
                            if (v > mx) mx = v;
                            cnt++;
                        }
                    }
                    float avg = cnt > 0 ? (sum / (float)cnt) : 0.0f;
                    gscore[(size_t)gy * (size_t)gw + (size_t)gx] = 0.65f * avg + 0.35f * mx;
                }
            }

            int qhead = 0, qtail = 0;
            int seed_rows = gh > 2 ? 2 : gh;
            for (int gy = 0; gy < seed_rows; gy++) {
                for (int gx = 0; gx < gw; gx++) {
                    size_t gi = (size_t)gy * (size_t)gw + (size_t)gx;
                    if (!vis[gi] && gscore[gi] >= 0.30f) {
                        vis[gi] = 1;
                        queue[qtail++] = (int)gi;
                    }
                }
            }
            while (qhead < qtail) {
                int cur = queue[qhead++];
                int cx = cur % gw, cy = cur / gw;
                conn[cur] = 1.0f;
                const int dx[4] = {-1, 1, 0, 0};
                const int dy[4] = {0, 0, -1, 1};
                for (int d = 0; d < 4; d++) {
                    int nx = cx + dx[d], ny = cy + dy[d];
                    if (nx < 0 || nx >= gw || ny < 0 || ny >= gh) continue;
                    size_t ni = (size_t)ny * (size_t)gw + (size_t)nx;
                    if (!vis[ni] && gscore[ni] >= 0.22f) {
                        vis[ni] = 1;
                        queue[qtail++] = (int)ni;
                    }
                }
            }

            /* Apply slight 1-cell dilation so thin branches don't pinch sky patches off */
            if (qtail > 0) {
                float *conn_dil = (float *)calloc(gn, sizeof(float));
                if (conn_dil) {
                    for (int gy = 0; gy < gh; gy++) {
                        for (int gx = 0; gx < gw; gx++) {
                            float mv = 0.0f;
                            for (int oy = -1; oy <= 1; oy++) {
                                int ny = pc_clampi(gy + oy, 0, gh - 1);
                                for (int ox = -1; ox <= 1; ox++) {
                                    int nx = pc_clampi(gx + ox, 0, gw - 1);
                                    float v = conn[(size_t)ny * (size_t)gw + (size_t)nx];
                                    if (v > mv) mv = v;
                                }
                            }
                            conn_dil[(size_t)gy * (size_t)gw + (size_t)gx] = mv;
                        }
                    }
                    for (int y = 0; y < h; y++) {
                        float fy = ((float)y + 0.5f) / (float)h * (float)gh - 0.5f;
                        int y0 = pc_clampi((int)floorf(fy), 0, gh - 1);
                        int y1 = y0 + 1 < gh ? y0 + 1 : y0;
                        float ty = pc_clampf(fy - (float)y0, 0.0f, 1.0f);
                        for (int x = 0; x < w; x++) {
                            float fx = ((float)x + 0.5f) / (float)w * (float)gw - 0.5f;
                            int x0 = pc_clampi((int)floorf(fx), 0, gw - 1);
                            int x1 = x0 + 1 < gw ? x0 + 1 : x0;
                            float tx = pc_clampf(fx - (float)x0, 0.0f, 1.0f);
                            float v00 = conn_dil[(size_t)y0 * (size_t)gw + (size_t)x0];
                            float v10 = conn_dil[(size_t)y0 * (size_t)gw + (size_t)x1];
                            float v01 = conn_dil[(size_t)y1 * (size_t)gw + (size_t)x0];
                            float v11 = conn_dil[(size_t)y1 * (size_t)gw + (size_t)x1];
                            float cw = pc_lerpf(pc_lerpf(v00, v10, tx), pc_lerpf(v01, v11, tx), ty);
                            out_alpha[(size_t)y * (size_t)w + (size_t)x] *= cw;
                        }
                    }
                    free(conn_dil);
                }
            } else {
                /* No top-connected sky found */
                memset(out_alpha, 0, n * sizeof(float));
            }
        }
        free(gscore);
        free(vis);
        free(queue);
        free(conn);
    }

    if (guide_luma) {
        pc_refine_mask_guided(guide_luma, out_alpha, w, h, pc_clampi((int)(min_dim / 90.0f), 3, 18), 0.002f);
    } else {
        pc_blur_mask_separable(out_alpha, w, h, pc_clampi((int)(min_dim * 0.008f), 1, 6));
    }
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

/* The subject alpha covers the whole photo: put it through the photo's own rotation, crop and lens
 * correction so that it lines up with the image being masked. */
static int pc_subject_alpha(uint32_t mask_id, const pc_edit_params_t *p, int w, int h, float *out_alpha) {
    int aw = 0, ah = 0;
    pthread_mutex_lock(&g_alpha_mu);
    for (int i = 0; i < PC_MAX_AI_ALPHAS; i++) {
        if (g_ai_alphas[i].valid && g_ai_alphas[i].mask_id == mask_id) {
            aw = g_ai_alphas[i].w; ah = g_ai_alphas[i].h;
            break;
        }
    }
    pthread_mutex_unlock(&g_alpha_mu);
    if (aw <= 0 || ah <= 0) return 0;
    if (!pc_params_have_geometry(p) || aw < 8 || ah < 8) {
        return pc_lookup_ai_alpha_bilinear(mask_id, w, h, out_alpha);
    }

    int done = 0;
    size_t n = (size_t)aw * (size_t)ah;
    float *plane = (float *)malloc(n * sizeof(float));
    pc_edit_params_t *gp = (pc_edit_params_t *)malloc(sizeof(*gp));
    pc_image_t *flat = NULL, *moved = NULL;
    if (plane && gp && pc_image_create(aw, ah, &flat) == PC_OK &&
        pc_lookup_ai_alpha_bilinear(mask_id, aw, ah, plane)) {
        for (size_t i = 0; i < n; i++) {
            flat->pixels[i * 4 + 0] = flat->pixels[i * 4 + 1] = flat->pixels[i * 4 + 2] = plane[i];
            flat->pixels[i * 4 + 3] = 1.0f;
        }
        flat->is_linear = 1;
        *gp = *p;
        gp->optics_profile_k1 = gp->optics_profile_k2 = gp->optics_profile_k3 = 0.0f;
        if (pc_image_apply_geometry_only(flat, gp, 1, &moved) == PC_OK && moved) {
            for (int y = 0; y < h; y++) {
                float sy = pc_clampf(((float)y + 0.5f) / (float)h * (float)moved->height - 0.5f, 0.0f, (float)(moved->height - 1));
                int y0 = (int)sy, y1 = y0 + 1 < moved->height ? y0 + 1 : y0;
                float fy = sy - (float)y0;
                const float *r0 = moved->pixels + (size_t)y0 * (size_t)moved->width * 4;
                const float *r1 = moved->pixels + (size_t)y1 * (size_t)moved->width * 4;
                for (int x = 0; x < w; x++) {
                    float sx = pc_clampf(((float)x + 0.5f) / (float)w * (float)moved->width - 0.5f, 0.0f, (float)(moved->width - 1));
                    int x0 = (int)sx, x1 = x0 + 1 < moved->width ? x0 + 1 : x0;
                    float fx = sx - (float)x0;
                    /* green: the channel without lateral colour correction */
                    float top = r0[x0 * 4 + 1] + (r0[x1 * 4 + 1] - r0[x0 * 4 + 1]) * fx;
                    float bot = r1[x0 * 4 + 1] + (r1[x1 * 4 + 1] - r1[x0 * 4 + 1]) * fx;
                    out_alpha[(size_t)y * (size_t)w + (size_t)x] = pc_clampf(top + (bot - top) * fy, 0.0f, 1.0f);
                }
            }
            done = 1;
        }
    }
    pc_image_free(flat);
    pc_image_free(moved);
    free(gp);
    free(plane);
    return done;
}

pc_mask_radial_t pc_mask_radial_of(const pc_mask_layer_t *m) {
    int placed = m->x0 != 0.0f || m->y0 != 0.0f;
    pc_mask_radial_t e = {
        placed ? m->x0 : 0.5f, placed ? m->y0 : 0.5f,
        m->rx > 0.005f ? m->rx : 0.35f, m->ry > 0.005f ? m->ry : 0.35f, m->angle
    };
    return e;
}

int pc_mask_needs_frame(const pc_mask_layer_t *m) {
    return m->enabled && (m->type == PC_MASK_AI_SKY || m->type == PC_MASK_AI_DEPTH);
}

int pc_masks_need_frame(const pc_edit_params_t *p) {
    if (!p || !(p->enabled_tools & PC_TOOL_MASKS)) return 0;
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < mcnt; i++) if (pc_mask_needs_frame(&p->masks[i])) return 1;
    return 0;
}

/* Cut the detail out of a mask that was found on the whole frame */
static void pc_sample_frame_alpha(const float *src, int sw, int sh, const pc_mask_view_t *v, int w, int h, float *out) {
    for (int y = 0; y < h; y++) {
        float sy = pc_clampf((v->y + ((float)y + 0.5f) / (float)h * v->h) * (float)sh - 0.5f, 0.0f, (float)(sh - 1));
        int y0 = (int)sy, y1 = y0 + 1 < sh ? y0 + 1 : y0;
        float fy = sy - (float)y0;
        const float *r0 = src + (size_t)y0 * (size_t)sw, *r1 = src + (size_t)y1 * (size_t)sw;
        for (int x = 0; x < w; x++) {
            float sx = pc_clampf((v->x + ((float)x + 0.5f) / (float)w * v->w) * (float)sw - 0.5f, 0.0f, (float)(sw - 1));
            int x0 = (int)sx, x1 = x0 + 1 < sw ? x0 + 1 : x0;
            float fx = sx - (float)x0;
            out[(size_t)y * (size_t)w + (size_t)x] =
                pc_lerpf(pc_lerpf(r0[x0], r0[x1], fx), pc_lerpf(r1[x0], r1[x1], fx), fy);
        }
    }
}

static void pc_rasterize_single_mask(const pc_image_t *img,
                                     const pc_edit_params_t *p,
                                     const pc_mask_layer_t *m,
                                     const float *guide_luma,
                                     const float *base_luma,
                                     const float *opt_depth,
                                     const pc_mask_view_t *view,
                                     float *out_alpha) {
    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    memset(out_alpha, 0, n * sizeof(float));

    /* Size of the whole frame at this scale, and where this image starts in it */
    float fw = view ? (float)w / view->w : (float)w;
    float fh = view ? (float)h / view->h : (float)h;
    float ox = view ? view->x * fw : 0.0f;
    float oy = view ? view->y * fh : 0.0f;

    if (view && pc_mask_needs_frame(m)) {
        const float *whole = view->frame ? view->frame->alphas[m - p->masks] : NULL;
        if (whole) pc_sample_frame_alpha(whole, view->frame->w, view->frame->h, view, w, h, out_alpha);
        return;
    }

    float min_dim = fminf(fw, fh);
    float feather_n = pc_clampf(m->feather / 100.0f, 0.0f, 1.0f);

    switch (m->type) {
        case PC_MASK_BRUSH: {
            int sc = pc_clampi(m->stroke_count, 0, PC_MAX_MASK_STROKES);
            for (int i = 0; i < sc; i++) {
                const pc_mask_stroke_t *s = &m->strokes[i];
                float cx = s->x * fw - ox;
                float cy = s->y * fh - oy;
                float rad = fmaxf(2.0f, s->radius * min_dim);
                if (cx + rad < 0.0f || cy + rad < 0.0f || cx - rad > (float)w || cy - rad > (float)h) continue;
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
                float ny = ((float)y + 0.5f + oy) / fh;
                for (int x = 0; x < w; x++) {
                    float nx = ((float)x + 0.5f + ox) / fw;
                    float t = ((nx - m->x0) * dx + (ny - m->y0) * dy) / len2;
                    out_alpha[(size_t)y * (size_t)w + (size_t)x] = 1.0f - pc_smoothstep(0.0f, 1.0f, t);
                }
            }
            break;
        }
        case PC_MASK_RADIAL: {
            pc_mask_radial_t e = pc_mask_radial_of(m);
            float rad = e.angle * (3.14159265f / 180.0f);
            float ca = cosf(rad), sa = sinf(rad);
            float ax = 1.0f / (e.rx * fw), ay = 1.0f / (e.ry * fh);
            float inner = 1.0f - fmaxf(0.08f, feather_n);
            for (int y = 0; y < h; y++) {
                float py = (float)y + 0.5f + oy - e.cy * fh;
                for (int x = 0; x < w; x++) {
                    float px = (float)x + 0.5f + ox - e.cx * fw;
                    float dx = (px * ca + py * sa) * ax;
                    float dy = (py * ca - px * sa) * ay;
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
            const int use_base = (m->luma_use_base != 0 && base_luma != NULL);
            for (size_t i = 0; i < n; i++) {
                float lv;
                if (use_base) {
                    lv = base_luma[i];
                } else if (guide_luma) {
                    lv = guide_luma[i];
                } else {
                    const float *px = img->pixels + i * 4;
                    lv = pc_luma(px[0], px[1], px[2]);
                }
                float lo = (rmin <= 1e-4f) ? 1.0f : pc_smoothstep(rmin - fall, rmin + fall * 0.25f, lv);
                float hi = (rmax >= 0.9999f) ? 1.0f : (1.0f - pc_smoothstep(rmax - fall * 0.25f, rmax + fall, lv));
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
            const float part[4] = { view ? view->px : 0.0f, view ? view->py : 0.0f,
                                    view ? view->pw : 1.0f, view ? view->ph : 1.0f };
            if (!(view ? pc_lookup_ai_alpha_rect(m->id, part, w, h, out_alpha)
                       : pc_subject_alpha(m->id, p, w, h, out_alpha))) {
                /* Fallback soft center-weighted oval if Vision alpha wasn't uploaded yet */
                for (int y = 0; y < h; y++) {
                    float dy = (((float)y + 0.5f + oy) / fh - 0.5f) / 0.42f;
                    for (int x = 0; x < w; x++) {
                        float dx = (((float)x + 0.5f + ox) / fw - 0.5f) / 0.34f;
                        out_alpha[(size_t)y * (size_t)w + (size_t)x] = 1.0f - pc_smoothstep(0.55f, 1.0f, sqrtf(dx * dx + dy * dy));
                    }
                }
            }
            break;
        }
        case PC_MASK_AI_SKY: {
            pc_compute_sky_mask_rgba(img->pixels, guide_luma, base_luma, opt_depth, w, h, out_alpha);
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
                    float lo = (rmin <= 1e-4f) ? 1.0f : pc_smoothstep(rmin - fall, rmin + fall * 0.25f, d);
                    float hi = (rmax >= 0.9999f) ? 1.0f : (1.0f - pc_smoothstep(rmax - fall * 0.25f, rmax + fall, d));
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
        int rad = pc_clampi((int)(min_dim * (0.006f + feather_n * 0.016f)), 2, 24);
        float eps = 0.0015f + feather_n * 0.012f;
        if (guide_luma && w >= 4 && h >= 4) {
            pc_refine_mask_guided(guide_luma, out_alpha, w, h, rad, eps);
        } else {
            pc_blur_mask_separable(out_alpha, w, h, pc_clampi(rad, 1, 10));
        }
    }
}

void pc_mask_cache_free(pc_mask_cache_t *cache) {
    if (!cache) return;
    for (int i = 0; i < PC_MAX_MASKS; i++) {
        free(cache->alphas[i]);
        cache->alphas[i] = NULL;
    }
    free(cache->guide_luma);
    free(cache->base_luma);
    free(cache->depth);
    memset(cache, 0, sizeof(*cache));
}

int pc_masks_have_linear_ops(const pc_edit_params_t *p) {
    if (!p || !(p->enabled_tools & PC_TOOL_MASKS)) return 0;
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        if (!m->enabled || m->opacity <= 1e-4f) continue;
        if (fabsf(m->exposure) > 1e-4f || fabsf(m->highlights) > 1e-4f ||
            fabsf(m->shadows) > 1e-4f || fabsf(m->temperature) > 1e-4f ||
            fabsf(m->tint) > 1e-4f) {
            return 1;
        }
    }
    return 0;
}

int pc_masks_have_display_ops(const pc_edit_params_t *p) {
    if (!p || !(p->enabled_tools & PC_TOOL_MASKS)) return 0;
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        if (!m->enabled || m->opacity <= 1e-4f) continue;
        if (fabsf(m->contrast) > 1e-4f || fabsf(m->whites) > 1e-4f ||
            fabsf(m->blacks) > 1e-4f || m->dehaze > 1e-4f ||
            fabsf(m->saturation) > 1e-4f || fabsf(m->vibrance) > 1e-4f ||
            fabsf(m->structure) > 1e-4f || m->sharpen > 1e-4f ||
            m->denoise > 1e-4f) {
            return 1;
        }
    }
    return 0;
}

/* Only the masks that need the whole frame, each on its own: the detail combines them with its other layers */
void pc_masks_render_frame(const pc_image_t *img, const pc_edit_params_t *p, pc_mask_cache_t *cache) {
    if (!img || !img->pixels || !p || !cache || !pc_masks_need_frame(p)) return;
    pc_mask_cache_free(cache);
    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    float *guide = (float *)malloc(n * sizeof(float));
    float *base = (float *)malloc(n * sizeof(float));
    float *depth = pc_ai_has_depth_model() ? (float *)malloc(n * sizeof(float)) : NULL;
    if (guide && base) {
        pc_build_guide_luma_rgba(img->pixels, w, h, guide);
        pc_build_base_luma(guide, w, h, NULL, base);
        if (depth && pc_ai_predict_depth(img, depth, w, h) != PC_OK) { free(depth); depth = NULL; }
        cache->w = w;
        cache->h = h;
        cache->count = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
        for (int i = 0; i < cache->count; i++) {
            if (!pc_mask_needs_frame(&p->masks[i])) continue;
            cache->alphas[i] = (float *)malloc(n * sizeof(float));
            if (cache->alphas[i]) {
                pc_rasterize_single_mask(img, p, &p->masks[i], guide, base, depth, NULL, cache->alphas[i]);
            }
        }
    }
    free(depth);
    free(base);
    free(guide);
}

void pc_masks_render_frame_from_linear(const float *lin_rgb, int w, int h, const pc_edit_params_t *p, pc_mask_cache_t *cache) {
    pc_image_t *srgb_view = pc_make_srgb_image_from_linear(lin_rgb, w, h);
    pc_masks_render_frame(srgb_view, p, cache);
    pc_image_free(srgb_view);
}

void pc_masks_prepare_from_linear(const float *lin_rgb, int w, int h, int is_linear_src,
                                  const pc_edit_params_t *p, const pc_mask_view_t *view, pc_mask_cache_t *cache) {
    (void)is_linear_src;
    if (!lin_rgb || !p || !cache || w <= 0 || h <= 0) return;
    pc_mask_cache_free(cache);
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    if (mcnt <= 0 || !(p->enabled_tools & PC_TOOL_MASKS)) return;

    size_t n = (size_t)w * (size_t)h;
    cache->w = w;
    cache->h = h;
    cache->count = mcnt;

    pc_image_t *srgb_view = pc_make_srgb_image_from_linear(lin_rgb, w, h);
    if (!srgb_view) { pc_mask_cache_free(cache); return; }

    cache->guide_luma = (float *)malloc(n * sizeof(float));
    if (cache->guide_luma) {
        pc_build_guide_luma_from_linear(lin_rgb, w, h, cache->guide_luma);
    }

    int need_depth = 0, need_base = 0;
    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        if (!m->enabled) continue;
        if (m->type == PC_MASK_AI_DEPTH || m->type == PC_MASK_AI_SKY) need_depth = 1;
        if (m->type == PC_MASK_AI_SKY || (m->type == PC_MASK_LUMA_RANGE && m->luma_use_base)) need_base = 1;
    }

    if (need_base && cache->guide_luma) {
        cache->base_luma = (float *)malloc(n * sizeof(float));
        if (cache->base_luma) {
            pc_build_base_luma(cache->guide_luma, w, h, view, cache->base_luma);
        }
    }

    if (need_depth && !view && pc_ai_has_depth_model()) {
        cache->depth = (float *)malloc(n * sizeof(float));
        if (cache->depth && pc_ai_predict_depth(srgb_view, cache->depth, w, h) != PC_OK) {
            free(cache->depth);
            cache->depth = NULL;
        }
    }

    float *prev_alpha = NULL;
    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        if (!m->enabled) continue;
        float *cur = (float *)malloc(n * sizeof(float));
        if (!cur) break;
        pc_rasterize_single_mask(srgb_view, p, m, cache->guide_luma, cache->base_luma, cache->depth, view, cur);
        if (prev_alpha && m->combine_op == PC_MASK_OP_SUBTRACT) {
            for (size_t k = 0; k < n; k++) cur[k] = pc_clampf(prev_alpha[k] - cur[k], 0.0f, 1.0f);
        } else if (prev_alpha && m->combine_op == PC_MASK_OP_INTERSECT) {
            for (size_t k = 0; k < n; k++) cur[k] = prev_alpha[k] * cur[k];
        }
        cache->alphas[i] = cur;
        prev_alpha = cur;
    }

    pc_image_free(srgb_view);
}

typedef struct pc_mask_lin_ctx {
    float *lin_rgb;
    int w, h;
    int is_linear_src;
    const pc_mask_layer_t *m;
    const float *alpha;
    const float *tone_logY;
    const float *tone_base;
    float wb_m[9];
    float exp_mult;
} pc_mask_lin_ctx_t;

static void pc_mask_linear_rows(int y0, int y1, void *arg) {
    pc_mask_lin_ctx_t *ctx = (pc_mask_lin_ctx_t *)arg;
    int w = ctx->w;
    const pc_mask_layer_t *m = ctx->m;
    float opac = pc_clampf(m->opacity / 100.0f, 0.0f, 1.0f);
    float exp_m = ctx->exp_mult;
    float hi_n = m->highlights / 100.0f;
    float sh_n = m->shadows / 100.0f;
    int use_wb = fabsf(m->temperature) > 0.01f || fabsf(m->tint) > 0.01f;
    int use_tone = (fabsf(hi_n) > 1e-4f || fabsf(sh_n) > 1e-4f);

    for (int y = y0; y < y1; y++) {
        size_t row_off = (size_t)y * (size_t)w;
        float *lrow = ctx->lin_rgb + row_off * 3;
        const float *arow = ctx->alpha + row_off;
        for (int x = 0; x < w; x++) {
            float wt = arow[x] * opac;
            if (wt <= 1e-4f) continue;
            size_t pi = row_off + (size_t)x;
            float r0 = fmaxf(0.0f, lrow[x * 3 + 0]);
            float g0 = fmaxf(0.0f, lrow[x * 3 + 1]);
            float b0 = fmaxf(0.0f, lrow[x * 3 + 2]);
            float r = r0, g = g0, b = b0;

            if (use_wb) {
                const float *bm = ctx->wb_m;
                float tr = bm[0] * r + bm[1] * g + bm[2] * b;
                float tg = bm[3] * r + bm[4] * g + bm[5] * b;
                float tb = bm[6] * r + bm[7] * g + bm[8] * b;
                r = fmaxf(0.0f, tr);
                g = fmaxf(0.0f, tg);
                b = fmaxf(0.0f, tb);
            }
            if (exp_m != 1.0f) {
                r *= exp_m;
                g *= exp_m;
                b *= exp_m;
            }
            if (use_tone) {
                float y_lin = pc_luma(r, g, b);
                float ly = ctx->tone_logY ? ctx->tone_logY[pi] : log2f(fmaxf(y_lin, 1e-4f));
                float base_ly = ctx->tone_base ? ctx->tone_base[pi] : ly;
                float detail = ly - base_ly;

                float w_hi = pc_smoothstep(-1.45f, 0.55f, base_ly);
                float taper = 1.0f;
                if (!ctx->is_linear_src && hi_n < 0.0f) {
                    taper = 1.0f - 0.30f * pc_smoothstep(0.88f, 1.0f, y_lin);
                }
                float delta_hi = hi_n * 1.55f * w_hi * taper;
                float detail_boost = (hi_n < 0.0f) ? (detail * 0.20f * (-hi_n) * w_hi) : 0.0f;

                float w_sh = (1.0f - pc_smoothstep(-5.8f, -1.35f, base_ly))
                           * pc_smoothstep(0.0002f, 0.006f, y_lin);
                float delta_sh = sh_n * 2.15f * w_sh;

                float gain = pc_clampf(exp2f(delta_hi + delta_sh + detail_boost), 0.12f, 8.0f);
                r *= gain;
                g *= gain;
                b *= gain;

                if (sh_n > 0.0f) {
                    float y_new = pc_luma(r, g, b);
                    float sat_keep = 1.0f - 0.08f * sh_n * w_sh;
                    r = fmaxf(0.0f, pc_lerpf(y_new, r, sat_keep));
                    g = fmaxf(0.0f, pc_lerpf(y_new, g, sat_keep));
                    b = fmaxf(0.0f, pc_lerpf(y_new, b, sat_keep));
                }
            }

            lrow[x * 3 + 0] = fmaxf(0.0f, pc_lerpf(r0, r, wt));
            lrow[x * 3 + 1] = fmaxf(0.0f, pc_lerpf(g0, g, wt));
            lrow[x * 3 + 2] = fmaxf(0.0f, pc_lerpf(b0, b, wt));
        }
    }
}

void pc_apply_masks_linear_in_place(float *lin_rgb, int w, int h, int is_linear_src,
                                    const float *tone_logY, const float *tone_base,
                                    const pc_edit_params_t *p, const pc_mask_cache_t *cache) {
    if (!lin_rgb || !p || !cache || cache->w != w || cache->h != h) return;
    if (!(p->enabled_tools & PC_TOOL_MASKS)) return;
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    if (mcnt > cache->count) mcnt = cache->count;

    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        const float *alpha = cache->alphas[i];
        if (!m->enabled || !alpha || m->opacity <= 1e-4f) continue;
        int any_lin = fabsf(m->exposure) > 1e-4f || fabsf(m->highlights) > 1e-4f ||
                      fabsf(m->shadows) > 1e-4f || fabsf(m->temperature) > 1e-4f ||
                      fabsf(m->tint) > 1e-4f;
        if (!any_lin) continue;

        pc_mask_lin_ctx_t lctx;
        lctx.lin_rgb = lin_rgb;
        lctx.w = w;
        lctx.h = h;
        lctx.is_linear_src = is_linear_src;
        lctx.m = m;
        lctx.alpha = alpha;
        lctx.tone_logY = tone_logY;
        lctx.tone_base = tone_base;
        lctx.exp_mult = powf(2.0f, m->exposure);
        pc_bradford_wb_matrix(m->temperature / 100.0f, m->tint / 100.0f, lctx.wb_m);
        pc_parallel_rows(h, pc_mask_linear_rows, &lctx);
    }
}

typedef struct pc_mask_apply_ctx {
    pc_image_t *img;
    const pc_mask_layer_t *m;
    const float *alpha;
    const float *blur_luma;
    int apply_linear_fallback;
    float wb_m[9];
    float exp_mult;
} pc_mask_apply_ctx_t;

static void pc_mask_apply_rows(int y0, int y1, void *arg) {
    pc_mask_apply_ctx_t *ctx = (pc_mask_apply_ctx_t *)arg;
    int w = ctx->img->width;
    const pc_mask_layer_t *m = ctx->m;
    float opac = pc_clampf(m->opacity / 100.0f, 0.0f, 1.0f);
    float con = m->contrast / 100.0f;
    float wh = m->whites / 100.0f;
    float bl = m->blacks / 100.0f;
    float dh = m->dehaze / 100.0f;
    float sat = m->saturation / 100.0f;
    float vib = m->vibrance / 100.0f;
    float struc = (m->structure + m->sharpen * 0.6f) / 100.0f;
    float den = m->denoise / 100.0f;
    float hi = ctx->apply_linear_fallback ? (m->highlights / 100.0f) : 0.0f;
    float sh = ctx->apply_linear_fallback ? (m->shadows / 100.0f) : 0.0f;
    float exp_m = ctx->apply_linear_fallback ? ctx->exp_mult : 1.0f;
    int use_wb = ctx->apply_linear_fallback && (fabsf(m->temperature) > 0.01f || fabsf(m->tint) > 0.01f);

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
            float r = r0, g = g0, b = b0;

            if (exp_m != 1.0f || use_wb) {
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
                r = pc_linear_to_srgb_fast(pc_clampf(lr, 0.0f, 1.0f));
                g = pc_linear_to_srgb_fast(pc_clampf(lg, 0.0f, 1.0f));
                b = pc_linear_to_srgb_fast(pc_clampf(lb, 0.0f, 1.0f));
            }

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
            if (fabsf(bl) > 1e-4f || fabsf(wh) > 1e-4f) {
                float toe = powf(1.0f - pc_clampf(r, 0.0f, 1.0f), 2.2f);
                float shd = powf(pc_clampf(r, 0.0f, 1.0f), 2.2f);
                r = pc_clampf(r + bl * 0.14f * toe + wh * 0.14f * shd, 0.0f, 1.0f);
                toe = powf(1.0f - pc_clampf(g, 0.0f, 1.0f), 2.2f);
                shd = powf(pc_clampf(g, 0.0f, 1.0f), 2.2f);
                g = pc_clampf(g + bl * 0.14f * toe + wh * 0.14f * shd, 0.0f, 1.0f);
                toe = powf(1.0f - pc_clampf(b, 0.0f, 1.0f), 2.2f);
                shd = powf(pc_clampf(b, 0.0f, 1.0f), 2.2f);
                b = pc_clampf(b + bl * 0.14f * toe + wh * 0.14f * shd, 0.0f, 1.0f);
            }
            if (dh > 1e-4f) {
                /* Atmospheric haze reduction: darken veiled mid/highlights, deepen blacks, gently boost chroma */
                float air = 0.90f;
                float k = dh * 0.42f;
                float minc = fminf(r, fminf(g, b));
                float t = pc_clampf(1.0f - k * (minc / air), 0.35f, 1.0f);
                r = pc_clampf((r - air) / t + air, 0.0f, 1.0f);
                g = pc_clampf((g - air) / t + air, 0.0f, 1.0f);
                b = pc_clampf((b - air) / t + air, 0.0f, 1.0f);
                float yl = pc_luma(r, g, b);
                if (ctx->blur_luma) {
                    float ld = (yl - ctx->blur_luma[(size_t)y * (size_t)w + (size_t)x]) * dh * 0.45f;
                    r = pc_clampf(r + ld, 0.0f, 1.0f);
                    g = pc_clampf(g + ld, 0.0f, 1.0f);
                    b = pc_clampf(b + ld, 0.0f, 1.0f);
                }
                float sm = 1.0f + dh * 0.25f;
                r = pc_clampf(yl + (r - yl) * sm, 0.0f, 1.0f);
                g = pc_clampf(yl + (g - yl) * sm, 0.0f, 1.0f);
                b = pc_clampf(yl + (b - yl) * sm, 0.0f, 1.0f);
            }
            if (ctx->blur_luma && (fabsf(struc) > 1e-4f || den > 1e-4f)) {
                float blv = ctx->blur_luma[(size_t)y * (size_t)w + (size_t)x];
                float detail = lv - blv;
                float delta = detail * (struc * 0.75f - den * 0.65f);
                r = pc_clampf(r + delta, 0.0f, 1.0f);
                g = pc_clampf(g + delta, 0.0f, 1.0f);
                b = pc_clampf(b + delta, 0.0f, 1.0f);
            }
            if (fabsf(sat) > 1e-4f || fabsf(vib) > 1e-4f) {
                float lr = pc_srgb_to_linear_fast(r);
                float lg = pc_srgb_to_linear_fast(g);
                float lb = pc_srgb_to_linear_fast(b);
                float L, oa, ob;
                pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                float C = sqrtf(oa * oa + ob * ob);
                float hdeg = atan2f(ob, oa) * (180.0f / 3.14159265f);
                if (hdeg < 0.0f) hdeg += 360.0f;
                float c_new = C;
                if (fabsf(vib) > 1e-4f) {
                    float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));
                    float low_c = 1.0f - pc_clampf(C / 0.28f, 0.0f, 1.0f);
                    c_new *= fmaxf(0.0f, 1.0f + vib * low_c * skin_p * 0.90f);
                }
                if (fabsf(sat) > 1e-4f) {
                    c_new *= fmaxf(0.0f, 1.0f + sat);
                }
                if (C > 1e-6f) {
                    float s = c_new / C;
                    oa *= s;
                    ob *= s;
                }
                pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr);
                g = pc_linear_to_srgb_fast(lg);
                b = pc_linear_to_srgb_fast(lb);
            }
            px[0] = pc_lerpf(r0, r, wt);
            px[1] = pc_lerpf(g0, g, wt);
            px[2] = pc_lerpf(b0, b, wt);
        }
    }
}

static void pc_apply_masks_internal(pc_image_t *img, const pc_edit_params_t *p,
                                    const pc_mask_cache_t *cache_opt, const pc_mask_view_t *view,
                                    int apply_linear_fallback) {
    if (!img || !img->pixels || !p) return;
    int mcnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    if (mcnt <= 0) return;

    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    int use_cache = (cache_opt != NULL && cache_opt->w == w && cache_opt->h == h && cache_opt->count >= mcnt);

    float *guide_luma = NULL, *base_luma = NULL, *depth = NULL;
    float *prev_alpha = NULL, *cur_alpha = NULL;

    if (!use_cache) {
        guide_luma = (float *)malloc(n * sizeof(float));
        if (guide_luma) pc_build_guide_luma_rgba(img->pixels, w, h, guide_luma);

        int need_depth = 0, need_base = 0;
        for (int i = 0; i < mcnt; i++) {
            const pc_mask_layer_t *m = &p->masks[i];
            if (!m->enabled) continue;
            if (m->type == PC_MASK_AI_DEPTH || m->type == PC_MASK_AI_SKY) need_depth = 1;
            if (m->type == PC_MASK_AI_SKY || (m->type == PC_MASK_LUMA_RANGE && m->luma_use_base)) need_base = 1;
        }
        if (need_base && guide_luma) {
            base_luma = (float *)malloc(n * sizeof(float));
            if (base_luma) pc_build_base_luma(guide_luma, w, h, view, base_luma);
        }
        if (need_depth && !view && pc_ai_has_depth_model()) {
            depth = (float *)malloc(n * sizeof(float));
            if (depth && pc_ai_predict_depth(img, depth, w, h) != PC_OK) {
                free(depth);
                depth = NULL;
            }
        }
        prev_alpha = (float *)malloc(n * sizeof(float));
        cur_alpha = (float *)malloc(n * sizeof(float));
        if (!prev_alpha || !cur_alpha) {
            free(prev_alpha); free(cur_alpha); free(depth); free(base_luma); free(guide_luma);
            return;
        }
    }

    int has_prev = 0;
    pc_init_fast_luts();

    float *luma_buf = NULL;
    int luma_ready = 0;
    int frame_min = view ? (int)fminf((float)w / view->w, (float)h / view->h) : (w < h ? w : h);

    for (int i = 0; i < mcnt; i++) {
        const pc_mask_layer_t *m = &p->masks[i];
        if (!m->enabled) continue;

        const float *alpha_ptr = NULL;
        if (use_cache) {
            alpha_ptr = cache_opt->alphas[i];
            if (!alpha_ptr) continue;
        } else {
            pc_rasterize_single_mask(img, p, m, guide_luma, base_luma, depth, view, cur_alpha);
            if (has_prev && m->combine_op == PC_MASK_OP_SUBTRACT) {
                for (size_t k = 0; k < n; k++) cur_alpha[k] = pc_clampf(prev_alpha[k] - cur_alpha[k], 0.0f, 1.0f);
            } else if (has_prev && m->combine_op == PC_MASK_OP_INTERSECT) {
                for (size_t k = 0; k < n; k++) cur_alpha[k] = prev_alpha[k] * cur_alpha[k];
            }
            memcpy(prev_alpha, cur_alpha, n * sizeof(float));
            has_prev = 1;
            alpha_ptr = cur_alpha;
        }

        int any_adj = fabsf(m->contrast) > 1e-4f || fabsf(m->whites) > 1e-4f ||
                      fabsf(m->blacks) > 1e-4f || m->dehaze > 1e-4f ||
                      fabsf(m->saturation) > 1e-4f || fabsf(m->vibrance) > 1e-4f ||
                      fabsf(m->structure) > 1e-4f || m->sharpen > 1e-4f ||
                      m->denoise > 1e-4f ||
                      (apply_linear_fallback && (fabsf(m->exposure) > 1e-4f || fabsf(m->highlights) > 1e-4f ||
                                                 fabsf(m->shadows) > 1e-4f || fabsf(m->temperature) > 1e-4f ||
                                                 fabsf(m->tint) > 1e-4f));
        if (!any_adj || m->opacity <= 1e-4f) continue;

        float *blur_luma = NULL;
        if (fabsf(m->structure) > 1e-4f || m->sharpen > 1e-4f || m->denoise > 1e-4f || m->dehaze > 1e-4f) {
            if (!luma_buf) luma_buf = (float *)malloc(n * sizeof(float));
            blur_luma = (float *)malloc(n * sizeof(float));
            if (luma_buf && blur_luma) {
                for (size_t k = 0; k < n; k++) {
                    const float *px = img->pixels + k * 4;
                    luma_buf[k] = pc_luma(px[0], px[1], px[2]);
                }
                int r = pc_clampi(frame_min / 140, 2, 10);
                pc_guided_filter_scalar(luma_buf, luma_buf, blur_luma, w, h, r, 0.025f);
                luma_ready = 1;
            }
        }

        float wb_m[9];
        float exp_mult = apply_linear_fallback ? powf(2.0f, m->exposure) : 1.0f;
        pc_bradford_wb_matrix(m->temperature / 100.0f, m->tint / 100.0f, wb_m);

        int gpu_ok = (n >= 48000) && pc_gpu_apply_mask_display(img, alpha_ptr, blur_luma, m,
                                                               apply_linear_fallback, wb_m, exp_mult);
        if (!gpu_ok) {
            pc_mask_apply_ctx_t actx;
            actx.img = img;
            actx.m = m;
            actx.alpha = alpha_ptr;
            actx.blur_luma = blur_luma;
            actx.apply_linear_fallback = apply_linear_fallback;
            actx.exp_mult = exp_mult;
            memcpy(actx.wb_m, wb_m, sizeof(wb_m));
            pc_parallel_rows(h, pc_mask_apply_rows, &actx);
        }
        free(blur_luma);
    }

    (void)luma_ready;
    free(luma_buf);
    free(prev_alpha);
    free(cur_alpha);
    free(depth);
    free(base_luma);
    free(guide_luma);
}

void pc_apply_masks_display_in_place(pc_image_t *img, const pc_edit_params_t *p,
                                     const pc_mask_cache_t *cache_opt) {
    pc_apply_masks_internal(img, p, cache_opt, NULL, 0);
}

void pc_apply_masks_in_place(pc_image_t *img, const pc_edit_params_t *p, const pc_mask_view_t *view_opt) {
    pc_apply_masks_internal(img, p, NULL, view_opt, 1);
}

pc_status_t pc_mask_render_overlay(const pc_image_t *img, const pc_edit_params_t *params,
                                   int active_mask_index, pc_rgba8_t **out_overlay) {
    if (!img || !params || !out_overlay) return PC_ERR_INVALID_ARG;
    *out_overlay = NULL;
    int mcnt = pc_clampi(params->mask_count, 0, PC_MAX_MASKS);
    if (active_mask_index < 0 || active_mask_index >= mcnt) return PC_ERR_INVALID_ARG;

    int w = img->width, h = img->height;
    size_t n = (size_t)w * (size_t)h;
    float *prev_alpha = (float *)malloc(n * sizeof(float));
    float *cur_alpha = (float *)malloc(n * sizeof(float));
    float *guide_luma = (float *)malloc(n * sizeof(float));
    if (!prev_alpha || !cur_alpha || !guide_luma) {
        free(prev_alpha); free(cur_alpha); free(guide_luma);
        return PC_ERR_MEMORY;
    }

    pc_build_guide_luma_rgba(img->pixels, w, h, guide_luma);
    float *base_luma = NULL;
    float *depth = NULL;
    int need_depth = 0, need_base = 0;
    for (int i = 0; i <= active_mask_index; i++) {
        const pc_mask_layer_t *mi = &params->masks[i];
        if (i < active_mask_index && !mi->enabled) continue;
        if (mi->type == PC_MASK_AI_DEPTH || mi->type == PC_MASK_AI_SKY) need_depth = 1;
        if (mi->type == PC_MASK_AI_SKY || (mi->type == PC_MASK_LUMA_RANGE && mi->luma_use_base)) need_base = 1;
    }
    if (need_base) {
        base_luma = (float *)malloc(n * sizeof(float));
        if (base_luma) pc_build_base_luma(guide_luma, w, h, NULL, base_luma);
    }
    if (need_depth && pc_ai_has_depth_model()) {
        depth = (float *)malloc(n * sizeof(float));
        if (depth && pc_ai_predict_depth(img, depth, w, h) != PC_OK) {
            free(depth); depth = NULL;
        }
    }

    int has_prev = 0;
    for (int i = 0; i <= active_mask_index; i++) {
        const pc_mask_layer_t *mi = &params->masks[i];
        if (i < active_mask_index && !mi->enabled) continue;
        pc_rasterize_single_mask(img, params, mi, guide_luma, base_luma, depth, NULL, cur_alpha);
        if (has_prev && mi->combine_op == PC_MASK_OP_SUBTRACT) {
            for (size_t k = 0; k < n; k++) cur_alpha[k] = pc_clampf(prev_alpha[k] - cur_alpha[k], 0.0f, 1.0f);
        } else if (has_prev && mi->combine_op == PC_MASK_OP_INTERSECT) {
            for (size_t k = 0; k < n; k++) cur_alpha[k] = prev_alpha[k] * cur_alpha[k];
        }
        memcpy(prev_alpha, cur_alpha, n * sizeof(float));
        has_prev = 1;
    }

    free(depth);
    free(base_luma);
    free(guide_luma);
    free(prev_alpha);

    pc_rgba8_t *ov = (pc_rgba8_t *)malloc(sizeof(pc_rgba8_t));
    if (!ov) { free(cur_alpha); return PC_ERR_MEMORY; }
    ov->width = w; ov->height = h;
    ov->pixels = (uint8_t *)malloc(n * 4);
    if (!ov->pixels) { free(ov); free(cur_alpha); return PC_ERR_MEMORY; }
    for (size_t i = 0; i < n; i++) {
        uint8_t a = (uint8_t)pc_clampi((int)(cur_alpha[i] * 135.0f + 0.5f), 0, 255);
        ov->pixels[i * 4 + 0] = 255;
        ov->pixels[i * 4 + 1] = 64;
        ov->pixels[i * 4 + 2] = 64;
        ov->pixels[i * 4 + 3] = a;
    }
    free(cur_alpha);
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

/* The square of the frame that the removal model works on; 0 = no stroke is inside the frame */
static int pc_erase_square(const pc_edit_params_t *p, int w, int h, int *out_x, int *out_y, int *out_w, int *out_h) {
    int sc = pc_clampi(p->erase_stroke_count, 0, PC_MAX_ERASE_STROKES);
    float min_dim = (float)(w < h ? w : h);

    int bx0 = w, by0 = h, bx1 = -1, by1 = -1;
    for (int i = 0; i < sc; i++) {
        const pc_erase_stroke_t *s = &p->erase_strokes[i];
        float cx = s->x * (float)w, cy = s->y * (float)h;
        float r = fmaxf(4.0f, s->radius * min_dim);
        if (cx + r < 0.0f || cy + r < 0.0f || cx - r > (float)w || cy - r > (float)h) continue; /* cropped away */
        int x0 = pc_clampi((int)floorf(cx - r), 0, w - 1);
        int x1 = pc_clampi((int)ceilf(cx + r), 0, w - 1);
        int y0 = pc_clampi((int)floorf(cy - r), 0, h - 1);
        int y1 = pc_clampi((int)ceilf(cy + r), 0, h - 1);
        if (x0 < bx0) bx0 = x0;
        if (y0 < by0) by0 = y0;
        if (x1 > bx1) bx1 = x1;
        if (y1 > by1) by1 = y1;
    }
    if (bx1 < bx0 || by1 < by0) return 0;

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
    if (cw < 16 || ch < 16) return 0;
    *out_x = cx0; *out_y = cy0; *out_w = cw; *out_h = ch;
    return 1;
}

int pc_erase_coverage(const pc_edit_params_t *p, int frame_w, int frame_h,
                      const pc_mask_view_t *view, int w, int h, float *out) {
    int sx, sy, sw, sh, any = 0;
    if (!(p->enabled_tools & PC_TOOL_ERASE) || p->erase_stroke_count <= 0) return 0;
    if (!pc_ai_has_lama_model() && !pc_ai_has_inpaint_model()) return 0;
    if (!pc_erase_square(p, frame_w, frame_h, &sx, &sy, &sw, &sh)) return 0;
    memset(out, 0, (size_t)w * (size_t)h * sizeof(float));

    /* The fill is feathered by a few pixels of its 512 px square: cover those too, then fade out */
    float grid = fmaxf(1.0f, (float)(sw > sh ? sw : sh) / 512.0f);
    float min_dim = (float)(frame_w < frame_h ? frame_w : frame_h);
    float kx = (float)w / (view->w * (float)frame_w), ky = (float)h / (view->h * (float)frame_h);
    int sc = pc_clampi(p->erase_stroke_count, 0, PC_MAX_ERASE_STROKES);
    for (int i = 0; i < sc; i++) {
        const pc_erase_stroke_t *s = &p->erase_strokes[i];
        float full = fmaxf(fmaxf(4.0f, 3.0f * grid), s->radius * min_dim) + 6.0f * grid;
        float edge = full + 6.0f * grid;
        float cx = (s->x - view->x) * (float)frame_w, cy = (s->y - view->y) * (float)frame_h;
        int x0 = (int)fmaxf(0.0f, floorf((cx - edge) * kx)), x1 = (int)fminf((float)w - 1.0f, ceilf((cx + edge) * kx));
        int y0 = (int)fmaxf(0.0f, floorf((cy - edge) * ky)), y1 = (int)fminf((float)h - 1.0f, ceilf((cy + edge) * ky));
        for (int y = y0; y <= y1; y++) {
            float dy = ((float)y + 0.5f) / ky - cy;
            float *row = out + (size_t)y * (size_t)w;
            for (int x = x0; x <= x1; x++) {
                if (row[x] >= 1.0f) continue;
                float dx = ((float)x + 0.5f) / kx - cx;
                float d2 = dx * dx + dy * dy;
                if (d2 >= edge * edge) continue;
                float v = d2 <= full * full ? 1.0f : 1.0f - pc_smoothstep(full, edge, sqrtf(d2));
                if (v > row[x]) row[x] = v;
                any = 1;
            }
        }
    }
    return any;
}

void pc_apply_gen_erase_in_place(pc_image_t *img, const pc_edit_params_t *p) {
    if (!img || !img->pixels || !p) return;
    int sc = pc_clampi(p->erase_stroke_count, 0, PC_MAX_ERASE_STROKES);
    int w = img->width, h = img->height;
    float min_dim = (float)(w < h ? w : h);
    int cx0, cy0, cw, ch;
    if (!pc_erase_square(p, w, h, &cx0, &cy0, &cw, &ch)) return;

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
