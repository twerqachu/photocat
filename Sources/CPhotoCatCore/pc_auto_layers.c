#include "pc_internal.h"

/* ============================================================================
 * Zone Telemetry & Deterministic Auto Multi-Layer Solver
 * ============================================================================ */

static void pc_compute_weighted_zone_stats(const float *weight_map,
                                           const float *perc_luma,
                                           const float *lin_luma,
                                           int is_linear_src,
                                           size_t n,
                                           pc_zone_stats_t *out) {
    memset(out, 0, sizeof(*out));
    if (!weight_map || !perc_luma || n == 0) return;

    double w_sum = 0.0;
    double l_sum = 0.0;
    double hi_sum = 0.0;
    double sh_sum = 0.0;
    double hist[128];
    memset(hist, 0, sizeof(hist));

    for (size_t i = 0; i < n; i++) {
        float w = pc_clampf(weight_map[i], 0.0f, 1.0f);
        if (w <= 0.05f) continue;
        float pl = pc_clampf(perc_luma[i], 0.0f, 1.0f);
        int bin = pc_clampi((int)(pl * 127.0f + 0.5f), 0, 127);
        hist[bin] += (double)w;
        w_sum += (double)w;
        l_sum += (double)w * (double)pl;

        int is_hi = 0;
        if (is_linear_src && lin_luma) {
            is_hi = (lin_luma[i] > 1.0f) ? 1 : 0;
        } else {
            is_hi = (pl > 0.96f) ? 1 : 0;
        }
        if (is_hi) hi_sum += (double)w;
        if (pl < 0.04f) sh_sum += (double)w;
    }

    out->area_frac = pc_clampf((float)(w_sum / (double)n), 0.0f, 1.0f);
    if (w_sum <= 1e-3) return;

    out->mean_luma = (float)(l_sum / w_sum);
    out->hi_clip_pct = (float)(hi_sum * 100.0 / w_sum);
    out->sh_clip_pct = (float)(sh_sum * 100.0 / w_sum);

    double t10 = w_sum * 0.10;
    double t50 = w_sum * 0.50;
    double t95 = w_sum * 0.95;
    double acc = 0.0;
    int got10 = 0, got50 = 0, got95 = 0;
    for (int i = 0; i < 128; i++) {
        acc += hist[i];
        float v = (float)i / 127.0f;
        if (!got10 && acc >= t10) { out->p10 = v; got10 = 1; }
        if (!got50 && acc >= t50) { out->p50 = v; got50 = 1; }
        if (!got95 && acc >= t95) { out->p95 = v; got95 = 1; break; }
    }
    if (!got95) out->p95 = 1.0f;
    out->contrast_iqr = fmaxf(0.0f, out->p95 - out->p10);
}

static void pc_append_summary(char *dst, size_t cap, const char *token) {
    if (!dst || cap == 0 || !token || token[0] == '\0') return;
    size_t len = strlen(dst);
    if (len > 0 && len + 4 < cap) {
        snprintf(dst + len, cap - len, " · %s", token);
    } else if (len == 0) {
        pc_copy_str(dst, cap, token);
    }
}

static uint32_t pc_next_mask_id(const pc_edit_params_t *p, uint32_t salt) {
    uint32_t max_id = 1000u + salt;
    int cnt = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < cnt; i++) {
        if (p->masks[i].id >= max_id) max_id = p->masks[i].id + 1u;
    }
    return max_id;
}

static pc_status_t pc_prepare_analysis_image(const pc_image_t *img, pc_image_t **out_small) {
    int max_dim = img->width > img->height ? img->width : img->height;
    if (max_dim <= 384) {
        return pc_image_clone(img, out_small);
    }
    float scale = 384.0f / (float)max_dim;
    int dw = pc_clampi((int)lroundf((float)img->width * scale), 16, 384);
    int dh = pc_clampi((int)lroundf((float)img->height * scale), 16, 384);
    pc_image_t *small = NULL;
    pc_status_t st = pc_image_resize(img, dw, dh, &small);
    if (st == PC_OK && small) small->is_linear = img->is_linear;
    *out_small = small;
    return st;
}

