#include "pc_internal.h"

/* ============================================================================
 * Defaults, Identity Check & Preset Blending
 * ============================================================================ */

void pc_edit_params_default(pc_edit_params_t *p) {
    if (!p) return;
    memset(p, 0, sizeof(*p));
    p->enabled_tools = PC_TOOL_ALL;

    for (int i = 0; i < 5; i++) {
        float y = (float)i * 0.25f;
        p->curve_rgb[i] = y;
        p->curve_r[i] = y;
        p->curve_g[i] = y;
        p->curve_b[i] = y;
    }

    p->crop_x = 0.0f;
    p->crop_y = 0.0f;
    p->crop_w = 1.0f;
    p->crop_h = 1.0f;

    p->dev_sharpen_radius = 50.0f;
    p->optics_vignette_midpoint = 50.0f;

    p->sharpen_radius = 50.0f;

    p->vignette_size = 50.0f;
    p->vignette_roundness = 0.0f;
    p->vignette_feather = 50.0f;
    p->vignette_inner_light = 0.0f;
    p->vignette_center_x = 0.5f;
    p->vignette_center_y = 0.5f;

    p->relight_depth = 50.0f;
    p->relight_dehalo = 30.0f;

    p->atmosphere_depth = 50.0f;
    p->atmosphere_lightness = 60.0f;
    p->atmosphere_mode = PC_ATMO_FOG;

    p->sun_look = 50.0f;
    p->sun_length = 50.0f;
    p->sun_penetration = 50.0f;
    p->sun_radius = 35.0f;
    p->sun_glow_radius = 45.0f;
    p->sun_glow_amount = 50.0f;
    p->sun_rays_number = 45.0f;
    p->sun_warmth = 50.0f;
    p->sun_rays_warmth = 50.0f;
    p->sun_center_x = 0.5f;
    p->sun_center_y = 0.25f;

    p->dramatic_local_contrast = 35.0f;

    p->glow_type = PC_GLOW_ORTON;
    p->glow_softness = 50.0f;

    p->matte_fade = 40.0f;
    p->matte_vividness = 50.0f;
    p->matte_tone_range = 50.0f;

    p->highkey_standard = 50.0f;

    p->toning_amount = 100.0f;

    p->grain_size = 25.0f;
    p->grain_roughness = 50.0f;

    p->dodge_burn_amount = 100.0f;
    p->rsfnet_style = PC_RSFNET_NONE;
    p->rsfnet_amount = 100.0f;
    p->portrait_blemish_amount = 100.0f;
    for (int i = 0; i < PC_MAX_POINT_COLORS; i++) {
        p->point_colors[i].range = 45.0f;
    }
    p->lens_blur_focus_x = 0.5f;
    p->lens_blur_focus_y = 0.5f;
    p->lens_blur_focus_depth = -1.0f;
    p->lens_blur_focus_range = 25.0f;
    p->lens_blur_bokeh_boost = 30.0f;
    p->preset_amount = 1.0f;
}

static int pc_feq(float a, float b) {
    return fabsf(a - b) < 1e-4f;
}

int pc_edit_params_is_identity(const pc_edit_params_t *p) {
    if (!p) return 1;

    if (!pc_feq(p->exposure, 0) || !pc_feq(p->contrast, 0) ||
        !pc_feq(p->highlights, 0) || !pc_feq(p->shadows, 0) ||
        !pc_feq(p->whites, 0) || !pc_feq(p->blacks, 0) ||
        !pc_feq(p->temperature, 0) || !pc_feq(p->tint, 0)) return 0;

    for (int i = 0; i < 5; i++) {
        float y = (float)i * 0.25f;
        if (!pc_feq(p->curve_rgb[i], y) || !pc_feq(p->curve_r[i], y) ||
            !pc_feq(p->curve_g[i], y) || !pc_feq(p->curve_b[i], y)) return 0;
    }

    if (!pc_feq(p->dev_sharpen, 0) || !pc_feq(p->dev_denoise_luma, 0) || !pc_feq(p->dev_denoise_color, 0) ||
        !pc_feq(p->optics_distortion, 0) || !pc_feq(p->optics_devignette, 0) || !pc_feq(p->optics_ca, 0) ||
        !pc_feq(p->transform_vertical, 0) || !pc_feq(p->transform_horizontal, 0) || !pc_feq(p->transform_aspect, 0)) return 0;

    if (!pc_feq(p->accent, 0) || !pc_feq(p->sky_enhancer, 0)) return 0;
    if (!pc_feq(p->crop_x, 0) || !pc_feq(p->crop_y, 0) ||
        !pc_feq(p->crop_w, 1) || !pc_feq(p->crop_h, 1) ||
        !pc_feq(p->straighten, 0) || p->rotate_steps != 0 ||
        p->flip_h != 0 || p->flip_v != 0) return 0;

    if (!pc_feq(p->structure_amount, 0) || !pc_feq(p->structure_boost, 0)) return 0;
    if (!pc_feq(p->saturation, 0) || !pc_feq(p->vibrance, 0) ||
        !pc_feq(p->remove_color_cast, 0)) return 0;
    for (int i = 0; i < 8; i++) {
        if (!pc_feq(p->hsl_hue[i], 0) || !pc_feq(p->hsl_sat[i], 0) || !pc_feq(p->hsl_lum[i], 0)) return 0;
        if (!pc_feq(p->bw_lum[i], 0) || !pc_feq(p->bw_sat[i], 0)) return 0;
    }
    if (p->bw_enabled) return 0;
    if (!pc_feq(p->details_small, 0) || !pc_feq(p->details_medium, 0) ||
        !pc_feq(p->details_large, 0) || !pc_feq(p->sharpen_amount, 0)) return 0;
    if (!pc_feq(p->denoise_luma, 0) || !pc_feq(p->denoise_color, 0)) return 0;
    if (!pc_feq(p->vignette_amount, 0) || !pc_feq(p->vignette_inner_light, 0)) return 0;
    if (!pc_feq(p->relight_near, 0) || !pc_feq(p->relight_far, 0) ||
        !pc_feq(p->relight_warmth_near, 0) || !pc_feq(p->relight_warmth_far, 0)) return 0;
    if (!pc_feq(p->atmosphere_amount, 0)) return 0;
    if (!pc_feq(p->golden_hour, 0) || !pc_feq(p->dehaze, 0) ||
        !pc_feq(p->foliage_enhancer, 0) || !pc_feq(p->foliage_hue, 0)) return 0;
    if (!pc_feq(p->sun_amount, 0)) return 0;
    if (!pc_feq(p->dramatic_amount, 0) || !pc_feq(p->glow_amount, 0)) return 0;
    if (!pc_feq(p->matte_amount, 0) || !pc_feq(p->highkey_amount, 0)) return 0;
    if (p->lut_amount > 1e-4f && (p->lut_builtin_id != 0 || p->lut_path[0] != '\0')) return 0;
    if (p->toning_amount > 1e-4f && (!pc_feq(p->toning_highlights_sat, 0) || !pc_feq(p->toning_shadows_sat, 0))) return 0;
    if (!pc_feq(p->grain_amount, 0)) return 0;
    if (!pc_feq(p->sc_highlights, 0) || !pc_feq(p->sc_midtones, 0) || !pc_feq(p->sc_shadows, 0)) return 0;
    if (!pc_feq(p->ch_brilliance, 0) || !pc_feq(p->ch_warmth, 0) || !pc_feq(p->ch_contrast_amount, 0) ||
        !pc_feq(p->ch_split_warm, 0) || !pc_feq(p->ch_split_cool, 0)) return 0;
    for (int i = 0; i < 3; i++) {
        if (!pc_feq(p->ch_bal_sh[i], 0) || !pc_feq(p->ch_bal_mid[i], 0) || !pc_feq(p->ch_bal_hi[i], 0)) return 0;
    }
    if (p->dodge_burn_count > 0 && p->dodge_burn_amount > 1e-4f) return 0;
    if (p->rsfnet_style != 0 && p->rsfnet_amount > 1e-4f) return 0;
    if (p->heal_spot_count > 0 && p->portrait_blemish_amount > 1e-4f) return 0;
    if (!pc_feq(p->portrait_skin_smooth, 0) || !pc_feq(p->portrait_eye_enhance, 0) ||
        !pc_feq(p->portrait_undereye, 0) || !pc_feq(p->portrait_face_light, 0)) return 0;
    if (!pc_feq(p->cal_shadow_tint, 0) || !pc_feq(p->cal_red_hue, 0) || !pc_feq(p->cal_red_sat, 0) ||
        !pc_feq(p->cal_green_hue, 0) || !pc_feq(p->cal_green_sat, 0) ||
        !pc_feq(p->cal_blue_hue, 0) || !pc_feq(p->cal_blue_sat, 0)) return 0;
    for (int i = 0; i < PC_MAX_POINT_COLORS; i++) {
        const pc_point_color_t *pc = &p->point_colors[i];
        if (pc->enabled && (!pc_feq(pc->shift_h, 0) || !pc_feq(pc->shift_s, 0) || !pc_feq(pc->shift_l, 0))) return 0;
    }
    if (p->mask_count > 0) return 0;
    if (p->lens_blur_amount > 1e-4f) return 0;
    if (p->erase_stroke_count > 0) return 0;
    if (p->ai_denoise_amount > 1e-4f) return 0;
    if (p->optics_auto_profile != 0) return 0;
    if (p->hdr_fusion > 1e-4f) return 0;

    return 1;
}

void pc_edit_params_blend(const pc_edit_params_t *base,
                          const pc_edit_params_t *target,
                          float amount,
                          pc_edit_params_t *out) {
    if (!base || !target || !out) return;
    float t = pc_clampf(amount, 0.0f, 1.0f);

    pc_edit_params_t *rp = (pc_edit_params_t *)malloc(sizeof(*rp));
    if (!rp) { pc_edit_params_default(out); return; }
    #define r (*rp)
    pc_edit_params_default(rp);
    /* Geometry stays the photo's own, including whether the crop tool is on */
    r.enabled_tools = (target->enabled_tools & ~(uint32_t)PC_TOOL_CROP) | (base->enabled_tools & (uint32_t)PC_TOOL_CROP);

    /* Preserve geometry from base when applying presets */
    r.crop_x = base->crop_x;
    r.crop_y = base->crop_y;
    r.crop_w = base->crop_w;
    r.crop_h = base->crop_h;
    r.straighten = base->straighten;
    r.rotate_steps = base->rotate_steps;
    r.flip_h = base->flip_h;
    r.flip_v = base->flip_v;

    #define BLEND(f) r.f = pc_lerpf(base->f, target->f, t)
    BLEND(exposure);
    BLEND(contrast);
    BLEND(highlights);
    BLEND(shadows);
    BLEND(whites);
    BLEND(blacks);
    BLEND(temperature);
    BLEND(tint);
    for (int i = 0; i < 5; i++) {
        BLEND(curve_rgb[i]);
        BLEND(curve_r[i]);
        BLEND(curve_g[i]);
        BLEND(curve_b[i]);
    }
    BLEND(dev_sharpen);
    BLEND(dev_sharpen_radius);
    BLEND(dev_sharpen_masking);
    BLEND(dev_denoise_luma);
    BLEND(dev_denoise_color);
    BLEND(dev_denoise_boost);
    BLEND(optics_distortion);
    BLEND(optics_devignette);
    BLEND(optics_vignette_midpoint);
    BLEND(optics_ca);
    BLEND(transform_vertical);
    BLEND(transform_horizontal);
    BLEND(transform_aspect);

    BLEND(accent);
    BLEND(sky_enhancer);
    BLEND(structure_amount);
    BLEND(structure_boost);
    BLEND(saturation);
    BLEND(vibrance);
    BLEND(remove_color_cast);
    for (int i = 0; i < 8; i++) {
        BLEND(hsl_hue[i]);
        BLEND(hsl_sat[i]);
        BLEND(hsl_lum[i]);
        BLEND(bw_lum[i]);
        BLEND(bw_sat[i]);
    }
    r.bw_enabled = (t >= 0.5f) ? target->bw_enabled : base->bw_enabled;
    if (target->bw_enabled && !base->bw_enabled && t > 0.0f && t < 1.0f) {
        r.bw_enabled = 1;
        r.saturation = pc_lerpf(base->saturation, -100.0f, t);
    }

    BLEND(details_small);
    BLEND(details_medium);
    BLEND(details_large);
    BLEND(details_masking);
    BLEND(sharpen_amount);
    BLEND(sharpen_radius);
    BLEND(sharpen_masking);
    BLEND(denoise_luma);
    BLEND(denoise_color);
    BLEND(denoise_boost);

    BLEND(vignette_amount);
    BLEND(vignette_size);
    BLEND(vignette_roundness);
    BLEND(vignette_feather);
    BLEND(vignette_inner_light);
    r.vignette_center_x = target->vignette_center_x;
    r.vignette_center_y = target->vignette_center_y;

    BLEND(relight_near);
    BLEND(relight_far);
    BLEND(relight_depth);
    BLEND(relight_dehalo);
    BLEND(relight_warmth_near);
    BLEND(relight_warmth_far);

    BLEND(atmosphere_amount);
    BLEND(atmosphere_depth);
    BLEND(atmosphere_lightness);
    r.atmosphere_mode = target->atmosphere_mode;

    BLEND(golden_hour);
    BLEND(dehaze);
    BLEND(foliage_enhancer);
    BLEND(foliage_hue);

    BLEND(sun_amount);
    BLEND(sun_look);
    BLEND(sun_length);
    BLEND(sun_penetration);
    BLEND(sun_radius);
    BLEND(sun_glow_radius);
    BLEND(sun_glow_amount);
    BLEND(sun_rays_number);
    BLEND(sun_randomize);
    BLEND(sun_warmth);
    BLEND(sun_rays_warmth);
    r.sun_center_x = target->sun_center_x;
    r.sun_center_y = target->sun_center_y;

    BLEND(dramatic_amount);
    BLEND(dramatic_local_contrast);
    BLEND(dramatic_brightness);
    BLEND(dramatic_saturation);

    r.glow_type = target->glow_type;
    BLEND(glow_amount);
    BLEND(glow_softness);
    BLEND(glow_brightness);
    BLEND(glow_contrast);
    BLEND(glow_warmth);

    BLEND(matte_amount);
    BLEND(matte_fade);
    BLEND(matte_contrast);
    BLEND(matte_vividness);
    BLEND(matte_tone_range);
    r.matte_tone_hue = target->matte_tone_hue;
    BLEND(matte_tone_sat);

    BLEND(highkey_amount);
    BLEND(highkey_standard);
    BLEND(highkey_dynamic);
    BLEND(highkey_blacks);
    BLEND(highkey_glow);
    BLEND(highkey_saturation);
    BLEND(highkey_contrast);

    r.lut_builtin_id = (t > 0.001f && (target->lut_builtin_id != 0 || target->lut_path[0] != '\0'))
        ? target->lut_builtin_id : base->lut_builtin_id;
    pc_copy_str(r.lut_path, sizeof(r.lut_path),
                (t > 0.001f && target->lut_path[0] != '\0') ? target->lut_path : base->lut_path);
    BLEND(lut_amount);
    BLEND(lut_contrast);
    BLEND(lut_saturation);

    BLEND(toning_amount);
    r.toning_highlights_hue = target->toning_highlights_sat > 0.1f ? target->toning_highlights_hue : base->toning_highlights_hue;
    BLEND(toning_highlights_sat);
    r.toning_shadows_hue = target->toning_shadows_sat > 0.1f ? target->toning_shadows_hue : base->toning_shadows_hue;
    BLEND(toning_shadows_sat);
    BLEND(toning_balance);

    BLEND(grain_amount);
    BLEND(grain_size);
    BLEND(grain_roughness);

    BLEND(sc_highlights);
    BLEND(sc_highlights_balance);
    BLEND(sc_midtones);
    BLEND(sc_midtones_balance);
    BLEND(sc_shadows);
    BLEND(sc_shadows_balance);

    BLEND(ch_brilliance);
    BLEND(ch_warmth);
    BLEND(ch_contrast_amount);
    r.ch_contrast_hue = target->ch_contrast_hue;
    BLEND(ch_split_warm);
    BLEND(ch_split_cool);
    for (int i = 0; i < 3; i++) {
        BLEND(ch_bal_sh[i]);
        BLEND(ch_bal_mid[i]);
        BLEND(ch_bal_hi[i]);
    }

    r.dodge_burn_count = base->dodge_burn_count;
    r.dodge_burn_amount = base->dodge_burn_amount;
    memcpy(r.dodge_burn_strokes, base->dodge_burn_strokes, sizeof(r.dodge_burn_strokes));

    r.rsfnet_style = target->rsfnet_style != 0 ? target->rsfnet_style : base->rsfnet_style;
    BLEND(rsfnet_amount);

    r.portrait_face = base->portrait_face;
    r.portrait_blemish_amount = base->portrait_blemish_amount;
    r.heal_spot_count = base->heal_spot_count;
    memcpy(r.heal_spots, base->heal_spots, sizeof(r.heal_spots));
    r.portrait_skin_smooth = base->portrait_skin_smooth;
    r.portrait_eye_enhance = base->portrait_eye_enhance;
    r.portrait_undereye = base->portrait_undereye;
    r.portrait_face_light = base->portrait_face_light;
    BLEND(cal_shadow_tint);
    BLEND(cal_red_hue);
    BLEND(cal_red_sat);
    BLEND(cal_green_hue);
    BLEND(cal_green_sat);
    BLEND(cal_blue_hue);
    BLEND(cal_blue_sat);
    memcpy(r.point_colors, target->point_colors, sizeof(r.point_colors));
    for (int i = 0; i < PC_MAX_POINT_COLORS; i++) {
        BLEND(point_colors[i].shift_h);
        BLEND(point_colors[i].shift_s);
        BLEND(point_colors[i].shift_l);
    }
    r.mask_count = base->mask_count;
    memcpy(r.masks, base->masks, sizeof(r.masks));
    r.lens_blur_amount = base->lens_blur_amount;
    r.lens_blur_focus_x = base->lens_blur_focus_x;
    r.lens_blur_focus_y = base->lens_blur_focus_y;
    r.lens_blur_focus_depth = base->lens_blur_focus_depth;
    r.lens_blur_focus_range = base->lens_blur_focus_range;
    r.lens_blur_bokeh_boost = base->lens_blur_bokeh_boost;
    r.erase_stroke_count = base->erase_stroke_count;
    memcpy(r.erase_strokes, base->erase_strokes, sizeof(r.erase_strokes));
    r.ai_denoise_amount = base->ai_denoise_amount;
    r.optics_auto_profile = base->optics_auto_profile;
    r.optics_profile_a = base->optics_profile_a;
    r.optics_profile_b = base->optics_profile_b;
    r.optics_profile_c = base->optics_profile_c;
    r.optics_profile_k1 = base->optics_profile_k1;
    r.optics_profile_k2 = base->optics_profile_k2;
    r.optics_profile_k3 = base->optics_profile_k3;
    r.optics_profile_vr = base->optics_profile_vr;
    r.optics_profile_vb = base->optics_profile_vb;
    pc_copy_str(r.optics_profile_name, sizeof(r.optics_profile_name), base->optics_profile_name);
    BLEND(hdr_fusion);
    #undef BLEND

    r.preset_amount = t;
    #undef r
    *out = *rp;
    free(rp);
}

/* ============================================================================
 * Geometry + Optics + Transform Stage
 * ============================================================================ */

static int pc_lens_profile_on(const pc_edit_params_t *p) {
    return p->optics_auto_profile && (p->enabled_tools & PC_TOOL_DEVELOP);
}

static int pc_has_geometry(const pc_edit_params_t *p, int apply_crop) {
    int crop_on = apply_crop && (p->enabled_tools & PC_TOOL_CROP) &&
        (!pc_feq(p->crop_x, 0) || !pc_feq(p->crop_y, 0) ||
         !pc_feq(p->crop_w, 1) || !pc_feq(p->crop_h, 1) ||
         !pc_feq(p->straighten, 0) || (p->rotate_steps & 3) != 0 ||
         p->flip_h != 0 || p->flip_v != 0);
    int optics_on = (p->enabled_tools & PC_TOOL_DEVELOP) &&
        (!pc_feq(p->optics_distortion, 0) || !pc_feq(p->optics_ca, 0) ||
         !pc_feq(p->transform_vertical, 0) || !pc_feq(p->transform_horizontal, 0) ||
         !pc_feq(p->transform_aspect, 0));
    return crop_on || optics_on || pc_lens_profile_on(p);
}

int pc_params_have_geometry(const pc_edit_params_t *p) {
    return pc_has_geometry(p, 1);
}

static void pc_sample_bilinear(const pc_image_t *src, float fx, float fy, float out[4]) {
    int w = src->width, h = src->height;
    fx = pc_clampf(fx, 0.0f, (float)(w - 1));
    fy = pc_clampf(fy, 0.0f, (float)(h - 1));
    int x0 = (int)floorf(fx), y0 = (int)floorf(fy);
    int x1 = x0 + 1 < w ? x0 + 1 : x0;
    int y1 = y0 + 1 < h ? y0 + 1 : y0;
    float tx = fx - (float)x0, ty = fy - (float)y0;
    const float *p00 = src->pixels + ((size_t)y0 * (size_t)w + (size_t)x0) * 4;
    const float *p10 = src->pixels + ((size_t)y0 * (size_t)w + (size_t)x1) * 4;
    const float *p01 = src->pixels + ((size_t)y1 * (size_t)w + (size_t)x0) * 4;
    const float *p11 = src->pixels + ((size_t)y1 * (size_t)w + (size_t)x1) * 4;
    for (int c = 0; c < 4; c++) {
        out[c] = pc_lerpf(pc_lerpf(p00[c], p10[c], tx), pc_lerpf(p01[c], p11[c], tx), ty);
    }
}

static pc_status_t pc_apply_geometry_and_optics(const pc_image_t *src,
                                                const pc_edit_params_t *p,
                                                int apply_crop,
                                                pc_image_t **out_dst) {
    pc_image_t *work = NULL;
    pc_status_t st = pc_image_clone(src, &work);
    if (st != PC_OK) return st;

    /* The lens profile is centred on the optical axis, so it goes before any rotation or crop */
    if (pc_lens_profile_on(p)) {
        st = pc_lens_apply_in_place(work, p);
        if (st != PC_OK) { pc_image_free(work); return st; }
    }

    int do_crop = apply_crop && (p->enabled_tools & PC_TOOL_CROP);

    if (do_crop) {
        int steps = p->rotate_steps & 3;
        if (steps != 0) {
            int sw = work->width, sh = work->height;
            int dw = (steps & 1) ? sh : sw;
            int dh = (steps & 1) ? sw : sh;
            pc_image_t *rot = NULL;
            st = pc_image_create(dw, dh, &rot);
            if (st != PC_OK) { pc_image_free(work); return st; }
            for (int y = 0; y < sh; y++) {
                for (int x = 0; x < sw; x++) {
                    int dx = x, dy = y;
                    if (steps == 1) { dx = sh - 1 - y; dy = x; }
                    else if (steps == 2) { dx = sw - 1 - x; dy = sh - 1 - y; }
                    else if (steps == 3) { dx = y; dy = sw - 1 - x; }
                    memcpy(rot->pixels + ((size_t)dy * (size_t)dw + (size_t)dx) * 4,
                           work->pixels + ((size_t)y * (size_t)sw + (size_t)x) * 4, 4 * sizeof(float));
                }
            }
            pc_image_free(work);
            work = rot;
        }

        if (p->flip_h || p->flip_v) {
            int w = work->width, h = work->height;
            pc_image_t *fl = NULL;
            st = pc_image_create(w, h, &fl);
            if (st != PC_OK) { pc_image_free(work); return st; }
            for (int y = 0; y < h; y++) {
                int sy = p->flip_v ? (h - 1 - y) : y;
                for (int x = 0; x < w; x++) {
                    int sx = p->flip_h ? (w - 1 - x) : x;
                    memcpy(fl->pixels + ((size_t)y * (size_t)w + (size_t)x) * 4,
                           work->pixels + ((size_t)sy * (size_t)w + (size_t)sx) * 4, 4 * sizeof(float));
                }
            }
            pc_image_free(work);
            work = fl;
        }
    }

    float cx = do_crop ? pc_clampf(p->crop_x, 0.0f, 0.99f) : 0.0f;
    float cy = do_crop ? pc_clampf(p->crop_y, 0.0f, 0.99f) : 0.0f;
    float cw = do_crop ? pc_clampf(p->crop_w, 0.01f, 1.0f - cx) : 1.0f;
    float ch = do_crop ? pc_clampf(p->crop_h, 0.01f, 1.0f - cy) : 1.0f;
    float straighten = do_crop ? p->straighten : 0.0f;

    int sw = work->width, sh = work->height;
    int dw = pc_clampi((int)roundf((float)sw * cw), 1, sw);
    int dh = pc_clampi((int)roundf((float)sh * ch), 1, sh);

    int do_optics = (p->enabled_tools & PC_TOOL_DEVELOP) &&
        (!pc_feq(p->optics_distortion, 0) || !pc_feq(p->optics_ca, 0) ||
         !pc_feq(p->transform_vertical, 0) || !pc_feq(p->transform_horizontal, 0) ||
         !pc_feq(p->transform_aspect, 0));

    if (dw == sw && dh == sh && fabsf(straighten) < 0.01f && !do_optics) {
        *out_dst = work;
        return PC_OK;
    }

    pc_image_t *out = NULL;
    st = pc_image_create(dw, dh, &out);
    if (st != PC_OK) { pc_image_free(work); return st; }

    float x0 = cx * (float)sw;
    float y0 = cy * (float)sh;
    float mid_x = x0 + 0.5f * cw * (float)sw;
    float mid_y = y0 + 0.5f * ch * (float)sh;
    float rad = -straighten * (3.14159265f / 180.0f);
    float ca = cosf(rad), sa = sinf(rad);

    float dist_k = do_optics ? (p->optics_distortion / 100.0f) * 0.28f : 0.0f;
    float ca_k = do_optics ? (p->optics_ca / 100.0f) * 0.008f : 0.0f;
    float persp_v = do_optics ? (p->transform_vertical / 100.0f) * 0.35f : 0.0f;
    float persp_h = do_optics ? (p->transform_horizontal / 100.0f) * 0.35f : 0.0f;
    float aspect_k = do_optics ? powf(2.0f, (p->transform_aspect / 100.0f) * 0.55f) : 1.0f;

    float half_w = 0.5f * (float)sw;
    float half_h = 0.5f * (float)sh;

    for (int y = 0; y < dh; y++) {
        float dy = (y0 + (float)y + 0.5f) - mid_y;
        float *drow = out->pixels + (size_t)y * (size_t)dw * 4;
        for (int x = 0; x < dw; x++) {
            float dx = (x0 + (float)x + 0.5f) - mid_x;
            float rx = mid_x + dx * ca - dy * sa;
            float ry = mid_y + dx * sa + dy * ca;

            /* Normalized coordinates [-1..1] for Optics & Transform */
            float ux = (rx - half_w) / fmaxf(1.0f, half_w);
            float uy = (ry - half_h) / fmaxf(1.0f, half_h);

            if (do_optics) {
                /* Aspect stretch */
                ux /= aspect_k;
                /* Perspective keystone */
                float sv = 1.0f + uy * persp_v;
                float sh_ = 1.0f + ux * persp_h;
                if (sv < 0.25f) sv = 0.25f;
                if (sh_ < 0.25f) sh_ = 0.25f;
                ux *= sv;
                uy *= sh_;
                /* Barrel / pincushion lens distortion */
                if (fabsf(dist_k) > 1e-5f) {
                    float r2 = ux * ux + uy * uy;
                    float scale = 1.0f + dist_k * r2;
                    ux *= scale;
                    uy *= scale;
                }
            }

            float sx = half_w + ux * half_w - 0.5f;
            float sy = half_h + uy * half_h - 0.5f;
            float px[4];
            pc_sample_bilinear(work, sx, sy, px);

            if (fabsf(ca_k) > 1e-6f) {
                float px_r[4], px_b[4];
                float sx_r = half_w + ux * (1.0f + ca_k) * half_w - 0.5f;
                float sy_r = half_h + uy * (1.0f + ca_k) * half_h - 0.5f;
                float sx_b = half_w + ux * (1.0f - ca_k) * half_w - 0.5f;
                float sy_b = half_h + uy * (1.0f - ca_k) * half_h - 0.5f;
                pc_sample_bilinear(work, sx_r, sy_r, px_r);
                pc_sample_bilinear(work, sx_b, sy_b, px_b);
                px[0] = px_r[0];
                px[2] = px_b[2];
            }

            drow[x * 4 + 0] = px[0];
            drow[x * 4 + 1] = px[1];
            drow[x * 4 + 2] = px[2];
            drow[x * 4 + 3] = px[3];
        }
    }

    out->is_linear = work->is_linear;
    pc_image_free(work);
    *out_dst = out;
    return PC_OK;
}

