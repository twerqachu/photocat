#include "pc_internal.h"

#include <ctype.h>
#include <pthread.h>

const char *pc_lut_builtin_name(int builtin_id) {
    switch (builtin_id) {
        case PC_LUT_NONE: return "None";
        case PC_LUT_TEAL_ORANGE: return "Teal & Orange";
        case PC_LUT_WARM_FILM: return "Warm Film";
        case PC_LUT_NORDIC_COOL: return "Nordic Cool";
        case PC_LUT_MOODY_FOREST: return "Moody Forest";
        case PC_LUT_GOLDEN_SUNSET: return "Golden Sunset";
        case PC_LUT_MATTE_NOIR: return "Matte Noir";
        default: return "Custom";
    }
}

void pc_lut_free(pc_lut3d_t *lut) {
    if (!lut) return;
    free(lut->data);
    free(lut);
}

static pc_lut3d_t *pc_lut_alloc(int size) {
    if (size < 2 || size > 129) return NULL;
    pc_lut3d_t *lut = (pc_lut3d_t *)calloc(1, sizeof(pc_lut3d_t));
    if (!lut) return NULL;
    size_t count = (size_t)size * (size_t)size * (size_t)size * 3;
    lut->data = (float *)malloc(count * sizeof(float));
    if (!lut->data) {
        free(lut);
        return NULL;
    }
    lut->size = size;
    lut->domain_min[0] = lut->domain_min[1] = lut->domain_min[2] = 0.0f;
    lut->domain_max[0] = lut->domain_max[1] = lut->domain_max[2] = 1.0f;
    return lut;
}

static inline void pc_lut_sample(const pc_lut3d_t *lut, int ir, int ig, int ib, float out[3]) {
    int s = lut->size;
    size_t idx = ((size_t)ib * (size_t)s * (size_t)s + (size_t)ig * (size_t)s + (size_t)ir) * 3;
    out[0] = lut->data[idx + 0];
    out[1] = lut->data[idx + 1];
    out[2] = lut->data[idx + 2];
}

/* Smooth artifact-free tetrahedral 3D LUT interpolation */
void pc_lut_eval_rgb(const pc_lut3d_t *lut, float r, float g, float b, float *out_r, float *out_g, float *out_b) {
    if (!lut || !lut->data) {
        *out_r = r; *out_g = g; *out_b = b;
        return;
    }

    float rn = pc_clampf((r - lut->domain_min[0]) / fmaxf(1e-6f, lut->domain_max[0] - lut->domain_min[0]), 0.0f, 1.0f);
    float gn = pc_clampf((g - lut->domain_min[1]) / fmaxf(1e-6f, lut->domain_max[1] - lut->domain_min[1]), 0.0f, 1.0f);
    float bn = pc_clampf((b - lut->domain_min[2]) / fmaxf(1e-6f, lut->domain_max[2] - lut->domain_min[2]), 0.0f, 1.0f);

    float max_i = (float)(lut->size - 1);
    float rf = rn * max_i, gf = gn * max_i, bf = bn * max_i;
    int r0 = pc_clampi((int)floorf(rf), 0, lut->size - 1);
    int g0 = pc_clampi((int)floorf(gf), 0, lut->size - 1);
    int b0 = pc_clampi((int)floorf(bf), 0, lut->size - 1);
    int r1 = pc_clampi(r0 + 1, 0, lut->size - 1);
    int g1 = pc_clampi(g0 + 1, 0, lut->size - 1);
    int b1 = pc_clampi(b0 + 1, 0, lut->size - 1);

    float dr = rf - (float)r0;
    float dg = gf - (float)g0;
    float db = bf - (float)b0;

    float c000[3], c111[3], ca[3], cb[3];
    pc_lut_sample(lut, r0, g0, b0, c000);
    pc_lut_sample(lut, r1, g1, b1, c111);

    float w1, w2, w3, w4;
    if (dr >= dg) {
        if (dg >= db) {
            pc_lut_sample(lut, r1, g0, b0, ca);
            pc_lut_sample(lut, r1, g1, b0, cb);
            w1 = 1.0f - dr; w2 = dr - dg; w3 = dg - db; w4 = db;
        } else if (dr >= db) {
            pc_lut_sample(lut, r1, g0, b0, ca);
            pc_lut_sample(lut, r1, g0, b1, cb);
            w1 = 1.0f - dr; w2 = dr - db; w3 = db - dg; w4 = dg;
        } else {
            pc_lut_sample(lut, r0, g0, b1, ca);
            pc_lut_sample(lut, r1, g0, b1, cb);
            w1 = 1.0f - db; w2 = db - dr; w3 = dr - dg; w4 = dg;
        }
    } else {
        if (db >= dg) {
            pc_lut_sample(lut, r0, g0, b1, ca);
            pc_lut_sample(lut, r0, g1, b1, cb);
            w1 = 1.0f - db; w2 = db - dg; w3 = dg - dr; w4 = dr;
        } else if (db >= dr) {
            pc_lut_sample(lut, r0, g1, b0, ca);
            pc_lut_sample(lut, r0, g1, b1, cb);
            w1 = 1.0f - dg; w2 = dg - db; w3 = db - dr; w4 = dr;
        } else {
            pc_lut_sample(lut, r0, g1, b0, ca);
            pc_lut_sample(lut, r1, g1, b0, cb);
            w1 = 1.0f - dg; w2 = dg - dr; w3 = dr - db; w4 = db;
        }
    }

    *out_r = w1 * c000[0] + w2 * ca[0] + w3 * cb[0] + w4 * c111[0];
    *out_g = w1 * c000[1] + w2 * ca[1] + w3 * cb[1] + w4 * c111[1];
    *out_b = w1 * c000[2] + w2 * ca[2] + w3 * cb[2] + w4 * c111[2];
}