pc_status_t pc_analyze_zones(const pc_image_t *img,
                             const pc_edit_params_t *params_opt,
                             uint32_t subject_mask_id,
                             pc_auto_layers_report_t *out_report) {
    (void)params_opt;
    if (!img || !img->pixels || !out_report) return PC_ERR_INVALID_ARG;
    memset(out_report, 0, sizeof(*out_report));
    out_report->light_cx = 0.5f;
    out_report->light_cy = 0.35f;

    pc_init_fast_luts();
    pc_image_t *work = NULL;
    pc_status_t st = pc_prepare_analysis_image(img, &work);
    if (st != PC_OK || !work) return st != PC_OK ? st : PC_ERR_MEMORY;

    int w = work->width, h = work->height;
    size_t n = (size_t)w * (size_t)h;
    int is_lin = work->is_linear;

    float *lin_luma = (float *)malloc(n * sizeof(float));
    float *perc_luma = (float *)malloc(n * sizeof(float));
    float *base_luma = (float *)malloc(n * sizeof(float));
    float *sky_w = (float *)calloc(n, sizeof(float));
    float *subj_w = (float *)calloc(n, sizeof(float));
    float *bg_w = (float *)calloc(n, sizeof(float));
    float *fg_w = (float *)calloc(n, sizeof(float));
    float *hi_w = (float *)calloc(n, sizeof(float));
    float *sh_w = (float *)calloc(n, sizeof(float));
    pc_image_t *srgb_view = NULL;
    float *depth = NULL;

    if (!lin_luma || !perc_luma || !base_luma || !sky_w || !subj_w || !bg_w || !fg_w || !hi_w || !sh_w ||
        pc_image_create(w, h, &srgb_view) != PC_OK || !srgb_view) {
        free(lin_luma); free(perc_luma); free(base_luma);
        free(sky_w); free(subj_w); free(bg_w); free(fg_w); free(hi_w); free(sh_w);
        pc_image_free(srgb_view);
        pc_image_free(work);
        return PC_ERR_MEMORY;
    }
    srgb_view->is_linear = 0;

    for (size_t i = 0; i < n; i++) {
        const float *px = work->pixels + i * 4;
        float lr, lg, lb, sr, sg, sb;
        if (is_lin) {
            lr = fmaxf(0.0f, px[0]); lg = fmaxf(0.0f, px[1]); lb = fmaxf(0.0f, px[2]);
            float fr, fg, fb;
            pc_filmic_shoulder_rgb(lr, lg, lb, &fr, &fg, &fb);
            sr = pc_linear_to_srgb_fast(fr);
            sg = pc_linear_to_srgb_fast(fg);
            sb = pc_linear_to_srgb_fast(fb);
        } else {
            sr = pc_clampf(px[0], 0.0f, 1.0f);
            sg = pc_clampf(px[1], 0.0f, 1.0f);
            sb = pc_clampf(px[2], 0.0f, 1.0f);
            lr = pc_srgb_to_linear_fast(sr);
            lg = pc_srgb_to_linear_fast(sg);
            lb = pc_srgb_to_linear_fast(sb);
        }
        lin_luma[i] = pc_luma(lr, lg, lb);
        perc_luma[i] = pc_luma(sr, sg, sb);
        srgb_view->pixels[i * 4 + 0] = sr;
        srgb_view->pixels[i * 4 + 1] = sg;
        srgb_view->pixels[i * 4 + 2] = sb;
        srgb_view->pixels[i * 4 + 3] = 1.0f;
    }

    int min_dim = w < h ? w : h;
    pc_guided_filter_scalar(perc_luma, perc_luma, base_luma, w, h, pc_clampi(min_dim / 32, 4, 24), 0.04f);

    if (pc_ai_has_depth_model()) {
        depth = (float *)malloc(n * sizeof(float));
        if (depth && pc_ai_predict_depth(srgb_view, depth, w, h) != PC_OK) {
            free(depth);
            depth = NULL;
        }
    }

    pc_compute_sky_mask_rgba(srgb_view->pixels, perc_luma, base_luma, depth, w, h, sky_w);

    int has_subj = 0;
    if (subject_mask_id != 0) {
        has_subj = pc_mask_sample_ai_alpha(subject_mask_id, w, h, subj_w);
    }

    /* Brightness centroid over top ~10% pixels for directional light sculpting */
    uint32_t bins[128] = {0};
    for (size_t i = 0; i < n; i++) bins[pc_clampi((int)(perc_luma[i] * 127.0f + 0.5f), 0, 127)]++;
    size_t acc = 0, target = (n * 9) / 10;
    float p90 = 0.75f;
    for (int i = 0; i < 128; i++) {
        acc += bins[i];
        if (acc >= target) { p90 = (float)i / 127.0f; break; }
    }
    double lwx = 0.0, lwy = 0.0, lwsum = 0.0;

    for (int y = 0; y < h; y++) {
        float ny = ((float)y + 0.5f) / (float)h;
        for (int x = 0; x < w; x++) {
            float nx = ((float)x + 0.5f) / (float)w;
            size_t i = (size_t)y * (size_t)w + (size_t)x;
            float sky = pc_clampf(sky_w[i], 0.0f, 1.0f);
            float sub = has_subj ? pc_clampf(subj_w[i], 0.0f, 1.0f) : 0.0f;
            float not_sky = 1.0f - sky;
            bg_w[i] = (1.0f - sub) * not_sky;
            float d = depth ? depth[i] : ny;
            fg_w[i] = pc_smoothstep(0.50f, 0.72f, d) * not_sky;
            float bl = base_luma[i];
            hi_w[i] = pc_smoothstep(0.70f, 0.84f, bl) * not_sky;
            sh_w[i] = (1.0f - pc_smoothstep(0.26f, 0.40f, bl)) * not_sky;
            if (perc_luma[i] >= p90) {
                double ww = (double)fmaxf(0.05f, perc_luma[i]);
                lwx += (double)nx * ww;
                lwy += (double)ny * ww;
                lwsum += ww;
            }
        }
    }
    if (lwsum > 1e-3) {
        out_report->light_cx = pc_clampf((float)(lwx / lwsum), 0.1f, 0.9f);
        out_report->light_cy = pc_clampf((float)(lwy / lwsum), 0.1f, 0.9f);
    }

    pc_compute_weighted_zone_stats(sky_w, perc_luma, lin_luma, is_lin, n, &out_report->sky);
    pc_compute_weighted_zone_stats(subj_w, perc_luma, lin_luma, is_lin, n, &out_report->subject);
    pc_compute_weighted_zone_stats(bg_w, perc_luma, lin_luma, is_lin, n, &out_report->background);
    pc_compute_weighted_zone_stats(fg_w, perc_luma, lin_luma, is_lin, n, &out_report->foreground);
    pc_compute_weighted_zone_stats(hi_w, perc_luma, lin_luma, is_lin, n, &out_report->highlights);
    pc_compute_weighted_zone_stats(sh_w, perc_luma, lin_luma, is_lin, n, &out_report->shadows);

    free(depth);
    pc_image_free(srgb_view);
    free(sh_w); free(hi_w); free(fg_w); free(bg_w); free(subj_w); free(sky_w);
    free(base_luma); free(perc_luma); free(lin_luma);
    pc_image_free(work);
    return PC_OK;
}

