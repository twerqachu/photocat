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
    float *blur_B = (float *)malloc(dn * sizeof(float));
    float *resp = (float *)calloc(dn, sizeof(float));
    float *da_map = (float *)calloc(dn, sizeof(float));
    float *dL_map = (float *)calloc(dn, sizeof(float));

    pc_spot_cand_t cands[256];
    int cand_cnt = 0;

    if (tmp_v && tmp_m && blur_L && blur_A && blur_B && resp && da_map && dL_map && skin_cnt >= 32) {
        int scales[2] = { r1, r2 };
        for (int si = 0; si < 2; si++) {
            int sc = scales[si];
            pc_masked_box_blur(Lbuf, skin_mask, dw, dh, sc, tmp_v, tmp_m, blur_L);
            pc_masked_box_blur(Abuf, skin_mask, dw, dh, sc, tmp_v, tmp_m, blur_A);
            pc_masked_box_blur(Bbuf, skin_mask, dw, dh, sc, tmp_v, tmp_m, blur_B);

            for (size_t i = 0; i < dn; i++) {
                if (inner_mask[i] && skin_mask[i]) {
                    float da = fmaxf(0.0f, Abuf[i] - blur_A[i]);
                    float dL = fmaxf(0.0f, blur_L[i] - Lbuf[i]);
                    float db = Bbuf[i] - blur_B[i];
                    da_map[i] = da;
                    dL_map[i] = dL;
                    /* Reject melanin moles/freckles (dark or brown with low erythema/darkness ratio).
                     * Only inflamed red blemishes (high OkLab +a relative to dL and +b) score high. */
                    int is_mole = (da < 0.014f) ||
                                  (dL > 0.032f && (da / (dL + 1e-4f)) < 0.42f) ||
                                  (db > da * 0.95f && dL > 0.018f);
                    if (is_mole) {
                        resp[i] = 0.0f;
                    } else {
                        resp[i] = da * 6.0f + fminf(dL, da * 1.6f) * 1.1f;
                    }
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
                        float rad_norm = pc_clampf((scale_full * 1.25f) / (float)min_dim, 0.0038f, 0.022f);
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

    free(tmp_v); free(tmp_m); free(blur_L); free(blur_A); free(blur_B);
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
    float R = pc_clampf(spot->radius * (float)min_dim, 2.5f, 80.0f);
    float R_heal = R * 1.15f;
    float ring_r = R * 1.22f;

    /* 1. Sample 24 perimeter pixels in OkLab for clean skin baseline & texture energy */
    float ring_L[24], ring_a[24], ring_b[24], ring_y[24];
    float sort_L[24], sort_a[24], sort_b[24];
    int ring_ok[24];
    int valid_cnt = 0;

    for (int k = 0; k < 24; k++) {
        float ang = (float)k * (6.2831853f / 24.0f);
        float px = cx + cosf(ang) * ring_r;
        float py = cy + sinf(ang) * ring_r;
        if (px < 1.0f || px >= (float)(W - 1) || py < 1.0f || py >= (float)(H - 1)) {
            ring_ok[k] = 0;
            continue;
        }
        float rgb[3];
        pc_sample_bilinear(img->pixels, W, H, px, py, rgb);
        float L, a, b;
        pc_pt_rgb_to_oklab(rgb[0], rgb[1], rgb[2], img->is_linear, &L, &a, &b);
        ring_L[k] = L;
        ring_a[k] = a;
        ring_b[k] = b;
        ring_y[k] = pc_luma(rgb[0], rgb[1], rgb[2]);
        sort_L[valid_cnt] = L;
        sort_a[valid_cnt] = a;
        sort_b[valid_cnt] = b;
        valid_cnt++;
        ring_ok[k] = 1;
    }
    if (valid_cnt < 6) return;

    qsort(sort_L, (size_t)valid_cnt, sizeof(float), pc_cmp_float_asc);
    qsort(sort_a, (size_t)valid_cnt, sizeof(float), pc_cmp_float_asc);
    qsort(sort_b, (size_t)valid_cnt, sizeof(float), pc_cmp_float_asc);
    float med_L = sort_L[valid_cnt / 2];
    float med_a = sort_a[valid_cnt / 2];
    float med_b = sort_b[valid_cnt / 2];

    double sum_ry = 0.0, sum_ry2 = 0.0;
    int kept_cnt = 0;
    for (int k = 0; k < 24; k++) {
        if (!ring_ok[k]) continue;
        if (fabsf(ring_L[k] - med_L) > 0.22f) {
            ring_ok[k] = 0;
            continue;
        }
        sum_ry += (double)ring_y[k];
        sum_ry2 += (double)(ring_y[k] * ring_y[k]);
        kept_cnt++;
    }
    if (kept_cnt < 4) return;
    double mean_ry = sum_ry / (double)kept_cnt;
    float ring_std_y = sqrtf(fmaxf(0.0f, (float)(sum_ry2 / (double)kept_cnt - mean_ry * mean_ry)));

    /* 2. Build padded patch bounding box so Dirichlet boundary lies strictly inside [0..bw-1]x[0..bh-1] */
    int pad = (int)ceilf(R_heal) + 2;
    int icx = (int)lroundf(cx);
    int icy = (int)lroundf(cy);
    int x0 = pc_clampi(icx - pad, 0, W - 1);
    int x1 = pc_clampi(icx + pad, 0, W - 1);
    int y0 = pc_clampi(icy - pad, 0, H - 1);
    int y1 = pc_clampi(icy + pad, 0, H - 1);
    int bw = x1 - x0 + 1;
    int bh = y1 - y0 + 1;
    if (bw < 5 || bh < 5) return;
    size_t bn = (size_t)bw * (size_t)bh;

    /* 3. Search 2 rings x 16 angles for a texture-matched clean skin donor patch */
    int best_don_dx = 0, best_don_dy = 0;
    float best_cost = FLT_MAX;
    int has_donor = 0;
    const float dist_mults[2] = { 1.95f, 2.65f };

    for (int ri = 0; ri < 2; ri++) {
        float ddist = R * dist_mults[ri];
        for (int k = 0; k < 16; k++) {
            float ang = (float)k * (6.2831853f / 16.0f);
            int ddx = (int)lroundf(cosf(ang) * ddist);
            int ddy = (int)lroundf(sinf(ang) * ddist);
            int dx0 = x0 + ddx;
            int dy0 = y0 + ddy;
            int dx1 = x1 + ddx;
            int dy1 = y1 + ddy;
            if (dx0 < 1 || dy0 < 1 || dx1 >= W - 1 || dy1 >= H - 1) continue;

            float dcx = cx + (float)ddx;
            float dcy = cy + (float)ddy;
            if (face && face->valid) {
                float e = R * 0.6f;
                if (pc_pt_in_excluded_feature(dcx / (float)W, dcy / (float)H, face) ||
                    pc_pt_in_excluded_feature((dcx - e) / (float)W, dcy / (float)H, face) ||
                    pc_pt_in_excluded_feature((dcx + e) / (float)W, dcy / (float)H, face) ||
                    pc_pt_in_excluded_feature(dcx / (float)W, (dcy - e) / (float)H, face) ||
                    pc_pt_in_excluded_feature(dcx / (float)W, (dcy + e) / (float)H, face)) {
                    continue;
                }
            }

            /* 3x3 grid inside candidate donor patch: reject non-skin/hair/blemish spikes, match pore energy */
            int reject = 0;
            double c_sum_L = 0.0, c_sum_y = 0.0, c_sum_y2 = 0.0, c_sum_ex_a = 0.0;
            float max_dark_dip = 0.0f;
            float step = R * 0.55f;
            for (int sy_i = -1; sy_i <= 1 && !reject; sy_i++) {
                for (int sx_i = -1; sx_i <= 1; sx_i++) {
                    int px = pc_clampi((int)lroundf(dcx + (float)sx_i * step), 1, W - 2);
                    int py = pc_clampi((int)lroundf(dcy + (float)sy_i * step), 1, H - 2);
                    const float *p = &img->pixels[((size_t)py * (size_t)W + (size_t)px) * 4];
                    float L, a, b;
                    pc_pt_rgb_to_oklab(p[0], p[1], p[2], img->is_linear, &L, &a, &b);
                    float ex_a = fmaxf(0.0f, a - med_a);
                    if (fabsf(L - med_L) > 0.24f || a < 0.003f || fabsf(b - med_b) > 0.085f || ex_a > 0.018f) {
                        reject = 1;
                        break;
                    }
                    float y = pc_luma(p[0], p[1], p[2]);
                    float dip = fmaxf(0.0f, med_L - L);
                    if (dip > max_dark_dip) max_dark_dip = dip;
                    c_sum_L += (double)L;
                    c_sum_y += (double)y;
                    c_sum_y2 += (double)(y * y);
                    c_sum_ex_a += (double)ex_a;
                }
            }
            if (reject) continue;

            float avg_L = (float)(c_sum_L / 9.0);
            double avg_y = c_sum_y / 9.0;
            float cand_std_y = sqrtf(fmaxf(0.0f, (float)(c_sum_y2 / 9.0 - avg_y * avg_y)));
            float mean_ex_a = (float)(c_sum_ex_a / 9.0);

            float cost = mean_ex_a * 4.0f
                       + fabsf(avg_L - med_L) * 2.4f
                       + fabsf(cand_std_y - ring_std_y) * 1.4f
                       + max_dark_dip * 2.0f;
            if (cost < best_cost) {
                best_cost = cost;
                best_don_dx = ddx;
                best_don_dy = ddy;
                has_donor = 1;
            }
        }
    }

    /* Relaxed donor search fallback so we NEVER fall back to D=0 circular blur */
    if (!has_donor) {
        float fallback_cost = FLT_MAX;
        for (int ri = 0; ri < 2; ri++) {
            float ddist = R * dist_mults[ri];
            for (int k = 0; k < 16; k++) {
                float ang = (float)k * (6.2831853f / 16.0f);
                int ddx = (int)lroundf(cosf(ang) * ddist);
                int ddy = (int)lroundf(sinf(ang) * ddist);
                int dx0 = x0 + ddx, dy0 = y0 + ddy, dx1 = x1 + ddx, dy1 = y1 + ddy;
                if (dx0 < 1 || dy0 < 1 || dx1 >= W - 1 || dy1 >= H - 1) continue;
                int px = pc_clampi((int)lroundf(cx + (float)ddx), 1, W - 2);
                int py = pc_clampi((int)lroundf(cy + (float)ddy), 1, H - 2);
                const float *p = &img->pixels[((size_t)py * (size_t)W + (size_t)px) * 4];
                float L, a, b;
                pc_pt_rgb_to_oklab(p[0], p[1], p[2], img->is_linear, &L, &a, &b);
                float c = fabsf(L - med_L) * 2.5f + fabsf(a - med_a) * 4.0f + fabsf(b - med_b) * 2.0f;
                if (c < fallback_cost) {
                    fallback_cost = c;
                    best_don_dx = ddx;
                    best_don_dy = ddy;
                    has_donor = 1;
                }
            }
        }
    }

    /* 4. Snapshot exact integer-aligned Target T, Donor D, and interior Poisson mask */
    float *T = (float *)malloc(bn * 3 * sizeof(float));
    float *D = (float *)calloc(bn * 3, sizeof(float));
    float *Hm = (float *)calloc(bn * 3, sizeof(float));
    uint8_t *mask = (uint8_t *)calloc(bn, 1);
    if (!T || !D || !Hm || !mask) {
        free(T); free(D); free(Hm); free(mask);
        return;
    }

    for (int y = 0; y < bh; y++) {
        int gy = y0 + y;
        for (int x = 0; x < bw; x++) {
            int gx = x0 + x;
            size_t bi = (size_t)y * (size_t)bw + (size_t)x;
            const float *tp = &img->pixels[((size_t)gy * (size_t)W + (size_t)gx) * 4];
            T[bi * 3 + 0] = tp[0];
            T[bi * 3 + 1] = tp[1];
            T[bi * 3 + 2] = tp[2];
            if (has_donor) {
                int sx = gx + best_don_dx;
                int sy = gy + best_don_dy;
                const float *dp = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
                D[bi * 3 + 0] = dp[0];
                D[bi * 3 + 1] = dp[1];
                D[bi * 3 + 2] = dp[2];
            }

            if (x >= 1 && x < bw - 1 && y >= 1 && y < bh - 1) {
                float dx = (float)gx - cx;
                float dy = (float)gy - cy;
                float d = sqrtf(dx * dx + dy * dy);
                float ang = atan2f(dy, dx);
                float phase = fmodf(cx * 0.13f + cy * 0.29f, 6.2831853f);
                float r_org = R_heal * (0.86f + 0.14f * cosf(3.0f * ang + phase) + 0.08f * sinf(5.0f * ang - phase));
                if (d < r_org) {
                    int keep_hair = 0;
                    if (d > r_org * 0.65f) {
                        float L, a, b;
                        pc_pt_rgb_to_oklab(tp[0], tp[1], tp[2], img->is_linear, &L, &a, &b);
                        if (fabsf(L - med_L) > 0.24f) keep_hair = 1;
                    }
                    if (!keep_hair) mask[bi] = 1;
                }
            }
        }
    }

    /* 5. Boundary Dirichlet conditions: H = T - D outside mask; initialize interior to boundary mean */
    double bsum[3] = {0.0, 0.0, 0.0};
    int bcnt = 0;
    for (int y = 0; y < bh; y++) {
        for (int x = 0; x < bw; x++) {
            size_t bi = (size_t)y * (size_t)bw + (size_t)x;
            if (mask[bi]) continue;
            float hr = T[bi * 3 + 0] - D[bi * 3 + 0];
            float hg = T[bi * 3 + 1] - D[bi * 3 + 1];
            float hb = T[bi * 3 + 2] - D[bi * 3 + 2];
            Hm[bi * 3 + 0] = hr;
            Hm[bi * 3 + 1] = hg;
            Hm[bi * 3 + 2] = hb;

            int adj = (x > 0 && mask[bi - 1]) || (x + 1 < bw && mask[bi + 1]) ||
                      (y > 0 && mask[bi - (size_t)bw]) || (y + 1 < bh && mask[bi + (size_t)bw]);
            if (adj) {
                bsum[0] += (double)hr;
                bsum[1] += (double)hg;
                bsum[2] += (double)hb;
                bcnt++;
            }
        }
    }
    if (bcnt > 0) {
        float init_r = (float)(bsum[0] / (double)bcnt);
        float init_g = (float)(bsum[1] / (double)bcnt);
        float init_b = (float)(bsum[2] / (double)bcnt);
        for (size_t i = 0; i < bn; i++) {
            if (mask[i]) {
                Hm[i * 3 + 0] = init_r;
                Hm[i * 3 + 1] = init_g;
                Hm[i * 3 + 2] = init_b;
            }
        }
    }

    /* 6. Solve Laplace's equation ΔH = 0 via Gauss-Seidel SOR (preserves 100% of donor pore texture) */
    float omega = pc_clampf(2.0f / (1.0f + sinf(3.14159265f / fmaxf(4.0f, 2.0f * R_heal))), 1.45f, 1.88f);
    int iters = pc_clampi((int)lroundf(R_heal * 3.5f), 40, 180);
    size_t row_s = (size_t)bw;

    for (int it = 0; it < iters; it++) {
        for (int y = 1; y < bh - 1; y++) {
            size_t row = (size_t)y * row_s;
            for (int x = 1; x < bw - 1; x++) {
                size_t bi = row + (size_t)x;
                if (!mask[bi]) continue;
                float *hc = &Hm[bi * 3];
                const float *hl = &Hm[(bi - 1) * 3];
                const float *hr = &Hm[(bi + 1) * 3];
                const float *hu = &Hm[(bi - row_s) * 3];
                const float *hd = &Hm[(bi + row_s) * 3];
                float avg_r = 0.25f * (hl[0] + hr[0] + hu[0] + hd[0]);
                float avg_g = 0.25f * (hl[1] + hr[1] + hu[1] + hd[1]);
                float avg_b = 0.25f * (hl[2] + hr[2] + hu[2] + hd[2]);
                hc[0] += omega * (avg_r - hc[0]);
                hc[1] += omega * (avg_g - hc[1]);
                hc[2] += omega * (avg_b - hc[2]);
            }
        }
    }

    /* 7. Reconstruct U = D + H and blend seamlessly into img */
    int is_lin = img->is_linear;
    for (int y = 1; y < bh - 1; y++) {
        int gy = y0 + y;
        size_t row = (size_t)y * row_s;
        for (int x = 1; x < bw - 1; x++) {
            size_t bi = row + (size_t)x;
            if (!mask[bi]) continue;
            int gx = x0 + x;
            float *dst = &img->pixels[((size_t)gy * (size_t)W + (size_t)gx) * 4];
            for (int c = 0; c < 3; c++) {
                float orig = T[bi * 3 + (size_t)c];
                float healed = D[bi * 3 + (size_t)c] + Hm[bi * 3 + (size_t)c];
                healed = is_lin ? fmaxf(healed, 0.0f) : pc_clampf(healed, 0.0f, 1.0f);
                dst[c] = orig + (healed - orig) * strength;
            }
        }
    }

    free(T);
    free(D);
    free(Hm);
    free(mask);
}

/* ============================================================================
 * Generative Skin Blemish Inpainting (Organic Irregular Mask + MI-GAN ONNX)
 * ============================================================================ */

static void pc_box_blur_scalar_float(const float *src, int w, int h, int radius,
                                     float *tmp, float *dst) {
    if (radius <= 0) {
        memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }
    for (int y = 0; y < h; y++) {
        size_t row = (size_t)y * (size_t)w;
        float sum = 0.0f;
        int cnt = 0;
        int xe = pc_clampi(radius, 0, w - 1);
        for (int x = 0; x <= xe; x++) { sum += src[row + (size_t)x]; cnt++; }
        for (int x = 0; x < w; x++) {
            tmp[row + (size_t)x] = sum / (float)cnt;
            int ox = x - radius, ix = x + radius + 1;
            if (ox >= 0) { sum -= src[row + (size_t)ox]; cnt--; }
            if (ix < w) { sum += src[row + (size_t)ix]; cnt++; }
        }
    }
    for (int x = 0; x < w; x++) {
        float sum = 0.0f;
        int cnt = 0;
        int ye = pc_clampi(radius, 0, h - 1);
        for (int y = 0; y <= ye; y++) { sum += tmp[(size_t)y * (size_t)w + (size_t)x]; cnt++; }
        for (int y = 0; y < h; y++) {
            dst[(size_t)y * (size_t)w + (size_t)x] = sum / (float)cnt;
            int oy = y - radius, iy = y + radius + 1;
            if (oy >= 0) { sum -= tmp[(size_t)oy * (size_t)w + (size_t)x]; cnt--; }
            if (iy < h) { sum += tmp[(size_t)iy * (size_t)w + (size_t)x]; cnt++; }
        }
    }
}

static int pc_heal_spots_generative(pc_image_t *img,
                                    const pc_heal_spot_t *spots, int spot_cnt,
                                    const pc_face_geom_t *face, float global_amt) {
    if (!pc_ai_has_inpaint_model() || !img || !img->pixels || spot_cnt <= 0) return 0;

    int W = img->width, H = img->height;
    int min_dim = W < H ? W : H;
    if (W < 32 || H < 32) return 0;

    /* 1. Compute tight bounding box covering all active spots with rich skin context */
    float bx0 = (float)W, by0 = (float)H, bx1 = 0.0f, by1 = 0.0f;
    float max_R = 4.0f;
    int active_cnt = 0;
    for (int i = 0; i < spot_cnt; i++) {
        float st = pc_clampf(spots[i].strength * global_amt, 0.0f, 1.0f);
        if (st <= 0.005f) continue;
        float cx = spots[i].x * (float)W;
        float cy = spots[i].y * (float)H;
        float R = pc_clampf(spots[i].radius * (float)min_dim, 3.0f, 80.0f);
        if (cx + R < 0.0f || cy + R < 0.0f || cx - R > (float)W || cy - R > (float)H) continue; /* cropped away */
        if (R > max_R) max_R = R;
        if (cx - R < bx0) bx0 = cx - R;
        if (cy - R < by0) by0 = cy - R;
        if (cx + R > bx1) bx1 = cx + R;
        if (cy + R > by1) by1 = cy + R;
        active_cnt++;
    }
    if (active_cnt == 0) return 1;

    float pad = fmaxf(96.0f, max_R * 6.0f);
    int x0 = pc_clampi((int)floorf(bx0 - pad), 0, W - 1);
    int y0 = pc_clampi((int)floorf(by0 - pad), 0, H - 1);
    int x1 = pc_clampi((int)ceilf(bx1 + pad), x0 + 1, W);
    int y1 = pc_clampi((int)ceilf(by1 + pad), y0 + 1, H);
    int cw = x1 - x0;
    int ch = y1 - y0;

    /* Ensure at least 256x256 context window if image is large enough */
    int target_min = 256;
    if (cw < target_min && W >= target_min) {
        int need = target_min - cw;
        x0 = pc_clampi(x0 - need / 2, 0, W - target_min);
        x1 = x0 + target_min;
        cw = target_min;
    }
    if (ch < target_min && H >= target_min) {
        int need = target_min - ch;
        y0 = pc_clampi(y0 - need / 2, 0, H - target_min);
        y1 = y0 + target_min;
        ch = target_min;
    }
    /* Cap crop at 1024x1024 so inference stays fast and crisp */
    if (cw > 1024 || ch > 1024) return 0;

    size_t cn = (size_t)cw * (size_t)ch;
    uint8_t *rgb_chw = (uint8_t *)malloc(cn * 3);
    uint8_t *out_chw = (uint8_t *)malloc(cn * 3);
    uint8_t *mask_u8 = (uint8_t *)malloc(cn);
    uint8_t *raw_hole = (uint8_t *)calloc(cn, 1);
    float *hard_w = (float *)calloc(cn, sizeof(float));
    float *soft_w = (float *)calloc(cn, sizeof(float));
    float *tmp_w = (float *)malloc(cn * sizeof(float));
    if (!rgb_chw || !out_chw || !mask_u8 || !raw_hole || !hard_w || !soft_w || !tmp_w) {
        free(rgb_chw); free(out_chw); free(mask_u8); free(raw_hole);
        free(hard_w); free(soft_w); free(tmp_w);
        return 0;
    }
    memset(mask_u8, 255, cn); /* MI-GAN: 255 = known, 0 = hole to generate */

    /* 2. Pack sRGB uint8 crop */
    int is_lin = img->is_linear;
    for (int y = 0; y < ch; y++) {
        int gy = y0 + y;
        const float *srow = &img->pixels[((size_t)gy * (size_t)W + (size_t)x0) * 4];
        size_t crow = (size_t)y * (size_t)cw;
        for (int x = 0; x < cw; x++) {
            float r = srow[x * 4 + 0];
            float g = srow[x * 4 + 1];
            float b = srow[x * 4 + 2];
            if (is_lin) {
                r = pc_linear_to_srgb_fast(r);
                g = pc_linear_to_srgb_fast(g);
                b = pc_linear_to_srgb_fast(b);
            }
            size_t idx = crow + (size_t)x;
            rgb_chw[idx]          = (uint8_t)(pc_clampf(r, 0.0f, 1.0f) * 255.0f + 0.5f);
            rgb_chw[cn + idx]     = (uint8_t)(pc_clampf(g, 0.0f, 1.0f) * 255.0f + 0.5f);
            rgb_chw[2 * cn + idx] = (uint8_t)(pc_clampf(b, 0.0f, 1.0f) * 255.0f + 0.5f);
        }
    }

    /* 3. Build pixel-accurate organic irregular masks for every blemish (NEVER a circle) */
    int any_hole = 0;
    for (int si = 0; si < spot_cnt; si++) {
        float strength = pc_clampf(spots[si].strength * global_amt, 0.0f, 1.0f);
        if (strength <= 0.005f) continue;

        float cx = spots[si].x * (float)W;
        float cy = spots[si].y * (float)H;
        float R = pc_clampf(spots[si].radius * (float)min_dim, 3.0f, 80.0f);
        float ring_r = R * 1.30f;

        /* Clean surrounding skin baseline in OkLab */
        float sort_L[24], sort_a[24], sort_b[24];
        int vc = 0;
        for (int k = 0; k < 24; k++) {
            float ang = (float)k * (6.2831853f / 24.0f);
            float px = cx + cosf(ang) * ring_r;
            float py = cy + sinf(ang) * ring_r;
            if (px < 1.0f || px >= (float)(W - 1) || py < 1.0f || py >= (float)(H - 1)) continue;
            float rgb[3];
            pc_sample_bilinear(img->pixels, W, H, px, py, rgb);
            pc_pt_rgb_to_oklab(rgb[0], rgb[1], rgb[2], is_lin, &sort_L[vc], &sort_a[vc], &sort_b[vc]);
            vc++;
        }
        float med_L = 0.62f, med_a = 0.045f, med_b = 0.055f;
        if (vc >= 4) {
            qsort(sort_L, (size_t)vc, sizeof(float), pc_cmp_float_asc);
            qsort(sort_a, (size_t)vc, sizeof(float), pc_cmp_float_asc);
            qsort(sort_b, (size_t)vc, sizeof(float), pc_cmp_float_asc);
            med_L = sort_L[vc / 2];
            med_a = sort_a[vc / 2];
            med_b = sort_b[vc / 2];
        }

        int sr = (int)ceilf(R * 1.35f) + 2;
        int lx0 = pc_clampi((int)floorf(cx) - x0 - sr, 1, cw - 2);
        int ly0 = pc_clampi((int)floorf(cy) - y0 - sr, 1, ch - 2);
        int lx1 = pc_clampi((int)ceilf(cx) - x0 + sr, lx0, cw - 2);
        int ly1 = pc_clampi((int)ceilf(cy) - y0 + sr, ly0, ch - 2);

        /* Find peak blemish anomaly near spot center */
        float peak = 0.0f;
        for (int ly = ly0; ly <= ly1; ly++) {
            float gy = (float)(y0 + ly);
            for (int lx = lx0; lx <= lx1; lx++) {
                float gx = (float)(x0 + lx);
                float d = hypotf(gx - cx, gy - cy);
                if (d > R * 0.85f) continue;
                const float *p = &img->pixels[((size_t)(y0 + ly) * (size_t)W + (size_t)(x0 + lx)) * 4];
                float L, a, b;
                pc_pt_rgb_to_oklab(p[0], p[1], p[2], is_lin, &L, &a, &b);
                float sc = fmaxf(0.0f, a - med_a) * 5.0f + fmaxf(0.0f, med_L - L) * 1.8f + fabsf(b - med_b) * 1.0f;
                if (sc > peak) peak = sc;
            }
        }
        float thr = fmaxf(0.042f, peak * 0.30f);
        float phase = fmodf(cx * 0.17f + cy * 0.31f + (float)si * 1.7f, 6.2831853f);

        /* Mark irregular blemish pixels + wavy organic core (never a geometric circle) */
        for (int ly = ly0; ly <= ly1; ly++) {
            float gy = (float)(y0 + ly);
            float ny = (gy + 0.5f) / (float)H;
            for (int lx = lx0; lx <= lx1; lx++) {
                float gx = (float)(x0 + lx);
                float dx = gx - cx, dy = gy - cy;
                float d = sqrtf(dx * dx + dy * dy);
                if (d > R * 1.35f) continue;
                float nx = (gx + 0.5f) / (float)W;
                if (face && face->valid && pc_pt_in_excluded_feature(nx, ny, face)) continue;

                const float *p = &img->pixels[((size_t)(y0 + ly) * (size_t)W + (size_t)(x0 + lx)) * 4];
                float L, a, b;
                pc_pt_rgb_to_oklab(p[0], p[1], p[2], is_lin, &L, &a, &b);
                if (d > R * 0.72f && fabsf(L - med_L) > 0.25f) continue; /* protect hair/eyelashes */

                float sc = fmaxf(0.0f, a - med_a) * 5.0f + fmaxf(0.0f, med_L - L) * 1.8f + fabsf(b - med_b) * 1.0f;
                float ang = atan2f(dy, dx);
                float r_core = R * (0.76f + 0.16f * cosf(3.0f * ang + phase) + 0.10f * sinf(5.0f * ang - phase));
                if (d < r_core || (d < R * 1.25f && sc >= thr)) {
                    size_t ci = (size_t)ly * (size_t)cw + (size_t)lx;
                    raw_hole[ci] = 1;
                    if (strength > hard_w[ci]) hard_w[ci] = strength;
                    any_hole = 1;
                }
            }
        }
    }

    if (!any_hole) {
        free(rgb_chw); free(out_chw); free(mask_u8); free(raw_hole);
        free(hard_w); free(soft_w); free(tmp_w);
        return 1;
    }

    /* 4. Morphological dilation of organic hole by 2..5 px so red/dark halo is fully inside MI-GAN mask */
    int dil_r = pc_clampi((int)lroundf(max_R * 0.22f), 2, 5);
    for (int y = 0; y < ch; y++) {
        for (int x = 0; x < cw; x++) {
            size_t ci = (size_t)y * (size_t)cw + (size_t)x;
            if (!raw_hole[ci]) continue;
            float wv = hard_w[ci];
            int dy0 = pc_clampi(y - dil_r, 0, ch - 1);
            int dy1 = pc_clampi(y + dil_r, 0, ch - 1);
            int dx0 = pc_clampi(x - dil_r, 0, cw - 1);
            int dx1 = pc_clampi(x + dil_r, 0, cw - 1);
            int r2 = dil_r * dil_r;
            for (int yy = dy0; yy <= dy1; yy++) {
                int dy = yy - y;
                size_t row = (size_t)yy * (size_t)cw;
                for (int xx = dx0; xx <= dx1; xx++) {
                    int dx = xx - x;
                    if (dx * dx + dy * dy <= r2) {
                        size_t ni = row + (size_t)xx;
                        mask_u8[ni] = 0;
                        if (wv > soft_w[ni]) soft_w[ni] = wv;
                    }
                }
            }
        }
    }

    /* 5. Run MI-GAN generative inpainting in ONE batched pass (LRU cached) */
    pc_status_t st = pc_ai_inpaint_rgb8(rgb_chw, mask_u8, cw, ch, out_chw);
    if (st != PC_OK) {
        free(rgb_chw); free(out_chw); free(mask_u8); free(raw_hole);
        free(hard_w); free(soft_w); free(tmp_w);
        return 0;
    }

    /* 6. Softly feather the organic blend mask and composite generated skin back seamlessly */
    int feather_r = pc_clampi((int)lroundf(max_R * 0.20f), 2, 5);
    pc_box_blur_scalar_float(soft_w, cw, ch, feather_r, tmp_w, hard_w);

    for (int y = 0; y < ch; y++) {
        int gy = y0 + y;
        float *drow = &img->pixels[((size_t)gy * (size_t)W + (size_t)x0) * 4];
        size_t crow = (size_t)y * (size_t)cw;
        for (int x = 0; x < cw; x++) {
            size_t idx = crow + (size_t)x;
            float bw = hard_w[idx];
            if (bw <= 0.001f) continue;
            float gr = (float)out_chw[idx] * (1.0f / 255.0f);
            float gg = (float)out_chw[cn + idx] * (1.0f / 255.0f);
            float gb = (float)out_chw[2 * cn + idx] * (1.0f / 255.0f);
            if (is_lin) {
                gr = pc_srgb_to_linear_fast(gr);
                gg = pc_srgb_to_linear_fast(gg);
                gb = pc_srgb_to_linear_fast(gb);
            }
            float *dst = &drow[x * 4];
            dst[0] = dst[0] + (gr - dst[0]) * bw;
            dst[1] = dst[1] + (gg - dst[1]) * bw;
            dst[2] = dst[2] + (gb - dst[2]) * bw;
        }
    }

    free(rgb_chw); free(out_chw); free(mask_u8); free(raw_hole);
    free(hard_w); free(soft_w); free(tmp_w);
    return 1;
}

void pc_portrait_apply_in_place(pc_image_t *img, const pc_edit_params_t *params) {
    if (!img || !img->pixels || !params) return;
    if ((params->enabled_tools & PC_TOOL_PORTRAIT) == 0) return;

    pc_init_fast_luts();
    int W = img->width;
    int H = img->height;
    if (W < 8 || H < 8) return;

    const pc_face_geom_t *f = &params->portrait_face;

    /* 1. Generative MI-GAN organic-mask blemish healing (fallback: texture-matched Poisson clone) */
    float blemish_amt = pc_clampf(params->portrait_blemish_amount / 100.0f, 0.0f, 1.0f);
    int spot_cnt = pc_clampi(params->heal_spot_count, 0, PC_MAX_HEAL_SPOTS);
    if (blemish_amt > 0.005f && spot_cnt > 0) {
        if (!pc_heal_spots_generative(img, params->heal_spots, spot_cnt, f, blemish_amt)) {
            for (int i = 0; i < spot_cnt; i++) {
                pc_heal_single_spot(img, &params->heal_spots[i], f, blemish_amt);
            }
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

    float pad_x = f->fw * 0.28f;
    float pad_y = f->fh * 0.30f;
    int rx0 = pc_clampi((int)floorf((f->fx - pad_x) * (float)W), 0, W - 1);
    int ry0 = pc_clampi((int)floorf((f->fy - pad_y) * (float)H), 0, H - 1);
    int rx1 = pc_clampi((int)ceilf((f->fx + f->fw + pad_x) * (float)W), rx0 + 1, W);
    int ry1 = pc_clampi((int)ceilf((f->fy + f->fh + pad_y * 1.35f) * (float)H), ry0 + 1, H);
    int rw = rx1 - rx0;
    int rh = ry1 - ry0;
    size_t rn = (size_t)rw * (size_t)rh;

    /* Prepare OkLab Edge-Preserving 3-Band Guided Frequency Separation for Even Skin */
    float *ok_L = NULL, *ok_a = NULL, *ok_b = NULL;
    float *L_fine = NULL, *L_med = NULL, *a_med = NULL, *b_med = NULL;
    float *skin_prob = NULL;

    if (skin_amt > 0.005f) {
        ok_L = (float *)malloc(rn * sizeof(float));
        ok_a = (float *)malloc(rn * sizeof(float));
        ok_b = (float *)malloc(rn * sizeof(float));
        L_fine = (float *)malloc(rn * sizeof(float));
        L_med = (float *)malloc(rn * sizeof(float));
        a_med = (float *)malloc(rn * sizeof(float));
        b_med = (float *)malloc(rn * sizeof(float));
        float *prob_raw = (float *)calloc(rn, sizeof(float));
        float *prob_tmp = (float *)malloc(rn * sizeof(float));
        skin_prob = (float *)calloc(rn, sizeof(float));

        if (ok_L && ok_a && ok_b && L_fine && L_med && a_med && b_med &&
            prob_raw && prob_tmp && skin_prob) {
            float fcx = f->fx + f->fw * 0.5f;
            float fcy = f->fy + f->fh * 0.54f;
            float frx = f->fw * 0.62f;
            float fry = f->fh * 0.68f;
            for (int y = 0; y < rh; y++) {
                int sy = ry0 + y;
                float ny = ((float)sy + 0.5f) / (float)H;
                for (int x = 0; x < rw; x++) {
                    int sx = rx0 + x;
                    float nx = ((float)sx + 0.5f) / (float)W;
                    size_t ridx = (size_t)y * (size_t)rw + (size_t)x;
                    const float *p = &img->pixels[((size_t)sy * (size_t)W + (size_t)sx) * 4];
                    float L, a, b;
                    pc_pt_rgb_to_oklab(p[0], p[1], p[2], img->is_linear, &L, &a, &b);
                    ok_L[ridx] = L;
                    ok_a[ridx] = a;
                    ok_b[ridx] = b;

                    float d2 = pc_pt_ellipse_d2(nx, ny, fcx, fcy, frx, fry);
                    if (d2 < 1.0f) {
                        float spatial = 1.0f - pc_smoothstep(0.42f, 1.0f, d2);
                        /* Soft OkLab skin-tone probability (zero jagged binary cutouts) */
                        float wL = pc_smoothstep(0.16f, 0.28f, L) * (1.0f - pc_smoothstep(0.90f, 0.98f, L));
                        float wa = pc_smoothstep(0.002f, 0.016f, a) * (1.0f - pc_smoothstep(0.13f, 0.20f, a));
                        float wb = pc_smoothstep(0.000f, 0.012f, b) * (1.0f - pc_smoothstep(0.14f, 0.22f, b));

                        /* Soft feature exclusion around eyes/brows, mouth, nostrils */
                        float ex = 1.0f;
                        float de_l = pc_pt_ellipse_d2(nx, ny, f->lex, f->ley - f->lery * 0.30f, f->lerx * 1.65f, f->lery * 1.95f);
                        float de_r = pc_pt_ellipse_d2(nx, ny, f->rex, f->rey - f->rery * 0.30f, f->rerx * 1.65f, f->rery * 1.95f);
                        float de_m = pc_pt_ellipse_d2(nx, ny, f->mx, f->my, f->mrx * 1.40f, f->mry * 1.50f);
                        float de_n = pc_pt_ellipse_d2(nx, ny, f->nx, f->ny + f->nry * 0.20f, f->nrx * 1.15f, f->nry * 0.95f);
                        ex *= pc_smoothstep(0.55f, 1.15f, de_l);
                        ex *= pc_smoothstep(0.55f, 1.15f, de_r);
                        ex *= pc_smoothstep(0.55f, 1.15f, de_m);
                        ex *= pc_smoothstep(0.50f, 1.10f, de_n);

                        prob_raw[ridx] = spatial * wL * wa * wb * ex;
                    }
                }
            }

            /* Feather skin probability mask so transitions are completely seamless */
            int prob_r = pc_clampi((int)lroundf((f->fw * (float)W) * 0.012f), 2, 6);
            pc_box_blur_scalar_float(prob_raw, rw, rh, prob_r, prob_tmp, skin_prob);

            /* Edge-preserving guided filter in OkLab:
             * - fine_rad isolates crisp pores & micro-hairs
             * - med_rad smooths mid-frequency blotches while preserving 3D facial contours */
            int fine_rad = pc_clampi((int)lroundf((f->fw * (float)W) * 0.008f), 1, 5);
            int med_rad = pc_clampi((int)lroundf((f->fw * (float)W) * 0.044f), 6, 26);
            if (med_rad < fine_rad + 3) med_rad = fine_rad + 3;

            pc_guided_filter_scalar(ok_L, ok_L, L_fine, rw, rh, fine_rad, 0.0012f);
            pc_guided_filter_scalar(ok_L, ok_L, L_med,  rw, rh, med_rad,  0.0075f);
            pc_guided_filter_scalar(ok_L, ok_a, a_med,  rw, rh, med_rad,  0.0200f);
            pc_guided_filter_scalar(ok_L, ok_b, b_med,  rw, rh, med_rad,  0.0200f);
        } else {
            skin_amt = 0.0f;
        }
        free(prob_raw);
        free(prob_tmp);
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

            /* Even Skin: OkLab edge-preserving 3-band guided frequency separation
             * Smooths patchy red/yellow chroma & mid-frequency unevenness while preserving 3D contours & real pores */
            if (skin_amt > 0.005f && skin_prob && skin_prob[ridx] > 0.002f) {
                float w = skin_amt * skin_prob[ridx];
                float hf_L = ok_L[ridx] - L_fine[ridx];
                float mf_L = L_fine[ridx] - L_med[ridx];
                float out_L = L_med[ridx] + mf_L * (1.0f - 0.78f * w) + hf_L * (1.0f - 0.10f * w);
                float out_a = ok_a[ridx] + (a_med[ridx] - ok_a[ridx]) * (0.86f * w);
                float out_b = ok_b[ridx] + (b_med[ridx] - ok_b[ridx]) * (0.86f * w);
                float lr, lg, lb;
                pc_oklab_gamut_clip(out_L, out_a, out_b, &lr, &lg, &lb);
                if (img->is_linear) {
                    r = lr; g = lg; b = lb;
                } else {
                    r = pc_linear_to_srgb_fast(lr);
                    g = pc_linear_to_srgb_fast(lg);
                    b = pc_linear_to_srgb_fast(lb);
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
    free(ok_L); free(ok_a); free(ok_b);
    free(L_fine); free(L_med); free(a_med); free(b_med);
    free(skin_prob);
}