pc_status_t pc_lut_load_cube(const char *path, pc_lut3d_t **out_lut) {
    if (!path || !out_lut) return PC_ERR_INVALID_ARG;
    *out_lut = NULL;

    FILE *fp = fopen(path, "r");
    if (!fp) return PC_ERR_IO;

    char line[512];
    int size = 0;
    float dmin[3] = {0, 0, 0};
    float dmax[3] = {1, 1, 1};
    pc_lut3d_t *lut = NULL;
    size_t idx = 0;
    size_t expected = 0;

    while (fgets(line, sizeof(line), fp)) {
        char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#' || *p == '\r' || *p == '\n' || *p == '\0') continue;

        if (strncmp(p, "LUT_3D_SIZE", 11) == 0) {
            if (sscanf(p + 11, "%d", &size) == 1 && size >= 2 && size <= 129) {
                if (lut) pc_lut_free(lut);
                lut = pc_lut_alloc(size);
                if (!lut) { fclose(fp); return PC_ERR_MEMORY; }
                lut->domain_min[0] = dmin[0]; lut->domain_min[1] = dmin[1]; lut->domain_min[2] = dmin[2];
                lut->domain_max[0] = dmax[0]; lut->domain_max[1] = dmax[1]; lut->domain_max[2] = dmax[2];
                expected = (size_t)size * (size_t)size * (size_t)size * 3;
                idx = 0;
            }
        } else if (strncmp(p, "DOMAIN_MIN", 10) == 0) {
            sscanf(p + 10, "%f %f %f", &dmin[0], &dmin[1], &dmin[2]);
            if (lut) { lut->domain_min[0] = dmin[0]; lut->domain_min[1] = dmin[1]; lut->domain_min[2] = dmin[2]; }
        } else if (strncmp(p, "DOMAIN_MAX", 10) == 0) {
            sscanf(p + 10, "%f %f %f", &dmax[0], &dmax[1], &dmax[2]);
            if (lut) { lut->domain_max[0] = dmax[0]; lut->domain_max[1] = dmax[1]; lut->domain_max[2] = dmax[2]; }
        } else if (lut && (isdigit((unsigned char)*p) || *p == '-' || *p == '+')) {
            float rv, gv, bv;
            if (sscanf(p, "%f %f %f", &rv, &gv, &bv) == 3 && idx + 3 <= expected) {
                lut->data[idx++] = rv;
                lut->data[idx++] = gv;
                lut->data[idx++] = bv;
            }
        }
    }

    fclose(fp);
    if (!lut || idx != expected) {
        pc_lut_free(lut);
        return PC_ERR_DECODE;
    }

    *out_lut = lut;
    return PC_OK;
}

