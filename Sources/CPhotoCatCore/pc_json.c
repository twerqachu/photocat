#include "pc_internal.h"

#include <ctype.h>
#include <stdarg.h>

/* ============================================================================
 * Dynamic string buffer for JSON serialization
 * ============================================================================ */

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    int err;
} pc_strbuf_t;

static void sb_init(pc_strbuf_t *sb) {
    sb->cap = 2048;
    sb->len = 0;
    sb->err = 0;
    sb->data = (char *)malloc(sb->cap);
    if (!sb->data) sb->err = 1;
    else sb->data[0] = '\0';
}

static void sb_reserve(pc_strbuf_t *sb, size_t extra) {
    if (sb->err) return;
    if (sb->len + extra + 1 <= sb->cap) return;
    size_t ncap = sb->cap * 2;
    while (ncap < sb->len + extra + 1) ncap *= 2;
    char *nd = (char *)realloc(sb->data, ncap);
    if (!nd) { sb->err = 1; return; }
    sb->data = nd;
    sb->cap = ncap;
}

static void sb_appendf(pc_strbuf_t *sb, const char *fmt, ...) {
    if (sb->err) return;
    va_list ap;
    va_start(ap, fmt);
    int need = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (need < 0) { sb->err = 1; return; }
    sb_reserve(sb, (size_t)need);
    if (sb->err) return;
    va_start(ap, fmt);
    vsnprintf(sb->data + sb->len, (size_t)need + 1, fmt, ap);
    va_end(ap);
    sb->len += (size_t)need;
}

static void sb_append_json_str(pc_strbuf_t *sb, const char *s) {
    sb_appendf(sb, "\"");
    if (s) {
        for (const char *p = s; *p; p++) {
            unsigned char ch = (unsigned char)*p;
            if (ch == '"') sb_appendf(sb, "\\\"");
            else if (ch == '\\') sb_appendf(sb, "\\\\");
            else if (ch == '\n') sb_appendf(sb, "\\n");
            else if (ch == '\r') sb_appendf(sb, "\\r");
            else if (ch == '\t') sb_appendf(sb, "\\t");
            else if (ch >= 0x20) sb_appendf(sb, "%c", (char)ch);
        }
    }
    sb_appendf(sb, "\"");
}

static void sb_append_farr(pc_strbuf_t *sb, const char *key, const float *arr, int count) {
    sb_appendf(sb, "\"%s\":[", key);
    for (int i = 0; i < count; i++) {
        sb_appendf(sb, "%s%.5f", i > 0 ? "," : "", (double)arr[i]);
    }
    sb_appendf(sb, "],");
}