/* ============================================================================
 * Monotonic Cubic Spline Curve LUT (5 control points)
 * ============================================================================ */

static void pc_build_curve_lut(const float y[5], float lut[1024]) {
    const float x[5] = {0.0f, 0.25f, 0.5f, 0.75f, 1.0f};
    float m[5];
    float d[4];
    for (int i = 0; i < 4; i++) d[i] = (y[i + 1] - y[i]) / (x[i + 1] - x[i]);
    m[0] = d[0];
    m[4] = d[3];
    for (int i = 1; i < 4; i++) {
        m[i] = (d[i - 1] * d[i] <= 0.0f) ? 0.0f : 0.5f * (d[i - 1] + d[i]);
    }
    for (int i = 0; i < 4; i++) {
        if (fabsf(d[i]) < 1e-6f) {
            m[i] = m[i + 1] = 0.0f;
        } else {
            float a = m[i] / d[i];
            float b = m[i + 1] / d[i];
            float s = a * a + b * b;
            if (s > 9.0f) {
                float t = 3.0f / sqrtf(s);
                m[i] = t * a * d[i];
                m[i + 1] = t * b * d[i];
            }
        }
    }
    for (int i = 0; i < 1024; i++) {
        float u = (float)i / 1023.0f;
        int seg = pc_clampi((int)(u * 4.0f), 0, 3);
        float t = (u - x[seg]) / 0.25f;
        float t2 = t * t, t3 = t2 * t;
        float val = (2.0f * t3 - 3.0f * t2 + 1.0f) * y[seg]
                  + (t3 - 2.0f * t2 + t) * 0.25f * m[seg]
                  + (-2.0f * t3 + 3.0f * t2) * y[seg + 1]
                  + (t3 - t2) * 0.25f * m[seg + 1];
        lut[i] = pc_clampf(val, 0.0f, 1.0f);
    }
}

static inline float pc_sample_curve(const float lut[1024], float x) {
    float fx = pc_clampf(x, 0.0f, 1.0f) * 1023.0f;
    int i0 = (int)fx;
    int i1 = i0 < 1023 ? i0 + 1 : 1023;
    float t = fx - (float)i0;
    return lut[i0] + (lut[i1] - lut[i0]) * t;
}

/* ============================================================================
 * Context & Perceptual Helpers (OkLCh / Linear / Guided)
 * ============================================================================ */

static const float k_oklch_centers[8] = {
    29.0f,  /* Red */
    58.0f,  /* Orange */
    109.0f, /* Yellow */
    142.0f, /* Green */
    195.0f, /* Aqua/Cyan */
    264.0f, /* Blue */
    305.0f, /* Purple */
    340.0f  /* Magenta */
};
static const float k_oklch_widths[8] = {
    34.0f, 34.0f, 40.0f, 44.0f, 42.0f, 44.0f, 38.0f, 36.0f
};

static inline void pc_oklab_to_lch(float a, float b, float *C, float *h_deg) {
    *C = sqrtf(a * a + b * b);
    float h = atan2f(b, a) * (180.0f / 3.14159265f);
    if (h < 0.0f) h += 360.0f;
    *h_deg = h;
}

static inline void pc_lch_to_oklab(float C, float h_deg, float *a, float *b) {
    float rad = h_deg * (3.14159265f / 180.0f);
    *a = C * cosf(rad);
    *b = C * sinf(rad);
}

static inline float pc_remap_bw(float v, float bl_n, float wh_n) {
    if (fabsf(bl_n) < 1e-4f && fabsf(wh_n) < 1e-4f) return v;
    /* Blacks pushes black point gently; Whites lifts/lowers white point */
    float x = pc_clampf(v, 0.0f, 1.0f);
    if (fabsf(bl_n) >= 1e-4f) {
        float toe = powf(1.0f - x, 2.2f);
        x = x + bl_n * 0.14f * toe;
        /* Soft compress negative blacks cleanly instead of hard clipping */
        if (x < 0.0f) x = 0.0f;
    }
    if (fabsf(wh_n) >= 1e-4f) {
        float sh = powf(pc_clampf(x, 0.0f, 1.0f), 2.2f);
        x = x + wh_n * 0.14f * sh;
    }
    return pc_clampf(x, 0.0f, 1.0f);
}

static inline float pc_sample_scalar_bilinear(const float *buf, int w, int h, float fx, float fy) {
    fx = pc_clampf(fx, 0.0f, (float)(w - 1));
    fy = pc_clampf(fy, 0.0f, (float)(h - 1));
    int x0 = (int)floorf(fx), y0 = (int)floorf(fy);
    int x1 = x0 + 1 < w ? x0 + 1 : x0;
    int y1 = y0 + 1 < h ? y0 + 1 : y0;
    float tx = fx - (float)x0, ty = fy - (float)y0;
    float v00 = buf[(size_t)y0 * (size_t)w + (size_t)x0];
    float v10 = buf[(size_t)y0 * (size_t)w + (size_t)x1];
    float v01 = buf[(size_t)y1 * (size_t)w + (size_t)x0];
    float v11 = buf[(size_t)y1 * (size_t)w + (size_t)x1];
    return pc_lerpf(pc_lerpf(v00, v10, tx), pc_lerpf(v01, v11, tx), ty);
}

typedef struct {
    const pc_image_t *base;
    pc_image_t *dst;
    const pc_edit_params_t *p;
    const pc_lut3d_t *lut;

    /* Stage 1 buffers (scene-referred linear) */
    float *lin_buf;            /* RGB linear [w*h*3] */
    const float *dn_luma_sm;   /* smoothed perceptual luma [w*h] */
    const float *dn_cr;        /* smoothed chroma R-Y */
    const float *dn_cg;        /* smoothed chroma G-Y */
    const float *dn_cb;        /* smoothed chroma B-Y */
    const float *tone_logY;    /* original log2(Y) [w*h] */
    const float *tone_base;    /* guided-filtered base log2(Y) [w*h] */
    float wb_m[9];
    float pivot_lin;

    /* Stage 2 buffers (from display-referred `dev`) */
    const float *luma_dev;     /* scalar sRGB luma [w*h] */
    const float *g_small;      /* guided small scale [w*h] */
    const float *g_med;        /* guided medium scale [w*h] */
    const float *g_large;      /* guided large scale [w*h] */
    const float *blur_glow_lin;/* linear RGB wide bloom [w*h*3] */
    const float *dehaze_t;     /* refined Dark Channel transmission [w*h] */
    const float *depth_map;    /* guided depth estimate [w*h] */
    const float *sun_buf;      /* 1/4-res volumetric raymarch buffer */
    int sun_w, sun_h;

    int has_curve_rgb, has_curve_r, has_curve_g, has_curve_b;
    float lut_rgb[1024], lut_r[1024], lut_g[1024], lut_b[1024];

    float accent_p02, accent_p50, accent_p98;
    float cast_m[9];
    float air_r, air_g, air_b;
    float tone_hi_a, tone_hi_b;
    float tone_sh_a, tone_sh_b;
    float matte_tint_a, matte_tint_b;

    int use_develop, use_enhance, use_structure, use_color, use_bw;
    int use_details, use_denoise, use_vignette, use_relight;
    int use_atmo, use_landscape, use_sunrays, use_dramatic;
    int use_glow, use_matte, use_highkey;
    int use_mood, use_toning, use_grain, use_supercontrast, use_color_harmony, use_dodge_burn;
    int skip_sat_vib;
} pc_pipe_ctx_t;

typedef struct {
    pc_image_t *img;
    float sat_n;
    float vib_n;
} pc_sat_vib_ctx_t;

static void pc_sat_vib_rows(int y0, int y1, void *arg) {
    pc_sat_vib_ctx_t *c = (pc_sat_vib_ctx_t *)arg;
    int w = c->img->width;
    float sat_n = c->sat_n;
    float vib_n = c->vib_n;
    for (int y = y0; y < y1; y++) {
        float *row = c->img->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float r = row[x * 4 + 0];
            float g = row[x * 4 + 1];
            float b = row[x * 4 + 2];
            float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
            float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
            float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
            if (fabsf(vib_n) > 1e-4f) {
                float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));
                float low_c = 1.0f - pc_clampf(C / 0.28f, 0.0f, 1.0f);
                C *= fmaxf(0.0f, 1.0f + vib_n * low_c * skin_p * 0.90f);
            }
            if (fabsf(sat_n) > 1e-4f) {
                C *= fmaxf(0.0f, 1.0f + sat_n);
            }
            pc_lch_to_oklab(C, hdeg, &oa, &ob);
            pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
            row[x * 4 + 0] = pc_linear_to_srgb_fast(lr);
            row[x * 4 + 1] = pc_linear_to_srgb_fast(lg);
            row[x * 4 + 2] = pc_linear_to_srgb_fast(lb);
        }
    }
}

typedef struct {
    pc_image_t *dev;
    const pc_image_t *ai_out;
    const pc_image_t *ref_base;
    float amt;
    int mode_lerp; /* 1 = dev = ref_base + amt*(ai_out - ref_base), 0 = dev = dev + amt*(ai_out - ref_base) */
} pc_ai_blend_ctx_t;

static void pc_ai_blend_rows(int y0, int y1, void *arg) {
    pc_ai_blend_ctx_t *c = (pc_ai_blend_ctx_t *)arg;
    int w = c->dev->width;
    float amt = c->amt;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w * 4;
        float *d = c->dev->pixels + off;
        const float *a = c->ai_out->pixels + off;
        const float *b = c->ref_base->pixels + off;
        for (int x = 0; x < w; x++) {
            int i = x * 4;
            float base_r = c->mode_lerp ? b[i + 0] : d[i + 0];
            float base_g = c->mode_lerp ? b[i + 1] : d[i + 1];
            float base_b = c->mode_lerp ? b[i + 2] : d[i + 2];
            d[i + 0] = pc_clampf(base_r + amt * (a[i + 0] - b[i + 0]), 0.0f, 1.0f);
            d[i + 1] = pc_clampf(base_g + amt * (a[i + 1] - b[i + 1]), 0.0f, 1.0f);
            d[i + 2] = pc_clampf(base_b + amt * (a[i + 2] - b[i + 2]), 0.0f, 1.0f);
        }
    }
}

static int pc_ai_sliders_match_base(const pc_edit_params_t *p, const float f[10]) {
    int p_dev = (p->enabled_tools & PC_TOOL_DEVELOP) != 0;
    int p_col = (p->enabled_tools & PC_TOOL_COLOR) != 0;
    float p_exp = p_dev ? p->exposure : 0.0f;
    float p_con = p_dev ? p->contrast : 0.0f;
    float p_hi  = p_dev ? p->highlights : 0.0f;
    float p_sh  = p_dev ? p->shadows : 0.0f;
    float p_wh  = p_dev ? p->whites : 0.0f;
    float p_bl  = p_dev ? p->blacks : 0.0f;
    float p_tmp = p_dev ? p->temperature : 0.0f;
    float p_tnt = p_dev ? p->tint : 0.0f;
    float p_sat = p_col ? p->saturation : 0.0f;
    float p_vib = p_col ? p->vibrance : 0.0f;

    if (fabsf(p_exp - f[0]) > 1e-3f ||
        fabsf(p_con - f[1]) > 1e-3f ||
        fabsf(p_hi  - f[2]) > 1e-3f ||
        fabsf(p_sh  - f[3]) > 1e-3f ||
        fabsf(p_wh  - f[4]) > 1e-3f ||
        fabsf(p_bl  - f[5]) > 1e-3f ||
        fabsf(p_tmp - f[6]) > 1e-3f ||
        fabsf(p_tnt - f[7]) > 1e-3f ||
        fabsf(p_sat - f[8]) > 1e-3f ||
        fabsf(p_vib - f[9]) > 1e-3f) {
        return 0;
    }
    if (p_dev) {
        if (fabsf(p->dev_sharpen) > 0.01f || fabsf(p->dev_denoise_luma) > 0.01f ||
            fabsf(p->dev_denoise_color) > 0.01f || fabsf(p->optics_devignette) > 0.01f) {
            return 0;
        }
        for (int i = 0; i < 5; i++) {
            float y = (float)i * 0.25f;
            if (fabsf(p->curve_rgb[i] - y) > 1e-3f || fabsf(p->curve_r[i] - y) > 1e-3f ||
                fabsf(p->curve_g[i] - y) > 1e-3f || fabsf(p->curve_b[i] - y) > 1e-3f) {
                return 0;
            }
        }
    }
    if (p_col && fabsf(p->remove_color_cast) > 0.01f) return 0;
    return 1;
}

/* ============================================================================
 * Stage 1: Scene-Referred Linear Denoise + Bradford WB + Guided HDR Tone
 * ============================================================================ */

static void pc_stage1_prep_rows(int y0, int y1, void *arg) {
    pc_pipe_ctx_t *c = (pc_pipe_ctx_t *)arg;
    const pc_edit_params_t *p = c->p;
    int w = c->base->width;
    int h = c->base->height;
    int is_lin = c->base->is_linear;
    float inv_w = w > 1 ? 1.0f / (float)(w - 1) : 0.0f;
    float inv_h = h > 1 ? 1.0f / (float)(h - 1) : 0.0f;

    float exp_mult = powf(2.0f, p->exposure);
    float devig_amt = (p->optics_devignette / 100.0f) * 0.65f;
    float devig_mid = 0.20f + (p->optics_vignette_midpoint / 100.0f) * 0.70f;
    int has_wb = (fabsf(p->temperature) > 1e-4f || fabsf(p->tint) > 1e-4f);

    float dn_luma = pc_clampf((p->denoise_luma + p->dev_denoise_luma) / 100.0f, 0.0f, 1.0f);
    float dn_color = pc_clampf((p->denoise_color + p->dev_denoise_color) / 100.0f, 0.0f, 1.0f);
    float dn_boost = 1.0f + pc_clampf((p->denoise_boost + p->dev_denoise_boost) / 100.0f, 0.0f, 1.0f) * 0.55f;

    for (int y = y0; y < y1; y++) {
        float ny = (float)y * inv_h;
        size_t row_off = (size_t)y * (size_t)w;
        float *lrow = c->lin_buf + row_off * 3;
        const float *srow = c->base->pixels + row_off * 4;

        for (int x = 0; x < w; x++) {
            size_t pi = row_off + (size_t)x;
            float r = lrow[x * 3 + 0];
            float g = lrow[x * 3 + 1];
            float b = lrow[x * 3 + 2];

            /* 1. Denoise (luminance guided + chroma box smoothed) */
            if (c->use_denoise) {
                float y_src = pc_luma(r, g, b);
                float y_new = y_src;
                if (c->dn_luma_sm && dn_luma > 1e-4f) {
                    float y_sm = powf(fmaxf(0.0f, c->dn_luma_sm[pi]), 2.2f);
                    y_new = pc_lerpf(y_src, y_sm, pc_clampf(dn_luma * 0.85f * dn_boost, 0.0f, 0.94f));
                }
                float cr = r - y_src, cg = g - y_src, cb = b - y_src;
                if (c->dn_cr && c->dn_cg && c->dn_cb && dn_color > 1e-4f) {
                    float wc = pc_clampf(dn_color * 0.90f * dn_boost, 0.0f, 0.96f);
                    cr = pc_lerpf(cr, c->dn_cr[pi], wc);
                    cg = pc_lerpf(cg, c->dn_cg[pi], wc);
                    cb = pc_lerpf(cb, c->dn_cb[pi], wc);
                }
                r = fmaxf(0.0f, y_new + cr);
                g = fmaxf(0.0f, y_new + cg);
                b = fmaxf(0.0f, y_new + cb);
                (void)srow; (void)is_lin;
            }

            /* 2. Develop: Lens Devignette, Bradford WB, Exposure */
            if (c->use_develop) {
                if (devig_amt > 1e-4f) {
                    float nx = (float)x * inv_w;
                    float dx = (nx - 0.5f) * 2.0f;
                    float dy = (ny - 0.5f) * 2.0f;
                    float dist = sqrtf(dx * dx + dy * dy) * 0.7071f;
                    float m = pc_smoothstep(devig_mid - 0.35f, devig_mid + 0.45f, dist);
                    float gain = 1.0f + devig_amt * m * m;
                    r *= gain; g *= gain; b *= gain;
                }
                if (has_wb) {
                    float nr = c->wb_m[0] * r + c->wb_m[1] * g + c->wb_m[2] * b;
                    float ng = c->wb_m[3] * r + c->wb_m[4] * g + c->wb_m[5] * b;
                    float nb = c->wb_m[6] * r + c->wb_m[7] * g + c->wb_m[8] * b;
                    r = fmaxf(0.0f, nr);
                    g = fmaxf(0.0f, ng);
                    b = fmaxf(0.0f, nb);
                }
                if (fabsf(p->exposure) > 1e-4f) {
                    r *= exp_mult; g *= exp_mult; b *= exp_mult;
                }
            }

            lrow[x * 3 + 0] = r;
            lrow[x * 3 + 1] = g;
            lrow[x * 3 + 2] = b;
        }
    }
}

static void pc_stage1_finish_rows(int y0, int y1, void *arg) {
    pc_pipe_ctx_t *c = (pc_pipe_ctx_t *)arg;
    const pc_edit_params_t *p = c->p;
    int w = c->base->width;
    int is_lin = c->base->is_linear;

    float hi_n = p->highlights / 100.0f;
    float sh_n = p->shadows / 100.0f;
    float wh_n = p->whites / 100.0f;
    float bl_n = p->blacks / 100.0f;
    float contrast_n = p->contrast / 100.0f;
    float log_pivot = log2f(pc_clampf(c->pivot_lin, 0.12f, 0.28f));

    for (int y = y0; y < y1; y++) {
        size_t row_off = (size_t)y * (size_t)w;
        const float *lrow = c->lin_buf + row_off * 3;
        const float *srow = c->base->pixels + row_off * 4;
        float *drow = c->dst->pixels + row_off * 4;

        for (int x = 0; x < w; x++) {
            size_t pi = row_off + (size_t)x;
            float r = lrow[x * 3 + 0];
            float g = lrow[x * 3 + 1];
            float b = lrow[x * 3 + 2];
            float a = srow[x * 4 + 3];

            if (c->use_develop) {
                /* Edge-preserving Highlights & Shadows recovery in log2 linear luminance */
                if (c->tone_logY && c->tone_base) {
                    float ly = c->tone_logY[pi];
                    float base_ly = c->tone_base[pi];
                    float detail = ly - base_ly;
                    float y_lin = pc_luma(r, g, b);

                    float w_hi = pc_smoothstep(-1.45f, 0.55f, base_ly);
                    float taper = 1.0f;
                    if (!is_lin && hi_n < 0.0f) {
                        taper = 1.0f - 0.30f * pc_smoothstep(0.88f, 1.0f, y_lin);
                    }
                    float delta_hi = hi_n * 1.55f * w_hi * taper;
                    if (hi_n < 0.0f) {
                        detail *= (1.0f + 0.20f * (-hi_n) * w_hi);
                    }

                    float w_sh = (1.0f - pc_smoothstep(-5.8f, -1.35f, base_ly))
                               * pc_smoothstep(0.0002f, 0.006f, y_lin);
                    float delta_sh = sh_n * 2.15f * w_sh;

                    float new_ly = base_ly + delta_hi + delta_sh + detail;
                    float gain = pc_clampf(exp2f(new_ly - ly), 0.12f, 8.0f);
                    r *= gain; g *= gain; b *= gain;

                    if (sh_n > 0.0f) {
                        float y_new = pc_luma(r, g, b);
                        float sat_keep = 1.0f - 0.08f * sh_n * w_sh;
                        r = fmaxf(0.0f, pc_lerpf(y_new, r, sat_keep));
                        g = fmaxf(0.0f, pc_lerpf(y_new, g, sat_keep));
                        b = fmaxf(0.0f, pc_lerpf(y_new, b, sat_keep));
                    }
                }

                /* Luminance-based Smart Contrast around scene log-average pivot */
                if (fabsf(contrast_n) > 1e-4f) {
                    float y_lin = pc_luma(r, g, b);
                    if (y_lin > 1e-5f) {
                        float d = log2f(y_lin) - log_pivot;
                        float d_new;
                        if (contrast_n >= 0.0f) {
                            float k = 1.0f + contrast_n * 0.58f;
                            d_new = d * (1.0f + (k - 1.0f) * expf(-(d * d) / 6.5f));
                        } else {
                            float k = 1.0f + contrast_n * 0.44f;
                            d_new = d * (1.0f + (k - 1.0f) * expf(-(d * d) / 5.5f));
                        }
                        float gain = pc_clampf(exp2f(d_new - d), 0.25f, 4.0f);
                        r *= gain; g *= gain; b *= gain;
                        float y_new = pc_luma(r, g, b);
                        float sat_k = 1.0f + contrast_n * 0.18f;
                        r = fmaxf(0.0f, pc_lerpf(y_new, r, sat_k));
                        g = fmaxf(0.0f, pc_lerpf(y_new, g, sat_k));
                        b = fmaxf(0.0f, pc_lerpf(y_new, b, sat_k));
                    }
                }
            }

            /* Filmic highlight rolloff + Linear -> sRGB display space */
            pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
            r = pc_linear_to_srgb_fast(r);
            g = pc_linear_to_srgb_fast(g);
            b = pc_linear_to_srgb_fast(b);

            /* Subtle natural camera base tone profile for linear RAW inputs */
            if (is_lin) {
                float sr = r * r * (3.0f - 2.0f * r);
                float sg = g * g * (3.0f - 2.0f * g);
                float sb = b * b * (3.0f - 2.0f * b);
                r = pc_lerpf(r, sr, 0.16f);
                g = pc_lerpf(g, sg, 0.16f);
                b = pc_lerpf(b, sb, 0.16f);
                float l = pc_luma(r, g, b);
                r = pc_clampf(pc_lerpf(l, r, 1.10f), 0.0f, 1.0f);
                g = pc_clampf(pc_lerpf(l, g, 1.10f), 0.0f, 1.0f);
                b = pc_clampf(pc_lerpf(l, b, 1.10f), 0.0f, 1.0f);
            }

            if (c->use_develop) {
                /* Blacks & Whites smooth monotonic endpoints */
                if (fabsf(bl_n) > 1e-4f || fabsf(wh_n) > 1e-4f) {
                    r = pc_remap_bw(r, bl_n, wh_n);
                    g = pc_remap_bw(g, bl_n, wh_n);
                    b = pc_remap_bw(b, bl_n, wh_n);
                }
                /* 5-point monotonic cubic spline curves */
                if (c->has_curve_rgb) {
                    r = pc_sample_curve(c->lut_rgb, r);
                    g = pc_sample_curve(c->lut_rgb, g);
                    b = pc_sample_curve(c->lut_rgb, b);
                }
                if (c->has_curve_r) r = pc_sample_curve(c->lut_r, r);
                if (c->has_curve_g) g = pc_sample_curve(c->lut_g, g);
                if (c->has_curve_b) b = pc_sample_curve(c->lut_b, b);
            }

            drow[x * 4 + 0] = pc_clampf(r, 0.0f, 1.0f);
            drow[x * 4 + 1] = pc_clampf(g, 0.0f, 1.0f);
            drow[x * 4 + 2] = pc_clampf(b, 0.0f, 1.0f);
            drow[x * 4 + 3] = a;
        }
    }
}


