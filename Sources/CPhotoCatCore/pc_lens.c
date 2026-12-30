#include "pc_internal.h"

#include <ctype.h>
#include <dirent.h>
#include <unistd.h>

/* ============================================================================
 * Built-in PTLens / Vignetting / TCA Profiles + Pure C lensfun XML Scanner
 * ============================================================================ */

typedef struct pc_builtin_lens {
    const char *match_substr;
    const char *display_name;
    float a, b, c;
    float k1, k2, k3;
    float vr, vb;
} pc_builtin_lens_t;

static const pc_builtin_lens_t kBuiltinLenses[] = {
    { "24-70mm F2.8 GM II", "Sony FE 24-70mm F2.8 GM II",  0.008f, -0.022f,  0.004f, -0.22f,  0.06f, 0.0f,  1.0004f, 0.9997f },
    { "24-70mm F2.8 GM",    "Sony FE 24-70mm F2.8 GM",     0.010f, -0.026f,  0.005f, -0.26f,  0.08f, 0.0f,  1.0005f, 0.9996f },
    { "20-70mm F4 G",       "Sony FE 20-70mm F4 G",        0.014f, -0.036f,  0.008f, -0.30f,  0.10f, 0.0f,  1.0006f, 0.9995f },
    { "28-60mm F4-5.6",     "Sony FE 28-60mm F4-5.6",      0.016f, -0.042f,  0.006f, -0.34f,  0.11f, 0.0f,  1.0006f, 0.9994f },
    { "35mm F1.4 GM",       "Sony FE 35mm F1.4 GM",        0.004f, -0.016f,  0.002f, -0.24f,  0.07f, 0.0f,  1.0003f, 0.9998f },
    { "50mm F1.4 GM",       "Sony FE 50mm F1.4 GM",        0.001f, -0.006f,  0.000f, -0.20f,  0.05f, 0.0f,  1.0002f, 0.9999f },
    { "85mm F1.4 GM",       "Sony FE 85mm F1.4 GM",        0.000f,  0.008f,  0.000f, -0.18f,  0.04f, 0.0f,  1.0002f, 0.9999f },
    { "70-200mm F2.8 GM",   "Sony FE 70-200mm F2.8 GM",   -0.002f,  0.014f,  0.000f, -0.16f,  0.04f, 0.0f,  1.0003f, 0.9998f },
    { "16-35mm F2.8 GM",    "Sony FE 16-35mm F2.8 GM",     0.015f, -0.038f,  0.009f, -0.32f,  0.10f, 0.0f,  1.0007f, 0.9994f },
    { "28-75mm",            "Tamron 28-75mm F2.8 Di III",  0.011f, -0.028f,  0.005f, -0.28f,  0.09f, 0.0f,  1.0005f, 0.9996f },
    { "150-500mm",          "Sigma 150-500mm F5-6.3 DG",  -0.003f,  0.016f,  0.000f, -0.22f,  0.05f, 0.0f,  1.0004f, 0.9997f },
    { "RF24-70mm F2.8",     "Canon RF 24-70mm F2.8L IS",   0.009f, -0.025f,  0.004f, -0.26f,  0.08f, 0.0f,  1.0005f, 0.9996f },
    { "RF50mm F1.8",        "Canon RF 50mm F1.8 STM",      0.003f, -0.014f,  0.002f, -0.28f,  0.09f, 0.0f,  1.0004f, 0.9997f },
    { "NIKKOR Z 24-70",     "Nikon Z 24-70mm F2.8 S",      0.007f, -0.020f,  0.003f, -0.22f,  0.06f, 0.0f,  1.0004f, 0.9997f },
    { "XF23mm",             "Fujifilm XF 23mm F1.4",       0.005f, -0.018f,  0.002f, -0.24f,  0.06f, 0.0f,  1.0004f, 0.9997f },
    { "XF35mm",             "Fujifilm XF 35mm F1.4",       0.002f, -0.010f,  0.001f, -0.20f,  0.05f, 0.0f,  1.0003f, 0.9998f },
    { "iPhone",             "Apple iPhone Pro Lens",       0.003f, -0.011f,  0.000f, -0.14f,  0.03f, 0.0f,  1.0002f, 0.9999f },
    { NULL, NULL, 0, 0, 0, 0, 0, 0, 1, 1 }
};

static int pc_str_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle || !needle[0]) return 0;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] && tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return 1;
    }
    return 0;
}

static int pc_parse_xml_attr_float(const char *tag, const char *attr, float *out_v) {
    char pat[64];
    snprintf(pat, sizeof(pat), "%s=\"", attr);
    const char *p = strstr(tag, pat);
    if (!p) return 0;
    p += strlen(pat);
    *out_v = (float)strtod(p, NULL);
    return 1;
}