static void sb_write_params_fields(pc_strbuf_t *sb, const pc_edit_params_t *p) {
    sb_appendf(sb, "\"enabled_tools\":%u,", p->enabled_tools);

    sb_appendf(sb, "\"exposure\":%.5f,", (double)p->exposure);
    sb_appendf(sb, "\"contrast\":%.5f,", (double)p->contrast);
    sb_appendf(sb, "\"highlights\":%.5f,", (double)p->highlights);
    sb_appendf(sb, "\"shadows\":%.5f,", (double)p->shadows);
    sb_appendf(sb, "\"whites\":%.5f,", (double)p->whites);
    sb_appendf(sb, "\"blacks\":%.5f,", (double)p->blacks);
    sb_appendf(sb, "\"temperature\":%.5f,", (double)p->temperature);
    sb_appendf(sb, "\"tint\":%.5f,", (double)p->tint);
    sb_append_farr(sb, "curve_rgb", p->curve_rgb, 5);
    sb_append_farr(sb, "curve_r", p->curve_r, 5);
    sb_append_farr(sb, "curve_g", p->curve_g, 5);
    sb_append_farr(sb, "curve_b", p->curve_b, 5);

    sb_appendf(sb, "\"accent\":%.5f,", (double)p->accent);
    sb_appendf(sb, "\"sky_enhancer\":%.5f,", (double)p->sky_enhancer);

    sb_appendf(sb, "\"crop_x\":%.5f,", (double)p->crop_x);
    sb_appendf(sb, "\"crop_y\":%.5f,", (double)p->crop_y);
    sb_appendf(sb, "\"crop_w\":%.5f,", (double)p->crop_w);
    sb_appendf(sb, "\"crop_h\":%.5f,", (double)p->crop_h);
    sb_appendf(sb, "\"straighten\":%.5f,", (double)p->straighten);
    sb_appendf(sb, "\"rotate_steps\":%d,", p->rotate_steps);
    sb_appendf(sb, "\"flip_h\":%d,", p->flip_h);
    sb_appendf(sb, "\"flip_v\":%d,", p->flip_v);

    sb_appendf(sb, "\"structure_amount\":%.5f,", (double)p->structure_amount);
    sb_appendf(sb, "\"structure_boost\":%.5f,", (double)p->structure_boost);

    sb_appendf(sb, "\"saturation\":%.5f,", (double)p->saturation);
    sb_appendf(sb, "\"vibrance\":%.5f,", (double)p->vibrance);
    sb_appendf(sb, "\"remove_color_cast\":%.5f,", (double)p->remove_color_cast);
    sb_append_farr(sb, "hsl_hue", p->hsl_hue, 8);
    sb_append_farr(sb, "hsl_sat", p->hsl_sat, 8);
    sb_append_farr(sb, "hsl_lum", p->hsl_lum, 8);

    sb_appendf(sb, "\"bw_enabled\":%d,", p->bw_enabled);
    sb_append_farr(sb, "bw_lum", p->bw_lum, 8);
    sb_append_farr(sb, "bw_sat", p->bw_sat, 8);

    sb_appendf(sb, "\"dev_sharpen\":%.5f,", (double)p->dev_sharpen);
    sb_appendf(sb, "\"dev_sharpen_radius\":%.5f,", (double)p->dev_sharpen_radius);
    sb_appendf(sb, "\"dev_sharpen_masking\":%.5f,", (double)p->dev_sharpen_masking);
    sb_appendf(sb, "\"dev_denoise_luma\":%.5f,", (double)p->dev_denoise_luma);
    sb_appendf(sb, "\"dev_denoise_color\":%.5f,", (double)p->dev_denoise_color);
    sb_appendf(sb, "\"dev_denoise_boost\":%.5f,", (double)p->dev_denoise_boost);
    sb_appendf(sb, "\"optics_distortion\":%.5f,", (double)p->optics_distortion);
    sb_appendf(sb, "\"optics_devignette\":%.5f,", (double)p->optics_devignette);
    sb_appendf(sb, "\"optics_vignette_midpoint\":%.5f,", (double)p->optics_vignette_midpoint);
    sb_appendf(sb, "\"optics_ca\":%.5f,", (double)p->optics_ca);
    sb_appendf(sb, "\"transform_vertical\":%.5f,", (double)p->transform_vertical);
    sb_appendf(sb, "\"transform_horizontal\":%.5f,", (double)p->transform_horizontal);
    sb_appendf(sb, "\"transform_aspect\":%.5f,", (double)p->transform_aspect);

    sb_appendf(sb, "\"details_small\":%.5f,", (double)p->details_small);
    sb_appendf(sb, "\"details_medium\":%.5f,", (double)p->details_medium);
    sb_appendf(sb, "\"details_large\":%.5f,", (double)p->details_large);
    sb_appendf(sb, "\"details_masking\":%.5f,", (double)p->details_masking);
    sb_appendf(sb, "\"sharpen_amount\":%.5f,", (double)p->sharpen_amount);
    sb_appendf(sb, "\"sharpen_radius\":%.5f,", (double)p->sharpen_radius);
    sb_appendf(sb, "\"sharpen_masking\":%.5f,", (double)p->sharpen_masking);

    sb_appendf(sb, "\"denoise_luma\":%.5f,", (double)p->denoise_luma);
    sb_appendf(sb, "\"denoise_color\":%.5f,", (double)p->denoise_color);
    sb_appendf(sb, "\"denoise_boost\":%.5f,", (double)p->denoise_boost);

    sb_appendf(sb, "\"vignette_amount\":%.5f,", (double)p->vignette_amount);
    sb_appendf(sb, "\"vignette_size\":%.5f,", (double)p->vignette_size);
    sb_appendf(sb, "\"vignette_roundness\":%.5f,", (double)p->vignette_roundness);
    sb_appendf(sb, "\"vignette_feather\":%.5f,", (double)p->vignette_feather);
    sb_appendf(sb, "\"vignette_inner_light\":%.5f,", (double)p->vignette_inner_light);
    sb_appendf(sb, "\"vignette_center_x\":%.5f,", (double)p->vignette_center_x);
    sb_appendf(sb, "\"vignette_center_y\":%.5f,", (double)p->vignette_center_y);

    sb_appendf(sb, "\"relight_near\":%.5f,", (double)p->relight_near);
    sb_appendf(sb, "\"relight_far\":%.5f,", (double)p->relight_far);
    sb_appendf(sb, "\"relight_depth\":%.5f,", (double)p->relight_depth);
    sb_appendf(sb, "\"relight_dehalo\":%.5f,", (double)p->relight_dehalo);
    sb_appendf(sb, "\"relight_warmth_near\":%.5f,", (double)p->relight_warmth_near);
    sb_appendf(sb, "\"relight_warmth_far\":%.5f,", (double)p->relight_warmth_far);

    sb_appendf(sb, "\"atmosphere_amount\":%.5f,", (double)p->atmosphere_amount);
    sb_appendf(sb, "\"atmosphere_depth\":%.5f,", (double)p->atmosphere_depth);
    sb_appendf(sb, "\"atmosphere_lightness\":%.5f,", (double)p->atmosphere_lightness);
    sb_appendf(sb, "\"atmosphere_mode\":%d,", p->atmosphere_mode);

    sb_appendf(sb, "\"golden_hour\":%.5f,", (double)p->golden_hour);
    sb_appendf(sb, "\"dehaze\":%.5f,", (double)p->dehaze);
    sb_appendf(sb, "\"foliage_enhancer\":%.5f,", (double)p->foliage_enhancer);
    sb_appendf(sb, "\"foliage_hue\":%.5f,", (double)p->foliage_hue);

    sb_appendf(sb, "\"sun_amount\":%.5f,", (double)p->sun_amount);
    sb_appendf(sb, "\"sun_look\":%.5f,", (double)p->sun_look);
    sb_appendf(sb, "\"sun_length\":%.5f,", (double)p->sun_length);
    sb_appendf(sb, "\"sun_penetration\":%.5f,", (double)p->sun_penetration);
    sb_appendf(sb, "\"sun_radius\":%.5f,", (double)p->sun_radius);
    sb_appendf(sb, "\"sun_glow_radius\":%.5f,", (double)p->sun_glow_radius);
    sb_appendf(sb, "\"sun_glow_amount\":%.5f,", (double)p->sun_glow_amount);
    sb_appendf(sb, "\"sun_rays_number\":%.5f,", (double)p->sun_rays_number);
    sb_appendf(sb, "\"sun_randomize\":%.5f,", (double)p->sun_randomize);
    sb_appendf(sb, "\"sun_warmth\":%.5f,", (double)p->sun_warmth);
    sb_appendf(sb, "\"sun_rays_warmth\":%.5f,", (double)p->sun_rays_warmth);
    sb_appendf(sb, "\"sun_center_x\":%.5f,", (double)p->sun_center_x);
    sb_appendf(sb, "\"sun_center_y\":%.5f,", (double)p->sun_center_y);

    sb_appendf(sb, "\"dramatic_amount\":%.5f,", (double)p->dramatic_amount);
    sb_appendf(sb, "\"dramatic_local_contrast\":%.5f,", (double)p->dramatic_local_contrast);
    sb_appendf(sb, "\"dramatic_brightness\":%.5f,", (double)p->dramatic_brightness);
    sb_appendf(sb, "\"dramatic_saturation\":%.5f,", (double)p->dramatic_saturation);

    sb_appendf(sb, "\"glow_type\":%d,", p->glow_type);
    sb_appendf(sb, "\"glow_amount\":%.5f,", (double)p->glow_amount);
    sb_appendf(sb, "\"glow_softness\":%.5f,", (double)p->glow_softness);
    sb_appendf(sb, "\"glow_brightness\":%.5f,", (double)p->glow_brightness);
    sb_appendf(sb, "\"glow_contrast\":%.5f,", (double)p->glow_contrast);
    sb_appendf(sb, "\"glow_warmth\":%.5f,", (double)p->glow_warmth);

    sb_appendf(sb, "\"matte_amount\":%.5f,", (double)p->matte_amount);
    sb_appendf(sb, "\"matte_fade\":%.5f,", (double)p->matte_fade);
    sb_appendf(sb, "\"matte_contrast\":%.5f,", (double)p->matte_contrast);
    sb_appendf(sb, "\"matte_vividness\":%.5f,", (double)p->matte_vividness);
    sb_appendf(sb, "\"matte_tone_range\":%.5f,", (double)p->matte_tone_range);
    sb_appendf(sb, "\"matte_tone_hue\":%.5f,", (double)p->matte_tone_hue);
    sb_appendf(sb, "\"matte_tone_sat\":%.5f,", (double)p->matte_tone_sat);

    sb_appendf(sb, "\"highkey_amount\":%.5f,", (double)p->highkey_amount);
    sb_appendf(sb, "\"highkey_standard\":%.5f,", (double)p->highkey_standard);
    sb_appendf(sb, "\"highkey_dynamic\":%.5f,", (double)p->highkey_dynamic);
    sb_appendf(sb, "\"highkey_blacks\":%.5f,", (double)p->highkey_blacks);
    sb_appendf(sb, "\"highkey_glow\":%.5f,", (double)p->highkey_glow);
    sb_appendf(sb, "\"highkey_saturation\":%.5f,", (double)p->highkey_saturation);
    sb_appendf(sb, "\"highkey_contrast\":%.5f,", (double)p->highkey_contrast);

    sb_appendf(sb, "\"lut_builtin_id\":%d,", p->lut_builtin_id);
    sb_appendf(sb, "\"lut_path\":");
    sb_append_json_str(sb, p->lut_path);
    sb_appendf(sb, ",\"lut_amount\":%.5f,", (double)p->lut_amount);
    sb_appendf(sb, "\"lut_contrast\":%.5f,", (double)p->lut_contrast);
    sb_appendf(sb, "\"lut_saturation\":%.5f,", (double)p->lut_saturation);

    sb_appendf(sb, "\"toning_amount\":%.5f,", (double)p->toning_amount);
    sb_appendf(sb, "\"toning_highlights_hue\":%.5f,", (double)p->toning_highlights_hue);
    sb_appendf(sb, "\"toning_highlights_sat\":%.5f,", (double)p->toning_highlights_sat);
    sb_appendf(sb, "\"toning_shadows_hue\":%.5f,", (double)p->toning_shadows_hue);
    sb_appendf(sb, "\"toning_shadows_sat\":%.5f,", (double)p->toning_shadows_sat);
    sb_appendf(sb, "\"toning_balance\":%.5f,", (double)p->toning_balance);
    sb_appendf(sb, "\"rsfnet_style\":%d,", p->rsfnet_style);
    sb_appendf(sb, "\"rsfnet_amount\":%.5f,", (double)p->rsfnet_amount);
    sb_appendf(sb, "\"ai_sliders_applied\":%d,", p->ai_sliders_applied);
    sb_append_farr(sb, "ai_base", p->ai_base, 10);

    sb_appendf(sb, "\"grain_amount\":%.5f,", (double)p->grain_amount);
    sb_appendf(sb, "\"grain_size\":%.5f,", (double)p->grain_size);
    sb_appendf(sb, "\"grain_roughness\":%.5f,", (double)p->grain_roughness);

    sb_appendf(sb, "\"sc_highlights\":%.5f,", (double)p->sc_highlights);
    sb_appendf(sb, "\"sc_highlights_balance\":%.5f,", (double)p->sc_highlights_balance);
    sb_appendf(sb, "\"sc_midtones\":%.5f,", (double)p->sc_midtones);
    sb_appendf(sb, "\"sc_midtones_balance\":%.5f,", (double)p->sc_midtones_balance);
    sb_appendf(sb, "\"sc_shadows\":%.5f,", (double)p->sc_shadows);
    sb_appendf(sb, "\"sc_shadows_balance\":%.5f,", (double)p->sc_shadows_balance);

    sb_appendf(sb, "\"ch_brilliance\":%.5f,", (double)p->ch_brilliance);
    sb_appendf(sb, "\"ch_warmth\":%.5f,", (double)p->ch_warmth);
    sb_appendf(sb, "\"ch_contrast_amount\":%.5f,", (double)p->ch_contrast_amount);
    sb_appendf(sb, "\"ch_contrast_hue\":%.5f,", (double)p->ch_contrast_hue);
    sb_appendf(sb, "\"ch_split_warm\":%.5f,", (double)p->ch_split_warm);
    sb_appendf(sb, "\"ch_split_cool\":%.5f,", (double)p->ch_split_cool);
    sb_append_farr(sb, "ch_bal_sh", p->ch_bal_sh, 3);
    sb_append_farr(sb, "ch_bal_mid", p->ch_bal_mid, 3);
    sb_append_farr(sb, "ch_bal_hi", p->ch_bal_hi, 3);

    sb_appendf(sb, "\"dodge_burn_amount\":%.5f,", (double)p->dodge_burn_amount);
    sb_appendf(sb, "\"dodge_burn_strokes\":[");
    int dbc = pc_clampi(p->dodge_burn_count, 0, PC_MAX_DB_STROKES);
    for (int i = 0; i < dbc; i++) {
        const pc_db_stroke_t *s = &p->dodge_burn_strokes[i];
        sb_appendf(sb, "%s[%.4f,%.4f,%.4f,%.4f]", i > 0 ? "," : "",
                   (double)s->x, (double)s->y, (double)s->radius, (double)s->strength);
    }
    sb_appendf(sb, "],");

    if (p->portrait_face.valid) {
        const pc_face_geom_t *f = &p->portrait_face;
        float fg[20] = {
            f->fx, f->fy, f->fw, f->fh,
            f->lex, f->ley, f->lerx, f->lery,
            f->rex, f->rey, f->rerx, f->rery,
            f->mx, f->my, f->mrx, f->mry,
            f->nx, f->ny, f->nrx, f->nry
        };
        sb_append_farr(sb, "portrait_face", fg, 20);
    }
    sb_appendf(sb, "\"portrait_blemish_amount\":%.5f,", (double)p->portrait_blemish_amount);
    sb_appendf(sb, "\"heal_spots\":[");
    int hsc = pc_clampi(p->heal_spot_count, 0, PC_MAX_HEAL_SPOTS);
    for (int i = 0; i < hsc; i++) {
        const pc_heal_spot_t *s = &p->heal_spots[i];
        sb_appendf(sb, "%s[%.5f,%.5f,%.5f,%.4f]", i > 0 ? "," : "",
                   (double)s->x, (double)s->y, (double)s->radius, (double)s->strength);
    }
    sb_appendf(sb, "],");
    sb_appendf(sb, "\"portrait_skin_smooth\":%.5f,", (double)p->portrait_skin_smooth);
    sb_appendf(sb, "\"portrait_eye_enhance\":%.5f,", (double)p->portrait_eye_enhance);
    sb_appendf(sb, "\"portrait_undereye\":%.5f,", (double)p->portrait_undereye);
    sb_appendf(sb, "\"portrait_face_light\":%.5f,", (double)p->portrait_face_light);

    sb_appendf(sb, "\"preset_amount\":%.5f", (double)p->preset_amount);
}