/* ============================================================================
 * 6 Built-in Procedural 3D LUTs matching Luminar Mood Presets
 * ============================================================================ */

static void pc_eval_builtin_transform(int id, float r, float g, float b, float *or_, float *og, float *ob) {
    float lr = pc_srgb_to_linear(pc_clampf(r, 0.0f, 1.0f));
    float lg = pc_srgb_to_linear(pc_clampf(g, 0.0f, 1.0f));
    float lb = pc_srgb_to_linear(pc_clampf(b, 0.0f, 1.0f));
    float L, a, bb;
    pc_linear_rgb_to_oklab(lr, lg, lb, &L, &a, &bb);

    float C_in = sqrtf(a * a + bb * bb);
    float h_in = atan2f(bb, a) * (180.0f / 3.14159265f);
    if (h_in < 0.0f) h_in += 360.0f;
    /* Skin-tone protection around OkLCh hue 55 deg so portraits stay natural */
    float skin_w = (1.0f - pc_smoothstep(12.0f, 38.0f, pc_hue_distance(h_in, 55.0f)))
                 * pc_smoothstep(0.02f, 0.09f, C_in);

    switch (id) {
        case PC_LUT_TEAL_ORANGE: {
            float sh = powf(pc_clampf(1.0f - L, 0.0f, 1.0f), 1.7f);
            float hi = powf(pc_clampf(L, 0.0f, 1.0f), 1.35f);
            /* Protect skin tones from cold teal cast in shadows */
            float teal_k = 1.0f - 0.82f * skin_w;
            a += hi * 0.018f - sh * 0.024f * teal_k;
            bb += hi * 0.036f - sh * 0.028f * teal_k;
            /* Subtle warm richness on skin */
            a += skin_w * 0.006f;
            bb += skin_w * 0.010f;
            /* Filmic S-curve in Oklab L */
            float s = L * L * (3.0f - 2.0f * L);
            L = pc_lerpf(L, s, 0.28f);
            L = 0.010f + L * 0.980f;
            break;
        }
        case PC_LUT_WARM_FILM: {
            /* Kodak Portra-inspired warm mids, clean skin, gentle lifted toe */
            float sh = powf(pc_clampf(1.0f - L, 0.0f, 1.0f), 1.9f);
            float hi = powf(pc_clampf(L, 0.0f, 1.0f), 1.25f);
            float cool_k = 1.0f - 0.60f * skin_w;
            a = a * pc_lerpf(0.95f, 1.03f, skin_w) + hi * 0.010f + 0.003f;
            bb = bb * pc_lerpf(0.94f, 1.04f, skin_w) + hi * 0.024f + sh * 0.004f * cool_k;
            float s = L * L * (3.0f - 2.0f * L);
            L = pc_lerpf(L, s, 0.16f);
            L = 0.020f + 0.962f * powf(pc_clampf(L, 0.0f, 1.0f), 0.96f);
            break;
        }
        case PC_LUT_NORDIC_COOL: {
            /* Crisp Scandinavian cool slate with skin-tone warmth preserved */
            float cool_k = 1.0f - 0.65f * skin_w;
            a = a * pc_lerpf(0.76f, 0.94f, skin_w) - 0.006f * cool_k;
            bb = bb * pc_lerpf(0.80f, 0.95f, skin_w) - 0.024f * (1.0f - L * 0.50f) * cool_k;
            float s = L * L * (3.0f - 2.0f * L);
            L = pc_lerpf(L, s, 0.30f);
            break;
        }
        case PC_LUT_MOODY_FOREST: {
            /* Deep emerald greens, muted warm browns, protected natural skin */
            float green_w = pc_smoothstep(-0.005f, 0.06f, -a) * pc_smoothstep(0.0f, 0.06f, bb);
            float desat_k = pc_lerpf(0.84f, 0.98f, skin_w);
            a = a * desat_k - green_w * 0.022f;
            bb = bb * desat_k + green_w * 0.008f - (1.0f - L) * 0.008f * (1.0f - 0.70f * skin_w);
            L = 0.020f + 0.950f * powf(pc_clampf(L, 0.0f, 1.0f), 1.04f);
            break;
        }
        case PC_LUT_GOLDEN_SUNSET: {
            /* Luminous sunlit gold in highlights, delicate cool depth in deep shadows */
            float hi = powf(pc_clampf(L, 0.0f, 1.0f), 1.15f);
            float sh = powf(pc_clampf(1.0f - L, 0.0f, 1.0f), 1.9f);
            float cool_k = 1.0f - 0.75f * skin_w;
            a += hi * 0.020f + sh * 0.004f * cool_k;
            bb += hi * 0.048f - sh * 0.018f * cool_k;
            L = pc_lerpf(L, L * L * (3.0f - 2.0f * L), 0.16f);
            break;
        }
        case PC_LUT_MATTE_NOIR: {
            /* Rich silver gelatin monochrome with subtle cool matte floor */
            float s = L * L * (3.0f - 2.0f * L);
            L = 0.036f + 0.930f * pc_lerpf(L, s, 0.42f);
            a = 0.0f;
            bb = -0.004f * (1.0f - L * 0.55f);
            break;
        }
        default:
            break;
    }

    pc_oklab_gamut_clip(L, a, bb, &lr, &lg, &lb);
    *or_ = pc_linear_to_srgb(lr);
    *og = pc_linear_to_srgb(lg);
    *ob = pc_linear_to_srgb(lb);
}

