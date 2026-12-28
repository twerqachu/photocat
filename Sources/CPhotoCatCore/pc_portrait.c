#include "pc_internal.h"

#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static inline void pc_pt_rgb_to_oklab(float r, float g, float b, int is_linear,
                                      float *L, float *a, float *ob) {
    if (!is_linear) {
        r = pc_srgb_to_linear_fast(r);
        g = pc_srgb_to_linear_fast(g);
        b = pc_srgb_to_linear_fast(b);
    }
    pc_linear_rgb_to_oklab(r, g, b, L, a, ob);
}

static inline int pc_pt_in_ellipse(float x, float y, float cx, float cy, float rx, float ry) {
    if (rx <= 1e-6f || ry <= 1e-6f) return 0;
    float dx = (x - cx) / rx;
    float dy = (y - cy) / ry;
    return (dx * dx + dy * dy) <= 1.0f;
}

static inline float pc_pt_ellipse_d2(float x, float y, float cx, float cy, float rx, float ry) {
    if (rx <= 1e-6f || ry <= 1e-6f) return 1e9f;
    float dx = (x - cx) / rx;
    float dy = (y - cy) / ry;
    return dx * dx + dy * dy;
}

static inline int pc_pt_in_excluded_feature(float nx, float ny, const pc_face_geom_t *f) {
    if (!f || !f->valid) return 0;
    /* Eyes + eyebrows shifted upward slightly */
    if (pc_pt_in_ellipse(nx, ny, f->lex, f->ley - f->lery * 0.35f, f->lerx * 1.70f, f->lery * 2.05f)) return 1;
    if (pc_pt_in_ellipse(nx, ny, f->rex, f->rey - f->rery * 0.35f, f->rerx * 1.70f, f->rery * 2.05f)) return 1;
    /* Mouth */
    if (pc_pt_in_ellipse(nx, ny, f->mx, f->my, f->mrx * 1.45f, f->mry * 1.55f)) return 1;
    /* Nose & nostrils */
    if (pc_pt_in_ellipse(nx, ny, f->nx, f->ny, f->nrx * 1.35f, f->nry * 1.35f)) return 1;
    return 0;
}

static int pc_cmp_float_asc(const void *pa, const void *pb) {
    float a = *(const float *)pa;
    float b = *(const float *)pb;
    return (a > b) - (a < b);
}

typedef struct pc_spot_cand {
    float nx, ny;
    float radius;
    float score;
    float scale_px;
} pc_spot_cand_t;

static int pc_cmp_cand_desc(const void *pa, const void *pb) {
    const pc_spot_cand_t *a = (const pc_spot_cand_t *)pa;
    const pc_spot_cand_t *b = (const pc_spot_cand_t *)pb;
    return (a->score < b->score) - (a->score > b->score);
}

/* Masked separable box blur for a single float channel (uses integral-free sliding window) */
static void pc_masked_box_blur(const float *src, const uint8_t *mask,
                               int w, int h, int radius,
                               float *tmp_v, float *tmp_m,
                               float *dst) {
    if (radius <= 0) {
        memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }

    /* Horizontal pass */
    for (int y = 0; y < h; y++) {
        size_t row = (size_t)y * (size_t)w;
        float sum_v = 0.0f;
        float sum_m = 0.0f;
        int x_end = pc_clampi(radius, 0, w - 1);
        for (int x = 0; x <= x_end; x++) {
            float m = mask[row + (size_t)x] ? 1.0f : 0.0f;
            sum_v += src[row + (size_t)x] * m;
            sum_m += m;
        }
        for (int x = 0; x < w; x++) {
            tmp_v[row + (size_t)x] = sum_v;
            tmp_m[row + (size_t)x] = sum_m;
            int out_x = x - radius;
            int in_x = x + radius + 1;
            if (out_x >= 0) {
                float m = mask[row + (size_t)out_x] ? 1.0f : 0.0f;
                sum_v -= src[row + (size_t)out_x] * m;
                sum_m -= m;
            }
            if (in_x < w) {
                float m = mask[row + (size_t)in_x] ? 1.0f : 0.0f;
                sum_v += src[row + (size_t)in_x] * m;
                sum_m += m;
            }
        }
    }

    /* Vertical pass */
    for (int x = 0; x < w; x++) {
        float sum_v = 0.0f;
        float sum_m = 0.0f;
        int y_end = pc_clampi(radius, 0, h - 1);
        for (int y = 0; y <= y_end; y++) {
            size_t idx = (size_t)y * (size_t)w + (size_t)x;
            sum_v += tmp_v[idx];
            sum_m += tmp_m[idx];
        }
        for (int y = 0; y < h; y++) {
            size_t idx = (size_t)y * (size_t)w + (size_t)x;
            dst[idx] = (sum_m > 0.5f) ? (sum_v / sum_m) : src[idx];
            int out_y = y - radius;
            int in_y = y + radius + 1;
            if (out_y >= 0) {
                size_t oidx = (size_t)out_y * (size_t)w + (size_t)x;
                sum_v -= tmp_v[oidx];
                sum_m -= tmp_m[oidx];
            }
            if (in_y < h) {
                size_t iidx = (size_t)in_y * (size_t)w + (size_t)x;
                sum_v += tmp_v[iidx];
                sum_m += tmp_m[iidx];
            }
        }
    }
}

/* ============================================================================
 * Portrait Analysis: Multi-Scale OkLab Erythema + Ring-Isotropy Blemish Detector
 * ============================================================================ */