static int pc_scan_lensfun_file(const char *path, const char *lens_model, pc_lens_profile_t *out) {
    FILE *fp = fopen(path, "r");
    if (!fp) return 0;
    char line[1024];
    int in_match = 0;
    int got_any = 0;
    char matched[96] = {0};
    float a = 0, b = 0, c = 0, k1 = 0, k2 = 0, k3 = 0, vr = 1.0f, vb = 1.0f;

    while (fgets(line, sizeof(line), fp)) {
        if (strstr(line, "<lens>")) {
            in_match = 0;
            got_any = 0;
            a = b = c = k1 = k2 = k3 = 0;
            vr = vb = 1.0f;
            matched[0] = '\0';
        } else if (strstr(line, "<model>")) {
            const char *s = strstr(line, "<model>") + 7;
            const char *e = strstr(s, "</model>");
            if (e) {
                char model_name[128];
                size_t len = (size_t)(e - s);
                if (len >= sizeof(model_name)) len = sizeof(model_name) - 1;
                memcpy(model_name, s, len);
                model_name[len] = '\0';
                if (pc_str_contains_ci(lens_model, model_name) || pc_str_contains_ci(model_name, lens_model)) {
                    in_match = 1;
                    pc_copy_str(matched, sizeof(matched), model_name);
                }
            }
        } else if (in_match && strstr(line, "<distortion")) {
            if (pc_parse_xml_attr_float(line, "a", &a) ||
                pc_parse_xml_attr_float(line, "b", &b) ||
                pc_parse_xml_attr_float(line, "c", &c)) {
                got_any = 1;
            }
        } else if (in_match && strstr(line, "<vignetting")) {
            if (pc_parse_xml_attr_float(line, "k1", &k1) ||
                pc_parse_xml_attr_float(line, "k2", &k2) ||
                pc_parse_xml_attr_float(line, "k3", &k3)) {
                got_any = 1;
            }
        } else if (in_match && strstr(line, "<tca")) {
            pc_parse_xml_attr_float(line, "vr", &vr);
            pc_parse_xml_attr_float(line, "vb", &vb);
            got_any = 1;
        } else if (in_match && strstr(line, "</lens>")) {
            if (got_any) {
                out->found = 1;
                pc_copy_str(out->matched_name, sizeof(out->matched_name), matched);
                out->a = a; out->b = b; out->c = c;
                out->k1 = k1; out->k2 = k2; out->k3 = k3;
                out->vr = vr; out->vb = vb;
                fclose(fp);
                return 1;
            }
            in_match = 0;
        }
    }
    fclose(fp);
    return 0;
}

static int pc_scan_lensfun_dir(const char *dir_path, const char *lens_model, pc_lens_profile_t *out) {
    DIR *d = opendir(dir_path);
    if (!d) return 0;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        size_t len = strlen(ent->d_name);
        if (len > 4 && strcmp(ent->d_name + len - 4, ".xml") == 0) {
            char full[1024];
            snprintf(full, sizeof(full), "%s/%s", dir_path, ent->d_name);
            if (pc_scan_lensfun_file(full, lens_model, out)) {
                closedir(d);
                return 1;
            }
        }
    }
    closedir(d);
    return 0;
}

pc_status_t pc_lens_match_profile(const char *camera_make, const char *camera_model,
                                  const char *lens_model, double focal_mm,
                                  pc_lens_profile_t *out_profile) {
    (void)focal_mm;
    if (!out_profile) return PC_ERR_INVALID_ARG;
    memset(out_profile, 0, sizeof(*out_profile));
    out_profile->vr = 1.0f;
    out_profile->vb = 1.0f;

    const char *query = (lens_model && lens_model[0]) ? lens_model : (camera_model ? camera_model : "");
    if (!query[0]) return PC_OK;

    /* 1. Try installed lensfun XML databases if present */
    const char *home = getenv("HOME");
    if (home && home[0]) {
        char user_dir[1024];
        snprintf(user_dir, sizeof(user_dir), "%s/.local/share/lensfun", home);
        if (pc_scan_lensfun_dir(user_dir, query, out_profile)) return PC_OK;
    }
    if (pc_scan_lensfun_dir("/opt/homebrew/share/lensfun", query, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/local/share/lensfun", query, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/share/lensfun/version_2", query, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/share/lensfun/version_1", query, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/share/lensfun", query, out_profile)) return PC_OK;

    /* 2. Built-in profile table */
    for (int i = 0; kBuiltinLenses[i].match_substr; i++) {
        if (pc_str_contains_ci(query, kBuiltinLenses[i].match_substr) ||
            (camera_make && pc_str_contains_ci(camera_make, kBuiltinLenses[i].match_substr))) {
            out_profile->found = 1;
            pc_copy_str(out_profile->matched_name, sizeof(out_profile->matched_name), kBuiltinLenses[i].display_name);
            out_profile->a = kBuiltinLenses[i].a;
            out_profile->b = kBuiltinLenses[i].b;
            out_profile->c = kBuiltinLenses[i].c;
            out_profile->k1 = kBuiltinLenses[i].k1;
            out_profile->k2 = kBuiltinLenses[i].k2;
            out_profile->k3 = kBuiltinLenses[i].k3;
            out_profile->vr = kBuiltinLenses[i].vr;
            out_profile->vb = kBuiltinLenses[i].vb;
            return PC_OK;
        }
    }
    return PC_OK;
}