static void pc_init_auto_mask(pc_mask_layer_t *m, uint32_t id, int type, const char *name) {
    memset(m, 0, sizeof(*m));
    m->id = id;
    m->enabled = 1;
    m->type = type;
    m->combine_op = PC_MASK_OP_ADD;
    m->opacity = 100.0f;
    m->feather = 45.0f;
    m->range_min = 0.0f;
    m->range_max = 1.0f;
    m->range_hue = 210.0f;
    m->range_hue_width = 35.0f;
    m->is_auto = 1;
    pc_copy_str(m->name, sizeof(m->name), name);
}

pc_status_t pc_auto_generate_layers(const pc_image_t *img,
                                    int iso,
                                    uint32_t subject_mask_id,
                                    const pc_face_geom_t *face_opt,
                                    pc_edit_params_t *inout_params,
                                    pc_auto_layers_report_t *out_report_opt) {
    if (!img || !img->pixels || !inout_params) return PC_ERR_INVALID_ARG;

    pc_auto_layers_report_t rep;
    pc_status_t st = pc_analyze_zones(img, inout_params, subject_mask_id, &rep);
    if (st != PC_OK) return st;

    /* Preserve manual masks (is_auto == 0); replace previous auto layers */
    int kept = 0;
    int old_cnt = pc_clampi(inout_params->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < old_cnt; i++) {
        if (!inout_params->masks[i].is_auto) {
            if (kept != i) inout_params->masks[kept] = inout_params->masks[i];
            kept++;
        }
    }
    for (int i = kept; i < PC_MAX_MASKS; i++) {
        memset(&inout_params->masks[i], 0, sizeof(inout_params->masks[i]));
    }
    inout_params->mask_count = kept;

    int start_idx = kept;
    int added = 0;
    int added_subject = 0;

    /* 1. Auto: Sky Recovery */
    if (inout_params->mask_count < PC_MAX_MASKS &&
        rep.sky.area_frac >= 0.06f &&
        (rep.sky.p95 > 0.72f || rep.sky.hi_clip_pct > 0.8f || rep.sky.contrast_iqr < 0.30f)) {
        pc_mask_layer_t *m = &inout_params->masks[inout_params->mask_count++];
        pc_init_auto_mask(m, pc_next_mask_id(inout_params, 10u), PC_MASK_AI_SKY, "Auto: Sky");
        m->feather = 45.0f;
        float ev = 0.0f;
        if (rep.sky.p95 > 0.72f || rep.sky.hi_clip_pct > 0.8f) {
            float target = 0.68f;
            float ratio = target / fmaxf(rep.sky.p95, 0.35f);
            ev = pc_clampf(log2f(ratio) * 1.4f - rep.sky.hi_clip_pct * 0.04f, -1.55f, -0.15f);
        } else {
            ev = -0.20f;
        }
        m->exposure = ev;
        m->highlights = pc_clampf(-25.0f - (rep.sky.p95 - 0.65f) * 120.0f - rep.sky.hi_clip_pct * 2.0f, -80.0f, -20.0f);
        m->dehaze = rep.sky.contrast_iqr < 0.25f ? 22.0f : 12.0f;
        m->vibrance = 12.0f;
        pc_append_summary(rep.summary, sizeof(rep.summary), "Sky");
        added++;
    }

    /* 2. Auto: Subject Pop */
    int has_face = (face_opt != NULL && face_opt->valid != 0);
    if (inout_params->mask_count < PC_MAX_MASKS &&
        subject_mask_id != 0 &&
        rep.subject.area_frac >= 0.03f && rep.subject.area_frac <= 0.75f) {
        pc_mask_layer_t *m = &inout_params->masks[inout_params->mask_count++];
        pc_init_auto_mask(m, subject_mask_id, PC_MASK_AI_SUBJECT, "Auto: Subject");
        m->feather = 35.0f;
        float gap = rep.background.p50 - rep.subject.p50;
        float ev = 0.15f;
        if (gap > 0.08f) {
            ev = pc_clampf(gap * 1.8f + 0.15f, 0.20f, 0.95f);
        } else if (rep.subject.p50 < 0.42f) {
            ev = pc_clampf((0.46f - rep.subject.p50) * 1.6f, 0.15f, 0.75f);
        }
        m->exposure = ev;
        m->shadows = pc_clampf(15.0f + fmaxf(0.0f, 0.45f - rep.subject.p50) * 110.0f, 15.0f, 55.0f);
        m->contrast = 12.0f;
        m->vibrance = 10.0f;
        m->structure = has_face ? 0.0f : 10.0f;
        pc_append_summary(rep.summary, sizeof(rep.summary), "Subject");
        added++;
        added_subject = 1;
    }

    /* 3. Auto: Background Depth (figure-ground separation) */
    if (added_subject && inout_params->mask_count < PC_MAX_MASKS &&
        rep.background.area_frac >= 0.12f &&
        rep.background.p50 >= rep.subject.p50 - 0.08f) {
        pc_mask_layer_t *m = &inout_params->masks[inout_params->mask_count++];
        pc_init_auto_mask(m, subject_mask_id, PC_MASK_AI_SUBJECT, "Auto: Background");
        m->inverted = 1;
        m->feather = 45.0f;
        float delta = pc_clampf((rep.background.p50 - rep.subject.p50 + 0.15f) * 0.95f, 0.15f, 0.42f);
        m->exposure = -delta;
        m->saturation = -8.0f;
        m->temperature = -5.0f;
        pc_append_summary(rep.summary, sizeof(rep.summary), "Background");
        added++;
    }

    /* 4. Auto: Shadows Lift + ISO-aware denoise */
    if (inout_params->mask_count < PC_MAX_MASKS &&
        rep.shadows.area_frac >= 0.10f && rep.shadows.p50 < 0.24f) {
        pc_mask_layer_t *m = &inout_params->masks[inout_params->mask_count++];
        pc_init_auto_mask(m, pc_next_mask_id(inout_params, 20u), PC_MASK_LUMA_RANGE, "Auto: Shadows");
        m->range_min = 0.0f;
        m->range_max = 0.34f;
        m->luma_use_base = 1;
        m->feather = 60.0f;
        float darkness = pc_clampf((0.26f - rep.shadows.p50) / 0.22f, 0.0f, 1.0f);
        m->shadows = pc_clampf(22.0f + darkness * 40.0f, 22.0f, 62.0f);
        m->exposure = pc_clampf(0.12f + darkness * 0.38f, 0.12f, 0.50f);
        m->blacks = -6.0f; /* anchor black point to prevent milky lift */
        m->denoise = (iso >= 1600) ? 35.0f : ((iso >= 800) ? 22.0f : ((iso >= 400) ? 12.0f : 6.0f));
        pc_append_summary(rep.summary, sizeof(rep.summary), "Shadows");
        added++;
    }

    /* 5. Auto: Highlights Guard (windows, snow, water speculars outside sky) */
    if (inout_params->mask_count < PC_MAX_MASKS &&
        rep.highlights.area_frac >= 0.04f &&
        (rep.highlights.hi_clip_pct > 0.8f || rep.highlights.p95 > 0.86f)) {
        pc_mask_layer_t *m = &inout_params->masks[inout_params->mask_count++];
        pc_init_auto_mask(m, pc_next_mask_id(inout_params, 30u), PC_MASK_LUMA_RANGE, "Auto: Highlights");
        m->range_min = 0.76f;
        m->range_max = 1.0f;
        m->luma_use_base = 1;
        m->feather = 55.0f;
        float excess = pc_clampf((rep.highlights.p95 - 0.80f) * 3.0f + rep.highlights.hi_clip_pct * 0.04f, 0.15f, 1.0f);
        m->highlights = pc_clampf(-30.0f - excess * 50.0f, -80.0f, -30.0f);
        m->exposure = pc_clampf(-0.15f - excess * 0.60f, -0.75f, -0.15f);
        m->whites = -12.0f;
        pc_append_summary(rep.summary, sizeof(rep.summary), "Highlights");
        added++;
    }

    /* 6. Auto: Directional Light Sculpt (when overall scene is flat) */
    float bg_iqr = rep.background.contrast_iqr;
    if (inout_params->mask_count < PC_MAX_MASKS && added < 4 && bg_iqr < 0.55f) {
        pc_mask_layer_t *m = &inout_params->masks[inout_params->mask_count++];
        pc_init_auto_mask(m, pc_next_mask_id(inout_params, 40u), PC_MASK_RADIAL, "Auto: Light Sculpt");
        m->x0 = rep.light_cx;
        m->y0 = rep.light_cy;
        m->rx = 0.45f;
        m->ry = 0.45f;
        m->feather = 85.0f;
        m->exposure = 0.22f;
        m->temperature = 6.0f;
        m->contrast = 8.0f;
        pc_append_summary(rep.summary, sizeof(rep.summary), "Light");
        added++;
    }

    /* Anti-HDR guard: keep max zone EV spread <= 2.2 EV so photo stays cohesive */
    if (added > 0) {
        float max_pos = 0.0f, min_neg = 0.0f;
        for (int i = start_idx; i < inout_params->mask_count; i++) {
            float ev = inout_params->masks[i].exposure;
            if (ev > max_pos) max_pos = ev;
            if (ev < min_neg) min_neg = ev;
        }
        float spread = max_pos - min_neg;
        if (spread > 2.2f) {
            float k = 2.2f / spread;
            for (int i = start_idx; i < inout_params->mask_count; i++) {
                inout_params->masks[i].exposure *= k;
            }
        }
        inout_params->enabled_tools |= PC_TOOL_MASKS;
    }

    rep.layers_added = added;
    if (out_report_opt) *out_report_opt = rep;
    return PC_OK;
}