pc_status_t pc_edit_params_to_json(const pc_edit_params_t *params, char **out_json) {
    if (!params || !out_json) return PC_ERR_INVALID_ARG;
    *out_json = NULL;
    pc_strbuf_t sb;
    sb_init(&sb);
    sb_appendf(&sb, "{");
    sb_write_params_fields(&sb, params);
    sb_appendf(&sb, "}");
    if (sb.err) {
        free(sb.data);
        return PC_ERR_MEMORY;
    }
    *out_json = sb.data;
    return PC_OK;
}

void pc_free_string(char *str) {
    free(str);
}

/* ============================================================================
 * Minimal Recursive JSON Parser
 * ============================================================================ */

static void skip_ws(const char **p) {
    while (**p && (**p == ' ' || **p == '\t' || **p == '\n' || **p == '\r')) (*p)++;
}

static int parse_json_str(const char **p, char *dst, size_t cap) {
    skip_ws(p);
    if (**p != '"') return 0;
    (*p)++;
    size_t i = 0;
    while (**p && **p != '"') {
        char ch = **p;
        if (ch == '\\' && (*p)[1]) {
            (*p)++;
            switch (**p) {
                case '"': ch = '"'; break;
                case '\\': ch = '\\'; break;
                case '/': ch = '/'; break;
                case 'n': ch = '\n'; break;
                case 'r': ch = '\r'; break;
                case 't': ch = '\t'; break;
                default: ch = **p; break;
            }
        }
        if (dst && i + 1 < cap) dst[i++] = ch;
        (*p)++;
    }
    if (dst && cap > 0) dst[i] = '\0';
    if (**p == '"') (*p)++;
    return 1;
}