/* ============================================================================
 * Parallel Pre-Pass Row Workers
 * ============================================================================ */

typedef struct {
    const pc_image_t *src;
    float *lin;
    int is_lin;
} pc_s2l_ctx_t;

static void pc_s2l_rows(int y0, int y1, void *arg) {
    pc_s2l_ctx_t *c = (pc_s2l_ctx_t *)arg;
    int w = c->src->width;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        const float *px = c->src->pixels + off * 4;
        float *l = c->lin + off * 3;
        if (c->is_lin) {
            for (int x = 0; x < w; x++) {
                l[x * 3 + 0] = fmaxf(0.0f, px[x * 4 + 0]);
                l[x * 3 + 1] = fmaxf(0.0f, px[x * 4 + 1]);
                l[x * 3 + 2] = fmaxf(0.0f, px[x * 4 + 2]);
            }
        } else {
            for (int x = 0; x < w; x++) {
                l[x * 3 + 0] = pc_srgb_to_linear_fast(px[x * 4 + 0]);
                l[x * 3 + 1] = pc_srgb_to_linear_fast(px[x * 4 + 1]);
                l[x * 3 + 2] = pc_srgb_to_linear_fast(px[x * 4 + 2]);
            }
        }
    }
}

typedef struct {
    const float *lin;
    float *out;
    int w;
} pc_lin_scalar_ctx_t;

static void pc_tone_logy_rows(int y0, int y1, void *arg) {
    pc_lin_scalar_ctx_t *c = (pc_lin_scalar_ctx_t *)arg;
    int w = c->w;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        const float *l = c->lin + off * 3;
        float *o = c->out + off;
        for (int x = 0; x < w; x++) {
            float yv = pc_luma(l[x * 3 + 0], l[x * 3 + 1], l[x * 3 + 2]);
            o[x] = log2f(fmaxf(yv, 1e-4f));
        }
    }
}

typedef struct {
    const pc_image_t *img;
    float *out;
} pc_img_scalar_ctx_t;

static void pc_luma_dev_rows(int y0, int y1, void *arg) {
    pc_img_scalar_ctx_t *c = (pc_img_scalar_ctx_t *)arg;
    int w = c->img->width;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        const float *px = c->img->pixels + off * 4;
        float *o = c->out + off;
        for (int x = 0; x < w; x++) {
            o[x] = pc_luma(px[x * 4 + 0], px[x * 4 + 1], px[x * 4 + 2]);
        }
    }
}

typedef struct {
    const pc_image_t *img;
    float *lin_rgba;
} pc_lin_rgba_ctx_t;

static void pc_lin_rgba_rows(int y0, int y1, void *arg) {
    pc_lin_rgba_ctx_t *c = (pc_lin_rgba_ctx_t *)arg;
    int w = c->img->width;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        const float *px = c->img->pixels + off * 4;
        float *dst = c->lin_rgba + off * 4;
        for (int x = 0; x < w; x++) {
            dst[x * 4 + 0] = pc_srgb_to_linear_fast(px[x * 4 + 0]);
            dst[x * 4 + 1] = pc_srgb_to_linear_fast(px[x * 4 + 1]);
            dst[x * 4 + 2] = pc_srgb_to_linear_fast(px[x * 4 + 2]);
            dst[x * 4 + 3] = 1.0f;
        }
    }
}

/* Parallel versions of the per-pixel pre-passes (these dominate full-resolution exports) */
typedef struct {
    const float *lin;
    float *luma_enc;           /* perceptual luma, or NULL */
    float *cr, *cg, *cb;       /* chroma differences, or NULL */
    int w;
} pc_dn_split_ctx_t;

static void pc_dn_split_rows(int y0, int y1, void *arg) {
    pc_dn_split_ctx_t *c = (pc_dn_split_ctx_t *)arg;
    size_t i1 = (size_t)y1 * (size_t)c->w;
    for (size_t i = (size_t)y0 * (size_t)c->w; i < i1; i++) {
        const float *l = c->lin + i * 3;
        float y = pc_luma(l[0], l[1], l[2]);
        if (c->luma_enc) c->luma_enc[i] = powf(fmaxf(0.0f, y), 1.0f / 2.2f);
        if (c->cr) {
            c->cr[i] = l[0] - y;
            c->cg[i] = l[1] - y;
            c->cb[i] = l[2] - y;
        }
    }
}

typedef struct {
    const pc_image_t *img;
    float *out;
    float air_r, air_g, air_b;
} pc_dark_ctx_t;

static void pc_dark_channel_rows(int y0, int y1, void *arg) {
    pc_dark_ctx_t *c = (pc_dark_ctx_t *)arg;
    size_t w = (size_t)c->img->width, i1 = (size_t)y1 * w;
    for (size_t i = (size_t)y0 * w; i < i1; i++) {
        const float *px = c->img->pixels + i * 4;
        float r = pc_srgb_to_linear_fast(px[0]) / c->air_r;
        float g = pc_srgb_to_linear_fast(px[1]) / c->air_g;
        float b = pc_srgb_to_linear_fast(px[2]) / c->air_b;
        c->out[i] = fminf(r, fminf(g, b));
    }
}

typedef struct {
    const float *in;
    float *out;
    int w;
    float omega;
} pc_transmission_ctx_t;

static void pc_transmission_rows(int y0, int y1, void *arg) {
    pc_transmission_ctx_t *c = (pc_transmission_ctx_t *)arg;
    size_t i1 = (size_t)y1 * (size_t)c->w;
    for (size_t i = (size_t)y0 * (size_t)c->w; i < i1; i++) {
        c->out[i] = pc_clampf(1.0f - c->omega * c->in[i], 0.12f, 1.0f);
    }
}

typedef struct {
    const float *luma;
    float *out;
    int w, h;
} pc_raw_depth_ctx_t;

static void pc_raw_depth_rows(int y0, int y1, void *arg) {
    pc_raw_depth_ctx_t *c = (pc_raw_depth_ctx_t *)arg;
    float inv_h = c->h > 1 ? 1.0f / (float)(c->h - 1) : 0.0f;
    for (int y = y0; y < y1; y++) {
        float vert = 1.0f - (float)y * inv_h;
        const float *l = c->luma + (size_t)y * (size_t)c->w;
        float *o = c->out + (size_t)y * (size_t)c->w;
        for (int x = 0; x < c->w; x++) {
            o[x] = pc_clampf(vert * 0.68f + l[x] * 0.32f, 0.0f, 1.0f);
        }
    }
}

/* Effect radii are tuned on the preview proxy (long edge up to PC_RADIUS_REF_DIM px). Above that they
 * keep growing with the image, so a full-resolution export or a zoomed ROI matches the preview. */
#define PC_RADIUS_REF_DIM 1400

static int pc_scaled_radius(float frac, int lo, int hi, int ref_dim, int w, int h) {
    int d = ref_dim < PC_RADIUS_REF_DIM ? ref_dim : PC_RADIUS_REF_DIM;
    float r = (float)pc_clampi((int)roundf(frac * (float)d), lo, hi);
    if (ref_dim > PC_RADIUS_REF_DIM) r *= (float)ref_dim / (float)PC_RADIUS_REF_DIM;
    int cap = (w < h ? w : h) / 3;
    if (cap < lo) cap = lo;
    return pc_clampi((int)roundf(r), lo, cap);
}

/* Wide linear-light bloom. Large radii are blurred on a box-downsampled copy: the result is just as
 * smooth, and a 60 MP export avoids two extra full-size float buffers. */
typedef struct {
    const pc_image_t *img;
    float *out_rgba;
    int sw, sh;
} pc_glow_down_ctx_t;

static void pc_glow_down_rows(int y0, int y1, void *arg) {
    pc_glow_down_ctx_t *c = (pc_glow_down_ctx_t *)arg;
    int w = c->img->width, h = c->img->height;
    for (int dy = y0; dy < y1; dy++) {
        int sy0 = (int)(((int64_t)dy * h) / c->sh), sy1 = (int)(((int64_t)(dy + 1) * h) / c->sh);
        if (sy1 <= sy0) sy1 = sy0 + 1;
        for (int dx = 0; dx < c->sw; dx++) {
            int sx0 = (int)(((int64_t)dx * w) / c->sw), sx1 = (int)(((int64_t)(dx + 1) * w) / c->sw);
            if (sx1 <= sx0) sx1 = sx0 + 1;
            float s[3] = {0.0f, 0.0f, 0.0f};
            for (int y = sy0; y < sy1; y++) {
                const float *px = c->img->pixels + ((size_t)y * (size_t)w + (size_t)sx0) * 4;
                for (int x = sx0; x < sx1; x++, px += 4) {
                    s[0] += pc_srgb_to_linear_fast(px[0]);
                    s[1] += pc_srgb_to_linear_fast(px[1]);
                    s[2] += pc_srgb_to_linear_fast(px[2]);
                }
            }
            float inv = 1.0f / (float)((sy1 - sy0) * (sx1 - sx0));
            float *o = c->out_rgba + ((size_t)dy * (size_t)c->sw + (size_t)dx) * 4;
            o[0] = s[0] * inv; o[1] = s[1] * inv; o[2] = s[2] * inv; o[3] = 1.0f;
        }
    }
}

typedef struct {
    const float *small_rgb;
    float *out_rgb;
    int sw, sh, w, h;
} pc_glow_up_ctx_t;

static void pc_glow_up_rows(int y0, int y1, void *arg) {
    pc_glow_up_ctx_t *c = (pc_glow_up_ctx_t *)arg;
    float kx = (float)c->sw / (float)c->w, ky = (float)c->sh / (float)c->h;
    for (int y = y0; y < y1; y++) {
        float fy = pc_clampf(((float)y + 0.5f) * ky - 0.5f, 0.0f, (float)(c->sh - 1));
        int iy = (int)fy, iy1 = iy + 1 < c->sh ? iy + 1 : iy;
        float ty = fy - (float)iy;
        const float *r0 = c->small_rgb + (size_t)iy * (size_t)c->sw * 3;
        const float *r1 = c->small_rgb + (size_t)iy1 * (size_t)c->sw * 3;
        float *o = c->out_rgb + (size_t)y * (size_t)c->w * 3;
        for (int x = 0; x < c->w; x++) {
            float fx = pc_clampf(((float)x + 0.5f) * kx - 0.5f, 0.0f, (float)(c->sw - 1));
            int ix = (int)fx, ix1 = ix + 1 < c->sw ? ix + 1 : ix;
            float tx = fx - (float)ix;
            for (int k = 0; k < 3; k++) {
                float a = pc_lerpf(r0[ix * 3 + k], r0[ix1 * 3 + k], tx);
                float b = pc_lerpf(r1[ix * 3 + k], r1[ix1 * 3 + k], tx);
                o[x * 3 + k] = pc_lerpf(a, b, ty);
            }
        }
    }
}

static float *pc_build_glow(const pc_image_t *dev, int radius) {
    int w = dev->width, h = dev->height;
    float *out = (float *)malloc((size_t)w * (size_t)h * 3 * sizeof(float));
    if (!out) return NULL;
    int f = radius / 24;
    if (f <= 1) {
        float *lin = (float *)malloc((size_t)w * (size_t)h * 4 * sizeof(float));
        if (!lin) { free(out); return NULL; }
        pc_lin_rgba_ctx_t lc = { dev, lin };
        pc_parallel_rows(h, pc_lin_rgba_rows, &lc);
        pc_blur_rgb_plane(lin, out, w, h, radius, 2);
        free(lin);
        return out;
    }
    int sw = (w + f - 1) / f, sh = (h + f - 1) / f;
    float *sl = (float *)malloc((size_t)sw * (size_t)sh * 4 * sizeof(float));
    float *sb = (float *)malloc((size_t)sw * (size_t)sh * 3 * sizeof(float));
    if (!sl || !sb) { free(sl); free(sb); free(out); return NULL; }
    pc_glow_down_ctx_t dc = { dev, sl, sw, sh };
    pc_parallel_rows(sh, pc_glow_down_rows, &dc);
    pc_blur_rgb_plane(sl, sb, sw, sh, (int)roundf((float)radius / (float)f), 2);
    free(sl);
    pc_glow_up_ctx_t uc = { sb, out, sw, sh, w, h };
    pc_parallel_rows(h, pc_glow_up_rows, &uc);
    free(sb);
    return out;
}

typedef struct {
    const float *occ;
    float *rays;
    int sw, sh;
    float aspect, scx, scy, sun_cx, sun_cy, sun_len, sun_rays_n, sun_rand, decay;
} pc_sun_march_ctx_t;

static void pc_sun_march_rows(int y0, int y1, void *arg) {
    pc_sun_march_ctx_t *c = (pc_sun_march_ctx_t *)arg;
    const int SAMPLES = 24;
    float inv_sh = c->sh > 1 ? 1.0f / (float)(c->sh - 1) : 0.0f;
    float inv_sw = c->sw > 1 ? 1.0f / (float)(c->sw - 1) : 0.0f;
    float inv_len = 1.0f / fmaxf(0.25f, c->sun_len);
    for (int y = y0; y < y1; y++) {
        float ny = (float)y * inv_sh;
        for (int x = 0; x < c->sw; x++) {
            float nx = (float)x * inv_sw;
            float dx = (nx - c->sun_cx) * c->aspect;
            float dy = (ny - c->sun_cy);
            float dist = sqrtf(dx * dx + dy * dy);
            float ang = atan2f(dy, dx);

            float step_x = ((float)x - c->scx) / (float)SAMPLES * 0.92f;
            float step_y = ((float)y - c->scy) / (float)SAMPLES * 0.92f;
            float fx = (float)x, fy = (float)y;
            float illu = 1.0f, acc = 0.0f, wsum = 0.0f;
            for (int i = 0; i < SAMPLES; i++) {
                fx -= step_x;
                fy -= step_y;
                float s_val = pc_sample_scalar_bilinear(c->occ, c->sw, c->sh, fx, fy);
                acc += s_val * illu;
                wsum += illu;
                illu *= c->decay;
            }
            float base_beam = (wsum > 1e-4f) ? (acc / wsum) : 0.0f;
            float r1 = 0.5f + 0.5f * sinf(ang * c->sun_rays_n + c->sun_rand);
            float r2 = 0.5f + 0.5f * sinf(ang * (c->sun_rays_n * 0.618f) - c->sun_rand * 1.7f);
            float pat = 0.45f + 0.55f * powf(r1 * 0.65f + r2 * 0.35f, 1.8f);
            float falloff = expf(-dist * inv_len);
            c->rays[(size_t)y * (size_t)c->sw + (size_t)x] = base_beam * pat * falloff;
        }
    }
}

/* ============================================================================
 * Stage 2: Volumetric Sunrays Raymarch (1/4-res occlusion buffer)
 * ============================================================================ */

static void pc_build_sunrays_buffer(const pc_image_t *dev, const pc_edit_params_t *p,
                                    float **out_buf, int *out_sw, int *out_sh) {
    int w = dev->width, h = dev->height;
    int sw = pc_clampi(w / 4, 32, 360);
    int sh = pc_clampi(h / 4, 24, 270);
    size_t sn = (size_t)sw * (size_t)sh;
    float *occ = (float *)malloc(sn * sizeof(float));
    float *rays = (float *)calloc(sn, sizeof(float));
    if (!occ || !rays) { free(occ); free(rays); return; }

    float sun_pen = p->sun_penetration / 100.0f;
    float sun_len = 0.25f + (p->sun_length / 100.0f) * 1.15f;
    float sun_rays_n = 7.0f + (p->sun_rays_number / 100.0f) * 26.0f;
    float sun_rand = p->sun_randomize * 0.137f;
    float sun_cx = p->sun_center_x;
    float sun_cy = p->sun_center_y;
    float thr_lo = 0.62f - sun_pen * 0.45f;
    float thr_hi = 0.94f - sun_pen * 0.25f;

    /* Sample scene bright/sky occlusion mask */
    for (int y = 0; y < sh; y++) {
        int sy = pc_clampi((y * h) / sh, 0, h - 1);
        const float *srow = dev->pixels + (size_t)sy * (size_t)w * 4;
        for (int x = 0; x < sw; x++) {
            int sx = pc_clampi((x * w) / sw, 0, w - 1);
            const float *px = srow + (size_t)sx * 4;
            float l = pc_luma(px[0], px[1], px[2]);
            /* Smooth transmission mask so rays stream through bright gaps & trees */
            occ[(size_t)y * (size_t)sw + (size_t)x] = pc_smoothstep(thr_lo, thr_hi, l);
        }
    }

    /* Parallel radial volumetric occlusion march (24 samples toward sun center) */
    pc_sun_march_ctx_t mctx = {
        .occ = occ, .rays = rays, .sw = sw, .sh = sh,
        .aspect = (float)sw / fmaxf(1.0f, (float)sh),
        .scx = sun_cx * (float)(sw - 1), .scy = sun_cy * (float)(sh - 1),
        .sun_cx = sun_cx, .sun_cy = sun_cy,
        .sun_len = sun_len, .sun_rays_n = sun_rays_n, .sun_rand = sun_rand,
        .decay = 0.88f + sun_len * 0.085f
    };
    pc_parallel_rows(sh, pc_sun_march_rows, &mctx);

    free(occ);
    *out_buf = rays;
    *out_sw = sw;
    *out_sh = sh;
}

/* ============================================================================
 * Stage 2 Row Kernel: All 23 Luminar Neo Tools (Guided + Oklab + Linear Light)
 * ============================================================================ */