pc_status_t pc_portrait_analyze(const pc_image_t *img,
                                const pc_face_geom_t *face,
                                pc_portrait_analysis_t *out_analysis) {
    if (!img || !img->pixels || !face || !face->valid || !out_analysis) {
        return PC_ERR_INVALID_ARG;
    }
    pc_init_fast_luts();
    memset(out_analysis, 0, sizeof(*out_analysis));
    out_analysis->is_portrait = 1;

    int W = img->width;
    int H = img->height;
    int min_dim = W < H ? W : H;
    if (W < 16 || H < 16 || face->fw < 0.02f || face->fh < 0.02f) {
        return PC_OK;
    }

    /* Extract face ROI with small margin */
    float pad_x = face->fw * 0.08f;
    float pad_y = face->fh * 0.08f;
    int rx0 = pc_clampi((int)floorf((face->fx - pad_x) * (float)W), 0, W - 1);
    int ry0 = pc_clampi((int)floorf((face->fy - pad_y) * (float)H), 0, H - 1);
    int rx1 = pc_clampi((int)ceilf((face->fx + face->fw + pad_x) * (float)W), rx0 + 1, W);
    int ry1 = pc_clampi((int)ceilf((face->fy + face->fh + pad_y) * (float)H), ry0 + 1, H);
    int rw = rx1 - rx0;
    int rh = ry1 - ry0;

    int dw = rw;
    int dh = rh;
    if (dw > 320) {
        float s = 320.0f / (float)dw;
        dw = 320;
        dh = pc_clampi((int)lroundf((float)rh * s), 16, 480);
    }
    if (dh > 420) {
        float s = 420.0f / (float)dh;
        dh = 420;
        dw = pc_clampi((int)lroundf((float)dw * s), 16, 320);
    }

    size_t dn = (size_t)dw * (size_t)dh;
    float *Lbuf = (float *)malloc(dn * sizeof(float));
    float *Abuf = (float *)malloc(dn * sizeof(float));
    float *Bbuf = (float *)malloc(dn * sizeof(float));
    uint8_t *skin_mask = (uint8_t *)calloc(dn, 1);
    uint8_t *inner_mask = (uint8_t *)calloc(dn, 1);
    if (!Lbuf || !Abuf || !Bbuf || !skin_mask || !inner_mask) {
        free(Lbuf); free(Abuf); free(Bbuf); free(skin_mask); free(inner_mask);
        return PC_ERR_MEMORY;
    }

    float fcx = face->fx + face->fw * 0.5f;
    float fcy = face->fy + face->fh * 0.5f;
    float frx = face->fw * 0.44f;
    float fry = face->fh * 0.47f;

    /* Sample downsampled ROI into OkLab & collect warm skin samples for median baseline */
    size_t max_samp = 4096;
    float *sL = (float *)malloc(max_samp * sizeof(float));
    float *sA = (float *)malloc(max_samp * sizeof(float));
    float *sB = (float *)malloc(max_samp * sizeof(float));
    size_t ns = 0;

    int stride = (dn > 12000) ? (int)(dn / 3200) : 1;
    if (stride < 1) stride = 1;

    for (int y = 0; y < dh; y++) {
        float sy_f = (float)ry0 + ((float)y + 0.5f) * ((float)rh / (float)dh);
        int sy = pc_clampi((int)sy_f, 0, H - 1);
        float ny = ((float)sy + 0.5f) / (float)H;
        for (int x = 0; x < dw; x++) {
            float sx_f = (float)rx0 + ((float)x + 0.5f) * ((float)rw / (float)dw);
            int sx = pc_clampi((int)sx_f, 0, W - 1);
            float nx = ((float)sx + 0.5f) / (float)W;
            size_t idx = (size_t)y * (size_t)dw + (size_t)x;
            const float *px = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
            float L, a, b;
            pc_pt_rgb_to_oklab(px[0], px[1], px[2], img->is_linear, &L, &a, &b);
            Lbuf[idx] = L;
            Abuf[idx] = a;
            Bbuf[idx] = b;

            float d2 = pc_pt_ellipse_d2(nx, ny, fcx, fcy, frx, fry);
            int excluded = pc_pt_in_excluded_feature(nx, ny, face);
            if (d2 <= 0.85f && !excluded) {
                inner_mask[idx] = 1;
                if (((int)idx % stride == 0) && ns < max_samp &&
                    a > 0.005f && b > 0.004f && L > 0.22f && L < 0.96f) {
                    sL[ns] = L;
                    sA[ns] = a;
                    sB[ns] = b;
                    ns++;
                }
            }
        }
    }

    float med_L = 0.62f, med_a = 0.045f, med_b = 0.055f;
    if (ns >= 16) {
        qsort(sL, ns, sizeof(float), pc_cmp_float_asc);
        qsort(sA, ns, sizeof(float), pc_cmp_float_asc);
        qsort(sB, ns, sizeof(float), pc_cmp_float_asc);
        med_L = sL[ns / 2];
        med_a = sA[ns / 2];
        med_b = sB[ns / 2];
    }
    free(sL); free(sA); free(sB);

    /* Build valid skin mask rejecting hair strands, bright fur/background, and deep shadows */
    double sum_dL2 = 0.0, sum_dA2 = 0.0;
    size_t skin_cnt = 0;
    for (size_t i = 0; i < dn; i++) {
        float L = Lbuf[i], a = Abuf[i], b = Bbuf[i];
        int is_skin = (fabsf(L - med_L) < 0.28f) &&
                      (a > 0.004f) &&
                      (b > 0.002f) &&
                      ((a - med_a) > -0.045f) &&
                      (fabsf(b - med_b) < 0.085f);
        if (is_skin) {
            skin_mask[i] = 1;
            if (inner_mask[i]) {
                float dL = L - med_L;
                float dA = a - med_a;
                sum_dL2 += (double)(dL * dL);
                sum_dA2 += (double)(dA * dA);
                skin_cnt++;
            }
        }
    }

    /* Multi-scale masked OkLab blur for blemish blob detection */
    float face_px = (float)dw * (face->fw / fmaxf((float)rw / (float)W, 1e-4f));
    int r1 = pc_clampi((int)lroundf(face_px * 0.013f), 2, 7);
    int r2 = pc_clampi((int)lroundf(face_px * 0.024f), 4, 13);
    if (r2 <= r1) r2 = r1 + 2;

    float *tmp_v = (float *)malloc(dn * sizeof(float));
    float *tmp_m = (float *)malloc(dn * sizeof(float));
    float *blur_L = (float *)malloc(dn * sizeof(float));
    float *blur_A = (float *)malloc(dn * sizeof(float));
    float *resp = (float *)calloc(dn, sizeof(float));
    float *da_map = (float *)calloc(dn, sizeof(float));
    float *dL_map = (float *)calloc(dn, sizeof(float));

    pc_spot_cand_t cands[256];
    int cand_cnt = 0;

    if (tmp_v && tmp_m && blur_L && blur_A && resp && da_map && dL_map && skin_cnt >= 32) {
        int scales[2] = { r1, r2 };
        for (int si = 0; si < 2; si++) {
            int sc = scales[si];
            pc_masked_box_blur(Lbuf, skin_mask, dw, dh, sc, tmp_v, tmp_m, blur_L);
            pc_masked_box_blur(Abuf, skin_mask, dw, dh, sc, tmp_v, tmp_m, blur_A);

            for (size_t i = 0; i < dn; i++) {
                if (inner_mask[i] && skin_mask[i]) {
                    float da = fmaxf(0.0f, Abuf[i] - blur_A[i]);
                    float dL = fmaxf(0.0f, blur_L[i] - Lbuf[i]);
                    da_map[i] = da;
                    dL_map[i] = dL;
                    resp[i] = da * 5.2f + dL * 1.45f;
                } else {
                    da_map[i] = 0.0f;
                    dL_map[i] = 0.0f;
                    resp[i] = 0.0f;
                }
            }

            int margin = pc_clampi(sc * 2 + 1, 3, 28);
            float ring_r = (float)sc * 2.0f;
            int nms_r = pc_clampi(sc, 2, 10);

            for (int y = margin; y < dh - margin; y++) {
                for (int x = margin; x < dw - margin; x++) {
                    size_t idx = (size_t)y * (size_t)dw + (size_t)x;
                    float rv = resp[idx];
                    if (rv <= 0.092f) continue;
                    if (Abuf[idx] <= 0.012f || Lbuf[idx] <= 0.25f) continue;

                    /* Local maximum check */
                    int is_max = 1;
                    for (int dy = -nms_r; dy <= nms_r && is_max; dy++) {
                        int yy = y + dy;
                        size_t row = (size_t)yy * (size_t)dw;
                        for (int dx = -nms_r; dx <= nms_r; dx++) {
                            if (dx == 0 && dy == 0) continue;
                            if (resp[row + (size_t)(x + dx)] > rv) {
                                is_max = 0;
                                break;
                            }
                        }
                    }
                    if (!is_max) continue;

                    /* 8-direction clean-skin ring isotropy check (rejects hair strands crossing skin) */
                    float c_da = da_map[idx];
                    float c_dL = dL_map[idx];
                    int clean_dirs = 0;
                    for (int k = 0; k < 8; k++) {
                        float ang = (float)k * (3.14159265f * 0.25f);
                        int kx = x + (int)lroundf(cosf(ang) * ring_r);
                        int ky = y + (int)lroundf(sinf(ang) * ring_r);
                        if (kx < 0 || kx >= dw || ky < 0 || ky >= dh) continue;
                        size_t kidx = (size_t)ky * (size_t)dw + (size_t)kx;
                        if (!skin_mask[kidx]) continue;
                        if (da_map[kidx] < c_da * 0.50f && dL_map[kidx] < c_dL * 0.60f) {
                            clean_dirs++;
                        }
                    }
                    if (clean_dirs < 6) continue;

                    if (cand_cnt < 256) {
                        float sx = (float)rx0 + ((float)x + 0.5f) * ((float)rw / (float)dw);
                        float sy = (float)ry0 + ((float)y + 0.5f) * ((float)rh / (float)dh);
                        float scale_full = (float)sc * ((float)rw / (float)dw);
                        float rad_norm = pc_clampf((scale_full * 1.45f) / (float)min_dim, 0.0045f, 0.028f);
                        cands[cand_cnt].nx = pc_clampf(sx / (float)W, 0.0f, 1.0f);
                        cands[cand_cnt].ny = pc_clampf(sy / (float)H, 0.0f, 1.0f);
                        cands[cand_cnt].radius = rad_norm;
                        cands[cand_cnt].score = rv;
                        cands[cand_cnt].scale_px = scale_full;
                        cand_cnt++;
                    }
                }
            }
        }

        if (cand_cnt > 1) {
            qsort(cands, (size_t)cand_cnt, sizeof(pc_spot_cand_t), pc_cmp_cand_desc);
        }

        int kept = 0;
        for (int i = 0; i < cand_cnt && kept < 12; i++) {
            float ax = cands[i].nx * (float)W;
            float ay = cands[i].ny * (float)H;
            int overlaps = 0;
            for (int j = 0; j < kept; j++) {
                float bx = out_analysis->blemishes[j].x * (float)W;
                float by = out_analysis->blemishes[j].y * (float)H;
                float r_b = out_analysis->blemishes[j].radius * (float)min_dim;
                float min_dist = 2.4f * fmaxf(cands[i].scale_px, r_b / 1.45f);
                float dx = ax - bx;
                float dy = ay - by;
                if (dx * dx + dy * dy < min_dist * min_dist) {
                    overlaps = 1;
                    break;
                }
            }
            if (overlaps) continue;
            out_analysis->blemishes[kept].x = cands[i].nx;
            out_analysis->blemishes[kept].y = cands[i].ny;
            out_analysis->blemishes[kept].radius = cands[i].radius;
            out_analysis->blemishes[kept].strength = 1.0f;
            out_analysis->blemish_confidence[kept] = pc_clampf((cands[i].score - 0.08f) / 0.16f, 0.2f, 1.0f);
            kept++;
        }
        out_analysis->blemish_count = kept;
    }

    /* Landmark-based portrait metrics: eyes, under-eye, skin unevenness, face exposure */
    if (skin_cnt >= 32) {
        float std_L = sqrtf((float)(sum_dL2 / (double)skin_cnt));
        float std_A = sqrtf((float)(sum_dA2 / (double)skin_cnt));
        out_analysis->skin_unevenness = pc_clampf((std_L * 2.2f + std_A * 9.0f - 0.18f) / 0.42f, 0.0f, 1.0f);
        out_analysis->face_underexposure = pc_clampf((0.60f - med_L) / 0.28f, 0.0f, 1.0f);
    }

    double eye_L = 0.0, ue_L = 0.0;
    size_t eye_n = 0, ue_n = 0;
    for (int y = 0; y < dh; y++) {
        float sy_f = (float)ry0 + ((float)y + 0.5f) * ((float)rh / (float)dh);
        float ny = sy_f / (float)H;
        for (int x = 0; x < dw; x++) {
            float sx_f = (float)rx0 + ((float)x + 0.5f) * ((float)rw / (float)dw);
            float nx = sx_f / (float)W;
            size_t idx = (size_t)y * (size_t)dw + (size_t)x;
            if (pc_pt_in_ellipse(nx, ny, face->lex, face->ley, face->lerx, face->lery) ||
                pc_pt_in_ellipse(nx, ny, face->rex, face->rey, face->rerx, face->rery)) {
                eye_L += (double)Lbuf[idx];
                eye_n++;
            }
            if (skin_mask[idx]) {
                if (pc_pt_in_ellipse(nx, ny, face->lex, face->ley + face->lery * 1.95f, face->lerx * 1.15f, face->lery * 0.85f) ||
                    pc_pt_in_ellipse(nx, ny, face->rex, face->rey + face->rery * 1.95f, face->rerx * 1.15f, face->rery * 0.85f)) {
                    ue_L += (double)Lbuf[idx];
                    ue_n++;
                }
            }
        }
    }
    if (eye_n >= 8) {
        float avg_eye_L = (float)(eye_L / (double)eye_n);
        out_analysis->eye_dimness = pc_clampf((0.50f - avg_eye_L) / 0.25f, 0.0f, 1.0f);
    }
    if (ue_n >= 8) {
        float avg_ue_L = (float)(ue_L / (double)ue_n);
        out_analysis->undereye_darkness = pc_clampf((med_L - avg_ue_L) / 0.14f, 0.0f, 1.0f);
    }

    free(tmp_v); free(tmp_m); free(blur_L); free(blur_A);
    free(resp); free(da_map); free(dL_map);
    free(Lbuf); free(Abuf); free(Bbuf); free(skin_mask); free(inner_mask);
    return PC_OK;
}