static int parse_json_double(const char **p, double *out) {
    skip_ws(p);
    char *end = NULL;
    double v = strtod(*p, &end);
    if (end == *p) return 0;
    *out = v;
    *p = end;
    return 1;
}

static int parse_json_farr(const char **p, float *arr, int count) {
    skip_ws(p);
    if (**p != '[') return 0;
    (*p)++;
    int idx = 0;
    while (**p) {
        skip_ws(p);
        if (**p == ']') { (*p)++; return 1; }
        double v = 0;
        if (!parse_json_double(p, &v)) return 0;
        if (idx < count) arr[idx++] = (float)v;
        skip_ws(p);
        if (**p == ',') (*p)++;
    }
    return 0;
}

static void skip_json_value(const char **p) {
    skip_ws(p);
    if (**p == '"') {
        parse_json_str(p, NULL, 0);
    } else if (**p == '{') {
        int depth = 1; (*p)++;
        while (**p && depth > 0) {
            if (**p == '"') parse_json_str(p, NULL, 0);
            else {
                if (**p == '{') depth++;
                else if (**p == '}') depth--;
                (*p)++;
            }
        }
    } else if (**p == '[') {
        int depth = 1; (*p)++;
        while (**p && depth > 0) {
            if (**p == '"') parse_json_str(p, NULL, 0);
            else {
                if (**p == '[') depth++;
                else if (**p == ']') depth--;
                (*p)++;
            }
        }
    } else {
        while (**p && **p != ',' && **p != '}' && **p != ']' && !isspace((unsigned char)**p)) (*p)++;
    }
}