static void pc_stage2_rows(int y0, int y1, void *arg) {
    pc_pipe_ctx_t *c = (pc_pipe_ctx_t *)arg;
    const pc_edit_params_t *p = c->p;
    int w = c->base->width;
    int h = c->base->height;
    float inv_w = w > 1 ? 1.0f / (float)(w - 1) : 0.0f;
    float inv_h = h > 1 ? 1.0f / (float)(h - 1) : 0.0f;
    float aspect = (float)w / fmaxf(1.0f, (float)h);

    float accent_n = p->accent / 100.0f;
    float sky_n = p->sky_enhancer / 100.0f;
    float struct_n = p->structure_amount / 100.0f;
    float struct_boost = 1.0f + (p->structure_boost / 100.0f) * 0.85f;

    float det_s = p->details_small / 100.0f;
    float det_m = p->details_medium / 100.0f;
    float det_l = p->details_large / 100.0f;
    float det_mask = p->details_masking / 100.0f;
    float sharp_n = (p->sharpen_amount + p->dev_sharpen) / 100.0f;
    float sharp_mask = fmaxf(p->sharpen_masking, p->dev_sharpen_masking) / 100.0f;

    float sat_n = c->skip_sat_vib ? 0.0f : (p->saturation / 100.0f);
    float vib_n = c->skip_sat_vib ? 0.0f : (p->vibrance / 100.0f);
    float cast_n = p->remove_color_cast / 100.0f;

    float dehaze_n = p->dehaze / 100.0f;
    float gold_n = p->golden_hour / 100.0f;
    float foliage_n = p->foliage_enhancer / 100.0f;
    float foliage_hue = p->foliage_hue / 100.0f;

    float vig_amt = p->vignette_amount / 100.0f;
    float vig_size = 0.25f + (p->vignette_size / 100.0f) * 0.95f;
    float vig_feather = fmaxf(0.10f, (p->vignette_feather / 100.0f) * 0.95f);
    float vig_round = p->vignette_roundness / 100.0f;
    float vig_inner = p->vignette_inner_light / 100.0f;
    float vig_cx = pc_clampf(p->vignette_center_x, 0.0f, 1.0f);
    float vig_cy = pc_clampf(p->vignette_center_y, 0.0f, 1.0f);

    float rel_near = p->relight_near / 100.0f;
    float rel_far = p->relight_far / 100.0f;
    float rel_depth = pc_clampf(p->relight_depth / 100.0f, 0.1f, 0.95f);
    float rel_wn = p->relight_warmth_near / 100.0f;
    float rel_wf = p->relight_warmth_far / 100.0f;

    float atmo_amt = p->atmosphere_amount / 100.0f;
    float atmo_depth = pc_clampf(p->atmosphere_depth / 100.0f, 0.05f, 1.0f);
    float atmo_light = pc_clampf(p->atmosphere_lightness / 100.0f, 0.1f, 1.0f);

    float sun_amt = p->sun_amount / 100.0f;
    float sun_look = p->sun_look / 100.0f;
    float sun_rad = 0.03f + (p->sun_radius / 100.0f) * 0.16f;
    float sun_glow_r = 0.10f + (p->sun_glow_radius / 100.0f) * 0.50f;
    float sun_glow_a = p->sun_glow_amount / 100.0f;
    float sun_warm = p->sun_warmth / 100.0f;
    float sun_rwarm = p->sun_rays_warmth / 100.0f;
    float sun_cx = p->sun_center_x;
    float sun_cy = p->sun_center_y;

    float dram_amt = p->dramatic_amount / 100.0f;
    float dram_lc = p->dramatic_local_contrast / 100.0f;
    float dram_br = p->dramatic_brightness / 100.0f;
    float dram_sat = p->dramatic_saturation / 100.0f;

    float glow_amt = p->glow_amount / 100.0f;
    float glow_br = p->glow_brightness / 100.0f;
    float glow_con = p->glow_contrast / 100.0f;
    float glow_warm = p->glow_warmth / 100.0f;

    float matte_amt = p->matte_amount / 100.0f;
    float matte_fade = (p->matte_fade / 100.0f) * 0.22f;
    float matte_con = p->matte_contrast / 100.0f;
    float matte_viv = (p->matte_vividness / 100.0f) - 0.5f;
    float matte_range = 0.20f + (p->matte_tone_range / 100.0f) * 0.65f;
    float matte_tsat = (p->matte_tone_sat / 100.0f) * 0.14f;

    float hk_amt = p->highkey_amount / 100.0f;
    float hk_std = p->highkey_standard / 100.0f;
    float hk_dyn = p->highkey_dynamic / 100.0f;
    float hk_bl = p->highkey_blacks / 100.0f;
    float hk_glow = p->highkey_glow / 100.0f;
    float hk_sat = p->highkey_saturation / 100.0f;
    float hk_con = p->highkey_contrast / 100.0f;

    float lut_amt = p->lut_amount / 100.0f;
    float lut_con = p->lut_contrast / 100.0f;
    float lut_sat = p->lut_saturation / 100.0f;

    float tone_master = p->toning_amount / 100.0f;
    float tone_hi_s = (p->toning_highlights_sat / 100.0f) * tone_master;
    float tone_sh_s = (p->toning_shadows_sat / 100.0f) * tone_master;
    float tone_bal = p->toning_balance / 100.0f;

    float grain_amt = (p->grain_amount / 100.0f) * 0.058f;
    float grain_freq = 1.0f / (0.45f + (p->grain_size / 100.0f) * 1.45f);
    float grain_rough = p->grain_roughness / 100.0f;

    float sc_hi = p->sc_highlights / 100.0f;
    float sc_hi_c = 0.78f + (p->sc_highlights_balance / 100.0f) * 0.14f;
    float sc_mid = p->sc_midtones / 100.0f;
    float sc_mid_c = 0.50f + (p->sc_midtones_balance / 100.0f) * 0.18f;
    float sc_sh = p->sc_shadows / 100.0f;
    float sc_sh_c = 0.22f + (p->sc_shadows_balance / 100.0f) * 0.14f;

    float ch_bril = p->ch_brilliance / 100.0f;
    float ch_warm = p->ch_warmth / 100.0f;
    float ch_con_a = p->ch_contrast_amount / 100.0f;
    /* Map UI hue [0..360] (HSL convention) roughly to OkLCh hue */
    float ch_con_h = p->ch_contrast_hue;
    float ch_sw = p->ch_split_warm / 100.0f;
    float ch_sc = p->ch_split_cool / 100.0f;

    float db_amt = p->dodge_burn_amount / 100.0f;
    int db_cnt = c->use_dodge_burn ? pc_clampi(p->dodge_burn_count, 0, PC_MAX_DB_STROKES) : 0;

    int any_hsl = 0;
    if (c->use_color) {
        for (int i = 0; i < 8; i++) {
            if (fabsf(p->hsl_hue[i]) > 0.01f || fabsf(p->hsl_sat[i]) > 0.01f || fabsf(p->hsl_lum[i]) > 0.01f) {
                any_hsl = 1;
                break;
            }
        }
    }

    int any_ch_bal = 0;
    if (c->use_color_harmony) {
        for (int i = 0; i < 3; i++) {
            if (fabsf(p->ch_bal_sh[i]) > 0.01f || fabsf(p->ch_bal_mid[i]) > 0.01f || fabsf(p->ch_bal_hi[i]) > 0.01f) {
                any_ch_bal = 1;
                break;
            }
        }
    }

    for (int y = y0; y < y1; y++) {
        float ny = (float)y * inv_h;
        size_t row_off = (size_t)y * (size_t)w;
        const float *srow = c->base->pixels + row_off * 4;
        float *drow = c->dst->pixels + row_off * 4;

        for (int x = 0; x < w; x++) {
            size_t pi = row_off + (size_t)x;
            float nx = (float)x * inv_w;

            float r = srow[x * 4 + 0];
            float g = srow[x * 4 + 1];
            float b = srow[x * 4 + 2];
            float a = srow[x * 4 + 3];

            /* ---- 1. Supercontrast (3-zone tonal + guided local contrast, shadow-safe) ---- */
            if (c->use_supercontrast) {
                float l = pc_luma(r, g, b);
                float gl = c->g_large ? c->g_large[pi] : l;
                float detail = l - gl;
                float delta = 0.0f;
                /* Anchor curves with soft relative envelope so shadows are never crushed */
                float env = pc_clampf(l * (1.0f - l) * 3.6f, 0.08f, 1.0f);
                if (sc_hi > 1e-4f) {
                    float w_hi = expf(-((l - sc_hi_c) * (l - sc_hi_c)) / 0.048f);
                    float local_s = tanhf((l - sc_hi_c) * 3.2f) * 0.075f * env;
                    delta += w_hi * sc_hi * (local_s + detail * 0.65f);
                }
                if (sc_mid > 1e-4f) {
                    float w_mid = expf(-((l - sc_mid_c) * (l - sc_mid_c)) / 0.068f);
                    float local_s = tanhf((l - sc_mid_c) * 3.0f) * 0.08f * env;
                    delta += w_mid * sc_mid * (local_s + detail * 0.72f);
                }
                if (sc_sh > 1e-4f) {
                    float w_sh = expf(-((l - sc_sh_c) * (l - sc_sh_c)) / 0.048f);
                    float local_s = tanhf((l - sc_sh_c) * 2.8f) * 0.065f * env;
                    delta += w_sh * sc_sh * (local_s + detail * 0.60f);
                }
                if (delta < 0.0f) {
                    delta *= pc_smoothstep(0.03f, 0.24f, l);
                }
                float nl = pc_clampf(l + pc_clampf(delta, -0.11f, 0.14f), 0.0f, 1.0f);
                if (l > 1e-4f) {
                    float gain = pc_clampf(nl / l, 0.62f, 2.0f);
                    r = pc_clampf(r * gain, 0.0f, 1.0f);
                    g = pc_clampf(g * gain, 0.0f, 1.0f);
                    b = pc_clampf(b * gain, 0.0f, 1.0f);
                }
            }

            /* ---- 2. Enhance (Accent auto-tone + Sky Enhancer cloud pop) ---- */
            if (c->use_enhance) {
                if (accent_n > 1e-4f) {
                    float l = pc_luma(r, g, b);
                    float gl = c->g_large ? c->g_large[pi] : l;
                    float span = fmaxf(0.35f, c->accent_p98 - c->accent_p02);
                    float stretched = pc_clampf((l - c->accent_p02 * 0.45f) / span, 0.0f, 1.0f);
                    float lift_mid = (0.5f - c->accent_p50) * 0.18f * (1.0f - fabsf(l - 0.5f) * 1.6f);
                    float local_pop = tanhf((l - gl) * 5.0f) * 0.10f;
                    float nl = pc_lerpf(l, pc_clampf(stretched + lift_mid + local_pop, 0.0f, 1.0f), accent_n * 0.52f);
                    if (l > 1e-4f) {
                        float gn = pc_clampf(nl / l, 0.4f, 2.2f);
                        r = pc_clampf(r * gn, 0.0f, 1.0f);
                        g = pc_clampf(g * gn, 0.0f, 1.0f);
                        b = pc_clampf(b * gn, 0.0f, 1.0f);
                    }
                    /* Skin-protected Oklab vibrance */
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                    float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                    float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));
                    float c_mult = 1.0f + accent_n * 0.28f * (1.0f - pc_clampf(C / 0.28f, 0.0f, 1.0f)) * skin_p;
                    pc_oklab_gamut_clip(L, oa * c_mult, ob * c_mult, &lr, &lg, &lb);
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                }
                if (sky_n > 1e-4f) {
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                    float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                    float blue_w = 1.0f - pc_smoothstep(22.0f, 58.0f, pc_hue_distance(hdeg, 258.0f));
                    float top_w = 1.0f - pc_smoothstep(0.35f, 0.78f, ny);
                    float lum_w = pc_smoothstep(0.28f, 0.55f, L);
                    float mask = sky_n * blue_w * top_w * lum_w;
                    if (mask > 0.001f) {
                        float l = pc_luma(r, g, b);
                        float gm = c->g_med ? c->g_med[pi] : l;
                        float cloud_pop = tanhf((l - gm) * 6.0f) * 0.08f * mask;
                        L = pc_clampf(L - mask * 0.09f + cloud_pop, 0.0f, 1.0f);
                        float c_mult = 1.0f + mask * 0.48f;
                        pc_oklab_gamut_clip(L, oa * c_mult, ob * c_mult, &lr, &lg, &lb);
                        r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                    }
                }
            }

            /* ---- 3. Structure (halo-free guided medium detail, variance-gated) ---- */
            if (c->use_structure && c->g_med) {
                float l = pc_luma(r, g, b);
                float d = l - c->g_med[pi];
                if (fabsf(d) > 1e-4f && l > 1e-4f) {
                    float skin_p = 1.0f;
                    if (struct_n > 0.0f) {
                        float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                        float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                        float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                        skin_p = 1.0f - 0.35f * (1.0f - pc_smoothstep(12.0f, 30.0f, pc_hue_distance(hdeg, 54.0f))) * pc_smoothstep(0.03f, 0.14f, C);
                    }
                    float shaped = tanhf(d * 7.5f) / 7.5f;
                    float mid_w = 0.35f + 0.65f * pc_clampf(l * (1.0f - l) * 3.8f, 0.0f, 1.0f);
                    float dl = shaped * struct_n * struct_boost * 1.15f * mid_w * skin_p;
                    if (dl < 0.0f) {
                        dl *= pc_smoothstep(0.03f, 0.22f, l);
                    }
                    float nl = pc_clampf(l + dl, 0.0f, 1.0f);
                    float gain = pc_clampf(nl / l, 0.62f, 1.85f);
                    r = pc_clampf(r * gain, 0.0f, 1.0f);
                    g = pc_clampf(g * gain, 0.0f, 1.0f);
                    b = pc_clampf(b * gain, 0.0f, 1.0f);
                }
            }

            /* ---- 4. Details & Sharpen (non-overlapping band-pass guided pyramid) ---- */
            if (c->use_details) {
                float l = pc_luma(r, g, b);
                float gs = c->g_small ? c->g_small[pi] : l;
                float gm = c->g_med ? c->g_med[pi] : gs;
                float gl = c->g_large ? c->g_large[pi] : gm;
                float dl = 0.0f;

                if (c->g_small && (fabsf(det_s) > 1e-4f || sharp_n > 1e-4f)) {
                    float d_s = l - gs;
                    float edge = fabsf(d_s);
                    float sm_w = (sharp_mask > 0.01f) ? pc_smoothstep(sharp_mask * 0.015f, sharp_mask * 0.06f + 0.008f, edge) : 1.0f;
                    float dm_w = (det_mask > 0.01f) ? pc_smoothstep(det_mask * 0.015f, det_mask * 0.06f + 0.008f, edge) : 1.0f;
                    dl += tanhf(d_s * 10.0f) / 10.0f * (det_s * 1.45f * dm_w + sharp_n * 1.90f * sm_w);
                }
                if (c->g_med && fabsf(det_m) > 1e-4f) {
                    float d_m = gs - gm;
                    float edge = fabsf(d_m);
                    float dm_w = (det_mask > 0.01f) ? pc_smoothstep(det_mask * 0.015f, det_mask * 0.07f + 0.008f, edge) : 1.0f;
                    dl += tanhf(d_m * 7.5f) / 7.5f * (det_m * 1.25f * dm_w);
                }
                if (c->g_large && fabsf(det_l) > 1e-4f) {
                    float d_l = gm - gl;
                    dl += tanhf(d_l * 5.5f) / 5.5f * (det_l * 1.05f);
                }
                dl = pc_clampf(dl, -0.20f, 0.20f);
                float nl = pc_clampf(l + dl, 0.0f, 1.0f);
                if (l > 1e-4f) {
                    float gain = pc_clampf(nl / l, 0.5f, 2.0f);
                    r = pc_clampf(r * gain, 0.0f, 1.0f);
                    g = pc_clampf(g * gain, 0.0f, 1.0f);
                    b = pc_clampf(b * gain, 0.0f, 1.0f);
                }
            }

            /* ---- 5. Landscape (Dark Channel Dehaze, Linear Golden Hour, OkLCh Foliage) ---- */
            if (c->use_landscape) {
                if (dehaze_n > 1e-4f && c->dehaze_t) {
                    float t_map = fmaxf(0.22f, c->dehaze_t[pi]);
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    float dr = (lr - c->air_r) / t_map + c->air_r;
                    float dg = (lg - c->air_g) / t_map + c->air_g;
                    float db = (lb - c->air_b) / t_map + c->air_b;
                    /* Protect dark shadows from over-darkening */
                    float y = pc_luma(lr, lg, lb);
                    float prot = pc_smoothstep(0.02f, 0.14f, y);
                    lr = fmaxf(0.0f, pc_lerpf(lr, dr, prot));
                    lg = fmaxf(0.0f, pc_lerpf(lg, dg, prot));
                    lb = fmaxf(0.0f, pc_lerpf(lb, db, prot));
                    /* Gentle chroma restore proportional to haze removed */
                    float y_d = pc_luma(lr, lg, lb);
                    float ch_k = 1.0f + 0.14f * dehaze_n * prot;
                    lr = fmaxf(0.0f, pc_lerpf(y_d, lr, ch_k));
                    lg = fmaxf(0.0f, pc_lerpf(y_d, lg, ch_k));
                    lb = fmaxf(0.0f, pc_lerpf(y_d, lb, ch_k));
                    pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                }
                if (gold_n > 1e-4f) {
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    float y = pc_luma(lr, lg, lb);
                    float hi_w = 0.25f + 0.75f * pc_smoothstep(0.06f, 0.65f, y);
                    /* Warm sunlit infusion in linear light */
                    float gain_r = 1.0f + 0.24f * gold_n * hi_w;
                    float gain_g = 1.0f + 0.12f * gold_n * hi_w;
                    float gain_b = 1.0f - 0.11f * gold_n * hi_w;
                    lr *= gain_r; lg *= gain_g; lb *= gain_b;
                    if (c->blur_glow_lin) {
                        const float *bg = c->blur_glow_lin + pi * 3;
                        float bloom = gold_n * 0.18f * hi_w;
                        lr += bg[0] * 1.15f * bloom;
                        lg += bg[1] * 0.84f * bloom;
                        lb += bg[2] * 0.38f * bloom;
                    }
                    /* Subtle OkLCh golden push on greens/yellows */
                    float L, oa, ob; pc_linear_rgb_to_oklab(fmaxf(0.0f, lr), fmaxf(0.0f, lg), fmaxf(0.0f, lb), &L, &oa, &ob);
                    float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                    float gy_w = (1.0f - pc_smoothstep(22.0f, 52.0f, pc_hue_distance(hdeg, 118.0f))) * pc_smoothstep(0.02f, 0.12f, C);
                    hdeg = fmodf(hdeg - gold_n * 18.0f * gy_w + 360.0f, 360.0f);
                    C *= (1.0f + gold_n * 0.18f * (0.3f + 0.7f * hi_w));
                    pc_lch_to_oklab(C, hdeg, &oa, &ob);
                    pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                    pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                }
                if (foliage_n > 1e-4f || fabsf(foliage_hue) > 1e-4f) {
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                    float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                    float g_mask = (1.0f - pc_smoothstep(20.0f, 52.0f, pc_hue_distance(hdeg, 138.0f)))
                                 * pc_smoothstep(0.025f, 0.085f, C);
                    if (g_mask > 0.001f) {
                        hdeg = fmodf(hdeg + foliage_hue * 38.0f * g_mask + 360.0f, 360.0f);
                        C *= (1.0f + foliage_n * 0.58f * g_mask);
                        L = pc_clampf(L - foliage_n * 0.035f * g_mask, 0.0f, 1.0f);
                        pc_lch_to_oklab(C, hdeg, &oa, &ob);
                        pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                        r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                    }
                }
            }

            /* ---- 6. Color (Bradford Cast Removal + Oklab Vibrance/Sat/8-Band HSL) ---- */
            if (c->use_color) {
                if (cast_n > 1e-4f || fabsf(vib_n) > 1e-4f || fabsf(sat_n) > 1e-4f || any_hsl) {
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    if (cast_n > 1e-4f) {
                        float nr = c->cast_m[0] * lr + c->cast_m[1] * lg + c->cast_m[2] * lb;
                        float ng = c->cast_m[3] * lr + c->cast_m[4] * lg + c->cast_m[5] * lb;
                        float nb = c->cast_m[6] * lr + c->cast_m[7] * lg + c->cast_m[8] * lb;
                        lr = fmaxf(0.0f, pc_lerpf(lr, nr, cast_n));
                        lg = fmaxf(0.0f, pc_lerpf(lg, ng, cast_n));
                        lb = fmaxf(0.0f, pc_lerpf(lb, nb, cast_n));
                    }
                    if (fabsf(vib_n) > 1e-4f || fabsf(sat_n) > 1e-4f || any_hsl) {
                        float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                        float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                        if (fabsf(vib_n) > 1e-4f) {
                            float skin_p = 1.0f - 0.50f * (1.0f - pc_smoothstep(14.0f, 34.0f, pc_hue_distance(hdeg, 54.0f)));
                            float low_c = 1.0f - pc_clampf(C / 0.28f, 0.0f, 1.0f);
                            C *= fmaxf(0.0f, 1.0f + vib_n * low_c * skin_p * 0.90f);
                        }
                        if (fabsf(sat_n) > 1e-4f) {
                            C *= fmaxf(0.0f, 1.0f + sat_n);
                        }
                        if (any_hsl && C > 0.008f) {
                            float dh = 0.0f, ds = 0.0f, dl = 0.0f;
                            for (int i = 0; i < 8; i++) {
                                if (fabsf(p->hsl_hue[i]) < 0.01f && fabsf(p->hsl_sat[i]) < 0.01f && fabsf(p->hsl_lum[i]) < 0.01f) continue;
                                float wt = 1.0f - pc_smoothstep(0.0f, k_oklch_widths[i], pc_hue_distance(hdeg, k_oklch_centers[i]));
                                if (wt > 0.001f) {
                                    dh += (p->hsl_hue[i] / 100.0f) * 32.0f * wt;
                                    ds += (p->hsl_sat[i] / 100.0f) * wt;
                                    dl += (p->hsl_lum[i] / 100.0f) * 0.22f * wt;
                                }
                            }
                            hdeg = fmodf(hdeg + dh + 360.0f, 360.0f);
                            C *= fmaxf(0.0f, 1.0f + ds);
                            L = pc_clampf(L + dl * pc_clampf(C / 0.12f, 0.0f, 1.0f), 0.0f, 1.0f);
                        }
                        pc_lch_to_oklab(C, hdeg, &oa, &ob);
                        pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                    }
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                }
            }

            /* ---- 7. Color Harmony (100% Oklab / OkLCh) ---- */
            if (c->use_color_harmony) {
                float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);

                if (ch_bril > 1e-4f) {
                    float boost = (1.0f - pc_clampf(C / 0.26f, 0.0f, 1.0f)) * ch_bril * 0.55f;
                    C *= (1.0f + boost);
                    L = pc_clampf(L + ch_bril * 0.025f * (1.0f - fabsf(L - 0.55f)), 0.0f, 1.0f);
                }
                if (ch_con_a > 1e-4f && C > 0.01f) {
                    float diff_rad = pc_hue_distance(hdeg, ch_con_h) * (3.14159265f / 180.0f);
                    float align = cosf(diff_rad);
                    L = pc_clampf(L + align * ch_con_a * 0.14f * pc_clampf(C / 0.14f, 0.0f, 1.0f), 0.0f, 1.0f);
                }
                pc_lch_to_oklab(C, hdeg, &oa, &ob);

                if (fabsf(ch_warm) > 1e-4f) {
                    oa += ch_warm * 0.024f;
                    ob += ch_warm * 0.045f;
                }
                if (fabsf(ch_sw) > 1e-4f) {
                    float wm = (1.0f - pc_smoothstep(28.0f, 82.0f, pc_hue_distance(hdeg, 56.0f))) * pc_clampf(C / 0.10f, 0.0f, 1.0f);
                    oa += ch_sw * 0.030f * wm;
                    ob += ch_sw * 0.042f * wm;
                }
                if (fabsf(ch_sc) > 1e-4f) {
                    float cm = (1.0f - pc_smoothstep(28.0f, 82.0f, pc_hue_distance(hdeg, 240.0f))) * pc_clampf(C / 0.10f, 0.0f, 1.0f);
                    oa -= ch_sc * 0.018f * cm;
                    ob -= ch_sc * 0.045f * cm;
                }
                if (any_ch_bal) {
                    float ws = powf(pc_clampf(1.0f - L, 0.0f, 1.0f), 1.8f);
                    float wh = powf(pc_clampf(L, 0.0f, 1.0f), 1.8f);
                    float wm = pc_clampf(1.0f - ws * 0.8f - wh * 0.8f, 0.0f, 1.0f);
                    /* Convert RGB balance controls into luminance-preserving Oklab a, b axes */
                    float cr = (ws * p->ch_bal_sh[0] + wm * p->ch_bal_mid[0] + wh * p->ch_bal_hi[0]) * 0.01f;
                    float cg = (ws * p->ch_bal_sh[1] + wm * p->ch_bal_mid[1] + wh * p->ch_bal_hi[1]) * 0.01f;
                    float cb = (ws * p->ch_bal_sh[2] + wm * p->ch_bal_mid[2] + wh * p->ch_bal_hi[2]) * 0.01f;
                    oa += (cr * 0.065f - cg * 0.055f);
                    ob += (cg * 0.030f + cr * 0.025f - cb * 0.075f);
                }

                pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 8. Black & White (smooth OkLCh 8-hue luminance response) ---- */
            if (c->use_bw) {
                float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                float C, hdeg; pc_oklab_to_lch(oa, ob, &C, &hdeg);
                float adj = 0.0f, sat_keep = 0.0f;
                for (int i = 0; i < 8; i++) {
                    float wt = 1.0f - pc_smoothstep(0.0f, k_oklch_widths[i], pc_hue_distance(hdeg, k_oklch_centers[i]));
                    if (wt > 0.001f) {
                        adj += (p->bw_lum[i] / 100.0f) * 0.28f * wt * pc_clampf(C / 0.14f, 0.0f, 1.0f);
                        sat_keep += (p->bw_sat[i] / 100.0f) * wt;
                    }
                }
                float L_mono = pc_clampf(L + adj, 0.0f, 1.0f);
                if (sat_keep > 0.001f) {
                    float k = pc_clampf(sat_keep, 0.0f, 1.0f);
                    pc_oklab_gamut_clip(L_mono, oa * k, ob * k, &lr, &lg, &lb);
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                } else {
                    float mono = pc_linear_to_srgb_fast(pc_clampf(L_mono * L_mono * L_mono, 0.0f, 1.0f));
                    r = g = b = mono;
                }
            }

            /* ---- 9. Relight (guided depth map, linear-light EV gain) ---- */
            if (c->use_relight) {
                float depth = c->depth_map ? c->depth_map[pi] : pc_clampf((1.0f - ny) * 0.65f + pc_luma(r, g, b) * 0.35f, 0.0f, 1.0f);
                float far_w = pc_smoothstep(rel_depth - 0.28f, rel_depth + 0.28f, depth);
                float near_w = 1.0f - far_w;
                float ev = near_w * rel_near * 1.15f + far_w * rel_far * 1.15f;
                float gain = powf(2.0f, ev);
                float warm = near_w * rel_wn * 0.22f + far_w * rel_wf * 0.22f;
                float lr = pc_srgb_to_linear_fast(r) * gain * (1.0f + warm);
                float lg = pc_srgb_to_linear_fast(g) * gain * (1.0f + warm * 0.25f);
                float lb = pc_srgb_to_linear_fast(b) * gain * fmaxf(0.25f, 1.0f - warm);
                pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 10. Atmosphere (linear-light Beer-Lambert scattering) ---- */
            if (c->use_atmo) {
                float depth = c->depth_map ? c->depth_map[pi] : pc_clampf((1.0f - ny) * 0.72f + pc_luma(r, g, b) * 0.28f, 0.0f, 1.0f);
                float mask = 0.0f;
                if (p->atmosphere_mode == PC_ATMO_FOG) {
                    mask = pc_smoothstep(1.0f - atmo_depth, 1.0f, depth);
                } else if (p->atmosphere_mode == PC_ATMO_LAYERED_FOG) {
                    float band = 1.0f - pc_smoothstep(0.0f, 0.28f, fabsf(ny - (0.55f - atmo_depth * 0.25f)));
                    mask = band * (0.4f + 0.6f * depth);
                } else if (p->atmosphere_mode == PC_ATMO_MIST) {
                    float l = pc_luma(r, g, b);
                    mask = 0.55f * (1.0f - l * 0.35f) * pc_smoothstep(0.0f, atmo_depth + 0.2f, 1.0f - ny * 0.65f);
                } else {
                    mask = 0.35f + 0.65f * depth * atmo_depth;
                }
                float tau = mask * atmo_amt * 1.45f;
                float trans = expf(-tau);
                float air = pc_srgb_to_linear_fast(atmo_light);
                float lr = pc_srgb_to_linear_fast(r) * trans + air * 0.96f * (1.0f - trans);
                float lg = pc_srgb_to_linear_fast(g) * trans + air * 0.98f * (1.0f - trans);
                float lb = pc_srgb_to_linear_fast(b) * trans + air * 1.02f * (1.0f - trans);
                pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 11. Sunrays (volumetric radial occlusion buffer in linear light) ---- */
            if (c->use_sunrays) {
                float dx = (nx - sun_cx) * aspect;
                float dy = (ny - sun_cy);
                float dist = sqrtf(dx * dx + dy * dy);
                float core = expf(-(dist * dist) / fmaxf(0.0005f, sun_rad * sun_rad * 0.45f));
                float halo = expf(-dist / fmaxf(0.06f, sun_glow_r)) * sun_glow_a * 0.65f;
                float rays = c->sun_buf ? pc_sample_scalar_bilinear(c->sun_buf, c->sun_w, c->sun_h,
                                                                    nx * (float)(c->sun_w - 1),
                                                                    ny * (float)(c->sun_h - 1)) : 0.0f;
                rays *= (0.50f + 0.70f * sun_look);

                float sun_lr = 1.0f, sun_lg = pc_lerpf(0.92f, 0.56f, sun_warm), sun_lb = pc_lerpf(0.82f, 0.14f, sun_warm);
                float ray_lr = 1.0f, ray_lg = pc_lerpf(0.90f, 0.52f, sun_rwarm), ray_lb = pc_lerpf(0.78f, 0.12f, sun_rwarm);

                float lc = (core * 1.15f + halo * 0.65f) * sun_amt;
                float lray = rays * sun_amt * 0.95f;
                float lr = pc_srgb_to_linear_fast(r) + sun_lr * lc + ray_lr * lray;
                float lg = pc_srgb_to_linear_fast(g) + sun_lg * lc + ray_lg * lray;
                float lb = pc_srgb_to_linear_fast(b) + sun_lb * lc + ray_lb * lray;
                pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 12. Dramatic (silver-retention bleach bypass + W3C soft-light) ---- */
            if (c->use_dramatic) {
                float l = pc_luma(r, g, b);
                float gm = c->g_med ? c->g_med[pi] : l;
                float d = l - gm;
                float lc_add = tanhf(d * 6.5f) / 6.5f * dram_amt * dram_lc * 1.35f;
                /* W3C soft-light contrast curve (avoids crushing shadows like 2*l*l) */
                float l_sl = l * l * (3.0f - 2.0f * l);
                float nl = pc_clampf(pc_lerpf(l, l_sl, dram_amt * 0.65f) + lc_add + dram_br * 0.14f * dram_amt, 0.0f, 1.0f);
                if (l > 1e-4f) {
                    float gain = pc_clampf(nl / l, 0.35f, 2.2f);
                    r = pc_clampf(r * gain, 0.0f, 1.0f);
                    g = pc_clampf(g * gain, 0.0f, 1.0f);
                    b = pc_clampf(b * gain, 0.0f, 1.0f);
                }
                float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                float sat_f = fmaxf(0.0f, (1.0f - 0.28f * dram_amt) * (1.0f + dram_sat * 0.55f * dram_amt));
                pc_oklab_gamut_clip(L, oa * sat_f, ob * sat_f, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 14. Glow (Linear Soft Focus, Glow, Orton Effect, Orton Soft) ---- */
            if (c->use_glow && c->blur_glow_lin) {
                const float *bg = c->blur_glow_lin + pi * 3;
                float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                float gbr = powf(2.0f, glow_br * 0.85f);
                float gr = bg[0] * gbr * (1.0f + glow_warm * 0.28f);
                float gg = bg[1] * gbr * (1.0f + glow_warm * 0.08f);
                float gb = bg[2] * gbr * fmaxf(0.35f, 1.0f - glow_warm * 0.22f);
                if (fabsf(glow_con) > 1e-4f) {
                    float k = 1.0f + glow_con * 0.65f;
                    gr = fmaxf(0.0f, 0.18f * powf(fmaxf(gr / 0.18f, 1e-4f), k));
                    gg = fmaxf(0.0f, 0.18f * powf(fmaxf(gg / 0.18f, 1e-4f), k));
                    gb = fmaxf(0.0f, 0.18f * powf(fmaxf(gb / 0.18f, 1e-4f), k));
                }
                float gl = pc_luma(gr, gg, gb);
                float nr = lr, ng = lg, nb = lb;
                if (p->glow_type == PC_GLOW_SOFT_FOCUS) {
                    nr = pc_lerpf(lr, gr, glow_amt * 0.62f);
                    ng = pc_lerpf(lg, gg, glow_amt * 0.62f);
                    nb = pc_lerpf(lb, gb, glow_amt * 0.62f);
                } else if (p->glow_type == PC_GLOW_GLOW) {
                    float bp = pc_smoothstep(0.22f, 0.90f, gl) * glow_amt * 0.85f;
                    nr = lr + gr * bp;
                    ng = lg + gg * bp;
                    nb = lb + gb * bp;
                } else if (p->glow_type == PC_GLOW_ORTON) {
                    /* Luminous Orton screen-bloom with subtle shadow richness */
                    float sr = fmaxf(0.0f, gr * 1.25f);
                    float sg = fmaxf(0.0f, gg * 1.25f);
                    float sb = fmaxf(0.0f, gb * 1.25f);
                    float sh_rich = pc_lerpf(0.92f, 1.05f, pc_smoothstep(0.10f, 0.65f, gl));
                    float or_r = lr * sh_rich + sr * (1.0f - pc_clampf(lr, 0.0f, 1.0f)) * 0.68f;
                    float or_g = lg * sh_rich + sg * (1.0f - pc_clampf(lg, 0.0f, 1.0f)) * 0.68f;
                    float or_b = lb * sh_rich + sb * (1.0f - pc_clampf(lb, 0.0f, 1.0f)) * 0.68f;
                    nr = pc_lerpf(lr, or_r, glow_amt * 0.72f);
                    ng = pc_lerpf(lg, or_g, glow_amt * 0.72f);
                    nb = pc_lerpf(lb, or_b, glow_amt * 0.72f);
                } else { /* PC_GLOW_ORTON_SOFT */
                    float hi = pc_smoothstep(0.12f, 0.85f, gl);
                    nr = pc_lerpf(lr, lr * (0.94f + 0.12f * hi) + gr * (0.24f + 0.36f * hi), glow_amt * 0.65f);
                    ng = pc_lerpf(lg, lg * (0.94f + 0.12f * hi) + gg * (0.24f + 0.36f * hi), glow_amt * 0.65f);
                    nb = pc_lerpf(lb, lb * (0.94f + 0.12f * hi) + gb * (0.24f + 0.36f * hi), glow_amt * 0.65f);
                }
                pc_filmic_shoulder_rgb(nr, ng, nb, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 15. High Key (Portrait — linear exposure lift + guided shadow opening) ---- */
            if (c->use_highkey) {
                float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                float y = pc_luma(lr, lg, lb);
                float gl = c->g_large ? pc_srgb_to_linear_fast(c->g_large[pi]) : y;
                float ev_lift = hk_std * 1.10f + hk_dyn * (1.0f - pc_smoothstep(0.05f, 0.55f, gl)) * 1.30f;
                float gain = powf(2.0f, ev_lift);
                float hr = lr * gain, hg = lg * gain, hb = lb * gain;
                if (c->blur_glow_lin && hk_glow > 1e-4f) {
                    const float *bg = c->blur_glow_lin + pi * 3;
                    float gm = hk_glow * 0.42f;
                    hr += bg[0] * gm; hg += bg[1] * gm; hb += bg[2] * gm;
                }
                if (fabsf(hk_bl) > 1e-4f) {
                    float bl_w = powf(pc_clampf(1.0f - pc_luma(r, g, b), 0.0f, 1.0f), 3.5f);
                    float bg = exp2f(hk_bl * 0.90f * bl_w);
                    hr *= bg; hg *= bg; hb *= bg;
                }
                pc_filmic_shoulder_rgb(hr, hg, hb, &hr, &hg, &hb);
                float sr = pc_linear_to_srgb_fast(hr), sg = pc_linear_to_srgb_fast(hg), sb = pc_linear_to_srgb_fast(hb);
                if (fabsf(hk_con) > 1e-4f) {
                    float k = 1.0f + hk_con * 0.45f;
                    sr = pc_clampf((sr - 0.5f) * k + 0.5f, 0.0f, 1.0f);
                    sg = pc_clampf((sg - 0.5f) * k + 0.5f, 0.0f, 1.0f);
                    sb = pc_clampf((sb - 0.5f) * k + 0.5f, 0.0f, 1.0f);
                }
                if (fabsf(hk_sat) > 1e-4f) {
                    float l2 = pc_luma(sr, sg, sb);
                    float sf = 1.0f + hk_sat * 0.55f;
                    sr = pc_clampf(pc_lerpf(l2, sr, sf), 0.0f, 1.0f);
                    sg = pc_clampf(pc_lerpf(l2, sg, sf), 0.0f, 1.0f);
                    sb = pc_clampf(pc_lerpf(l2, sb, sf), 0.0f, 1.0f);
                }
                r = pc_lerpf(r, sr, hk_amt);
                g = pc_lerpf(g, sg, hk_amt);
                b = pc_lerpf(b, sb, hk_amt);
            }

            /* ---- 16. Matte (filmic lifted toe, rolled shoulder, Oklab shadow tint) ---- */
            if (c->use_matte) {
                float mr = r, mg = g, mb = b;
                float k = 1.0f + matte_con * 0.50f;
                mr = (mr - 0.5f) * k + 0.5f;
                mg = (mg - 0.5f) * k + 0.5f;
                mb = (mb - 0.5f) * k + 0.5f;
                mr = matte_fade + pc_clampf(mr, 0.0f, 1.0f) * (1.0f - matte_fade * 1.25f);
                mg = matte_fade + pc_clampf(mg, 0.0f, 1.0f) * (1.0f - matte_fade * 1.25f);
                mb = matte_fade + pc_clampf(mb, 0.0f, 1.0f) * (1.0f - matte_fade * 1.25f);
                float lr = pc_srgb_to_linear_fast(mr), lg = pc_srgb_to_linear_fast(mg), lb = pc_srgb_to_linear_fast(mb);
                float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                float vf = fmaxf(0.0f, 1.0f + matte_viv * 0.85f);
                oa *= vf; ob *= vf;
                if (matte_tsat > 1e-4f) {
                    float tw = 1.0f - pc_smoothstep(0.0f, matte_range, L);
                    oa += c->matte_tint_a * tw * matte_tsat;
                    ob += c->matte_tint_b * tw * matte_tsat;
                }
                pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                r = pc_lerpf(r, pc_linear_to_srgb_fast(lr), matte_amt);
                g = pc_lerpf(g, pc_linear_to_srgb_fast(lg), matte_amt);
                b = pc_lerpf(b, pc_linear_to_srgb_fast(lb), matte_amt);
            }

            /* ---- 17. Mood (Tetrahedral 3D LUT) ---- */
            if (c->use_mood && c->lut) {
                float lr, lg, lb;
                pc_lut_eval_rgb(c->lut, r, g, b, &lr, &lg, &lb);
                if (fabsf(lut_con) > 1e-4f) {
                    float k = 1.0f + lut_con * 0.55f;
                    lr = pc_clampf((lr - 0.5f) * k + 0.5f, 0.0f, 1.0f);
                    lg = pc_clampf((lg - 0.5f) * k + 0.5f, 0.0f, 1.0f);
                    lb = pc_clampf((lb - 0.5f) * k + 0.5f, 0.0f, 1.0f);
                }
                if (fabsf(lut_sat) > 1e-4f) {
                    float lin_r = pc_srgb_to_linear_fast(lr), lin_g = pc_srgb_to_linear_fast(lg), lin_b = pc_srgb_to_linear_fast(lb);
                    float L, oa, ob; pc_linear_rgb_to_oklab(lin_r, lin_g, lin_b, &L, &oa, &ob);
                    float sf = fmaxf(0.0f, 1.0f + lut_sat);
                    pc_oklab_gamut_clip(L, oa * sf, ob * sf, &lin_r, &lin_g, &lin_b);
                    lr = pc_linear_to_srgb_fast(lin_r); lg = pc_linear_to_srgb_fast(lin_g); lb = pc_linear_to_srgb_fast(lin_b);
                }
                r = pc_clampf(pc_lerpf(r, lr, lut_amt), 0.0f, 1.0f);
                g = pc_clampf(pc_lerpf(g, lg, lut_amt), 0.0f, 1.0f);
                b = pc_clampf(pc_lerpf(b, lb, lut_amt), 0.0f, 1.0f);
            }

            /* ---- 18. Toning (strictly luminance-preserving Oklab split toning) ---- */
            if (c->use_toning) {
                float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                float L, oa, ob; pc_linear_rgb_to_oklab(lr, lg, lb, &L, &oa, &ob);
                float pivot = 0.56f - tone_bal * 0.28f;
                float hw = pc_smoothstep(pivot - 0.18f, 0.96f, L) * tone_hi_s * 0.11f;
                float sw = (1.0f - pc_smoothstep(0.04f, pivot + 0.18f, L)) * tone_sh_s * 0.11f;
                /* Protect pure black/white from weird tinting */
                float ext = pc_smoothstep(0.02f, 0.12f, L) * (1.0f - pc_smoothstep(0.92f, 1.0f, L));
                oa += (c->tone_hi_a * hw + c->tone_sh_a * sw) * ext;
                ob += (c->tone_hi_b * hw + c->tone_sh_b * sw) * ext;
                pc_oklab_gamut_clip(L, oa, ob, &lr, &lg, &lb);
                r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
            }

            /* ---- 19. Dodge & Burn (linear-light EV strokes with highlight rolloff) ---- */
            if (db_cnt > 0 && db_amt > 1e-4f) {
                float ev = 0.0f;
                for (int i = 0; i < db_cnt; i++) {
                    const pc_db_stroke_t *s = &p->dodge_burn_strokes[i];
                    float dx = (nx - s->x) * aspect;
                    float dy = (ny - s->y);
                    float rad = fmaxf(0.002f, s->radius);
                    float d2 = (dx * dx + dy * dy) / (rad * rad);
                    if (d2 < 3.5f) {
                        ev += s->strength * expf(-d2 * 1.6f);
                    }
                }
                if (fabsf(ev) > 1e-4f) {
                    float gain = powf(2.0f, pc_clampf(ev * db_amt * 1.35f, -2.5f, 2.5f));
                    float lr = pc_srgb_to_linear_fast(r) * gain;
                    float lg = pc_srgb_to_linear_fast(g) * gain;
                    float lb = pc_srgb_to_linear_fast(b) * gain;
                    pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                }
            }

            /* ---- 20. Film Grain (fine monochrome silver-halide emulsion, zero chroma confetti) ---- */
            if (c->use_grain) {
                float l = pc_luma(r, g, b);
                float mid_w = pc_clampf(l * (1.0f - l) * 4.0f, 0.08f, 1.0f);
                float fx = (float)x * grain_freq;
                float fy = (float)y * grain_freq;
                float n_crisp = pc_hash_u32(x, y, 17u);
                float n_smooth = pc_value_noise_2d(fx, fy, 97u);
                float nv = (n_smooth * (1.0f - grain_rough * 0.55f) + n_crisp * (grain_rough * 0.55f + 0.25f))
                         * grain_amt * mid_w;
                r = pc_clampf(r + nv, 0.0f, 1.0f);
                g = pc_clampf(g + nv, 0.0f, 1.0f);
                b = pc_clampf(b + nv, 0.0f, 1.0f);
            }

            /* ---- 21. Vignette (optical linear-light falloff + Inner Light) ---- */
            if (c->use_vignette) {
                float dx = (nx - vig_cx) * 2.0f;
                float dy = (ny - vig_cy) * 2.0f;
                float ax = dx * pc_lerpf(1.0f, aspect, pc_clampf(vig_round, 0.0f, 1.0f));
                float ay = dy * pc_lerpf(1.0f, 1.0f / fmaxf(0.5f, aspect), pc_clampf(-vig_round, 0.0f, 1.0f));
                float dist = sqrtf(ax * ax + ay * ay) * 0.72f;
                float vig_mask = pc_smoothstep(vig_size - vig_feather * 0.5f, vig_size + vig_feather * 0.5f, dist);
                if (fabsf(vig_amt) > 1e-4f || vig_inner > 1e-4f) {
                    float lr = pc_srgb_to_linear_fast(r), lg = pc_srgb_to_linear_fast(g), lb = pc_srgb_to_linear_fast(b);
                    if (vig_amt < -1e-4f) {
                        float mult = powf(2.0f, vig_amt * vig_mask * 2.4f);
                        lr *= mult; lg *= mult; lb *= mult;
                    } else if (vig_amt > 1e-4f) {
                        float f = vig_amt * vig_mask * 0.75f;
                        lr = pc_lerpf(lr, 1.0f, f); lg = pc_lerpf(lg, 1.0f, f); lb = pc_lerpf(lb, 1.0f, f);
                    }
                    if (vig_inner > 1e-4f) {
                        float gain = powf(2.0f, (1.0f - vig_mask) * vig_inner * 0.72f);
                        lr *= gain; lg *= gain; lb *= gain;
                    }
                    pc_filmic_shoulder_rgb(lr, lg, lb, &lr, &lg, &lb);
                    r = pc_linear_to_srgb_fast(lr); g = pc_linear_to_srgb_fast(lg); b = pc_linear_to_srgb_fast(lb);
                }
            }

            drow[x * 4 + 0] = pc_clampf(r, 0.0f, 1.0f);
            drow[x * 4 + 1] = pc_clampf(g, 0.0f, 1.0f);
            drow[x * 4 + 2] = pc_clampf(b, 0.0f, 1.0f);
            drow[x * 4 + 3] = a;
        }
    }
}

/* ============================================================================
 * Public Entry Point
 * ============================================================================ */

static void pc_strip_ai_base_sliders(pc_edit_params_t *tp) {
    if (!tp || tp->ai_sliders_applied == 0) return;
    tp->exposure    = pc_clampf(tp->exposure    - tp->ai_base[0], -5.0f, 5.0f);
    tp->contrast    = pc_clampf(tp->contrast    - tp->ai_base[1], -100.0f, 100.0f);
    tp->highlights  = pc_clampf(tp->highlights  - tp->ai_base[2], -100.0f, 100.0f);
    tp->shadows     = pc_clampf(tp->shadows     - tp->ai_base[3], -100.0f, 100.0f);
    tp->whites      = pc_clampf(tp->whites      - tp->ai_base[4], -100.0f, 100.0f);
    tp->blacks      = pc_clampf(tp->blacks      - tp->ai_base[5], -100.0f, 100.0f);
    tp->temperature = pc_clampf(tp->temperature - tp->ai_base[6], -100.0f, 100.0f);
    tp->tint        = pc_clampf(tp->tint        - tp->ai_base[7], -100.0f, 100.0f);
    tp->saturation  = pc_clampf(tp->saturation  - tp->ai_base[8], -100.0f, 100.0f);
    tp->vibrance    = pc_clampf(tp->vibrance    - tp->ai_base[9], -100.0f, 100.0f);
    tp->ai_sliders_applied = 0;
    memset(tp->ai_base, 0, sizeof(tp->ai_base));
}

/* Process options that are not part of the saved edit */
typedef struct {
    int ref_dim;      /* long edge of the whole image that `src` belongs to; 0 = src itself */
    int interactive;  /* slider drag: reuse the last neural masks of this photo */
    const pc_mask_view_t *view;  /* `src` is a detail of the frame: where the masks lie in it */
    pc_mask_cache_t *frame_masks; /* only find the masks that need the whole frame, then stop (no image) */
} pc_process_opts_t;

static pc_status_t pc_process_core(const pc_image_t *src,
                                   const pc_edit_params_t *params,
                                   int apply_crop,
                                   pc_process_opts_t opts,
                                   pc_image_t **out_dst);

pc_status_t pc_process_image(const pc_image_t *src,
                             const pc_edit_params_t *params,
                             int apply_crop,
                             pc_image_t **out_dst) {
    pc_process_opts_t opts = {0};
    return pc_process_core(src, params, apply_crop, opts, out_dst);
}

pc_status_t pc_process_image_interactive(const pc_image_t *src,
                                         const pc_edit_params_t *params,
                                         int apply_crop,
                                         pc_image_t **out_dst) {
    pc_process_opts_t opts = { .interactive = 1 };
    return pc_process_core(src, params, apply_crop, opts, out_dst);
}

/* ============================================================================
 * Camera Calibration (RGB Primaries) & Point Color (Selective HSL)
 * ============================================================================ */

typedef struct pc_cal_ctx {
    pc_image_t *img;
    float m[9];
    float shadow_tint;
} pc_cal_ctx_t;

static void pc_calibration_rows(int y0, int y1, void *arg) {
    pc_cal_ctx_t *ctx = (pc_cal_ctx_t *)arg;
    int w = ctx->img->width;
    const float *m = ctx->m;
    float st = ctx->shadow_tint;
    for (int y = y0; y < y1; y++) {
        float *row = ctx->img->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float *px = row + (size_t)x * 4;
            float r = pc_srgb_to_linear_fast(px[0]);
            float g = pc_srgb_to_linear_fast(px[1]);
            float b = pc_srgb_to_linear_fast(px[2]);
            float nr = m[0] * r + m[1] * g + m[2] * b;
            float ng = m[3] * r + m[4] * g + m[5] * b;
            float nb = m[6] * r + m[7] * g + m[8] * b;
            if (fabsf(st) > 1e-4f) {
                float luma = pc_luma(nr, ng, nb);
                float sh_w = powf(1.0f - pc_clampf(luma, 0.0f, 1.0f), 2.0f);
                ng *= (1.0f - st * 0.18f * sh_w);
                nr *= (1.0f + st * 0.09f * sh_w);
                nb *= (1.0f + st * 0.09f * sh_w);
            }
            float y_orig = pc_luma(r, g, b);
            float y_new = fmaxf(pc_luma(nr, ng, nb), 1e-5f);
            if (y_orig > 1e-5f) {
                float scale = pc_lerpf(1.0f, y_orig / y_new, 0.35f);
                nr *= scale; ng *= scale; nb *= scale;
            }
            px[0] = pc_linear_to_srgb_fast(pc_clampf(nr, 0.0f, 1.0f));
            px[1] = pc_linear_to_srgb_fast(pc_clampf(ng, 0.0f, 1.0f));
            px[2] = pc_linear_to_srgb_fast(pc_clampf(nb, 0.0f, 1.0f));
        }
    }
}

static void pc_apply_calibration_in_place(pc_image_t *img, const pc_edit_params_t *p) {
    if (!(p->enabled_tools & PC_TOOL_CALIBRATION)) return;
    if (pc_feq(p->cal_shadow_tint, 0) &&
        pc_feq(p->cal_red_hue, 0) && pc_feq(p->cal_red_sat, 0) &&
        pc_feq(p->cal_green_hue, 0) && pc_feq(p->cal_green_sat, 0) &&
        pc_feq(p->cal_blue_hue, 0) && pc_feq(p->cal_blue_sat, 0)) {
        return;
    }
    pc_init_fast_luts();
    /* Primary hue shifts steer each primary vector toward neighboring primaries */
    float rh = p->cal_red_hue / 100.0f;
    float gh = p->cal_green_hue / 100.0f;
    float bh = p->cal_blue_hue / 100.0f;
    float rs = 1.0f + p->cal_red_sat / 100.0f * 0.5f;
    float gs = 1.0f + p->cal_green_sat / 100.0f * 0.5f;
    float bs = 1.0f + p->cal_blue_sat / 100.0f * 0.5f;

    /* Column vectors for R, G, B primaries with hue rotation */
    float r_vec[3] = { 1.0f, fmaxf(0.0f, rh * 0.35f), fmaxf(0.0f, -rh * 0.35f) };
    float g_vec[3] = { fmaxf(0.0f, -gh * 0.35f), 1.0f, fmaxf(0.0f, gh * 0.35f) };
    float b_vec[3] = { fmaxf(0.0f, bh * 0.35f), fmaxf(0.0f, -bh * 0.35f), 1.0f };

    /* Normalize each column sum and apply primary saturation around gray (1/3) */
    float *vecs[3] = { r_vec, g_vec, b_vec };
    float sats[3] = { rs, gs, bs };
    for (int c = 0; c < 3; c++) {
        float sum = vecs[c][0] + vecs[c][1] + vecs[c][2];
        if (sum > 1e-4f) {
            vecs[c][0] /= sum; vecs[c][1] /= sum; vecs[c][2] /= sum;
        }
        float avg = 1.0f / 3.0f;
        for (int r = 0; r < 3; r++) {
            vecs[c][r] = avg + (vecs[c][r] - avg) * sats[c];
        }
    }

    pc_cal_ctx_t ctx;
    ctx.img = img;
    ctx.shadow_tint = p->cal_shadow_tint / 100.0f;
    for (int r = 0; r < 3; r++) {
        ctx.m[r * 3 + 0] = r_vec[r];
        ctx.m[r * 3 + 1] = g_vec[r];
        ctx.m[r * 3 + 2] = b_vec[r];
    }
    pc_parallel_rows(img->height, pc_calibration_rows, &ctx);
}

typedef struct pc_pc_ctx {
    pc_image_t *img;
    const pc_edit_params_t *p;
} pc_pc_ctx_t;

static void pc_point_color_rows(int y0, int y1, void *arg) {
    pc_pc_ctx_t *ctx = (pc_pc_ctx_t *)arg;
    int w = ctx->img->width;
    const pc_edit_params_t *p = ctx->p;
    for (int y = y0; y < y1; y++) {
        float *row = ctx->img->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float *px = row + (size_t)x * 4;
            float r = pc_clampf(px[0], 0.0f, 1.0f);
            float g = pc_clampf(px[1], 0.0f, 1.0f);
            float b = pc_clampf(px[2], 0.0f, 1.0f);
            float h, s, l;
            pc_rgb_to_hsl(r, g, b, &h, &s, &l);
            float dh = 0.0f, ds = 0.0f, dl = 0.0f;
            int touched = 0;
            for (int i = 0; i < PC_MAX_POINT_COLORS; i++) {
                const pc_point_color_t *pc = &p->point_colors[i];
                if (!pc->enabled) continue;
                if (pc_feq(pc->shift_h, 0) && pc_feq(pc->shift_s, 0) && pc_feq(pc->shift_l, 0)) continue;
                float rng = pc_clampf(pc->range > 0.1f ? pc->range : 45.0f, 8.0f, 100.0f) / 100.0f;
                float hd = pc_hue_distance(h, pc->src_h) / (18.0f + rng * 60.0f);
                float sd = (s - pc->src_s) / (0.18f + rng * 0.45f);
                float ld = (l - pc->src_l) / (0.22f + rng * 0.50f);
                float d2 = hd * hd + sd * sd + ld * ld;
                if (d2 > 9.0f) continue;
                float wt = expf(-0.5f * d2) * pc_smoothstep(0.0f, 0.08f, s);
                if (wt > 1e-4f) {
                    dh += (pc->shift_h / 100.0f) * 60.0f * wt;
                    ds += (pc->shift_s / 100.0f) * 0.85f * wt;
                    dl += (pc->shift_l / 100.0f) * 0.42f * wt;
                    touched = 1;
                }
            }
            if (touched) {
                h = fmodf(h + dh + 360.0f, 360.0f);
                s = pc_clampf(s + ds, 0.0f, 1.0f);
                l = pc_clampf(l + dl, 0.0f, 1.0f);
                pc_hsl_to_rgb(h, s, l, &r, &g, &b);
                px[0] = r; px[1] = g; px[2] = b;
            }
        }
    }
}

static void pc_apply_point_color_in_place(pc_image_t *img, const pc_edit_params_t *p) {
    if (!(p->enabled_tools & PC_TOOL_POINT_COLOR)) return;
    int any = 0;
    for (int i = 0; i < PC_MAX_POINT_COLORS; i++) {
        const pc_point_color_t *pc = &p->point_colors[i];
        if (pc->enabled && (!pc_feq(pc->shift_h, 0) || !pc_feq(pc->shift_s, 0) || !pc_feq(pc->shift_l, 0))) {
            any = 1; break;
        }
    }
    if (!any) return;
    pc_pc_ctx_t ctx = { img, p };
    pc_parallel_rows(img->height, pc_point_color_rows, &ctx);
}

static void pc_apply_post_feature_passes(pc_image_t **dev_io, const pc_edit_params_t *p,
                                         const pc_mask_cache_t *mask_cache_opt, pc_process_opts_t opts) {
    pc_image_t *dev = *dev_io;
    if (!dev) return;
    dev->is_linear = 0;

    if ((p->enabled_tools & PC_TOOL_ERASE) && p->erase_stroke_count > 0) {
        pc_apply_gen_erase_in_place(dev, p);
    }
    if ((p->enabled_tools & PC_TOOL_AI_DENOISE) && p->ai_denoise_amount > 0.01f && pc_ai_has_denoise_model()) {
        pc_image_t *denoised = NULL;
        float amt = pc_clampf(p->ai_denoise_amount / 100.0f, 0.0f, 1.0f);
        if (pc_ai_denoise_neural(dev, amt, &denoised) == PC_OK && denoised) {
            pc_image_free(dev);
            dev = denoised;
            *dev_io = dev;
        }
    }
    pc_apply_calibration_in_place(dev, p);
    pc_apply_point_color_in_place(dev, p);
    if (opts.frame_masks) {
        pc_masks_render_frame(dev, p, opts.frame_masks);
        return;
    }
    if ((p->enabled_tools & PC_TOOL_MASKS) && p->mask_count > 0) {
        if (mask_cache_opt && mask_cache_opt->count > 0) {
            pc_apply_masks_display_in_place(dev, p, mask_cache_opt);
        } else {
            pc_apply_masks_in_place(dev, p, opts.view);
        }
    }
    if ((p->enabled_tools & PC_TOOL_LENS_BLUR) && p->lens_blur_amount > 0.01f) {
        pc_apply_lens_blur_in_place(dev, p);
    }
}

static pc_status_t pc_process_core_impl(const pc_image_t *src,
                                        pc_edit_params_t *pp,
                                        int apply_crop,
                                        pc_process_opts_t opts,
                                        pc_image_t **out_dst) {
    #define p (*pp)
    pc_init_fast_luts();

    if (p.ai_sliders_applied != 0 && p.rsfnet_style >= 1 && p.rsfnet_style <= 8 &&
        (((p.enabled_tools & PC_TOOL_AI_RETOUCH) == 0) || p.rsfnet_amount <= 0.01f)) {
        pc_strip_ai_base_sliders(&p);
    }

    /* Shown without its crop, the photo still wants every local edit where it belongs */
    if (!apply_crop) pc_edit_params_uncrop(&p, src->width, src->height);

    int has_geom = pc_has_geometry(&p, apply_crop);
    if (!has_geom && !src->is_linear && pc_edit_params_is_identity(&p)) {
        return pc_image_clone(src, out_dst);
    }

    /* `base` is only read, so without geometry it can simply point at src (saves a 1 GB copy at 60 MP) */
    pc_image_t *geom = NULL;
    const pc_image_t *base = src;
    pc_status_t st = PC_OK;
    if (has_geom) {
        st = pc_apply_geometry_and_optics(src, &p, apply_crop, &geom);
        if (st != PC_OK) return st;
        base = geom;
    }

    int w = base->width, h = base->height;
    size_t n = (size_t)w * (size_t)h;
    int max_dim = w > h ? w : h;
    if (opts.ref_dim > max_dim) max_dim = opts.ref_dim;
    float scale_r = fmaxf(0.5f, (float)max_dim / 1200.0f);

    pc_pipe_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.base = base;
    #undef p
    ctx.p = pp;
    #define p (*pp)

    ctx.use_develop = (p.enabled_tools & PC_TOOL_DEVELOP) != 0;
    ctx.use_enhance = (p.enabled_tools & PC_TOOL_ENHANCE) && (p.accent > 0.01f || p.sky_enhancer > 0.01f);
    ctx.use_structure = (p.enabled_tools & PC_TOOL_STRUCTURE) && (fabsf(p.structure_amount) > 0.01f);
    ctx.use_color = (p.enabled_tools & PC_TOOL_COLOR) != 0;
    ctx.use_bw = (p.enabled_tools & PC_TOOL_BW) && p.bw_enabled != 0;
    ctx.use_details = ((p.enabled_tools & PC_TOOL_DETAILS) &&
                       (fabsf(p.details_small) > 0.01f || fabsf(p.details_medium) > 0.01f ||
                        fabsf(p.details_large) > 0.01f || p.sharpen_amount > 0.01f)) ||
                      ((p.enabled_tools & PC_TOOL_DEVELOP) && p.dev_sharpen > 0.01f);
    ctx.use_denoise = ((p.enabled_tools & PC_TOOL_DENOISE) && (p.denoise_luma > 0.01f || p.denoise_color > 0.01f)) ||
                      ((p.enabled_tools & PC_TOOL_DEVELOP) && (p.dev_denoise_luma > 0.01f || p.dev_denoise_color > 0.01f));
    ctx.use_vignette = (p.enabled_tools & PC_TOOL_VIGNETTE) && (fabsf(p.vignette_amount) > 0.01f || p.vignette_inner_light > 0.01f);
    ctx.use_relight = (p.enabled_tools & PC_TOOL_RELIGHT) &&
                      (fabsf(p.relight_near) > 0.01f || fabsf(p.relight_far) > 0.01f ||
                       fabsf(p.relight_warmth_near) > 0.01f || fabsf(p.relight_warmth_far) > 0.01f);
    ctx.use_atmo = (p.enabled_tools & PC_TOOL_ATMOSPHERE) && p.atmosphere_amount > 0.01f;
    ctx.use_landscape = (p.enabled_tools & PC_TOOL_LANDSCAPE) &&
                        (p.golden_hour > 0.01f || p.dehaze > 0.01f || p.foliage_enhancer > 0.01f || fabsf(p.foliage_hue) > 0.01f);
    ctx.use_sunrays = (p.enabled_tools & PC_TOOL_SUNRAYS) && p.sun_amount > 0.01f;
    ctx.use_dramatic = (p.enabled_tools & PC_TOOL_DRAMATIC) && p.dramatic_amount > 0.01f;
    ctx.use_glow = (p.enabled_tools & PC_TOOL_GLOW) && p.glow_amount > 0.01f;
    ctx.use_matte = (p.enabled_tools & PC_TOOL_MATTE) && p.matte_amount > 0.01f;
    ctx.use_highkey = (p.enabled_tools & PC_TOOL_HIGH_KEY) && p.highkey_amount > 0.01f;
    ctx.use_mood = (p.enabled_tools & PC_TOOL_MOOD) && p.lut_amount > 0.01f && (p.lut_builtin_id > 0 || p.lut_path[0] != '\0');
    ctx.use_toning = (p.enabled_tools & PC_TOOL_TONING) && p.toning_amount > 0.01f &&
                     (p.toning_highlights_sat > 0.01f || p.toning_shadows_sat > 0.01f);
    ctx.use_grain = (p.enabled_tools & PC_TOOL_GRAIN) && p.grain_amount > 0.01f;
    ctx.use_supercontrast = (p.enabled_tools & PC_TOOL_SUPERCONTRAST) &&
                            (p.sc_highlights > 0.01f || p.sc_midtones > 0.01f || p.sc_shadows > 0.01f);
    ctx.use_color_harmony = (p.enabled_tools & PC_TOOL_COLOR_HARMONY) &&
                            (p.ch_brilliance > 0.01f || fabsf(p.ch_warmth) > 0.01f ||
                             p.ch_contrast_amount > 0.01f || fabsf(p.ch_split_warm) > 0.01f || fabsf(p.ch_split_cool) > 0.01f ||
                             fabsf(p.ch_bal_sh[0]) > 0.01f || fabsf(p.ch_bal_sh[1]) > 0.01f || fabsf(p.ch_bal_sh[2]) > 0.01f ||
                             fabsf(p.ch_bal_mid[0]) > 0.01f || fabsf(p.ch_bal_mid[1]) > 0.01f || fabsf(p.ch_bal_mid[2]) > 0.01f ||
                             fabsf(p.ch_bal_hi[0]) > 0.01f || fabsf(p.ch_bal_hi[1]) > 0.01f || fabsf(p.ch_bal_hi[2]) > 0.01f);
    ctx.use_dodge_burn = (p.enabled_tools & PC_TOOL_DODGE_BURN) && p.dodge_burn_count > 0 && p.dodge_burn_amount > 0.01f;

    /* Curves */
    for (int i = 0; i < 5; i++) {
        float y = (float)i * 0.25f;
        if (!pc_feq(p.curve_rgb[i], y)) ctx.has_curve_rgb = 1;
        if (!pc_feq(p.curve_r[i], y)) ctx.has_curve_r = 1;
        if (!pc_feq(p.curve_g[i], y)) ctx.has_curve_g = 1;
        if (!pc_feq(p.curve_b[i], y)) ctx.has_curve_b = 1;
    }
    if (ctx.has_curve_rgb) pc_build_curve_lut(p.curve_rgb, ctx.lut_rgb);
    if (ctx.has_curve_r) pc_build_curve_lut(p.curve_r, ctx.lut_r);
    if (ctx.has_curve_g) pc_build_curve_lut(p.curve_g, ctx.lut_g);
    if (ctx.has_curve_b) pc_build_curve_lut(p.curve_b, ctx.lut_b);

    /* Bradford WB Matrix */
    pc_bradford_wb_matrix(p.temperature / 100.0f, p.tint / 100.0f, ctx.wb_m);

    /* Fast fused Metal GPU Stage 1 path (zero CPU lin_buf allocation when Denoise, Hi/Sh, HDR Fusion & Linear Masks inactive) */
    int need_tone_map = ctx.use_develop && (fabsf(p.highlights) > 0.01f || fabsf(p.shadows) > 0.01f);
    int dev_optics_devig = ctx.use_develop && (fabsf(p.optics_devignette) > 0.01f);
    int has_linear_masks = pc_masks_have_linear_ops(&p);
    int has_hdr_fusion = ctx.use_develop && (p.hdr_fusion > 0.01f);
    pc_mask_cache_t mask_cache;
    memset(&mask_cache, 0, sizeof(mask_cache));
    pc_image_t *dev = NULL;
    int stage1_gpu_done = 0;

    if (n >= 48000 && !ctx.use_denoise && !need_tone_map && !dev_optics_devig && !has_linear_masks && !has_hdr_fusion) {
        ctx.pivot_lin = 0.18f;
        if (ctx.use_develop && fabsf(p.contrast) > 0.01f) {
            size_t step = n > 20000 ? n / 10000 : 1, cnt = 0;
            double sum_log = 0.0;
            for (size_t i = 0; i < n; i += step) {
                const float *px = base->pixels + i * 4;
                float r = base->is_linear ? fmaxf(0.0f, px[0]) : pc_srgb_to_linear_fast(px[0]);
                float g = base->is_linear ? fmaxf(0.0f, px[1]) : pc_srgb_to_linear_fast(px[1]);
                float b = base->is_linear ? fmaxf(0.0f, px[2]) : pc_srgb_to_linear_fast(px[2]);
                if (fabsf(p.temperature) > 1e-4f || fabsf(p.tint) > 1e-4f) {
                    float nr = ctx.wb_m[0] * r + ctx.wb_m[1] * g + ctx.wb_m[2] * b;
                    float ng = ctx.wb_m[3] * r + ctx.wb_m[4] * g + ctx.wb_m[5] * b;
                    float nb = ctx.wb_m[6] * r + ctx.wb_m[7] * g + ctx.wb_m[8] * b;
                    r = fmaxf(0.0f, nr); g = fmaxf(0.0f, ng); b = fmaxf(0.0f, nb);
                }
                float em = powf(2.0f, p.exposure);
                float y = pc_luma(r * em, g * em, b * em);
                sum_log += (double)logf(fmaxf(y, 1e-4f));
                cnt++;
            }
            if (cnt > 0) ctx.pivot_lin = pc_clampf(expf((float)(sum_log / (double)cnt)), 0.12f, 0.28f);
        }
        st = pc_image_create(w, h, &dev);
        if (st != PC_OK) { pc_image_free(geom); return st; }
        if (pc_gpu_stage1_develop(base, dev, &p, NULL, NULL, NULL, ctx.wb_m, ctx.pivot_lin,
                                  ctx.use_develop, ctx.has_curve_rgb, ctx.has_curve_r,
                                  ctx.has_curve_g, ctx.has_curve_b,
                                  ctx.lut_rgb, ctx.lut_r, ctx.lut_g, ctx.lut_b)) {
            stage1_gpu_done = 1;
        }
    }

    if (!stage1_gpu_done) {
        /* Allocate Stage 1 linear RGB buffer */
        float *lin = (float *)malloc(n * 3 * sizeof(float));
        if (!lin) { pc_image_free(dev); pc_image_free(geom); return PC_ERR_MEMORY; }
        pc_s2l_ctx_t s2l = { base, lin, base->is_linear };
        pc_parallel_rows(h, pc_s2l_rows, &s2l);
        ctx.lin_buf = lin;

        /* Denoise pre-pass (guided luminance + box chroma) */
        float *dn_l_sm = NULL, *dn_cr = NULL, *dn_cg = NULL, *dn_cb = NULL;
        if (ctx.use_denoise) {
            float total_l = p.denoise_luma + p.dev_denoise_luma;
            float total_c = p.denoise_color + p.dev_denoise_color;
            float dn_boost = 1.0f + pc_clampf((p.denoise_boost + p.dev_denoise_boost) / 100.0f, 0.0f, 1.0f) * 0.55f;
            if (total_l > 0.01f) {
                float *lenc = (float *)malloc(n * sizeof(float));
                dn_l_sm = (float *)malloc(n * sizeof(float));
                if (lenc && dn_l_sm) {
                    pc_dn_split_ctx_t sc = { lin, lenc, NULL, NULL, NULL, w };
                    pc_parallel_rows(h, pc_dn_split_rows, &sc);
                    int rl = pc_clampi((int)roundf((1.5f + total_l * 0.03f) * scale_r), 1, 6);
                    float eps_l = 0.002f + pc_clampf(total_l / 100.0f, 0.0f, 1.0f) * 0.035f * dn_boost;
                    pc_guided_filter_scalar(lenc, lenc, dn_l_sm, w, h, rl, eps_l);
                }
                free(lenc);
            }
            if (total_c > 0.01f) {
                dn_cr = (float *)malloc(n * sizeof(float));
                dn_cg = (float *)malloc(n * sizeof(float));
                dn_cb = (float *)malloc(n * sizeof(float));
                if (dn_cr && dn_cg && dn_cb) {
                    pc_dn_split_ctx_t sc = { lin, NULL, dn_cr, dn_cg, dn_cb, w };
                    pc_parallel_rows(h, pc_dn_split_rows, &sc);
                    int rc = pc_clampi((int)roundf((2.0f + total_c * 0.045f) * scale_r), 1, 10);
                    /* The blur works in place */
                    pc_blur_scalar_plane(dn_cr, dn_cr, w, h, rc, 2);
                    pc_blur_scalar_plane(dn_cg, dn_cg, w, h, rc, 2);
                    pc_blur_scalar_plane(dn_cb, dn_cb, w, h, rc, 2);
                } else {
                    free(dn_cr); free(dn_cg); free(dn_cb);
                    dn_cr = dn_cg = dn_cb = NULL;
                }
            }
        }
        ctx.dn_luma_sm = dn_l_sm;
        ctx.dn_cr = dn_cr; ctx.dn_cg = dn_cg; ctx.dn_cb = dn_cb;

        /* Stage 1a: Denoise + Devignette + Bradford WB + Exposure */
        pc_parallel_rows(h, pc_stage1_prep_rows, &ctx);
        free(dn_l_sm); free(dn_cr); free(dn_cg); free(dn_cb);
        ctx.dn_luma_sm = ctx.dn_cr = ctx.dn_cg = ctx.dn_cb = NULL;

        /* Smart HDR Fusion (Mertens Laplacian Pyramid Exposure Fusion in linear RGB) */
        if (has_hdr_fusion) {
            pc_apply_hdr_fusion_linear_in_place(lin, w, h, pc_clampf(p.hdr_fusion / 100.0f, 0.0f, 1.0f));
        }

        /* Guided Highlights/Shadows log2(Y) decomposition */
        float *tone_logY = NULL, *tone_base = NULL;
        if (need_tone_map || has_linear_masks) {
            tone_logY = (float *)malloc(n * sizeof(float));
            tone_base = (float *)malloc(n * sizeof(float));
            if (tone_logY && tone_base) {
                pc_lin_scalar_ctx_t tctx = { lin, tone_logY, w };
                pc_parallel_rows(h, pc_tone_logy_rows, &tctx);
                int rt = pc_scaled_radius(0.035f, 8, 48, max_dim, w, h);
                pc_guided_filter_scalar(tone_logY, tone_logY, tone_base, w, h, rt, 0.14f);
            }
        }

        /* Stage 1.5: Linear local masks BEFORE filmic shoulder so RAW highlights recover cleanly */
        if (has_linear_masks && opts.frame_masks) {
            pc_masks_render_frame_from_linear(lin, w, h, &p, opts.frame_masks);
            free(tone_logY); free(tone_base); free(lin);
            pc_image_free(dev); pc_image_free(geom);
            return PC_OK;
        }
        if (has_linear_masks) {
            pc_masks_prepare_from_linear(lin, w, h, base->is_linear, &p, opts.view, &mask_cache);
            pc_apply_masks_linear_in_place(lin, w, h, base->is_linear, tone_logY, tone_base, &p, &mask_cache);
            if (need_tone_map && tone_logY && tone_base) {
                pc_lin_scalar_ctx_t tctx = { lin, tone_logY, w };
                pc_parallel_rows(h, pc_tone_logy_rows, &tctx);
                int rt = pc_scaled_radius(0.035f, 8, 48, max_dim, w, h);
                pc_guided_filter_scalar(tone_logY, tone_logY, tone_base, w, h, rt, 0.14f);
            }
        }
        ctx.tone_logY = tone_logY;
        ctx.tone_base = tone_base;

        /* Scene log-average linear pivot for Smart Contrast */
        ctx.pivot_lin = 0.18f;
        if (ctx.use_develop && fabsf(p.contrast) > 0.01f) {
            size_t step = n > 20000 ? n / 10000 : 1, cnt = 0;
            double sum_log = 0.0;
            for (size_t i = 0; i < n; i += step) {
                float y = pc_luma(lin[i * 3 + 0], lin[i * 3 + 1], lin[i * 3 + 2]);
                sum_log += (double)logf(fmaxf(y, 1e-4f));
                cnt++;
            }
            if (cnt > 0) {
                ctx.pivot_lin = pc_clampf(expf((float)(sum_log / (double)cnt)), 0.12f, 0.28f);
            }
        }

        if (!dev) {
            st = pc_image_create(w, h, &dev);
            if (st != PC_OK) {
                free(tone_logY); free(tone_base); free(lin);
                pc_image_free(geom);
                return st;
            }
        }
        ctx.dst = dev;

        /* Stage 1b: Highlights/Shadows + Smart Contrast + Filmic Shoulder + Linear->sRGB + Whites/Blacks + Curves */
        if (!(n >= 48000 && pc_gpu_stage1_develop(base, dev, &p, lin, tone_logY, tone_base, ctx.wb_m, ctx.pivot_lin,
                                                  ctx.use_develop, ctx.has_curve_rgb, ctx.has_curve_r,
                                                  ctx.has_curve_g, ctx.has_curve_b,
                                                  ctx.lut_rgb, ctx.lut_r, ctx.lut_g, ctx.lut_b))) {
            pc_parallel_rows(h, pc_stage1_finish_rows, &ctx);
        }
        free(tone_logY); free(tone_base); free(lin);
        ctx.tone_logY = ctx.tone_base = ctx.lin_buf = NULL;
    }

    /* Optional AI Retouch (RSFNet / SepLUT / AdaInt) with zero double-application residual blending */
    if ((p.enabled_tools & PC_TOOL_AI_RETOUCH) && p.rsfnet_style >= 1 && p.rsfnet_style <= 8 && p.rsfnet_amount > 0.01f) {
        float amt = pc_clampf(p.rsfnet_amount / 100.0f, 0.0f, 1.0f);
        if (p.ai_sliders_applied == 0) {
            pc_image_t *ai_out = NULL;
            if (pc_ai_apply_retouch_ex(dev, p.rsfnet_style, amt, opts.interactive ? base : NULL, &ai_out) == PC_OK && ai_out) {
                pc_image_free(dev);
                dev = ai_out;
            }
        } else {
            /* Apply user's saturation/vibrance before AI residual so all 10 Develop+Color sliders sit pre-AI */
            if (ctx.use_color && (fabsf(p.saturation) > 0.01f || fabsf(p.vibrance) > 0.01f)) {
                pc_sat_vib_ctx_t svctx = { dev, p.saturation / 100.0f, p.vibrance / 100.0f };
                pc_parallel_rows(h, pc_sat_vib_rows, &svctx);
                ctx.skip_sat_vib = 1;
            }

            const pc_image_t *orig_srgb = NULL;
            pc_image_t *own_orig = NULL;
            if (base->is_linear) {
                pc_edit_params_t *neutral_p = (pc_edit_params_t *)malloc(sizeof(*neutral_p));
                if (neutral_p) {
                    pc_edit_params_default(neutral_p);
                    if (pc_process_image(base, neutral_p, 0, &own_orig) == PC_OK) {
                        orig_srgb = own_orig;
                    }
                    free(neutral_p);
                }
            } else {
                orig_srgb = base;
            }

            if (orig_srgb) {
                pc_image_t *ai_out = NULL;
                if (pc_ai_apply_rsfnet(orig_srgb, p.rsfnet_style, 1.0f, &ai_out) == PC_OK && ai_out) {
                    if (pc_ai_sliders_match_base(&p, p.ai_base)) {
                        pc_ai_blend_ctx_t bctx = { dev, ai_out, orig_srgb, amt, 1 };
                        pc_parallel_rows(h, pc_ai_blend_rows, &bctx);
                    } else {
                        pc_edit_params_t *base_p = (pc_edit_params_t *)malloc(sizeof(*base_p));
                        if (base_p) {
                            pc_edit_params_default(base_p);
                            base_p->exposure = p.ai_base[0];
                            base_p->contrast = p.ai_base[1];
                            base_p->highlights = p.ai_base[2];
                            base_p->shadows = p.ai_base[3];
                            base_p->whites = p.ai_base[4];
                            base_p->blacks = p.ai_base[5];
                            base_p->temperature = p.ai_base[6];
                            base_p->tint = p.ai_base[7];
                            base_p->saturation = p.ai_base[8];
                            base_p->vibrance = p.ai_base[9];
                            if (base_p->exposure != 0.0f || base_p->contrast != 0.0f ||
                                base_p->highlights != 0.0f || base_p->shadows != 0.0f ||
                                base_p->whites != 0.0f || base_p->blacks != 0.0f ||
                                base_p->temperature != 0.0f || base_p->tint != 0.0f) {
                                base_p->enabled_tools |= PC_TOOL_DEVELOP;
                            }
                            if (base_p->saturation != 0.0f || base_p->vibrance != 0.0f) {
                                base_p->enabled_tools |= PC_TOOL_COLOR;
                            }
                            pc_image_t *base_dc = NULL;
                            if (pc_process_core(base, base_p, 0, opts, &base_dc) == PC_OK && base_dc) {
                                pc_ai_blend_ctx_t bctx = { dev, ai_out, base_dc, amt, 0 };
                                pc_parallel_rows(h, pc_ai_blend_rows, &bctx);
                                pc_image_free(base_dc);
                            }
                            free(base_p);
                        } else {
                            pc_ai_blend_ctx_t bctx = { dev, ai_out, orig_srgb, amt, 1 };
                            pc_parallel_rows(h, pc_ai_blend_rows, &bctx);
                        }
                    }
                    pc_image_free(ai_out);
                }
                pc_image_free(own_orig);
            }
        }
    }

    /* Portrait Retouch (Frequency-Separated Blemish Heal + Localized Face Enhancements) */
    dev->is_linear = 0;
    pc_portrait_apply_in_place(dev, &p);

    /* Fast-path: skip Stage 2 entirely when only Develop/Denoise/Geometry/Portrait tools are active */
    int any_color_ops = 0;
    if (ctx.use_color) {
        if (p.remove_color_cast > 0.01f || (!ctx.skip_sat_vib && (fabsf(p.vibrance) > 0.01f || fabsf(p.saturation) > 0.01f))) {
            any_color_ops = 1;
        } else {
            for (int i = 0; i < 8; i++) {
                if (fabsf(p.hsl_hue[i]) > 0.01f || fabsf(p.hsl_sat[i]) > 0.01f || fabsf(p.hsl_lum[i]) > 0.01f) {
                    any_color_ops = 1; break;
                }
            }
        }
    }
    int any_stage2 = ctx.use_supercontrast || ctx.use_enhance || ctx.use_structure || ctx.use_details ||
                     ctx.use_landscape || any_color_ops || ctx.use_color_harmony || ctx.use_bw ||
                     ctx.use_relight || ctx.use_atmo || ctx.use_sunrays || ctx.use_dramatic ||
                     ctx.use_glow || ctx.use_highkey || ctx.use_matte ||
                     ctx.use_mood || ctx.use_toning || ctx.use_dodge_burn || ctx.use_grain || ctx.use_vignette;
    if (!any_stage2) {
        pc_image_free(geom);
        pc_apply_post_feature_passes(&dev, &p, &mask_cache, opts);
        pc_mask_cache_free(&mask_cache);
        dev->is_linear = 0;
        *out_dst = dev;
        return PC_OK;
    }

    pc_image_free(geom);
    geom = NULL;

    /* ========================================================================
     * Stage 2 Precomputations (from display-referred `dev`)
     * ======================================================================== */

    /* Color cast removal matrix (Bradford-style neutral balance from gray-world + bright pixels) */
    ctx.cast_m[0] = ctx.cast_m[4] = ctx.cast_m[8] = 1.0f;
    if (ctx.use_color && p.remove_color_cast > 0.01f) {
        double sr = 0, sg = 0, sb = 0, wsum = 0;
        size_t step = n > 50000 ? n / 25000 : 1;
        for (size_t i = 0; i < n; i += step) {
            float r = pc_srgb_to_linear_fast(dev->pixels[i * 4 + 0]);
            float g = pc_srgb_to_linear_fast(dev->pixels[i * 4 + 1]);
            float b = pc_srgb_to_linear_fast(dev->pixels[i * 4 + 2]);
            float y = pc_luma(r, g, b);
            float mx = fmaxf(r, fmaxf(g, b)), mn = fminf(r, fminf(g, b));
            float sat = mx > 1e-4f ? (mx - mn) / mx : 0.0f;
            float wt = (y > 0.04f && y < 0.92f) ? (1.0f + (1.0f - sat) * 1.5f) : 0.0f;
            sr += r * wt; sg += g * wt; sb += b * wt; wsum += wt;
        }
        if (wsum > 1e-3) {
            float ar = (float)(sr / wsum), ag = (float)(sg / wsum), ab = (float)(sb / wsum);
            float avg = (ar + ag + ab) / 3.0f;
            ctx.cast_m[0] = pc_clampf(avg / fmaxf(ar, 1e-3f), 0.72f, 1.38f);
            ctx.cast_m[4] = pc_clampf(avg / fmaxf(ag, 1e-3f), 0.72f, 1.38f);
            ctx.cast_m[8] = pc_clampf(avg / fmaxf(ab, 1e-3f), 0.72f, 1.38f);
        }
    }

    if (ctx.use_toning) {
        float lr, lg, lb, L;
        pc_hsl_to_rgb(p.toning_highlights_hue, 1.0f, 0.50f, &lr, &lg, &lb);
        pc_linear_rgb_to_oklab(pc_srgb_to_linear_fast(lr), pc_srgb_to_linear_fast(lg), pc_srgb_to_linear_fast(lb),
                               &L, &ctx.tone_hi_a, &ctx.tone_hi_b);
        pc_hsl_to_rgb(p.toning_shadows_hue, 1.0f, 0.50f, &lr, &lg, &lb);
        pc_linear_rgb_to_oklab(pc_srgb_to_linear_fast(lr), pc_srgb_to_linear_fast(lg), pc_srgb_to_linear_fast(lb),
                               &L, &ctx.tone_sh_a, &ctx.tone_sh_b);
    }
    if (ctx.use_matte && p.matte_tone_sat > 0.01f) {
        float lr, lg, lb, L;
        pc_hsl_to_rgb(p.matte_tone_hue, 1.0f, 0.50f, &lr, &lg, &lb);
        pc_linear_rgb_to_oklab(pc_srgb_to_linear_fast(lr), pc_srgb_to_linear_fast(lg), pc_srgb_to_linear_fast(lb),
                               &L, &ctx.matte_tint_a, &ctx.matte_tint_b);
    }

    pc_lut3d_t *loaded_lut = NULL;
    if (ctx.use_mood) {
        if (p.lut_path[0] != '\0') pc_lut_load_cube(p.lut_path, &loaded_lut);
        if (!loaded_lut && p.lut_builtin_id > 0) pc_lut_get_builtin(p.lut_builtin_id, &loaded_lut);
        ctx.lut = loaded_lut;
    }

    int need_gs = ctx.use_details && (fabsf(p.details_small) > 0.01f || fabsf(p.details_medium) > 0.01f || p.sharpen_amount > 0.01f || p.dev_sharpen > 0.01f);
    int need_gm = ctx.use_structure || (ctx.use_details && (fabsf(p.details_medium) > 0.01f || fabsf(p.details_large) > 0.01f)) || ctx.use_dramatic || (ctx.use_enhance && p.sky_enhancer > 0.01f);
    int need_gl = ctx.use_supercontrast || (ctx.use_enhance && p.accent > 0.01f) || (ctx.use_details && fabsf(p.details_large) > 0.01f) || (ctx.use_highkey && p.highkey_dynamic > 0.01f);
    int need_glow_lin = ctx.use_glow || (ctx.use_landscape && p.golden_hour > 0.01f) || (ctx.use_highkey && p.highkey_glow > 0.01f);
    int need_dehaze = ctx.use_landscape && p.dehaze > 0.01f;
    int need_depth = ctx.use_relight || ctx.use_atmo;
    int need_luma = need_gs || need_gm || need_gl || need_dehaze || need_depth || (ctx.use_enhance && p.accent > 0.01f);

    float *luma_dev = NULL, *g_small = NULL, *g_med = NULL, *g_large = NULL;
    float *blur_glow_lin = NULL, *dehaze_t = NULL, *depth_map = NULL, *sun_buf = NULL;

    if (need_luma) {
        luma_dev = (float *)malloc(n * sizeof(float));
        if (luma_dev) {
            pc_img_scalar_ctx_t lctx = { dev, luma_dev };
            pc_parallel_rows(h, pc_luma_dev_rows, &lctx);
        }
    }

    /* Accent percentiles */
    ctx.accent_p02 = 0.02f; ctx.accent_p50 = 0.50f; ctx.accent_p98 = 0.98f;
    if (ctx.use_enhance && p.accent > 0.01f && luma_dev) {
        uint32_t bins[128] = {0};
        size_t step = n > 30000 ? n / 15000 : 1, total = 0;
        for (size_t i = 0; i < n; i += step) {
            bins[pc_clampi((int)(luma_dev[i] * 127.0f + 0.5f), 0, 127)]++;
            total++;
        }
        if (total > 0) {
            uint64_t t02 = total / 50, t50 = total / 2, t98 = (total * 49) / 50, acc = 0;
            int g02 = 0, g50 = 0;
            for (int i = 0; i < 128; i++) {
                acc += bins[i];
                if (!g02 && acc >= t02) { ctx.accent_p02 = (float)i / 127.0f; g02 = 1; }
                if (!g50 && acc >= t50) { ctx.accent_p50 = (float)i / 127.0f; g50 = 1; }
                if (acc >= t98) { ctx.accent_p98 = (float)i / 127.0f; break; }
            }
        }
    }

    if (need_gs && luma_dev) {
        g_small = (float *)malloc(n * sizeof(float));
        int rs = pc_clampi((int)roundf((0.7f + fmaxf(p.sharpen_radius, p.dev_sharpen_radius) * 0.025f) * scale_r), 1, 4);
        if (g_small) pc_guided_filter_scalar(luma_dev, luma_dev, g_small, w, h, rs, 0.012f);
    }
    if (need_gm && luma_dev) {
        g_med = (float *)malloc(n * sizeof(float));
        int rm = pc_scaled_radius(0.010f, 3, 16, max_dim, w, h);
        if (g_med) pc_guided_filter_scalar(luma_dev, luma_dev, g_med, w, h, rm, 0.032f);
    }
    if (need_gl && luma_dev) {
        g_large = (float *)malloc(n * sizeof(float));
        int rl = pc_scaled_radius(0.032f, 8, 42, max_dim, w, h);
        if (g_large) pc_guided_filter_scalar(luma_dev, luma_dev, g_large, w, h, rl, 0.055f);
    }

    if (need_glow_lin) {
        float soft = p.glow_softness;
        if (soft < 10.0f) soft = 45.0f;
        /* fraction is expressed against the same 1200 px base as scale_r */
        int gr = pc_scaled_radius((5.0f + soft * 0.22f) / 1200.0f, 3, 36, max_dim, w, h);
        blur_glow_lin = pc_build_glow(dev, gr);
    }

    /* Dark Channel Prior Dehaze */
    ctx.air_r = ctx.air_g = ctx.air_b = 0.85f;
    if (need_dehaze && luma_dev) {
        float *dc = (float *)malloc(n * sizeof(float));
        float *dc_er = (float *)malloc(n * sizeof(float));
        float *t0 = (float *)malloc(n * sizeof(float));
        dehaze_t = (float *)malloc(n * sizeof(float));
        if (dc && dc_er && t0 && dehaze_t) {
            pc_dark_ctx_t dkc = { dev, dc, 1.0f, 1.0f, 1.0f };
            pc_parallel_rows(h, pc_dark_channel_rows, &dkc);
            int re = pc_scaled_radius(0.008f, 3, 12, max_dim, w, h);
            pc_erode_scalar_plane(dc, dc_er, w, h, re);

            /* Estimate RGB airlight from top ~0.1% brightest dark-channel pixels */
            float max_dc = 0.0f;
            for (size_t i = 0; i < n; i++) if (dc_er[i] > max_dc) max_dc = dc_er[i];
            float thr = max_dc * 0.90f;
            double ar = 0, ag = 0, ab = 0; uint64_t acnt = 0;
            size_t step = n > 60000 ? n / 30000 : 1;
            for (size_t i = 0; i < n; i += step) {
                if (dc_er[i] >= thr) {
                    ar += pc_srgb_to_linear_fast(dev->pixels[i * 4 + 0]);
                    ag += pc_srgb_to_linear_fast(dev->pixels[i * 4 + 1]);
                    ab += pc_srgb_to_linear_fast(dev->pixels[i * 4 + 2]);
                    acnt++;
                }
            }
            if (acnt > 0) {
                ctx.air_r = pc_clampf((float)(ar / (double)acnt), 0.58f, 1.0f);
                ctx.air_g = pc_clampf((float)(ag / (double)acnt), 0.58f, 1.0f);
                ctx.air_b = pc_clampf((float)(ab / (double)acnt), 0.58f, 1.0f);
            }
            float omega = 0.78f * (p.dehaze / 100.0f);
            dkc.air_r = ctx.air_r; dkc.air_g = ctx.air_g; dkc.air_b = ctx.air_b;
            pc_parallel_rows(h, pc_dark_channel_rows, &dkc);
            pc_erode_scalar_plane(dc, dc_er, w, h, re);
            pc_transmission_ctx_t trc = { dc_er, t0, w, omega };
            pc_parallel_rows(h, pc_transmission_rows, &trc);
            int rg = pc_scaled_radius(0.025f, 8, 32, max_dim, w, h);
            pc_guided_filter_scalar(luma_dev, t0, dehaze_t, w, h, rg, 0.004f);
        }
        free(dc); free(dc_er); free(t0);
    }

    /* Guided depth map for Relight & Atmosphere */
    if (need_depth && luma_dev) {
        float *raw_d = (float *)malloc(n * sizeof(float));
        depth_map = (float *)malloc(n * sizeof(float));
        if (raw_d && depth_map) {
            pc_raw_depth_ctx_t rdc = { luma_dev, raw_d, w, h };
            pc_parallel_rows(h, pc_raw_depth_rows, &rdc);
            float dehalo = pc_clampf(p.relight_dehalo / 100.0f, 0.0f, 1.0f);
            float eps = 0.005f + (1.0f - dehalo) * 0.055f;
            int rd = pc_scaled_radius(0.030f, 8, 36, max_dim, w, h);
            pc_guided_filter_scalar(luma_dev, raw_d, depth_map, w, h, rd, eps);
        }
        free(raw_d);
    }

    /* Volumetric Sunrays occlusion raymarch */
    int sun_w = 0, sun_h = 0;
    if (ctx.use_sunrays) {
        pc_build_sunrays_buffer(dev, &p, &sun_buf, &sun_w, &sun_h);
    }

    /* Stage 2 only touches the pixel it is computing, so it runs in place */
    ctx.base = dev;
    ctx.dst = dev;
    ctx.luma_dev = luma_dev;
    ctx.g_small = g_small;
    ctx.g_med = g_med;
    ctx.g_large = g_large;
    ctx.blur_glow_lin = blur_glow_lin;
    ctx.dehaze_t = dehaze_t;
    ctx.depth_map = depth_map;
    ctx.sun_buf = sun_buf;
    ctx.sun_w = sun_w;
    ctx.sun_h = sun_h;

    uint32_t s2_flags = 0;
    if (ctx.use_supercontrast) s2_flags |= PC_GPU_S2_SUPERCONTRAST;
    if (ctx.use_enhance)       s2_flags |= PC_GPU_S2_ENHANCE;
    if (ctx.use_structure)     s2_flags |= PC_GPU_S2_STRUCTURE;
    if (ctx.use_details)       s2_flags |= PC_GPU_S2_DETAILS;
    if (ctx.use_landscape)     s2_flags |= PC_GPU_S2_LANDSCAPE;
    if (ctx.use_color)         s2_flags |= PC_GPU_S2_COLOR;
    if (ctx.use_color_harmony) s2_flags |= PC_GPU_S2_COLOR_HARMONY;
    if (ctx.use_bw)            s2_flags |= PC_GPU_S2_BW;
    if (ctx.use_relight)       s2_flags |= PC_GPU_S2_RELIGHT;
    if (ctx.use_atmo)          s2_flags |= PC_GPU_S2_ATMO;
    if (ctx.use_sunrays)       s2_flags |= PC_GPU_S2_SUNRAYS;
    if (ctx.use_dramatic)      s2_flags |= PC_GPU_S2_DRAMATIC;
    if (ctx.use_glow)          s2_flags |= PC_GPU_S2_GLOW;
    if (ctx.use_highkey)       s2_flags |= PC_GPU_S2_HIGHKEY;
    if (ctx.use_matte)         s2_flags |= PC_GPU_S2_MATTE;
    if (ctx.use_mood)          s2_flags |= PC_GPU_S2_MOOD;
    if (ctx.use_toning)        s2_flags |= PC_GPU_S2_TONING;
    if (ctx.use_dodge_burn)    s2_flags |= PC_GPU_S2_DODGE_BURN;
    if (ctx.use_grain)         s2_flags |= PC_GPU_S2_GRAIN;
    if (ctx.use_vignette)      s2_flags |= PC_GPU_S2_VIGNETTE;
    if (ctx.skip_sat_vib)      s2_flags |= PC_GPU_S2_SKIP_SAT_VIB;

    if (!(n >= 48000 && pc_gpu_stage2_filters(dev, dev, &p, ctx.lut,
                                              g_small, g_med, g_large, blur_glow_lin, dehaze_t, depth_map,
                                              sun_buf, sun_w, sun_h,
                                              ctx.accent_p02, ctx.accent_p50, ctx.accent_p98,
                                              ctx.cast_m, ctx.air_r, ctx.air_g, ctx.air_b,
                                              ctx.tone_hi_a, ctx.tone_hi_b, ctx.tone_sh_a, ctx.tone_sh_b,
                                              ctx.matte_tint_a, ctx.matte_tint_b, s2_flags))) {
        pc_parallel_rows(h, pc_stage2_rows, &ctx);
    }

    free(luma_dev);
    free(g_small);
    free(g_med);
    free(g_large);
    free(blur_glow_lin);
    free(dehaze_t);
    free(depth_map);
    free(sun_buf);
    pc_lut_free(loaded_lut);

    pc_apply_post_feature_passes(&dev, &p, &mask_cache, opts);
    pc_mask_cache_free(&mask_cache);
    dev->is_linear = 0;
    *out_dst = dev;
    return PC_OK;
    #undef p
}

static pc_status_t pc_process_core(const pc_image_t *src,
                                   const pc_edit_params_t *params,
                                   int apply_crop,
                                   pc_process_opts_t opts,
                                   pc_image_t **out_dst) {
    if (!src || !src->pixels || !out_dst) return PC_ERR_INVALID_ARG;
    *out_dst = NULL;
    pc_edit_params_t *pp = (pc_edit_params_t *)malloc(sizeof(*pp));
    if (!pp) return PC_ERR_MEMORY;
    if (params) *pp = *params;
    else pc_edit_params_default(pp);
    pc_status_t st = pc_process_core_impl(src, pp, apply_crop, opts, out_dst);
    free(pp);
    return st;
}

/* ============================================================================
 * Full-Resolution Tiled Detail Processing (for crisp 150%-800% zoom)
 * ============================================================================ */

pc_status_t pc_image_apply_geometry_only(const pc_image_t *src,
                                         const pc_edit_params_t *params,
                                         int apply_crop,
                                         pc_image_t **out_dst) {
    if (!src || !params || !out_dst) return PC_ERR_INVALID_ARG;
    *out_dst = NULL;
    if (!pc_has_geometry(params, apply_crop)) {
        return pc_image_clone(src, out_dst);
    }
    pc_image_t *dst = NULL;
    pc_status_t st = pc_apply_geometry_and_optics(src, params, apply_crop, &dst);
    if (st != PC_OK || !dst) return st;
    dst->is_linear = src->is_linear;
    *out_dst = dst;
    return PC_OK;
}

static void pc_tile_sample_bilinear(const pc_image_t *img, float fx, float fy, float out[3]) {
    fx = pc_clampf(fx, 0.0f, (float)(img->width - 1));
    fy = pc_clampf(fy, 0.0f, (float)(img->height - 1));
    int x0 = (int)fx;
    int y0 = (int)fy;
    int x1 = (x0 + 1 < img->width) ? (x0 + 1) : x0;
    int y1 = (y0 + 1 < img->height) ? (y0 + 1) : y0;
    float tx = fx - (float)x0;
    float ty = fy - (float)y0;
    const float *p00 = &img->pixels[((size_t)y0 * (size_t)img->width + (size_t)x0) * 4];
    const float *p10 = &img->pixels[((size_t)y0 * (size_t)img->width + (size_t)x1) * 4];
    const float *p01 = &img->pixels[((size_t)y1 * (size_t)img->width + (size_t)x0) * 4];
    const float *p11 = &img->pixels[((size_t)y1 * (size_t)img->width + (size_t)x1) * 4];
    for (int c = 0; c < 3; c++) {
        float top = p00[c] + (p10[c] - p00[c]) * tx;
        float bot = p01[c] + (p11[c] - p01[c]) * tx;
        out[c] = top + (bot - top) * ty;
    }
}

static void pc_tile_box_blur_rgb(const float *src, float *tmp, float *dst, int w, int h, int radius) {
    if (radius <= 0) {
        memcpy(dst, src, (size_t)w * (size_t)h * 3 * sizeof(float));
        return;
    }
    /* Horizontal pass */
    for (int y = 0; y < h; y++) {
        size_t row = (size_t)y * (size_t)w * 3;
        float sr = 0.0f, sg = 0.0f, sb = 0.0f;
        int cnt = 0;
        int x_end = pc_clampi(radius, 0, w - 1);
        for (int x = 0; x <= x_end; x++) {
            sr += src[row + (size_t)x * 3 + 0];
            sg += src[row + (size_t)x * 3 + 1];
            sb += src[row + (size_t)x * 3 + 2];
            cnt++;
        }
        for (int x = 0; x < w; x++) {
            float inv = cnt > 0 ? (1.0f / (float)cnt) : 1.0f;
            tmp[row + (size_t)x * 3 + 0] = sr * inv;
            tmp[row + (size_t)x * 3 + 1] = sg * inv;
            tmp[row + (size_t)x * 3 + 2] = sb * inv;
            int ox = x - radius;
            int ix = x + radius + 1;
            if (ox >= 0) {
                sr -= src[row + (size_t)ox * 3 + 0];
                sg -= src[row + (size_t)ox * 3 + 1];
                sb -= src[row + (size_t)ox * 3 + 2];
                cnt--;
            }
            if (ix < w) {
                sr += src[row + (size_t)ix * 3 + 0];
                sg += src[row + (size_t)ix * 3 + 1];
                sb += src[row + (size_t)ix * 3 + 2];
                cnt++;
            }
        }
    }
    /* Vertical pass */
    for (int x = 0; x < w; x++) {
        float sr = 0.0f, sg = 0.0f, sb = 0.0f;
        int cnt = 0;
        int y_end = pc_clampi(radius, 0, h - 1);
        for (int y = 0; y <= y_end; y++) {
            size_t i = ((size_t)y * (size_t)w + (size_t)x) * 3;
            sr += tmp[i + 0];
            sg += tmp[i + 1];
            sb += tmp[i + 2];
            cnt++;
        }
        for (int y = 0; y < h; y++) {
            size_t i = ((size_t)y * (size_t)w + (size_t)x) * 3;
            float inv = cnt > 0 ? (1.0f / (float)cnt) : 1.0f;
            dst[i + 0] = sr * inv;
            dst[i + 1] = sg * inv;
            dst[i + 2] = sb * inv;
            int oy = y - radius;
            int iy = y + radius + 1;
            if (oy >= 0) {
                size_t oi = ((size_t)oy * (size_t)w + (size_t)x) * 3;
                sr -= tmp[oi + 0];
                sg -= tmp[oi + 1];
                sb -= tmp[oi + 2];
                cnt--;
            }
            if (iy < h) {
                size_t ii = ((size_t)iy * (size_t)w + (size_t)x) * 3;
                sr += tmp[ii + 0];
                sg += tmp[ii + 1];
                sb += tmp[ii + 2];
                cnt++;
            }
        }
    }
}

pc_status_t pc_process_tile(const pc_image_t *full_aligned_src,
                            const pc_image_t *proxy_rendered,
                            const pc_edit_params_t *params,
                            float norm_x, float norm_y,
                            float norm_w, float norm_h,
                            int out_max_dim,
                            int show_clipping,
                            int show_focus_mask,
                            pc_rgba8_t **out_rgba) {
    if (!full_aligned_src || !full_aligned_src->pixels || !params || !out_rgba) {
        return PC_ERR_INVALID_ARG;
    }
    *out_rgba = NULL;
    if (norm_w <= 1e-4f || norm_h <= 1e-4f) return PC_ERR_INVALID_ARG;

    int fw = full_aligned_src->width;
    int fh = full_aligned_src->height;
    int max_dim = out_max_dim > 0 ? out_max_dim : 640;

    float fx0 = pc_clampf(norm_x, 0.0f, 1.0f) * (float)fw;
    float fy0 = pc_clampf(norm_y, 0.0f, 1.0f) * (float)fh;
    float fx1 = pc_clampf(norm_x + norm_w, 0.0f, 1.0f) * (float)fw;
    float fy1 = pc_clampf(norm_y + norm_h, 0.0f, 1.0f) * (float)fh;

    int sx0 = pc_clampi((int)floorf(fx0), 0, fw - 1);
    int sy0 = pc_clampi((int)floorf(fy0), 0, fh - 1);
    int sx1 = pc_clampi((int)ceilf(fx1), sx0 + 1, fw);
    int sy1 = pc_clampi((int)ceilf(fy1), sy0 + 1, fh);
    int sw = sx1 - sx0;
    int sh = sy1 - sy0;

    /* Preserve tile aspect ratio; do not upscale past source tile pixels */
    float scale = 1.0f;
    int longest_s = sw > sh ? sw : sh;
    if (longest_s > max_dim) {
        scale = (float)max_dim / (float)longest_s;
    }
    int tw = pc_clampi((int)lroundf((float)sw * scale), 1, max_dim);
    int th = pc_clampi((int)lroundf((float)sh * scale), 1, max_dim);

    /* Border padding so blur/sharpen/guided kernels have zero tile-edge seams */
    int pad_out = 20;
    float inv_scale = (scale > 1e-4f) ? (1.0f / scale) : 1.0f;
    int pad_sx = pc_clampi((int)ceilf((float)pad_out * inv_scale), 2, 128);
    int pad_sy = pad_sx;

    int psx0 = sx0 - pad_sx;
    int psy0 = sy0 - pad_sy;
    int psw = sw + 2 * pad_sx;
    int psh = sh + 2 * pad_sy;

    pc_image_t *padded_src = NULL;
    pc_status_t st = pc_image_create(psw, psh, &padded_src);
    if (st != PC_OK || !padded_src) return st;
    padded_src->is_linear = full_aligned_src->is_linear;

    for (int y = 0; y < psh; y++) {
        int sy = pc_clampi(psy0 + y, 0, fh - 1);
        const float *srow = &full_aligned_src->pixels[(size_t)sy * (size_t)fw * 4];
        float *drow = &padded_src->pixels[(size_t)y * (size_t)psw * 4];
        for (int x = 0; x < psw; x++) {
            int sx = pc_clampi(psx0 + x, 0, fw - 1);
            const float *sp = &srow[(size_t)sx * 4];
            float *dp = &drow[(size_t)x * 4];
            dp[0] = sp[0];
            dp[1] = sp[1];
            dp[2] = sp[2];
            dp[3] = 1.0f;
        }
    }

    int target_pw = tw + 2 * pad_out;
    int target_ph = th + 2 * pad_out;
    int off_px = pad_out;
    int off_py = pad_out;
    pc_image_t *work_in = padded_src;
    if (psw > target_pw || psh > target_ph) {
        pc_image_t *resized = NULL;
        if (pc_image_resize(padded_src, target_pw, target_ph, &resized) == PC_OK && resized) {
            resized->is_linear = padded_src->is_linear;
            pc_image_free(padded_src);
            work_in = resized;
        } else {
            off_px = pad_sx;
            off_py = pad_sy;
            tw = sw;
            th = sh;
        }
    } else {
        off_px = pad_sx;
        off_py = pad_sy;
        tw = sw;
        th = sh;
    }

    /* Prepare tile edit parameters (geometry already applied on full_aligned_src) */
    pc_edit_params_t *tp_ptr = (pc_edit_params_t *)malloc(sizeof(*tp_ptr));
    if (!tp_ptr) {
        pc_image_free(work_in);
        return PC_ERR_MEMORY;
    }
    *tp_ptr = *params;
    #define tp (*tp_ptr)
    tp.enabled_tools &= ~(uint32_t)PC_TOOL_CROP;
    tp.crop_x = 0.0f; tp.crop_y = 0.0f; tp.crop_w = 1.0f; tp.crop_h = 1.0f;
    tp.straighten = 0.0f;
    tp.rotate_steps = 0;
    tp.flip_h = 0;
    tp.flip_v = 0;
    tp.optics_distortion = 0.0f;
    tp.optics_devignette = 0.0f;
    tp.optics_ca = 0.0f;
    tp.optics_auto_profile = 0;
    tp.transform_vertical = 0.0f;
    tp.transform_horizontal = 0.0f;
    tp.transform_aspect = 0.0f;

    /* Remap heal_spots into padded-tile normalized coordinates */
    int min_full = fw < fh ? fw : fh;
    int min_tile = psw < psh ? psw : psh;
    int hsc = pc_clampi(tp.heal_spot_count, 0, PC_MAX_HEAL_SPOTS);
    int new_hsc = 0;
    for (int i = 0; i < hsc; i++) {
        pc_heal_spot_t s = tp.heal_spots[i];
        float tx = (s.x * (float)fw - (float)psx0) / (float)psw;
        float ty = (s.y * (float)fh - (float)psy0) / (float)psh;
        float tr = (s.radius * (float)min_full) / (float)fmaxf(1.0f, (float)min_tile);
        if (tx >= -0.08f && tx <= 1.08f && ty >= -0.08f && ty <= 1.08f) {
            tp.heal_spots[new_hsc].x = tx;
            tp.heal_spots[new_hsc].y = ty;
            tp.heal_spots[new_hsc].radius = tr;
            tp.heal_spots[new_hsc].strength = s.strength;
            new_hsc++;
        }
    }
    tp.heal_spot_count = new_hsc;

    int has_portrait_face_tools =
        ((tp.enabled_tools & PC_TOOL_PORTRAIT) != 0) &&
        tp.portrait_face.valid &&
        (tp.portrait_skin_smooth > 0.01f || tp.portrait_eye_enhance > 0.01f ||
         tp.portrait_undereye > 0.01f || tp.portrait_face_light > 0.01f);

    int ai_retouch_active = ((tp.enabled_tools & PC_TOOL_AI_RETOUCH) != 0) &&
                            tp.rsfnet_style >= 1 && tp.rsfnet_style <= 8 && tp.rsfnet_amount > 0.01f;

    int has_global_or_spatial =
        ai_retouch_active ||
        (((tp.enabled_tools & PC_TOOL_VIGNETTE) != 0) && (fabsf(tp.vignette_amount) > 0.01f || tp.vignette_inner_light > 0.01f)) ||
        (((tp.enabled_tools & PC_TOOL_SUNRAYS) != 0) && tp.sun_amount > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_RELIGHT) != 0) && (fabsf(tp.relight_near) > 0.01f || fabsf(tp.relight_far) > 0.01f || fabsf(tp.relight_warmth_near) > 0.01f || fabsf(tp.relight_warmth_far) > 0.01f)) ||
        (((tp.enabled_tools & PC_TOOL_ATMOSPHERE) != 0) && tp.atmosphere_amount > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_DODGE_BURN) != 0) && tp.dodge_burn_count > 0 && tp.dodge_burn_amount > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_ENHANCE) != 0) && (tp.accent > 0.01f || tp.sky_enhancer > 0.01f)) ||
        (((tp.enabled_tools & PC_TOOL_COLOR) != 0) && tp.remove_color_cast > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_MASKS) != 0) && tp.mask_count > 0) ||
        (((tp.enabled_tools & PC_TOOL_DEVELOP) != 0) && tp.hdr_fusion > 0.01f) ||
        has_portrait_face_tools;

    if (has_global_or_spatial && proxy_rendered != NULL) {
        if (ai_retouch_active) {
            pc_strip_ai_base_sliders(&tp);
        }
        tp.enabled_tools &= ~((uint32_t)PC_TOOL_AI_RETOUCH |
                              (uint32_t)PC_TOOL_VIGNETTE |
                              (uint32_t)PC_TOOL_SUNRAYS |
                              (uint32_t)PC_TOOL_RELIGHT |
                              (uint32_t)PC_TOOL_ATMOSPHERE |
                              (uint32_t)PC_TOOL_DODGE_BURN |
                              (uint32_t)PC_TOOL_ENHANCE |
                              (uint32_t)PC_TOOL_MASKS);
        tp.hdr_fusion = 0.0f;
        tp.remove_color_cast = 0.0f;
        /* Keep remapped heal_spots active at full sensor res, lock face-wide portrait tools to proxy */
        tp.portrait_face.valid = 0;
        tp.portrait_skin_smooth = 0.0f;
        tp.portrait_eye_enhance = 0.0f;
        tp.portrait_undereye = 0.0f;
        tp.portrait_face_light = 0.0f;
    }

    pc_image_t *proc_padded = NULL;
    pc_process_opts_t popts = {0};
    popts.ref_dim = (int)lroundf((float)(fw > fh ? fw : fh) * (float)work_in->width / (float)psw);
    st = pc_process_core(work_in, tp_ptr, 0, popts, &proc_padded);
    #undef tp
    free(tp_ptr);
    pc_image_free(work_in);
    if (st != PC_OK || !proc_padded) return st;

    /* Crop out the inner (tw, th) tile */
    pc_image_t *hi_tile = NULL;
    st = pc_image_create(tw, th, &hi_tile);
    if (st != PC_OK || !hi_tile) {
        pc_image_free(proc_padded);
        return st;
    }
    hi_tile->is_linear = 0;

    for (int y = 0; y < th; y++) {
        int py = pc_clampi(off_py + y, 0, proc_padded->height - 1);
        const float *srow = &proc_padded->pixels[(size_t)py * (size_t)proc_padded->width * 4];
        float *drow = &hi_tile->pixels[(size_t)y * (size_t)tw * 4];
        int px0 = pc_clampi(off_px, 0, proc_padded->width - 1);
        int copy_w = (px0 + tw <= proc_padded->width) ? tw : (proc_padded->width - px0);
        memcpy(drow, &srow[(size_t)px0 * 4], (size_t)copy_w * 4 * sizeof(float));
    }
    pc_image_free(proc_padded);

    /* Seam-free low-frequency tone/color lock onto proxy_rendered for global/spatial tools */
    if (has_global_or_spatial && proxy_rendered != NULL && proxy_rendered->pixels != NULL) {
        size_t tn = (size_t)tw * (size_t)th;
        float *hi_rgb = (float *)malloc(tn * 3 * sizeof(float));
        float *tmp_rgb = (float *)malloc(tn * 3 * sizeof(float));
        float *blur_rgb = (float *)malloc(tn * 3 * sizeof(float));
        if (hi_rgb && tmp_rgb && blur_rgb) {
            for (size_t i = 0; i < tn; i++) {
                hi_rgb[i * 3 + 0] = hi_tile->pixels[i * 4 + 0];
                hi_rgb[i * 3 + 1] = hi_tile->pixels[i * 4 + 1];
                hi_rgb[i * 3 + 2] = hi_tile->pixels[i * 4 + 2];
            }
            int blur_r = pc_clampi(tw / 40, 5, 16);
            pc_tile_box_blur_rgb(hi_rgb, tmp_rgb, blur_rgb, tw, th, blur_r);

            float pw = (float)proxy_rendered->width;
            float ph = (float)proxy_rendered->height;
            for (int y = 0; y < th; y++) {
                float vy = norm_y + (((float)y + 0.5f) / (float)th) * norm_h;
                float py = vy * ph - 0.5f;
                for (int x = 0; x < tw; x++) {
                    float vx = norm_x + (((float)x + 0.5f) / (float)tw) * norm_w;
                    float px = vx * pw - 0.5f;
                    float prgb[3];
                    pc_tile_sample_bilinear(proxy_rendered, px, py, prgb);

                    size_t i = (size_t)y * (size_t)tw + (size_t)x;
                    float py_l = pc_luma(prgb[0], prgb[1], prgb[2]);
                    float by_l = pc_luma(blur_rgb[i * 3 + 0], blur_rgb[i * 3 + 1], blur_rgb[i * 3 + 2]);
                    float gain = pc_clampf(py_l / fmaxf(by_l, 0.08f), 0.55f, 1.85f);
                    float hi_prot = 1.0f - pc_smoothstep(0.88f, 1.0f, py_l) * 0.5f;
                    gain *= hi_prot;

                    float *dst = &hi_tile->pixels[i * 4];
                    for (int c = 0; c < 3; c++) {
                        float detail = hi_rgb[i * 3 + (size_t)c] - blur_rgb[i * 3 + (size_t)c];
                        dst[c] = pc_clampf(prgb[c] + detail * gain, 0.0f, 1.0f);
                    }
                    dst[3] = 1.0f;
                }
            }
        }
        free(hi_rgb);
        free(tmp_rgb);
        free(blur_rgb);
    }

    st = pc_image_to_rgba8_ex(hi_tile, show_clipping ? 1 : 0, show_focus_mask ? 1 : 0, 0.14f, out_rgba);
    pc_image_free(hi_tile);
    return st;
}