/* ============================================================================
 * Frequency-Separated Ring-Guided Patch Healing & Localized Face Tools
 * ============================================================================ */

static void pc_sample_bilinear(const float *pixels, int w, int h, float fx, float fy, float out[3]) {
    fx = pc_clampf(fx, 0.0f, (float)(w - 1));
    fy = pc_clampf(fy, 0.0f, (float)(h - 1));
    int x0 = (int)fx;
    int y0 = (int)fy;
    int x1 = (x0 + 1 < w) ? (x0 + 1) : x0;
    int y1 = (y0 + 1 < h) ? (y0 + 1) : y0;
    float tx = fx - (float)x0;
    float ty = fy - (float)y0;
    const float *p00 = &pixels[((size_t)y0 * (size_t)w + (size_t)x0) * 4];
    const float *p10 = &pixels[((size_t)y0 * (size_t)w + (size_t)x1) * 4];
    const float *p01 = &pixels[((size_t)y1 * (size_t)w + (size_t)x0) * 4];
    const float *p11 = &pixels[((size_t)y1 * (size_t)w + (size_t)x1) * 4];
    for (int c = 0; c < 3; c++) {
        float top = p00[c] + (p10[c] - p00[c]) * tx;
        float bot = p01[c] + (p11[c] - p01[c]) * tx;
        out[c] = top + (bot - top) * ty;
    }
}