static int parse_params_object(const char **p, pc_edit_params_t *out) {
    skip_ws(p);
    if (**p != '{') return 0;
    (*p)++;

    while (**p) {
        skip_ws(p);
        if (**p == '}') { (*p)++; return 1; }

        char key[64];
        if (!parse_json_str(p, key, sizeof(key))) return 0;
        skip_ws(p);
        if (**p != ':') return 0;
        (*p)++;
        skip_ws(p);

        double dv = 0;
        if (strcmp(key, "enabled_tools") == 0 && parse_json_double(p, &dv)) {
            out->enabled_tools = (uint32_t)dv;
        } else if (strcmp(key, "curve_rgb") == 0) { parse_json_farr(p, out->curve_rgb, 5);
        } else if (strcmp(key, "curve_r") == 0) { parse_json_farr(p, out->curve_r, 5);
        } else if (strcmp(key, "curve_g") == 0) { parse_json_farr(p, out->curve_g, 5);
        } else if (strcmp(key, "curve_b") == 0) { parse_json_farr(p, out->curve_b, 5);
        } else if (strcmp(key, "hsl_hue") == 0) { parse_json_farr(p, out->hsl_hue, 8);
        } else if (strcmp(key, "hsl_sat") == 0) { parse_json_farr(p, out->hsl_sat, 8);
        } else if (strcmp(key, "hsl_lum") == 0) { parse_json_farr(p, out->hsl_lum, 8);
        } else if (strcmp(key, "bw_lum") == 0) { parse_json_farr(p, out->bw_lum, 8);
        } else if (strcmp(key, "bw_sat") == 0) { parse_json_farr(p, out->bw_sat, 8);
        } else if (strcmp(key, "ch_bal_sh") == 0) { parse_json_farr(p, out->ch_bal_sh, 3);
        } else if (strcmp(key, "ch_bal_mid") == 0) { parse_json_farr(p, out->ch_bal_mid, 3);
        } else if (strcmp(key, "ch_bal_hi") == 0) { parse_json_farr(p, out->ch_bal_hi, 3);
        } else if (strcmp(key, "ai_base") == 0) { parse_json_farr(p, out->ai_base, 10);
        } else if (strcmp(key, "dodge_burn_strokes") == 0) {
            skip_ws(p);
            if (**p == '[') {
                (*p)++;
                int idx = 0;
                while (**p) {
                    skip_ws(p);
                    if (**p == ']') { (*p)++; break; }
                    float vals[4] = {0};
                    if (parse_json_farr(p, vals, 4) && idx < PC_MAX_DB_STROKES) {
                        out->dodge_burn_strokes[idx].x = vals[0];
                        out->dodge_burn_strokes[idx].y = vals[1];
                        out->dodge_burn_strokes[idx].radius = vals[2];
                        out->dodge_burn_strokes[idx].strength = vals[3];
                        idx++;
                    }
                    skip_ws(p);
                    if (**p == ',') (*p)++;
                }
                out->dodge_burn_count = idx;
            }
        } else if (strcmp(key, "portrait_face") == 0) {
            float fg[20] = {0};
            if (parse_json_farr(p, fg, 20)) {
                out->portrait_face.valid = 1;
                out->portrait_face.fx = fg[0]; out->portrait_face.fy = fg[1];
                out->portrait_face.fw = fg[2]; out->portrait_face.fh = fg[3];
                out->portrait_face.lex = fg[4]; out->portrait_face.ley = fg[5];
                out->portrait_face.lerx = fg[6]; out->portrait_face.lery = fg[7];
                out->portrait_face.rex = fg[8]; out->portrait_face.rey = fg[9];
                out->portrait_face.rerx = fg[10]; out->portrait_face.rery = fg[11];
                out->portrait_face.mx = fg[12]; out->portrait_face.my = fg[13];
                out->portrait_face.mrx = fg[14]; out->portrait_face.mry = fg[15];
                out->portrait_face.nx = fg[16]; out->portrait_face.ny = fg[17];
                out->portrait_face.nrx = fg[18]; out->portrait_face.nry = fg[19];
            }
        } else if (strcmp(key, "heal_spots") == 0) {
            skip_ws(p);
            if (**p == '[') {
                (*p)++;
                int idx = 0;
                while (**p) {
                    skip_ws(p);
                    if (**p == ']') { (*p)++; break; }
                    float vals[4] = {0};
                    if (parse_json_farr(p, vals, 4) && idx < PC_MAX_HEAL_SPOTS) {
                        out->heal_spots[idx].x = vals[0];
                        out->heal_spots[idx].y = vals[1];
                        out->heal_spots[idx].radius = vals[2];
                        out->heal_spots[idx].strength = vals[3];
                        idx++;
                    }
                    skip_ws(p);
                    if (**p == ',') (*p)++;
                }
                out->heal_spot_count = idx;
            }
        } else if (strcmp(key, "lut_path") == 0) { parse_json_str(p, out->lut_path, sizeof(out->lut_path));
        } else if (parse_json_double(p, &dv)) {
            float v = (float)dv;
            if (strcmp(key, "exposure") == 0) out->exposure = v;
            else if (strcmp(key, "contrast") == 0) out->contrast = v;
            else if (strcmp(key, "highlights") == 0) out->highlights = v;
            else if (strcmp(key, "shadows") == 0) out->shadows = v;
            else if (strcmp(key, "whites") == 0) out->whites = v;
            else if (strcmp(key, "blacks") == 0) out->blacks = v;
            else if (strcmp(key, "temperature") == 0) out->temperature = v;
            else if (strcmp(key, "tint") == 0) out->tint = v;
            else if (strcmp(key, "accent") == 0) out->accent = v;
            else if (strcmp(key, "sky_enhancer") == 0) out->sky_enhancer = v;
            else if (strcmp(key, "crop_x") == 0) out->crop_x = v;
            else if (strcmp(key, "crop_y") == 0) out->crop_y = v;
            else if (strcmp(key, "crop_w") == 0) out->crop_w = v;
            else if (strcmp(key, "crop_h") == 0) out->crop_h = v;
            else if (strcmp(key, "straighten") == 0) out->straighten = v;
            else if (strcmp(key, "rotate_steps") == 0) out->rotate_steps = (int)dv;
            else if (strcmp(key, "flip_h") == 0) out->flip_h = (int)dv;
            else if (strcmp(key, "flip_v") == 0) out->flip_v = (int)dv;
            else if (strcmp(key, "structure_amount") == 0) out->structure_amount = v;
            else if (strcmp(key, "structure_boost") == 0) out->structure_boost = v;
            else if (strcmp(key, "saturation") == 0) out->saturation = v;
            else if (strcmp(key, "vibrance") == 0) out->vibrance = v;
            else if (strcmp(key, "remove_color_cast") == 0) out->remove_color_cast = v;
            else if (strcmp(key, "bw_enabled") == 0) out->bw_enabled = (int)dv;
            else if (strcmp(key, "dev_sharpen") == 0) out->dev_sharpen = v;
            else if (strcmp(key, "dev_sharpen_radius") == 0) out->dev_sharpen_radius = v;
            else if (strcmp(key, "dev_sharpen_masking") == 0) out->dev_sharpen_masking = v;
            else if (strcmp(key, "dev_denoise_luma") == 0) out->dev_denoise_luma = v;
            else if (strcmp(key, "dev_denoise_color") == 0) out->dev_denoise_color = v;
            else if (strcmp(key, "dev_denoise_boost") == 0) out->dev_denoise_boost = v;
            else if (strcmp(key, "optics_distortion") == 0) out->optics_distortion = v;
            else if (strcmp(key, "optics_devignette") == 0) out->optics_devignette = v;
            else if (strcmp(key, "optics_vignette_midpoint") == 0) out->optics_vignette_midpoint = v;
            else if (strcmp(key, "optics_ca") == 0) out->optics_ca = v;
            else if (strcmp(key, "transform_vertical") == 0) out->transform_vertical = v;
            else if (strcmp(key, "transform_horizontal") == 0) out->transform_horizontal = v;
            else if (strcmp(key, "transform_aspect") == 0) out->transform_aspect = v;
            else if (strcmp(key, "details_small") == 0) out->details_small = v;
            else if (strcmp(key, "details_medium") == 0) out->details_medium = v;
            else if (strcmp(key, "details_large") == 0) out->details_large = v;
            else if (strcmp(key, "details_masking") == 0) out->details_masking = v;
            else if (strcmp(key, "sharpen_amount") == 0) out->sharpen_amount = v;
            else if (strcmp(key, "sharpen_radius") == 0) out->sharpen_radius = v;
            else if (strcmp(key, "sharpen_masking") == 0) out->sharpen_masking = v;
            else if (strcmp(key, "denoise_luma") == 0) out->denoise_luma = v;
            else if (strcmp(key, "denoise_color") == 0) out->denoise_color = v;
            else if (strcmp(key, "denoise_boost") == 0) out->denoise_boost = v;
            else if (strcmp(key, "vignette_amount") == 0) out->vignette_amount = v;
            else if (strcmp(key, "vignette_size") == 0) out->vignette_size = v;
            else if (strcmp(key, "vignette_roundness") == 0) out->vignette_roundness = v;
            else if (strcmp(key, "vignette_feather") == 0) out->vignette_feather = v;
            else if (strcmp(key, "vignette_inner_light") == 0) out->vignette_inner_light = v;
            else if (strcmp(key, "vignette_center_x") == 0) out->vignette_center_x = v;
            else if (strcmp(key, "vignette_center_y") == 0) out->vignette_center_y = v;
            else if (strcmp(key, "relight_near") == 0) out->relight_near = v;
            else if (strcmp(key, "relight_far") == 0) out->relight_far = v;
            else if (strcmp(key, "relight_depth") == 0) out->relight_depth = v;
            else if (strcmp(key, "relight_dehalo") == 0) out->relight_dehalo = v;
            else if (strcmp(key, "relight_warmth_near") == 0) out->relight_warmth_near = v;
            else if (strcmp(key, "relight_warmth_far") == 0) out->relight_warmth_far = v;
            else if (strcmp(key, "atmosphere_amount") == 0) out->atmosphere_amount = v;
            else if (strcmp(key, "atmosphere_depth") == 0) out->atmosphere_depth = v;
            else if (strcmp(key, "atmosphere_lightness") == 0) out->atmosphere_lightness = v;
            else if (strcmp(key, "atmosphere_mode") == 0) out->atmosphere_mode = (int)dv;
            else if (strcmp(key, "golden_hour") == 0) out->golden_hour = v;
            else if (strcmp(key, "dehaze") == 0) out->dehaze = v;
            else if (strcmp(key, "foliage_enhancer") == 0) out->foliage_enhancer = v;
            else if (strcmp(key, "foliage_hue") == 0) out->foliage_hue = v;
            else if (strcmp(key, "sun_amount") == 0) out->sun_amount = v;
            else if (strcmp(key, "sun_look") == 0) out->sun_look = v;
            else if (strcmp(key, "sun_length") == 0) out->sun_length = v;
            else if (strcmp(key, "sun_penetration") == 0) out->sun_penetration = v;
            else if (strcmp(key, "sun_radius") == 0) out->sun_radius = v;
            else if (strcmp(key, "sun_glow_radius") == 0) out->sun_glow_radius = v;
            else if (strcmp(key, "sun_glow_amount") == 0) out->sun_glow_amount = v;
            else if (strcmp(key, "sun_rays_number") == 0) out->sun_rays_number = v;
            else if (strcmp(key, "sun_randomize") == 0) out->sun_randomize = v;
            else if (strcmp(key, "sun_warmth") == 0) out->sun_warmth = v;
            else if (strcmp(key, "sun_rays_warmth") == 0) out->sun_rays_warmth = v;
            else if (strcmp(key, "sun_center_x") == 0) out->sun_center_x = v;
            else if (strcmp(key, "sun_center_y") == 0) out->sun_center_y = v;
            else if (strcmp(key, "dramatic_amount") == 0) out->dramatic_amount = v;
            else if (strcmp(key, "dramatic_local_contrast") == 0) out->dramatic_local_contrast = v;
            else if (strcmp(key, "dramatic_brightness") == 0) out->dramatic_brightness = v;
            else if (strcmp(key, "dramatic_saturation") == 0) out->dramatic_saturation = v;
            else if (strcmp(key, "glow_type") == 0) out->glow_type = (int)dv;
            else if (strcmp(key, "glow_amount") == 0) out->glow_amount = v;
            else if (strcmp(key, "glow_softness") == 0) out->glow_softness = v;
            else if (strcmp(key, "glow_brightness") == 0) out->glow_brightness = v;
            else if (strcmp(key, "glow_contrast") == 0) out->glow_contrast = v;
            else if (strcmp(key, "glow_warmth") == 0) out->glow_warmth = v;
            else if (strcmp(key, "matte_amount") == 0) out->matte_amount = v;
            else if (strcmp(key, "matte_fade") == 0) out->matte_fade = v;
            else if (strcmp(key, "matte_contrast") == 0) out->matte_contrast = v;
            else if (strcmp(key, "matte_vividness") == 0) out->matte_vividness = v;
            else if (strcmp(key, "matte_tone_range") == 0) out->matte_tone_range = v;
            else if (strcmp(key, "matte_tone_hue") == 0) out->matte_tone_hue = v;
            else if (strcmp(key, "matte_tone_sat") == 0) out->matte_tone_sat = v;
            else if (strcmp(key, "highkey_amount") == 0) out->highkey_amount = v;
            else if (strcmp(key, "highkey_standard") == 0) out->highkey_standard = v;
            else if (strcmp(key, "highkey_dynamic") == 0) out->highkey_dynamic = v;
            else if (strcmp(key, "highkey_blacks") == 0) out->highkey_blacks = v;
            else if (strcmp(key, "highkey_glow") == 0) out->highkey_glow = v;
            else if (strcmp(key, "highkey_saturation") == 0) out->highkey_saturation = v;
            else if (strcmp(key, "highkey_contrast") == 0) out->highkey_contrast = v;
            else if (strcmp(key, "lut_builtin_id") == 0) out->lut_builtin_id = (int)dv;
            else if (strcmp(key, "lut_amount") == 0) out->lut_amount = v;
            else if (strcmp(key, "lut_contrast") == 0) out->lut_contrast = v;
            else if (strcmp(key, "lut_saturation") == 0) out->lut_saturation = v;
            else if (strcmp(key, "toning_amount") == 0) out->toning_amount = v;
            else if (strcmp(key, "toning_highlights_hue") == 0) out->toning_highlights_hue = v;
            else if (strcmp(key, "toning_highlights_sat") == 0) out->toning_highlights_sat = v;
            else if (strcmp(key, "toning_shadows_hue") == 0) out->toning_shadows_hue = v;
            else if (strcmp(key, "toning_shadows_sat") == 0) out->toning_shadows_sat = v;
            else if (strcmp(key, "toning_balance") == 0) out->toning_balance = v;
            else if (strcmp(key, "sc_highlights") == 0) out->sc_highlights = v;
            else if (strcmp(key, "sc_highlights_balance") == 0) out->sc_highlights_balance = v;
            else if (strcmp(key, "sc_midtones") == 0) out->sc_midtones = v;
            else if (strcmp(key, "sc_midtones_balance") == 0) out->sc_midtones_balance = v;
            else if (strcmp(key, "sc_shadows") == 0) out->sc_shadows = v;
            else if (strcmp(key, "sc_shadows_balance") == 0) out->sc_shadows_balance = v;
            else if (strcmp(key, "ch_brilliance") == 0) out->ch_brilliance = v;
            else if (strcmp(key, "ch_warmth") == 0) out->ch_warmth = v;
            else if (strcmp(key, "ch_contrast_amount") == 0) out->ch_contrast_amount = v;
            else if (strcmp(key, "ch_contrast_hue") == 0) out->ch_contrast_hue = v;
            else if (strcmp(key, "ch_split_warm") == 0) out->ch_split_warm = v;
            else if (strcmp(key, "ch_split_cool") == 0) out->ch_split_cool = v;
            else if (strcmp(key, "dodge_burn_amount") == 0) out->dodge_burn_amount = v;
            else if (strcmp(key, "portrait_blemish_amount") == 0) out->portrait_blemish_amount = v;
            else if (strcmp(key, "portrait_skin_smooth") == 0) out->portrait_skin_smooth = v;
            else if (strcmp(key, "portrait_eye_enhance") == 0) out->portrait_eye_enhance = v;
            else if (strcmp(key, "portrait_undereye") == 0) out->portrait_undereye = v;
            else if (strcmp(key, "portrait_face_light") == 0) out->portrait_face_light = v;
            else if (strcmp(key, "toning_shadows_sat") == 0) out->toning_shadows_sat = v;
            else if (strcmp(key, "toning_balance") == 0) out->toning_balance = v;
            else if (strcmp(key, "grain_amount") == 0) out->grain_amount = v;
            else if (strcmp(key, "grain_size") == 0) out->grain_size = v;
            else if (strcmp(key, "grain_roughness") == 0) out->grain_roughness = v;
            else if (strcmp(key, "rsfnet_style") == 0) out->rsfnet_style = (int)dv;
            else if (strcmp(key, "rsfnet_amount") == 0) out->rsfnet_amount = v;
            else if (strcmp(key, "ai_sliders_applied") == 0) out->ai_sliders_applied = ((int)dv != 0) ? 1 : 0;
            else if (strcmp(key, "preset_amount") == 0) out->preset_amount = v;
        } else {
            skip_json_value(p);
        }

        skip_ws(p);
        if (**p == ',') (*p)++;
    }
    return 0;
}