static pc_lut3d_t *g_builtin_luts[7] = {0};
static pthread_once_t g_builtin_luts_once = PTHREAD_ONCE_INIT;

static void pc_build_builtin_luts(void) {
    pc_init_fast_luts();
    const int size = 17;
    float inv = 1.0f / (float)(size - 1);
    for (int id = 1; id <= 6; id++) {
        pc_lut3d_t *lut = pc_lut_alloc(size);
        if (!lut) continue;
        for (int ib = 0; ib < size; ib++) {
            for (int ig = 0; ig < size; ig++) {
                for (int ir = 0; ir < size; ir++) {
                    float r = (float)ir * inv;
                    float g = (float)ig * inv;
                    float b = (float)ib * inv;
                    size_t idx = ((size_t)ib * (size_t)size * (size_t)size + (size_t)ig * (size_t)size + (size_t)ir) * 3;
                    pc_eval_builtin_transform(id, r, g, b,
                                              &lut->data[idx + 0],
                                              &lut->data[idx + 1],
                                              &lut->data[idx + 2]);
                }
            }
        }
        g_builtin_luts[id] = lut;
    }
}

pc_status_t pc_lut_get_builtin(int builtin_id, pc_lut3d_t **out_lut) {
    if (!out_lut) return PC_ERR_INVALID_ARG;
    *out_lut = NULL;
    if (builtin_id < 1 || builtin_id > 6) return PC_ERR_INVALID_ARG;

    pthread_once(&g_builtin_luts_once, pc_build_builtin_luts);
    const pc_lut3d_t *cached = g_builtin_luts[builtin_id];
    if (!cached) return PC_ERR_MEMORY;

    pc_lut3d_t *copy = pc_lut_alloc(cached->size);
    if (!copy) return PC_ERR_MEMORY;
    size_t bytes = (size_t)cached->size * (size_t)cached->size * (size_t)cached->size * 3 * sizeof(float);
    memcpy(copy->data, cached->data, bytes);
    *out_lut = copy;
    return PC_OK;
}