static void pc_heal_single_spot(pc_image_t *img, const pc_heal_spot_t *spot,
                                const pc_face_geom_t *face, float global_amt) {
    int W = img->width;
    int H = img->height;
    int min_dim = W < H ? W : H;
    float strength = pc_clampf(spot->strength * global_amt, 0.0f, 1.0f);
    if (strength <= 0.005f) return;

    float cx = spot->x * (float)W;
    float cy = spot->y * (float)H;
    float R = pc_clampf(spot->radius * (float)min_dim, 2.5f, 90.0f);
    float R_out = R * 1.38f;
    float ring_r = R * 1.28f;

    /* Sample 24 perimeter ring pixels & outlier-trim non-skin points */
    float ring_x[24], ring_y[24];
    float ring_rgb[24][3];
    float ring_luma[24], sorted_luma[24];
    int ring_ok[24];
    int valid_cnt = 0;

    for (int k = 0; k < 24; k++) {
        float ang = (float)k * (6.2831853f / 24.0f);
        float px = cx + cosf(ang) * ring_r;
        float py = cy + sinf(ang) * ring_r;
        ring_x[k] = px;
        ring_y[k] = py;
        if (px < 1.0f || px >= (float)(W - 1) || py < 1.0f || py >= (float)(H - 1)) {
            ring_ok[k] = 0;
            continue;
        }
        pc_sample_bilinear(img->pixels, W, H, px, py, ring_rgb[k]);
        ring_luma[k] = pc_luma(ring_rgb[k][0], ring_rgb[k][1], ring_rgb[k][2]);
        sorted_luma[valid_cnt++] = ring_luma[k];
        ring_ok[k] = 1;
    }
    if (valid_cnt < 6) return;

    qsort(sorted_luma, (size_t)valid_cnt, sizeof(float), pc_cmp_float_asc);
    float med_y = sorted_luma[valid_cnt / 2];

    float mean_rgb[3] = {0, 0, 0};
    int kept_cnt = 0;
    for (int k = 0; k < 24; k++) {
        if (!ring_ok[k]) continue;
        if (fabsf(ring_luma[k] - med_y) > 0.22f) {
            ring_ok[k] = 0;
            continue;
        }
        mean_rgb[0] += ring_rgb[k][0];
        mean_rgb[1] += ring_rgb[k][1];
        mean_rgb[2] += ring_rgb[k][2];
        kept_cnt++;
    }
    if (kept_cnt < 4) return;
    mean_rgb[0] /= (float)kept_cnt;
    mean_rgb[1] /= (float)kept_cnt;
    mean_rgb[2] /= (float)kept_cnt;
    float ring_mean_y = pc_luma(mean_rgb[0], mean_rgb[1], mean_rgb[2]);

    /* Choose cleanest neighboring skin donor patch for high-frequency pore texture */
    float donor_cx = cx;
    float donor_cy = cy;
    float best_cost = FLT_MAX;
    float donor_dist = R * 2.4f;
    int has_donor = 0;

    for (int k = 0; k < 12; k++) {
        float ang = (float)k * (6.2831853f / 12.0f);
        float dcx = cx + cosf(ang) * donor_dist;
        float dcy = cy + sinf(ang) * donor_dist;
        if (dcx - R_out < 2.0f || dcx + R_out >= (float)(W - 2) ||
            dcy - R_out < 2.0f || dcy + R_out >= (float)(H - 2)) {
            continue;
        }
        if (face && face->valid && pc_pt_in_excluded_feature(dcx / (float)W, dcy / (float)H, face)) {
            continue;
        }
        float sum_y = 0.0f, sum_y2 = 0.0f, sum_a = 0.0f;
        int sn = 0;
        for (int s = 0; s < 5; s++) {
            float ox = (s == 1 ? -R * 0.5f : (s == 2 ? R * 0.5f : 0.0f));
            float oy = (s == 3 ? -R * 0.5f : (s == 4 ? R * 0.5f : 0.0f));
            float rgb[3];
            pc_sample_bilinear(img->pixels, W, H, dcx + ox, dcy + oy, rgb);
            float y = pc_luma(rgb[0], rgb[1], rgb[2]);
            float L, a, b;
            pc_pt_rgb_to_oklab(rgb[0], rgb[1], rgb[2], img->is_linear, &L, &a, &b);
            sum_y += y;
            sum_y2 += y * y;
            sum_a += fmaxf(0.0f, a);
            sn++;
        }
        float avg_y = sum_y / (float)sn;
        float var_y = fmaxf(0.0f, sum_y2 / (float)sn - avg_y * avg_y);
        float avg_a = sum_a / (float)sn;
        float cost = avg_a * 2.2f + sqrtf(var_y) * 1.8f + fabsf(avg_y - ring_mean_y) * 1.6f;
        if (cost < best_cost) {
            best_cost = cost;
            donor_cx = dcx;
            donor_cy = dcy;
            has_donor = 1;
        }
    }

    int x0 = pc_clampi((int)floorf(cx - R_out), 0, W - 1);
    int x1 = pc_clampi((int)ceilf(cx + R_out), 0, W - 1);
    int y0 = pc_clampi((int)floorf(cy - R_out), 0, H - 1);
    int y1 = pc_clampi((int)ceilf(cy + R_out), 0, H - 1);
    int bw = x1 - x0 + 1;
    int bh = y1 - y0 + 1;
    float *copy = (float *)malloc((size_t)bw * (size_t)bh * 3 * sizeof(float));
    if (!copy) return;

    for (int y = y0; y <= y1; y++) {
        for (int x = x0; x <= x1; x++) {
            const float *p = &img->pixels[((size_t)y * (size_t)W + (size_t)x) * 4];
            size_t bi = ((size_t)(y - y0) * (size_t)bw + (size_t)(x - x0)) * 3;
            copy[bi + 0] = p[0];
            copy[bi + 1] = p[1];
            copy[bi + 2] = p[2];
        }
    }

    float off_x = donor_cx - cx;
    float off_y = donor_cy - cy;
    int don_x0 = (int)lroundf((float)x0 + off_x);
    int don_y0 = (int)lroundf((float)y0 + off_y);
    int don_safe = has_donor && don_x0 >= 1 && don_y0 >= 1 &&
                   (don_x0 + bw + 1) < W && (don_y0 + bh + 1) < H;

    /* Snapshot donor patch before mutating img in case patch overlaps ring edges */
    float *dcopy = NULL;
    int dbw = bw + 2, dbh = bh + 2;
    if (don_safe) {
        dcopy = (float *)malloc((size_t)dbw * (size_t)dbh * 3 * sizeof(float));
        if (dcopy) {
            for (int y = 0; y < dbh; y++) {
                int sy = don_y0 - 1 + y;
                for (int x = 0; x < dbw; x++) {
                    int sx = don_x0 - 1 + x;
                    const float *p = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
                    size_t di = ((size_t)y * (size_t)dbw + (size_t)x) * 3;
                    dcopy[di + 0] = p[0];
                    dcopy[di + 1] = p[1];
                    dcopy[di + 2] = p[2];
                }
            }
        }
    }

    for (int y = y0; y <= y1; y++) {
        for (int x = x0; x <= x1; x++) {
            float dx = (float)x - cx;
            float dy = (float)y - cy;
            float d = sqrtf(dx * dx + dy * dy);
            if (d >= R_out) continue;

            float feather = 1.0f - pc_smoothstep(R * 0.55f, R_out, d);
            float w = strength * feather;
            if (w <= 1e-4f) continue;

            /* Smooth inverse-distance harmonic interpolation of clean perimeter ring */
            float lf[3] = {0, 0, 0};
            float wsum = 0.0f;
            for (int k = 0; k < 24; k++) {
                if (!ring_ok[k]) continue;
                float rx = (float)x - ring_x[k];
                float ry = (float)y - ring_y[k];
                float rw = 1.0f / (rx * rx + ry * ry + R * R * 0.08f);
                lf[0] += ring_rgb[k][0] * rw;
                lf[1] += ring_rgb[k][1] * rw;
                lf[2] += ring_rgb[k][2] * rw;
                wsum += rw;
            }
            if (wsum > 1e-6f) {
                lf[0] /= wsum;
                lf[1] /= wsum;
                lf[2] /= wsum;
            } else {
                lf[0] = mean_rgb[0];
                lf[1] = mean_rgb[1];
                lf[2] = mean_rgb[2];
            }

            /* Transfer high-frequency skin pore texture from clean donor patch */
            float hf[3] = {0, 0, 0};
            if (dcopy) {
                int lx = (x - x0) + 1;
                int ly = (y - y0) + 1;
                const float *dc = &dcopy[((size_t)ly * (size_t)dbw + (size_t)lx) * 3];
                float avg[3] = {0, 0, 0};
                for (int oy = -1; oy <= 1; oy++) {
                    for (int ox = -1; ox <= 1; ox++) {
                        const float *dn = &dcopy[((size_t)(ly + oy) * (size_t)dbw + (size_t)(lx + ox)) * 3];
                        avg[0] += dn[0];
                        avg[1] += dn[1];
                        avg[2] += dn[2];
                    }
                }
                for (int c = 0; c < 3; c++) {
                    hf[c] = (dc[c] - avg[c] * (1.0f / 9.0f)) * 0.85f;
                }
            }

            float *dst = &img->pixels[((size_t)y * (size_t)W + (size_t)x) * 4];
            size_t bi = ((size_t)(y - y0) * (size_t)bw + (size_t)(x - x0)) * 3;
            for (int c = 0; c < 3; c++) {
                float orig = copy[bi + c];
                float healed = pc_clampf(lf[c] + hf[c], 0.0f, 1.0f);
                dst[c] = orig + (healed - orig) * w;
            }
        }
    }

    free(dcopy);
    free(copy);
}