typedef struct {
    const pc_image_t *proxy;
    float *dst_rgba;
    int w;
    int h;
    float norm_x;
    float norm_y;
    float norm_w;
    float norm_h;
} pc_zoom_sample_ctx_t;

static void pc_zoom_sample_proxy_rows(int y0, int y1, void *arg) {
    pc_zoom_sample_ctx_t *c = (pc_zoom_sample_ctx_t *)arg;
    float pw = (float)c->proxy->width;
    float ph = (float)c->proxy->height;
    for (int y = y0; y < y1; y++) {
        float vy = c->norm_y + (((float)y + 0.5f) / (float)c->h) * c->norm_h;
        float py = vy * ph - 0.5f;
        float *drow = c->dst_rgba + (size_t)y * (size_t)c->w * 4;
        for (int x = 0; x < c->w; x++) {
            float vx = c->norm_x + (((float)x + 0.5f) / (float)c->w) * c->norm_w;
            float px = vx * pw - 0.5f;
            float prgb[3];
            pc_tile_sample_bilinear(c->proxy, px, py, prgb);
            float *d = drow + (size_t)x * 4;
            d[0] = prgb[0];
            d[1] = prgb[1];
            d[2] = prgb[2];
            d[3] = 1.0f;
        }
    }
}

typedef struct {
    float *work_rgba;
    const float *low_proxy;
    const float *low_proc;
    int w;
    float eps;
} pc_zoom_lock_ctx_t;