/* ============================================================================
 * Smart HDR Fusion (Mertens Laplacian Pyramid Exposure Fusion on Single RAW)
 * ============================================================================ */

static void pc_pyr_downsample(const float *src, int sw, int sh, int ch,
                              float *dst, int *out_dw, int *out_dh) {
    int dw = (sw + 1) / 2;
    int dh = (sh + 1) / 2;
    if (dw < 1) dw = 1;
    if (dh < 1) dh = 1;
    *out_dw = dw;
    *out_dh = dh;

    float *tmp = (float *)malloc((size_t)sh * (size_t)dw * (size_t)ch * sizeof(float));
    if (!tmp) {
        memset(dst, 0, (size_t)dw * (size_t)dh * (size_t)ch * sizeof(float));
        return;
    }
    static const float k[5] = { 1.0f / 16.0f, 4.0f / 16.0f, 6.0f / 16.0f, 4.0f / 16.0f, 1.0f / 16.0f };

    for (int y = 0; y < sh; y++) {
        const float *srow = src + (size_t)y * (size_t)sw * (size_t)ch;
        float *trow = tmp + (size_t)y * (size_t)dw * (size_t)ch;
        for (int dx = 0; dx < dw; dx++) {
            int cx = dx * 2;
            for (int c = 0; c < ch; c++) {
                float sum = 0.0f;
                for (int t = -2; t <= 2; t++) {
                    int sx = pc_clampi(cx + t, 0, sw - 1);
                    sum += srow[(size_t)sx * (size_t)ch + (size_t)c] * k[t + 2];
                }
                trow[(size_t)dx * (size_t)ch + (size_t)c] = sum;
            }
        }
    }
    for (int dy = 0; dy < dh; dy++) {
        int cy = dy * 2;
        float *drow = dst + (size_t)dy * (size_t)dw * (size_t)ch;
        for (int dx = 0; dx < dw; dx++) {
            for (int c = 0; c < ch; c++) {
                float sum = 0.0f;
                for (int t = -2; t <= 2; t++) {
                    int sy = pc_clampi(cy + t, 0, sh - 1);
                    sum += tmp[((size_t)sy * (size_t)dw + (size_t)dx) * (size_t)ch + (size_t)c] * k[t + 2];
                }
                drow[(size_t)dx * (size_t)ch + (size_t)c] = sum;
            }
        }
    }
    free(tmp);
}