void pc_portrait_apply_in_place(pc_image_t *img, const pc_edit_params_t *params) {
    if (!img || !img->pixels || !params) return;
    if ((params->enabled_tools & PC_TOOL_PORTRAIT) == 0) return;

    pc_init_fast_luts();
    int W = img->width;
    int H = img->height;
    if (W < 8 || H < 8) return;

    const pc_face_geom_t *f = &params->portrait_face;

    /* 1. Frequency-separated blemish healing */
    float blemish_amt = pc_clampf(params->portrait_blemish_amount / 100.0f, 0.0f, 1.0f);
    int spot_cnt = pc_clampi(params->heal_spot_count, 0, PC_MAX_HEAL_SPOTS);
    if (blemish_amt > 0.005f && spot_cnt > 0) {
        for (int i = 0; i < spot_cnt; i++) {
            pc_heal_single_spot(img, &params->heal_spots[i], f, blemish_amt);
        }
    }

    /* 2. Localized landmark-guided face enhancements */
    if (!f->valid) return;
    float skin_amt = pc_clampf(params->portrait_skin_smooth / 100.0f, 0.0f, 1.0f);
    float eye_amt = pc_clampf(params->portrait_eye_enhance / 100.0f, 0.0f, 1.0f);
    float ue_amt = pc_clampf(params->portrait_undereye / 100.0f, 0.0f, 1.0f);
    float light_amt = pc_clampf(params->portrait_face_light / 100.0f, 0.0f, 1.0f);

    if (skin_amt <= 0.005f && eye_amt <= 0.005f && ue_amt <= 0.005f && light_amt <= 0.005f) {
        return;
    }

    float pad_x = f->fw * 0.20f;
    float pad_y = f->fh * 0.20f;
    int rx0 = pc_clampi((int)floorf((f->fx - pad_x) * (float)W), 0, W - 1);
    int ry0 = pc_clampi((int)floorf((f->fy - pad_y) * (float)H), 0, H - 1);
    int rx1 = pc_clampi((int)ceilf((f->fx + f->fw + pad_x) * (float)W), rx0 + 1, W);
    int ry1 = pc_clampi((int)ceilf((f->fy + f->fh + pad_y) * (float)H), ry0 + 1, H);
    int rw = rx1 - rx0;
    int rh = ry1 - ry0;
    size_t rn = (size_t)rw * (size_t)rh;

    /* Prepare low-frequency skin RGB buffer if Even Skin is active */
    float *lf_r = NULL, *lf_g = NULL, *lf_b = NULL;
    float *sm_tmp_v = NULL, *sm_tmp_m = NULL;
    uint8_t *sm_mask = NULL;
    float *roi_r = NULL, *roi_g = NULL, *roi_b = NULL;

    if (skin_amt > 0.005f) {
        roi_r = (float *)malloc(rn * sizeof(float));
        roi_g = (float *)malloc(rn * sizeof(float));
        roi_b = (float *)malloc(rn * sizeof(float));
        lf_r = (float *)malloc(rn * sizeof(float));
        lf_g = (float *)malloc(rn * sizeof(float));
        lf_b = (float *)malloc(rn * sizeof(float));
        sm_tmp_v = (float *)malloc(rn * sizeof(float));
        sm_tmp_m = (float *)malloc(rn * sizeof(float));
        sm_mask = (uint8_t *)calloc(rn, 1);

        if (roi_r && roi_g && roi_b && lf_r && lf_g && lf_b && sm_tmp_v && sm_tmp_m && sm_mask) {
            float fcx = f->fx + f->fw * 0.5f;
            float fcy = f->fy + f->fh * 0.5f;
            float frx = f->fw * 0.48f;
            float fry = f->fh * 0.52f;
            for (int y = 0; y < rh; y++) {
                int sy = ry0 + y;
                float ny = ((float)sy + 0.5f) / (float)H;
                for (int x = 0; x < rw; x++) {
                    int sx = rx0 + x;
                    float nx = ((float)sx + 0.5f) / (float)W;
                    size_t ridx = (size_t)y * (size_t)rw + (size_t)x;
                    const float *p = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
                    roi_r[ridx] = p[0];
                    roi_g[ridx] = p[1];
                    roi_b[ridx] = p[2];
                    if (pc_pt_ellipse_d2(nx, ny, fcx, fcy, frx, fry) <= 1.0f &&
                        !pc_pt_in_excluded_feature(nx, ny, f)) {
                        float L, a, b;
                        pc_pt_rgb_to_oklab(p[0], p[1], p[2], img->is_linear, &L, &a, &b);
                        if (a > 0.005f && b > 0.003f && L > 0.22f && L < 0.96f) {
                            sm_mask[ridx] = 1;
                        }
                    }
                }
            }
            int sm_rad = pc_clampi((int)lroundf((f->fw * (float)W) * 0.032f), 3, 22);
            pc_masked_box_blur(roi_r, sm_mask, rw, rh, sm_rad, sm_tmp_v, sm_tmp_m, lf_r);
            pc_masked_box_blur(roi_g, sm_mask, rw, rh, sm_rad, sm_tmp_v, sm_tmp_m, lf_g);
            pc_masked_box_blur(roi_b, sm_mask, rw, rh, sm_rad, sm_tmp_v, sm_tmp_m, lf_b);
        } else {
            skin_amt = 0.0f;
        }
    }

    float fcx = f->fx + f->fw * 0.5f;
    float fcy = f->fy + f->fh * 0.5f;
    float frx = f->fw * 0.50f;
    float fry = f->fh * 0.54f;

    /* Copy ROI for subtle eye micro-clarity */
    float *orig_roi = NULL;
    if (eye_amt > 0.005f) {
        orig_roi = (float *)malloc(rn * 3 * sizeof(float));
        if (orig_roi) {
            for (int y = 0; y < rh; y++) {
                int sy = ry0 + y;
                for (int x = 0; x < rw; x++) {
                    int sx = rx0 + x;
                    const float *p = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
                    size_t oi = ((size_t)y * (size_t)rw + (size_t)x) * 3;
                    orig_roi[oi + 0] = p[0];
                    orig_roi[oi + 1] = p[1];
                    orig_roi[oi + 2] = p[2];
                }
            }
        }
    }

    for (int y = 0; y < rh; y++) {
        int sy = ry0 + y;
        float ny = ((float)sy + 0.5f) / (float)H;
        for (int x = 0; x < rw; x++) {
            int sx = rx0 + x;
            float nx = ((float)sx + 0.5f) / (float)W;
            size_t ridx = (size_t)y * (size_t)rw + (size_t)x;
            float *px = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
            float r = px[0], g = px[1], b = px[2];

            /* Even Skin: smooth low-frequency blotchiness, preserve 92% of pores */
            if (skin_amt > 0.005f && sm_mask && sm_mask[ridx]) {
                float d2 = pc_pt_ellipse_d2(nx, ny, fcx, fcy, frx * 0.94f, fry * 0.94f);
                float fw = 1.0f - pc_smoothstep(0.55f, 1.0f, d2);
                float blend = skin_amt * fw * 0.52f;
                r = r + (lf_r[ridx] - r) * blend;
                g = g + (lf_g[ridx] - g) * blend;
                b = b + (lf_b[ridx] - b) * blend;
                /* Preserve crisp micro-pore texture */
                float y_orig = pc_luma(roi_r[ridx], roi_g[ridx], roi_b[ridx]);
                float y_cur = pc_luma(r, g, b);
                if (x > 0 && x + 1 < rw && y > 0 && y + 1 < rh) {
                    float n_avg = (pc_luma(roi_r[ridx - 1], roi_g[ridx - 1], roi_b[ridx - 1]) +
                                   pc_luma(roi_r[ridx + 1], roi_g[ridx + 1], roi_b[ridx + 1]) +
                                   pc_luma(roi_r[ridx - (size_t)rw], roi_g[ridx - (size_t)rw], roi_b[ridx - (size_t)rw]) +
                                   pc_luma(roi_r[ridx + (size_t)rw], roi_g[ridx + (size_t)rw], roi_b[ridx + (size_t)rw])) * 0.25f;
                    float pore_hf = (y_orig - n_avg) * 0.92f;
                    float delta = (y_cur + pore_hf * blend) - y_cur;
                    r += delta; g += delta; b += delta;
                }
            }

            /* Under-Eye crescent softening */
            if (ue_amt > 0.005f) {
                float d2l = pc_pt_ellipse_d2(nx, ny, f->lex, f->ley + f->lery * 1.90f, f->lerx * 1.18f, f->lery * 0.92f);
                float d2r = pc_pt_ellipse_d2(nx, ny, f->rex, f->rey + f->rery * 1.90f, f->rerx * 1.18f, f->rery * 0.92f);
                float d2 = fminf(d2l, d2r);
                if (d2 < 1.0f) {
                    float L, a, bb;
                    pc_pt_rgb_to_oklab(r, g, b, img->is_linear, &L, &a, &bb);
                    if (a > 0.003f && L > 0.16f) {
                        float fw = (1.0f - pc_smoothstep(0.18f, 1.0f, d2)) * ue_amt;
                        float lift = (1.0f - pc_clampf(L, 0.0f, 1.0f)) * fw * 0.13f;
                        r += lift * 1.04f;
                        g += lift * 0.98f;
                        b += lift * 0.90f;
                    }
                }
            }

            /* Eye clarity, gentle iris lift & catchlight boost */
            if (eye_amt > 0.005f) {
                float d2l = pc_pt_ellipse_d2(nx, ny, f->lex, f->ley, f->lerx * 1.25f, f->lery * 1.35f);
                float d2r = pc_pt_ellipse_d2(nx, ny, f->rex, f->rey, f->rerx * 1.25f, f->rery * 1.35f);
                float d2 = fminf(d2l, d2r);
                if (d2 < 1.0f) {
                    float fw = (1.0f - pc_smoothstep(0.25f, 1.0f, d2)) * eye_amt;
                    float y_cur = pc_luma(r, g, b);
                    float lift = fw * 0.09f * (1.0f - y_cur * 0.45f);
                    float catch_k = pc_smoothstep(0.62f, 0.92f, y_cur) * fw * 0.14f;
                    r += lift + catch_k;
                    g += lift + catch_k;
                    b += lift + catch_k * 1.02f;

                    if (orig_roi && x > 0 && x + 1 < rw && y > 0 && y + 1 < rh) {
                        size_t oi = ridx * 3;
                        for (int c = 0; c < 3; c++) {
                            float avg = (orig_roi[oi - 3 + (size_t)c] +
                                         orig_roi[oi + 3 + (size_t)c] +
                                         orig_roi[oi - (size_t)rw * 3 + (size_t)c] +
                                         orig_roi[oi + (size_t)rw * 3 + (size_t)c]) * 0.25f;
                            float hf = orig_roi[oi + (size_t)c] - avg;
                            if (c == 0) r += hf * fw * 0.55f;
                            else if (c == 1) g += hf * fw * 0.55f;
                            else b += hf * fw * 0.55f;
                        }
                    }
                }
            }

            /* Soft face fill light protecting highlights */
            if (light_amt > 0.005f) {
                float d2 = pc_pt_ellipse_d2(nx, ny, fcx, fcy, frx * 1.18f, fry * 1.18f);
                if (d2 < 1.0f) {
                    float fw = (1.0f - pc_smoothstep(0.08f, 1.0f, d2)) * light_amt;
                    float y_cur = pc_luma(r, g, b);
                    float protect = 1.0f - pc_smoothstep(0.62f, 0.98f, y_cur);
                    float gain = 1.0f + fw * 0.22f * protect;
                    r *= gain;
                    g *= gain;
                    b *= gain;
                }
            }

            px[0] = pc_clampf(r, 0.0f, 1.0f);
            px[1] = pc_clampf(g, 0.0f, 1.0f);
            px[2] = pc_clampf(b, 0.0f, 1.0f);
        }
    }

    free(orig_roi);
    free(roi_r); free(roi_g); free(roi_b);
    free(lf_r); free(lf_g); free(lf_b);
    free(sm_tmp_v); free(sm_tmp_m); free(sm_mask);
}