pc_status_t pc_edit_params_from_json(const char *json, pc_edit_params_t *out_params) {
    if (!json || !out_params) return PC_ERR_INVALID_ARG;
    pc_edit_params_default(out_params);
    const char *p = json;
    if (!parse_params_object(&p, out_params)) return PC_ERR_DECODE;
    return PC_OK;
}

pc_status_t pc_preset_json_serialize(const pc_preset_record_t *preset, char **out_json) {
    if (!preset || !out_json) return PC_ERR_INVALID_ARG;
    *out_json = NULL;
    pc_strbuf_t sb;
    sb_init(&sb);
    sb_appendf(&sb, "{\"format\":\"photocat-preset\",\"version\":1,\"name\":");
    sb_append_json_str(&sb, preset->name);
    sb_appendf(&sb, ",\"category\":");
    sb_append_json_str(&sb, preset->category);
    sb_appendf(&sb, ",\"tags\":");
    sb_append_json_str(&sb, preset->tags);
    sb_appendf(&sb, ",\"description\":");
    sb_append_json_str(&sb, preset->description);
    sb_appendf(&sb, ",\"edits\":{");
    sb_write_params_fields(&sb, &preset->params);
    sb_appendf(&sb, "}}");
    if (sb.err) {
        free(sb.data);
        return PC_ERR_MEMORY;
    }
    *out_json = sb.data;
    return PC_OK;
}