static float pc_sample_chan_bilinear(const float *src, int w, int h, float fx, float fy, int ch) {
    fx = pc_clampf(fx, 0.0f, (float)(w - 1));
    fy = pc_clampf(fy, 0.0f, (float)(h - 1));
    int x0 = (int)floorf(fx), y0 = (int)floorf(fy);
    int x1 = x0 + 1 < w ? x0 + 1 : x0;
    int y1 = y0 + 1 < h ? y0 + 1 : y0;
    float dx = fx - (float)x0, dy = fy - (float)y0;
    float v00 = src[((size_t)y0 * (size_t)w + (size_t)x0) * 4 + ch];
    float v10 = src[((size_t)y0 * (size_t)w + (size_t)x1) * 4 + ch];
    float v01 = src[((size_t)y1 * (size_t)w + (size_t)x0) * 4 + ch];
    float v11 = src[((size_t)y1 * (size_t)w + (size_t)x1) * 4 + ch];
    float top = v00 + (v10 - v00) * dx;
    float bot = v01 + (v11 - v01) * dx;
    return top + (bot - top) * dy;
}

typedef struct pc_lens_ctx {
    const float *src;
    float *dst;
    int w, h;
    float a, b, c, d;
    float k1, k2, k3;
    float vr, vb;
} pc_lens_ctx_t;

static void pc_lens_rows(int y0, int y1, void *arg) {
    pc_lens_ctx_t *ctx = (pc_lens_ctx_t *)arg;
    int w = ctx->w, h = ctx->h;
    float cx = (float)(w - 1) * 0.5f;
    float cy = (float)(h - 1) * 0.5f;
    float half_diag = sqrtf(cx * cx + cy * cy);
    if (half_diag < 1.0f) half_diag = 1.0f;

    for (int y = y0; y < y1; y++) {
        float ny = ((float)y - cy) / half_diag;
        float *drow = ctx->dst + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float nx = ((float)x - cx) / half_diag;
            float r2 = nx * nx + ny * ny;
            float r = sqrtf(r2);
            float poly = ((ctx->a * r + ctx->b) * r + ctx->c) * r + ctx->d;
            float sx_g = cx + nx * poly * half_diag;
            float sy_g = cy + ny * poly * half_diag;
            float sx_r = cx + nx * poly * ctx->vr * half_diag;
            float sy_r = cy + ny * poly * ctx->vr * half_diag;
            float sx_b = cx + nx * poly * ctx->vb * half_diag;
            float sy_b = cy + ny * poly * ctx->vb * half_diag;

            float rr = pc_sample_chan_bilinear(ctx->src, w, h, sx_r, sy_r, 0);
            float gg = pc_sample_chan_bilinear(ctx->src, w, h, sx_g, sy_g, 1);
            float bb = pc_sample_chan_bilinear(ctx->src, w, h, sx_b, sy_b, 2);

            float vig = 1.0f + r2 * (ctx->k1 + r2 * (ctx->k2 + r2 * ctx->k3));
            float gain = (vig > 0.25f) ? (1.0f / vig) : 4.0f;
            gain = pc_clampf(gain, 0.5f, 2.2f);
            drow[(size_t)x * 4 + 0] = rr * gain;
            drow[(size_t)x * 4 + 1] = gg * gain;
            drow[(size_t)x * 4 + 2] = bb * gain;
            drow[(size_t)x * 4 + 3] = 1.0f;
        }
    }
}

pc_status_t pc_lens_apply_in_place(pc_image_t *img, const pc_edit_params_t *params) {
    if (!img || !img->pixels || !params) return PC_ERR_INVALID_ARG;
    if (!params->optics_auto_profile) return PC_OK;

    float a = params->optics_profile_a;
    float b = params->optics_profile_b;
    float c = params->optics_profile_c;
    float k1 = params->optics_profile_k1;
    float k2 = params->optics_profile_k2;
    float k3 = params->optics_profile_k3;
    float vr = params->optics_profile_vr > 0.5f ? params->optics_profile_vr : 1.0f;
    float vb = params->optics_profile_vb > 0.5f ? params->optics_profile_vb : 1.0f;
    if (fabsf(a) < 1e-6f && fabsf(b) < 1e-6f && fabsf(c) < 1e-6f &&
        fabsf(k1) < 1e-6f && fabsf(k2) < 1e-6f && fabsf(k3) < 1e-6f &&
        fabsf(vr - 1.0f) < 1e-6f && fabsf(vb - 1.0f) < 1e-6f) {
        return PC_OK;
    }

    size_t n = (size_t)img->width * (size_t)img->height;
    float *src_copy = (float *)malloc(n * 4 * sizeof(float));
    if (!src_copy) return PC_ERR_MEMORY;
    memcpy(src_copy, img->pixels, n * 4 * sizeof(float));

    pc_lens_ctx_t ctx = {
        src_copy, img->pixels, img->width, img->height,
        a, b, c, 1.0f - (a + b + c),
        k1, k2, k3, vr, vb
    };
    pc_parallel_rows(img->height, pc_lens_rows, &ctx);
    free(src_copy);
    return PC_OK;
}