static void pc_zoom_lock_rows(int y0, int y1, void *arg) {
    pc_zoom_lock_ctx_t *c = (pc_zoom_lock_ctx_t *)arg;
    int w = c->w;
    for (int y = y0; y < y1; y++) {
        size_t row = (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            size_t i = row + (size_t)x;
            float *dst = c->work_rgba + i * 4;
            const float *lp = c->low_proxy + i * 3;
            const float *lh = c->low_proc + i * 3;
            for (int ch = 0; ch < 3; ch++) {
                float ratio = pc_clampf((lp[ch] + c->eps) / (lh[ch] + c->eps), 0.35f, 2.60f);
                dst[ch] = pc_clampf(dst[ch] * ratio, 0.0f, 1.0f);
            }
            dst[3] = 1.0f;
        }
    }
}

typedef struct {
    float *rgba;
    const float *cover;
    const float *fill;  /* NULL: leave only what is outside the removal, for the tone comparison */
    float *weighted;
    int w;
} pc_zoom_cover_ctx_t;

/* weighted = (rgba + 0.04) * (1 - cover): blurred, it averages only pixels that still show the photo */
static void pc_zoom_weight_rows(int y0, int y1, void *arg) {
    pc_zoom_cover_ctx_t *c = (pc_zoom_cover_ctx_t *)arg;
    for (size_t i = (size_t)y0 * (size_t)c->w, e = (size_t)y1 * (size_t)c->w; i < e; i++) {
        float k = 1.0f - c->cover[i];
        for (int ch = 0; ch < 3; ch++) c->weighted[i * 4 + ch] = (c->rgba[i * 4 + ch] + 0.04f) * k;
        c->weighted[i * 4 + 3] = 1.0f;
    }
}