static void pc_pyr_upsample_add(const float *src, int sw, int sh, int ch,
                                int dw, int dh, float *dst, float scale) {
    /* Bilinear upsample + light separable 3-tap smooth for clean pyramid collapse */
    for (int y = 0; y < dh; y++) {
        float fy = ((float)y + 0.5f) * (float)sh / (float)dh - 0.5f;
        int y0 = pc_clampi((int)floorf(fy), 0, sh - 1);
        int y1 = y0 + 1 < sh ? y0 + 1 : y0;
        float ty = pc_clampf(fy - (float)y0, 0.0f, 1.0f);
        const float *r0 = src + (size_t)y0 * (size_t)sw * (size_t)ch;
        const float *r1 = src + (size_t)y1 * (size_t)sw * (size_t)ch;
        float *drow = dst + (size_t)y * (size_t)dw * (size_t)ch;
        for (int x = 0; x < dw; x++) {
            float fx = ((float)x + 0.5f) * (float)sw / (float)dw - 0.5f;
            int x0 = pc_clampi((int)floorf(fx), 0, sw - 1);
            int x1 = x0 + 1 < sw ? x0 + 1 : x0;
            float tx = pc_clampf(fx - (float)x0, 0.0f, 1.0f);
            for (int c = 0; c < ch; c++) {
                float v00 = r0[(size_t)x0 * (size_t)ch + (size_t)c];
                float v10 = r0[(size_t)x1 * (size_t)ch + (size_t)c];
                float v01 = r1[(size_t)x0 * (size_t)ch + (size_t)c];
                float v11 = r1[(size_t)x1 * (size_t)ch + (size_t)c];
                float v = pc_lerpf(pc_lerpf(v00, v10, tx), pc_lerpf(v01, v11, tx), ty);
                drow[(size_t)x * (size_t)ch + (size_t)c] += v * scale;
            }
        }
    }
}