pc_status_t pc_preset_json_parse(const char *json, pc_preset_record_t *out_preset) {
    if (!json || !out_preset) return PC_ERR_INVALID_ARG;
    memset(out_preset, 0, sizeof(*out_preset));
    pc_edit_params_default(&out_preset->params);

    const char *p = json;
    skip_ws(&p);
    if (*p != '{') return PC_ERR_DECODE;
    p++;
    while (*p) {
        skip_ws(&p);
        if (*p == '}') break;
        char key[64];
        if (!parse_json_str(&p, key, sizeof(key))) return PC_ERR_DECODE;
        skip_ws(&p);
        if (*p != ':') return PC_ERR_DECODE;
        p++;
        skip_ws(&p);
        if (strcmp(key, "name") == 0) parse_json_str(&p, out_preset->name, sizeof(out_preset->name));
        else if (strcmp(key, "category") == 0) parse_json_str(&p, out_preset->category, sizeof(out_preset->category));
        else if (strcmp(key, "tags") == 0) parse_json_str(&p, out_preset->tags, sizeof(out_preset->tags));
        else if (strcmp(key, "description") == 0) parse_json_str(&p, out_preset->description, sizeof(out_preset->description));
        else if (strcmp(key, "edits") == 0) parse_params_object(&p, &out_preset->params);
        else skip_json_value(&p);
        skip_ws(&p);
        if (*p == ',') p++;
    }
    if (out_preset->name[0] == '\0') pc_copy_str(out_preset->name, sizeof(out_preset->name), "Imported Preset");
    if (out_preset->category[0] == '\0') pc_copy_str(out_preset->category, sizeof(out_preset->category), "Custom");
    return PC_OK;
}