static void pc_zoom_fill_rows(int y0, int y1, void *arg) {
    pc_zoom_cover_ctx_t *c = (pc_zoom_cover_ctx_t *)arg;
    for (size_t i = (size_t)y0 * (size_t)c->w, e = (size_t)y1 * (size_t)c->w; i < e; i++) {
        if (c->cover[i] <= 0.0f) continue;
        for (int ch = 0; ch < 3; ch++) c->rgba[i * 4 + ch] = pc_lerpf(c->rgba[i * 4 + ch], c->fill[i * 4 + ch], c->cover[i]);
    }
}

struct pc_zoom_masks { pc_mask_cache_t cache; };

pc_status_t pc_zoom_masks_create(const pc_image_t *frame_src, const pc_edit_params_t *params,
                                 int apply_crop, pc_zoom_masks_t **out) {
    if (!frame_src || !params || !out) return PC_ERR_INVALID_ARG;
    *out = NULL;
    if (!pc_masks_need_frame(params)) return PC_OK;
    pc_zoom_masks_t *m = (pc_zoom_masks_t *)calloc(1, sizeof(*m));
    if (!m) return PC_ERR_MEMORY;
    pc_process_opts_t opts = { .frame_masks = &m->cache };
    pc_image_t *img = NULL;
    pc_edit_params_t *p = (pc_edit_params_t *)malloc(sizeof(*p));
    pc_status_t st = PC_ERR_MEMORY;
    if (p) {
        *p = *params;
        p->enabled_tools &= ~(uint32_t)PC_TOOL_LENS_BLUR;
        st = pc_process_core(frame_src, p, apply_crop, opts, &img);
        free(p);
    }
    pc_image_free(img);
    if (st == PC_OK && m->cache.count == 0) st = PC_ERR_MEMORY;
    if (st != PC_OK) { pc_zoom_masks_free(m); return st; }
    *out = m;
    return PC_OK;
}