#define PC_HDR_MAX_LEVELS 6
#define PC_HDR_EXPOSURES 3

typedef struct pc_hdr_build_ctx {
    const float *lin_rgb;
    float *exp_img[PC_HDR_EXPOSURES];
    float *exp_wt[PC_HDR_EXPOSURES];
    int w, h;
} pc_hdr_build_ctx_t;

static void pc_hdr_build_exposures_rows(int y0, int y1, void *arg) {
    pc_hdr_build_ctx_t *ctx = (pc_hdr_build_ctx_t *)arg;
    static const float gains[PC_HDR_EXPOSURES] = { 0.25f, 1.0f, 4.0f }; /* -2 EV, 0 EV, +2 EV */
    int w = ctx->w;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        const float *lr_row = ctx->lin_rgb + off * 3;
        for (int x = 0; x < w; x++) {
            size_t pi = off + (size_t)x;
            float r0 = fmaxf(0.0f, lr_row[x * 3 + 0]);
            float g0 = fmaxf(0.0f, lr_row[x * 3 + 1]);
            float b0 = fmaxf(0.0f, lr_row[x * 3 + 2]);
            for (int k = 0; k < PC_HDR_EXPOSURES; k++) {
                float fr, fg, fb;
                pc_filmic_shoulder_rgb(r0 * gains[k], g0 * gains[k], b0 * gains[k], &fr, &fg, &fb);
                float sr = pc_linear_to_srgb_fast(fr);
                float sg = pc_linear_to_srgb_fast(fg);
                float sb = pc_linear_to_srgb_fast(fb);
                float *dst = ctx->exp_img[k] + pi * 3;
                dst[0] = sr; dst[1] = sg; dst[2] = sb;
            }
        }
    }
}

static void pc_hdr_weights_rows(int y0, int y1, void *arg) {
    pc_hdr_build_ctx_t *ctx = (pc_hdr_build_ctx_t *)arg;
    int w = ctx->w, h = ctx->h;
    const float inv_2sig2 = 1.0f / (2.0f * 0.22f * 0.22f);

    for (int y = y0; y < y1; y++) {
        int yu = y > 0 ? y - 1 : 0;
        int yd = y + 1 < h ? y + 1 : h - 1;
        for (int x = 0; x < w; x++) {
            int xl = x > 0 ? x - 1 : 0;
            int xr = x + 1 < w ? x + 1 : w - 1;
            size_t pi = (size_t)y * (size_t)w + (size_t)x;
            float wsum = 0.0f;
            float wv[PC_HDR_EXPOSURES];

            for (int k = 0; k < PC_HDR_EXPOSURES; k++) {
                const float *im = ctx->exp_img[k];
                const float *pc = im + pi * 3;
                float r = pc[0], g = pc[1], b = pc[2];
                float lc = pc_luma(r, g, b);
                const float *pl = im + ((size_t)y * (size_t)w + (size_t)xl) * 3;
                const float *pr = im + ((size_t)y * (size_t)w + (size_t)xr) * 3;
                const float *pu = im + ((size_t)yu * (size_t)w + (size_t)x) * 3;
                const float *pd = im + ((size_t)yd * (size_t)w + (size_t)x) * 3;
                float con = fabsf(4.0f * lc
                                  - pc_luma(pl[0], pl[1], pl[2])
                                  - pc_luma(pr[0], pr[1], pr[2])
                                  - pc_luma(pu[0], pu[1], pu[2])
                                  - pc_luma(pd[0], pd[1], pd[2]));
                float mu = (r + g + b) * (1.0f / 3.0f);
                float sat = sqrtf(((r - mu) * (r - mu) + (g - mu) * (g - mu) + (b - mu) * (b - mu)) * (1.0f / 3.0f));
                float dr = r - 0.5f, dg = g - 0.5f, db = b - 0.5f;
                float well = expf(-(dr * dr + dg * dg + db * db) * inv_2sig2);
                float wk = powf(con + 1e-3f, 0.25f) * powf(sat + 1e-3f, 0.20f) * well + 1e-4f;
                wv[k] = wk;
                wsum += wk;
            }
            float inv = wsum > 1e-6f ? (1.0f / wsum) : (1.0f / (float)PC_HDR_EXPOSURES);
            for (int k = 0; k < PC_HDR_EXPOSURES; k++) {
                ctx->exp_wt[k][pi] = wv[k] * inv;
            }
        }
    }
}