void pc_zoom_masks_free(pc_zoom_masks_t *masks) {
    if (!masks) return;
    pc_mask_cache_free(&masks->cache);
    free(masks);
}

pc_status_t pc_process_zoom_roi(const pc_image_t *roi_src,
                                const pc_image_t *proxy_rendered,
                                const pc_edit_params_t *params,
                                float norm_x, float norm_y,
                                float norm_w, float norm_h,
                                int show_clipping,
                                int show_focus_mask,
                                pc_rgba8_t **out_rgba) {
    return pc_process_zoom_roi_ex(roi_src, proxy_rendered, NULL, params, 1, norm_x, norm_y, norm_w, norm_h,
                                  show_clipping, show_focus_mask, out_rgba);
}

pc_status_t pc_process_zoom_roi_ex(const pc_image_t *roi_src,
                                   const pc_image_t *proxy_rendered,
                                   const pc_zoom_masks_t *frame_masks,
                                   const pc_edit_params_t *params,
                                   int apply_crop,
                                   float norm_x, float norm_y,
                                   float norm_w, float norm_h,
                                   int show_clipping,
                                   int show_focus_mask,
                                   pc_rgba8_t **out_rgba) {
    if (!roi_src || !roi_src->pixels || !out_rgba) return PC_ERR_INVALID_ARG;
    *out_rgba = NULL;
    if (norm_w <= 1e-4f || norm_h <= 1e-4f) return PC_ERR_INVALID_ARG;

    pc_init_fast_luts();
    pc_edit_params_t *tp_ptr = (pc_edit_params_t *)malloc(sizeof(*tp_ptr));
    if (!tp_ptr) return PC_ERR_MEMORY;
    if (params) {
        *tp_ptr = *params;
    } else {
        pc_edit_params_default(tp_ptr);
    }
    #define tp (*tp_ptr)

    int frame_w = proxy_rendered ? proxy_rendered->width : (int)lroundf((float)roi_src->width / norm_w);
    int frame_h = proxy_rendered ? proxy_rendered->height : (int)lroundf((float)roi_src->height / norm_h);
    if (!apply_crop) pc_edit_params_uncrop(tp_ptr, frame_w, frame_h);

    int cropped = apply_crop && (tp.enabled_tools & PC_TOOL_CROP);
    float crop_x = cropped ? pc_clampf(tp.crop_x, 0.0f, 0.99f) : 0.0f;
    float crop_y = cropped ? pc_clampf(tp.crop_y, 0.0f, 0.99f) : 0.0f;
    float crop_w = cropped ? pc_clampf(tp.crop_w, 0.01f, 1.0f - crop_x) : 1.0f;
    float crop_h = cropped ? pc_clampf(tp.crop_h, 0.01f, 1.0f - crop_y) : 1.0f;
    pc_mask_view_t view = {
        norm_x, norm_y, norm_w, norm_h,
        crop_x + norm_x * crop_w, crop_y + norm_y * crop_h, norm_w * crop_w, norm_h * crop_h,
        frame_masks ? &frame_masks->cache : NULL
    };

    /* What was put in place of a removed object is taken from the rendered preview: the model fills a
     * 512 px square whatever the size of the photo, so there is no finer version of it */
    size_t rn = (size_t)roi_src->width * (size_t)roi_src->height;
    float *cover = NULL;
    if ((tp.enabled_tools & PC_TOOL_ERASE) && tp.erase_stroke_count > 0) {
        cover = (float *)malloc(rn * sizeof(float));
        if (!cover) { free(tp_ptr); return PC_ERR_MEMORY; }
        if (!pc_erase_coverage(tp_ptr, frame_w, frame_h, &view, roi_src->width, roi_src->height, cover)) {
            free(cover);
            cover = NULL;
        } else if (!proxy_rendered || !proxy_rendered->pixels) {
            free(cover); free(tp_ptr);
            return PC_ERR_INVALID_ARG; /* never show the removed object again */
        }
        tp.enabled_tools &= ~(uint32_t)PC_TOOL_ERASE;
    }

    /* roi_src is already cropped to the viewport ROI; clear crop & lens/transform geometry */
    tp.enabled_tools &= ~(uint32_t)PC_TOOL_CROP;
    tp.crop_x = 0.0f; tp.crop_y = 0.0f; tp.crop_w = 1.0f; tp.crop_h = 1.0f;
    tp.straighten = 0.0f;
    tp.rotate_steps = 0;
    tp.flip_h = 0;
    tp.flip_v = 0;
    tp.optics_distortion = 0.0f;
    tp.optics_devignette = 0.0f;
    tp.optics_ca = 0.0f;
    tp.optics_auto_profile = 0;
    tp.transform_vertical = 0.0f;
    tp.transform_horizontal = 0.0f;
    tp.transform_aspect = 0.0f;

    /* Remap heal_spots into ROI normalized coordinates for native-resolution Poisson healing */
    if (proxy_rendered && proxy_rendered->width > 1 && proxy_rendered->height > 1 &&
        ((tp.enabled_tools & PC_TOOL_PORTRAIT) != 0) && tp.heal_spot_count > 0) {
        float pw = (float)proxy_rendered->width;
        float ph = (float)proxy_rendered->height;
        float min_full = pw < ph ? pw : ph;
        float roi_pw = pw * norm_w;
        float roi_ph = ph * norm_h;
        float min_roi = roi_pw < roi_ph ? roi_pw : roi_ph;
        int hsc = pc_clampi(tp.heal_spot_count, 0, PC_MAX_HEAL_SPOTS);
        int out_cnt = 0;
        for (int i = 0; i < hsc; i++) {
            pc_heal_spot_t sp = tp.heal_spots[i];
            float tx = (sp.x - norm_x) / norm_w;
            float ty = (sp.y - norm_y) / norm_h;
            float tr = (sp.radius * min_full) / fmaxf(1.0f, min_roi);
            if (tx >= -0.06f && tx <= 1.06f && ty >= -0.06f && ty <= 1.06f) {
                tp.heal_spots[out_cnt].x = tx;
                tp.heal_spots[out_cnt].y = ty;
                tp.heal_spots[out_cnt].radius = tr;
                tp.heal_spots[out_cnt].strength = sp.strength;
                out_cnt++;
            }
        }
        tp.heal_spot_count = out_cnt;
    }

    int has_portrait_face_tools =
        ((tp.enabled_tools & PC_TOOL_PORTRAIT) != 0) &&
        tp.portrait_face.valid &&
        (tp.portrait_skin_smooth > 0.01f || tp.portrait_eye_enhance > 0.01f ||
         tp.portrait_undereye > 0.01f || tp.portrait_face_light > 0.01f);

    int ai_retouch_active = ((tp.enabled_tools & PC_TOOL_AI_RETOUCH) != 0) &&
                            tp.rsfnet_style >= 1 && tp.rsfnet_style <= 8 && tp.rsfnet_amount > 0.01f;

    /* Masks are drawn at full detail, unless one needs the whole frame and it was not given */
    int masks_here = !pc_masks_need_frame(tp_ptr) || view.frame != NULL;

    int has_global_or_spatial =
        ai_retouch_active ||
        (((tp.enabled_tools & PC_TOOL_VIGNETTE) != 0) && (fabsf(tp.vignette_amount) > 0.01f || tp.vignette_inner_light > 0.01f)) ||
        (((tp.enabled_tools & PC_TOOL_SUNRAYS) != 0) && tp.sun_amount > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_RELIGHT) != 0) && (fabsf(tp.relight_near) > 0.01f || fabsf(tp.relight_far) > 0.01f || fabsf(tp.relight_warmth_near) > 0.01f || fabsf(tp.relight_warmth_far) > 0.01f)) ||
        (((tp.enabled_tools & PC_TOOL_ATMOSPHERE) != 0) && tp.atmosphere_amount > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_DODGE_BURN) != 0) && tp.dodge_burn_count > 0 && tp.dodge_burn_amount > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_ENHANCE) != 0) && (tp.accent > 0.01f || tp.sky_enhancer > 0.01f)) ||
        (((tp.enabled_tools & PC_TOOL_COLOR) != 0) && tp.remove_color_cast > 0.01f) ||
        (((tp.enabled_tools & PC_TOOL_MASKS) != 0) && tp.mask_count > 0 && !masks_here) ||
        (((tp.enabled_tools & PC_TOOL_DEVELOP) != 0) && tp.hdr_fusion > 0.01f) ||
        has_portrait_face_tools;

    if (has_global_or_spatial && proxy_rendered != NULL) {
        if (ai_retouch_active) {
            pc_strip_ai_base_sliders(&tp);
        }
        tp.enabled_tools &= ~((uint32_t)PC_TOOL_AI_RETOUCH |
                              (uint32_t)PC_TOOL_VIGNETTE |
                              (uint32_t)PC_TOOL_SUNRAYS |
                              (uint32_t)PC_TOOL_RELIGHT |
                              (uint32_t)PC_TOOL_ATMOSPHERE |
                              (uint32_t)PC_TOOL_DODGE_BURN |
                              (uint32_t)PC_TOOL_ENHANCE);
        if (!masks_here) tp.enabled_tools &= ~(uint32_t)PC_TOOL_MASKS;
        tp.hdr_fusion = 0.0f;
        tp.remove_color_cast = 0.0f;
        tp.portrait_face.valid = 0;
        tp.portrait_skin_smooth = 0.0f;
        tp.portrait_eye_enhance = 0.0f;
        tp.portrait_undereye = 0.0f;
        tp.portrait_face_light = 0.0f;
    }

    pc_image_t *proc_roi = NULL;
    pc_process_opts_t popts = {0};
    popts.view = &view;
    popts.ref_dim = (int)lroundf(fmaxf((float)roi_src->width / norm_w, (float)roi_src->height / norm_h));
    pc_status_t st = pc_process_core(roi_src, tp_ptr, 0, popts, &proc_roi);
    #undef tp
    free(tp_ptr);
    if (st != PC_OK || !proc_roi) { free(cover); return st != PC_OK ? st : PC_ERR_MEMORY; }

    /* Smooth multiplicative tone/color lock onto proxy_rendered ONLY when spatial/AI tools are active */
    int lock = has_global_or_spatial && proxy_rendered && proxy_rendered->pixels &&
               proxy_rendered->width > 1 && proxy_rendered->height > 1;
    if (lock || cover) {
        int w = proc_roi->width;
        int h = proc_roi->height;
        size_t n = (size_t)w * (size_t)h;
        float *proxy_rgba = (float *)malloc(n * 4 * sizeof(float));
        if (!proxy_rgba) { free(cover); pc_image_free(proc_roi); return PC_ERR_MEMORY; }
        pc_zoom_sample_ctx_t sctx = { proxy_rendered, proxy_rgba, w, h, norm_x, norm_y, norm_w, norm_h };
        pc_parallel_rows(h, pc_zoom_sample_proxy_rows, &sctx);
        if (lock) {
            float *low_proxy = (float *)malloc(n * 3 * sizeof(float));
            float *low_proc = (float *)malloc(n * 3 * sizeof(float));
            float *weighted = cover ? (float *)malloc(n * 4 * sizeof(float)) : NULL;
            if (low_proxy && low_proc && (!cover || weighted)) {
                int min_side = w < h ? w : h;
                int blur_r = pc_clampi(min_side / 48, 6, 16);
                if (cover) {
                    /* The removed object is still in proc_roi: keep it out of the comparison */
                    pc_zoom_cover_ctx_t wctx = { proxy_rgba, cover, NULL, weighted, w };
                    pc_parallel_rows(h, pc_zoom_weight_rows, &wctx);
                    pc_blur_rgb_plane(weighted, low_proxy, w, h, blur_r, 2);
                    wctx.rgba = proc_roi->pixels;
                    pc_parallel_rows(h, pc_zoom_weight_rows, &wctx);
                    pc_blur_rgb_plane(weighted, low_proc, w, h, blur_r, 2);
                } else {
                    pc_blur_rgb_plane(proxy_rgba, low_proxy, w, h, blur_r, 2);
                    pc_blur_rgb_plane(proc_roi->pixels, low_proc, w, h, blur_r, 2);
                }
                pc_zoom_lock_ctx_t lctx = { proc_roi->pixels, low_proxy, low_proc, w, cover ? 1e-5f : 0.04f };
                pc_parallel_rows(h, pc_zoom_lock_rows, &lctx);
            }
            free(low_proxy);
            free(low_proc);
            free(weighted);
        }
        if (cover) {
            pc_zoom_cover_ctx_t fctx = { proc_roi->pixels, cover, proxy_rgba, NULL, w };
            pc_parallel_rows(h, pc_zoom_fill_rows, &fctx);
        }
        free(proxy_rgba);
    }
    free(cover);

    st = pc_image_to_rgba8_ex(proc_roi, show_clipping ? 1 : 0, show_focus_mask ? 1 : 0, 0.14f, out_rgba);
    pc_image_free(proc_roi);
    return st;
}