void pc_apply_hdr_fusion_linear_in_place(float *lin_rgb, int w, int h, float amount_01) {
    float amt = pc_clampf(amount_01, 0.0f, 1.0f);
    if (!lin_rgb || w < 4 || h < 4 || amt <= 1e-4f) return;

    pc_init_fast_luts();
    size_t n = (size_t)w * (size_t)h;

    pc_hdr_build_ctx_t bctx;
    memset(&bctx, 0, sizeof(bctx));
    bctx.lin_rgb = lin_rgb;
    bctx.w = w;
    bctx.h = h;

    for (int k = 0; k < PC_HDR_EXPOSURES; k++) {
        bctx.exp_img[k] = (float *)malloc(n * 3 * sizeof(float));
        bctx.exp_wt[k] = (float *)malloc(n * sizeof(float));
        if (!bctx.exp_img[k] || !bctx.exp_wt[k]) {
            for (int j = 0; j < PC_HDR_EXPOSURES; j++) { free(bctx.exp_img[j]); free(bctx.exp_wt[j]); }
            return;
        }
    }

    pc_parallel_rows(h, pc_hdr_build_exposures_rows, &bctx);
    pc_parallel_rows(h, pc_hdr_weights_rows, &bctx);

    /* Determine pyramid depth (up to 6 levels while min dim >= 16) */
    int lw[PC_HDR_MAX_LEVELS], lh[PC_HDR_MAX_LEVELS];
    lw[0] = w; lh[0] = h;
    int levels = 1;
    while (levels < PC_HDR_MAX_LEVELS) {
        int nw = (lw[levels - 1] + 1) / 2;
        int nh = (lh[levels - 1] + 1) / 2;
        if ((nw < nh ? nw : nh) < 16) break;
        lw[levels] = nw;
        lh[levels] = nh;
        levels++;
    }

    float *fused_pyr[PC_HDR_MAX_LEVELS];
    memset(fused_pyr, 0, sizeof(fused_pyr));
    for (int lv = 0; lv < levels; lv++) {
        fused_pyr[lv] = (float *)calloc((size_t)lw[lv] * (size_t)lh[lv] * 3, sizeof(float));
        if (!fused_pyr[lv]) {
            for (int j = 0; j < PC_HDR_MAX_LEVELS; j++) free(fused_pyr[j]);
            for (int j = 0; j < PC_HDR_EXPOSURES; j++) { free(bctx.exp_img[j]); free(bctx.exp_wt[j]); }
            return;
        }
    }

    /* Accumulate weighted Laplacian pyramid across the 3 virtual exposures */
    for (int k = 0; k < PC_HDR_EXPOSURES; k++) {
        float *g_img_cur = bctx.exp_img[k];
        float *g_wt_cur = bctx.exp_wt[k];
        for (int lv = 0; lv < levels; lv++) {
            size_t ln = (size_t)lw[lv] * (size_t)lh[lv];
            if (lv == levels - 1) {
                float *dst = fused_pyr[lv];
                for (size_t i = 0; i < ln; i++) {
                    float wv = g_wt_cur[i];
                    dst[i * 3 + 0] += g_img_cur[i * 3 + 0] * wv;
                    dst[i * 3 + 1] += g_img_cur[i * 3 + 1] * wv;
                    dst[i * 3 + 2] += g_img_cur[i * 3 + 2] * wv;
                }
            } else {
                int nw = lw[lv + 1], nh = lh[lv + 1];
                size_t nn = (size_t)nw * (size_t)nh;
                float *g_img_next = (float *)malloc(nn * 3 * sizeof(float));
                float *g_wt_next = (float *)malloc(nn * sizeof(float));
                float *up = (float *)calloc(ln * 3, sizeof(float));
                if (!g_img_next || !g_wt_next || !up) {
                    free(g_img_next); free(g_wt_next); free(up);
                    if (lv > 0) { free(g_img_cur); free(g_wt_cur); }
                    for (int j = 0; j < PC_HDR_MAX_LEVELS; j++) free(fused_pyr[j]);
                    for (int j = 0; j < PC_HDR_EXPOSURES; j++) { free(bctx.exp_img[j]); free(bctx.exp_wt[j]); }
                    return;
                }
                int dw = 0, dh = 0;
                pc_pyr_downsample(g_img_cur, lw[lv], lh[lv], 3, g_img_next, &dw, &dh);
                pc_pyr_downsample(g_wt_cur, lw[lv], lh[lv], 1, g_wt_next, &dw, &dh);
                pc_pyr_upsample_add(g_img_next, nw, nh, 3, lw[lv], lh[lv], up, 1.0f);

                float *dst = fused_pyr[lv];
                for (size_t i = 0; i < ln; i++) {
                    float wv = g_wt_cur[i];
                    dst[i * 3 + 0] += (g_img_cur[i * 3 + 0] - up[i * 3 + 0]) * wv;
                    dst[i * 3 + 1] += (g_img_cur[i * 3 + 1] - up[i * 3 + 1]) * wv;
                    dst[i * 3 + 2] += (g_img_cur[i * 3 + 2] - up[i * 3 + 2]) * wv;
                }
                free(up);
                if (lv > 0) { free(g_img_cur); free(g_wt_cur); }
                g_img_cur = g_img_next;
                g_wt_cur = g_wt_next;
            }
        }
        if (levels > 1) { free(g_img_cur); free(g_wt_cur); }
    }
    for (int k = 0; k < PC_HDR_EXPOSURES; k++) {
        free(bctx.exp_img[k]);
        free(bctx.exp_wt[k]);
    }

    /* Collapse fused pyramid from coarsest to finest */
    for (int lv = levels - 1; lv > 0; lv--) {
        pc_pyr_upsample_add(fused_pyr[lv], lw[lv], lh[lv], 3, lw[lv - 1], lh[lv - 1], fused_pyr[lv - 1], 1.0f);
        free(fused_pyr[lv]);
        fused_pyr[lv] = NULL;
    }

    /* Blend in filmic display-referred sRGB space so huge linear highlights (>1.0)
     * never swamp the fused output, then convert back to linear RGB. */
    const float *fused = fused_pyr[0];
    for (size_t i = 0; i < n; i++) {
        float lr = fmaxf(0.0f, lin_rgb[i * 3 + 0]);
        float lg = fmaxf(0.0f, lin_rgb[i * 3 + 1]);
        float lb = fmaxf(0.0f, lin_rgb[i * 3 + 2]);
        float f0r, f0g, f0b;
        pc_filmic_shoulder_rgb(lr, lg, lb, &f0r, &f0g, &f0b);
        float s0r = pc_linear_to_srgb_fast(f0r);
        float s0g = pc_linear_to_srgb_fast(f0g);
        float s0b = pc_linear_to_srgb_fast(f0b);
        float fr = pc_clampf(fused[i * 3 + 0], 0.0f, 1.0f);
        float fg = pc_clampf(fused[i * 3 + 1], 0.0f, 1.0f);
        float fb = pc_clampf(fused[i * 3 + 2], 0.0f, 1.0f);
        if (isfinite(fr) && isfinite(fg) && isfinite(fb)) {
            lin_rgb[i * 3 + 0] = pc_srgb_to_linear_fast(pc_lerpf(s0r, fr, amt));
            lin_rgb[i * 3 + 1] = pc_srgb_to_linear_fast(pc_lerpf(s0g, fg, amt));
            lin_rgb[i * 3 + 2] = pc_srgb_to_linear_fast(pc_lerpf(s0b, fb, amt));
        }
    }
    free(fused_pyr[0]);
}
