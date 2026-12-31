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
    { "28-75mm",            "28-75mm (generic)",           0.011f, -0.028f,  0.005f, -0.28f,  0.09f, 0.0f,  1.0005f, 0.9996f },
    { "150-500mm",          "150-500mm (generic)",        -0.003f,  0.016f,  0.000f, -0.22f,  0.05f, 0.0f,  1.0004f, 0.9997f },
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
    snprintf(pat, sizeof(pat), " %s=\"", attr);
    const char *p = strstr(tag, pat);
    if (!p) return 0;
    p += strlen(pat);
    *out_v = (float)strtod(p, NULL);
    return 1;
}

/* One calibrated focal length: v[0..2] = a,b,c or vr,vb,- or k1,k2,k3 */
typedef struct pc_lens_calib {
    float focal, v[3];
} pc_lens_calib_t;

#define PC_MAX_CALIB 48

/* Linear interpolation between the two calibrated focal lengths around `focal` */
static int pc_calib_at(const pc_lens_calib_t *c, int n, float focal, float out[3]) {
    if (n <= 0) return 0;
    int lo = -1, hi = -1;
    for (int i = 0; i < n; i++) {
        if (focal <= 0.0f) { lo = hi = n / 2; break; }
        if (c[i].focal <= focal && (lo < 0 || c[i].focal > c[lo].focal)) lo = i;
        if (c[i].focal >= focal && (hi < 0 || c[i].focal < c[hi].focal)) hi = i;
    }
    if (lo < 0) lo = hi;
    if (hi < 0) hi = lo;
    float span = c[hi].focal - c[lo].focal;
    float t = span > 1e-3f ? (focal - c[lo].focal) / span : 0.0f;
    for (int k = 0; k < 3; k++) out[k] = c[lo].v[k] + (c[hi].v[k] - c[lo].v[k]) * t;
    return 1;
}

/* lensfun measures distortion against half the short side, this pipeline against half the diagonal */
static void pc_distortion_to_diagonal(float abc[3], float d) {
    const float s = 1.8027756f; /* 3:2 frame */
    float a = abc[0] * s * s * s, b = abc[1] * s * s, c = abc[2] * s;
    float sum = a + b + c + d;
    if (fabsf(sum) < 0.2f) sum = 1.0f;
    abc[0] = a / sum; abc[1] = b / sum; abc[2] = c / sum;
}

static int pc_scan_lensfun_file(const char *path, const char *lens_model, float focal, float aperture,
                                pc_lens_profile_t *out) {
    FILE *fp = fopen(path, "r");
    if (!fp) return 0;
    char line[1024];
    int in_match = 0, found = 0;
    char matched[96] = {0};
    pc_lens_calib_t *dist = (pc_lens_calib_t *)calloc(PC_MAX_CALIB * 3, sizeof(*dist));
    if (!dist) { fclose(fp); return 0; }
    pc_lens_calib_t *tca = dist + PC_MAX_CALIB, *vig = tca + PC_MAX_CALIB;
    int nd = 0, nt = 0, nv = 0;
    float vig_ap = 0.0f, vig_dist = 0.0f;

    while (!found && fgets(line, sizeof(line), fp)) {
        if (strstr(line, "<lens>")) {
            in_match = 0;
            nd = nt = nv = 0;
            matched[0] = '\0';
        } else if (!in_match && strstr(line, "<model")) {
            const char *s = strchr(strstr(line, "<model"), '>');
            const char *e = s ? strstr(s, "</model>") : NULL;
            if (e && e > s + 1) {
                char model_name[128];
                size_t len = (size_t)(e - ++s);
                if (len >= sizeof(model_name)) len = sizeof(model_name) - 1;
                memcpy(model_name, s, len);
                model_name[len] = '\0';
                if (pc_str_contains_ci(lens_model, model_name) || pc_str_contains_ci(model_name, lens_model)) {
                    in_match = 1;
                    pc_copy_str(matched, sizeof(matched), model_name);
                }
            }
        } else if (in_match && strstr(line, "<distortion") && nd < PC_MAX_CALIB) {
            pc_lens_calib_t *c = &dist[nd];
            memset(c, 0, sizeof(*c));
            pc_parse_xml_attr_float(line, "focal", &c->focal);
            float d = 1.0f, k = 0.0f;
            int ok = 0;
            if (strstr(line, "\"ptlens\"")) {
                ok |= pc_parse_xml_attr_float(line, "a", &c->v[0]);
                ok |= pc_parse_xml_attr_float(line, "b", &c->v[1]);
                ok |= pc_parse_xml_attr_float(line, "c", &c->v[2]);
                d = 1.0f - c->v[0] - c->v[1] - c->v[2];
            } else if (strstr(line, "\"poly3\"") && pc_parse_xml_attr_float(line, "k1", &k)) {
                c->v[1] = k;
                d = 1.0f - k;
                ok = 1;
            }
            if (ok) { pc_distortion_to_diagonal(c->v, d); nd++; }
        } else if (in_match && strstr(line, "<tca") && nt < PC_MAX_CALIB) {
            pc_lens_calib_t *c = &tca[nt];
            memset(c, 0, sizeof(*c));
            c->v[0] = c->v[1] = 1.0f;
            pc_parse_xml_attr_float(line, "focal", &c->focal);
            int linear = pc_parse_xml_attr_float(line, "kr", &c->v[0]) | pc_parse_xml_attr_float(line, "kb", &c->v[1]);
            int poly = pc_parse_xml_attr_float(line, "vr", &c->v[0]) | pc_parse_xml_attr_float(line, "vb", &c->v[1]);
            if (linear || poly) nt++;
        } else if (in_match && strstr(line, "<vignetting") && strstr(line, "\"pa\"")) {
            /* Closest focal length first, then closest aperture, then the farthest subject distance */
            pc_lens_calib_t c = {0};
            float ap = 0.0f, dst = 0.0f;
            pc_parse_xml_attr_float(line, "focal", &c.focal);
            pc_parse_xml_attr_float(line, "aperture", &ap);
            pc_parse_xml_attr_float(line, "distance", &dst);
            pc_parse_xml_attr_float(line, "k1", &c.v[0]);
            pc_parse_xml_attr_float(line, "k2", &c.v[1]);
            pc_parse_xml_attr_float(line, "k3", &c.v[2]);
            float want = aperture > 0.0f ? aperture : 5.6f;
            float df = fabsf(c.focal - focal) - fabsf(vig[0].focal - focal);
            float da = fabsf(ap - want) - fabsf(vig_ap - want);
            if (nv == 0 || df < -0.01f || (df <= 0.01f && (da < -0.01f || (da <= 0.01f && dst > vig_dist)))) {
                vig[0] = c;
                vig_ap = ap;
                vig_dist = dst;
                nv = 1;
            }
        } else if (in_match && strstr(line, "</lens>")) {
            if (nd || nt || nv) {
                float v[3];
                out->found = found = 1;
                pc_copy_str(out->matched_name, sizeof(out->matched_name), matched);
                if (pc_calib_at(dist, nd, focal, v)) { out->a = v[0]; out->b = v[1]; out->c = v[2]; }
                if (pc_calib_at(tca, nt, focal, v)) { out->vr = v[0]; out->vb = v[1]; }
                if (nv) { out->k1 = vig[0].v[0]; out->k2 = vig[0].v[1]; out->k3 = vig[0].v[2]; }
            }
            in_match = 0;
        }
    }
    free(dist);
    fclose(fp);
    return found;
}

/* ----------------------------------------------------------------------------
 * Correction data the camera wrote into the file itself (Sony ARW). It describes this very shot:
 * lens, focal length, focus distance and aperture, so nothing has to be looked up.
 * -------------------------------------------------------------------------- */

typedef struct pc_tiff_view {
    const uint8_t *d;
    size_t n;
    int le;
} pc_tiff_view_t;

static uint32_t pc_tv_u(const pc_tiff_view_t *t, size_t off, int bytes) {
    if (off > t->n || t->n - off < (size_t)bytes) return 0;
    uint32_t v = 0;
    for (int i = 0; i < bytes; i++) v |= (uint32_t)t->d[off + (size_t)i] << (8 * (t->le ? i : bytes - 1 - i));
    return v;
}

/* Offset of an IFD entry's value (inline or not), 0 when the tag is missing */
static size_t pc_tv_find(const pc_tiff_view_t *t, size_t ifd, uint32_t tag, uint32_t *out_count) {
    uint32_t n = pc_tv_u(t, ifd, 2);
    for (uint32_t i = 0; ifd && i < n && i < 512; i++) {
        size_t e = ifd + 2 + (size_t)i * 12;
        if (pc_tv_u(t, e, 2) != tag) continue;
        uint32_t type = pc_tv_u(t, e + 2, 2), count = pc_tv_u(t, e + 4, 4);
        uint32_t size = (type == 3 || type == 8) ? 2 : (type == 1 || type == 2 || type == 7) ? 1 : 4;
        *out_count = count;
        return (uint64_t)count * size > 4 ? pc_tv_u(t, e + 8, 4) : e + 8;
    }
    return 0;
}

/* Least squares fit of y = sum(c[j] * x^pow[j]) with n points, m <= 4 terms */
static int pc_fit_poly(const double *x, const double *y, int n, const int *pow_, int m, double *c) {
    double A[4][5] = {{0}};
    for (int i = 0; i < n; i++) {
        double t[4];
        for (int j = 0; j < m; j++) t[j] = pow(x[i], pow_[j]);
        for (int r = 0; r < m; r++) {
            for (int k = 0; k < m; k++) A[r][k] += t[r] * t[k];
            A[r][m] += t[r] * y[i];
        }
    }
    for (int r = 0; r < m; r++) {
        int best = r;
        for (int k = r + 1; k < m; k++) if (fabs(A[k][r]) > fabs(A[best][r])) best = k;
        if (fabs(A[best][r]) < 1e-12) return 0;
        for (int k = 0; k <= m; k++) { double s = A[r][k]; A[r][k] = A[best][k]; A[best][k] = s; }
        for (int q = 0; q < m; q++) {
            if (q == r) continue;
            double f = A[q][r] / A[r][r];
            for (int k = r; k <= m; k++) A[q][k] -= f * A[r][k];
        }
    }
    for (int r = 0; r < m; r++) c[r] = A[r][m] / A[r][r];
    return 1;
}

pc_status_t pc_lens_read_embedded_profile(const char *photo_path, pc_lens_profile_t *out_profile) {
    if (!photo_path || !out_profile) return PC_ERR_INVALID_ARG;
    memset(out_profile, 0, sizeof(*out_profile));
    out_profile->vr = out_profile->vb = 1.0f;
    const char *ext = strrchr(photo_path, '.');
    if (!ext || !pc_str_contains_ci(ext, ".arw")) return PC_OK;

    FILE *fp = fopen(photo_path, "rb");
    if (!fp) return PC_ERR_IO;
    size_t cap = 2 * 1024 * 1024; /* the tags sit in the header, far ahead of the image data */
    uint8_t *buf = (uint8_t *)malloc(cap);
    if (!buf) { fclose(fp); return PC_ERR_MEMORY; }
    pc_tiff_view_t t = { buf, fread(buf, 1, cap, fp), 0 };
    fclose(fp);

    int16_t raw[3][64];
    int cnt[3] = {0, 0, 0};
    if (t.n > 16 && ((buf[0] == 'I' && buf[1] == 'I') || (buf[0] == 'M' && buf[1] == 'M'))) {
        t.le = buf[0] == 'I';
        uint32_t nsub = 0, count = 0;
        size_t subs = pc_tv_find(&t, pc_tv_u(&t, 4, 4), 0x014A, &nsub);
        static const uint32_t kTags[3] = { 0x7032, 0x7035, 0x7037 }; /* vignetting, colour fringes, distortion */
        for (uint32_t s = 0; subs && s < nsub && s < 8; s++) {
            size_t ifd = pc_tv_u(&t, subs + (size_t)s * 4, 4);
            for (int k = 0; k < 3; k++) {
                size_t off = pc_tv_find(&t, ifd, kTags[k], &count);
                if (!off || cnt[k] || count < 2 || count > 64 || off + count * 2 > t.n) continue;
                int used = (int16_t)pc_tv_u(&t, off, 2);
                if (used <= 0 || used > (int)count - 1) continue;
                for (int i = 0; i < used; i++) raw[k][i] = (int16_t)pc_tv_u(&t, off + 2 + (size_t)i * 2, 2);
                cnt[k] = used;
            }
        }
    }
    free(buf);

    double x[64], y[64], c[4];
    if (cnt[2] >= 8) {
        static const int kPow[4] = { 0, 1, 2, 3 };
        int n = cnt[2];
        for (int i = 0; i < n; i++) {
            x[i] = (i + 0.5) / (n - 1);
            y[i] = 1.0 + raw[2][i] / 16384.0;
        }
        if (pc_fit_poly(x, y, n, kPow, 4, c)) {
            double sum = c[0] + c[1] + c[2] + c[3];
            if (sum > 0.5 && sum < 2.0) {
                out_profile->a = (float)(c[3] / sum);
                out_profile->b = (float)(c[2] / sum);
                out_profile->c = (float)(c[1] / sum);
                out_profile->found = 1;
            }
        }
    }
    if (cnt[0] >= 8) {
        static const int kPow[3] = { 2, 4, 6 };
        int n = cnt[0];
        for (int i = 0; i < n; i++) {
            double v = pow(2.0, 0.5 - pow(2.0, raw[0][i] / 8192.0 - 1.0));
            x[i] = (i + 0.5) / (n - 1);
            y[i] = v - 1.0; /* checked on smooth areas of ILCE-7CR frames: the square corrects twice as much */
        }
        if (pc_fit_poly(x, y, n, kPow, 3, c)) {
            out_profile->k1 = (float)c[0];
            out_profile->k2 = (float)c[1];
            out_profile->k3 = (float)c[2];
            out_profile->found = 1;
        }
    }
    if (cnt[1] >= 16 && (cnt[1] & 1) == 0) {
        /* One scale per channel here, so take the outer half, where the fringes are visible */
        int n = cnt[1] / 2;
        double r = 0, b = 0;
        for (int i = n / 2; i < n; i++) { r += raw[1][i]; b += raw[1][n + i]; }
        out_profile->vr = (float)(1.0 + r / (n - n / 2) / 2097152.0);
        out_profile->vb = (float)(1.0 + b / (n - n / 2) / 2097152.0);
        out_profile->found = 1;
    }
    if (out_profile->found) pc_copy_str(out_profile->matched_name, sizeof(out_profile->matched_name), "From camera");
    return PC_OK;
}

static int pc_scan_lensfun_dir(const char *dir_path, const char *lens_model, float focal, float aperture,
                               pc_lens_profile_t *out) {
    DIR *d = opendir(dir_path);
    if (!d) return 0;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        size_t len = strlen(ent->d_name);
        if (len > 4 && strcmp(ent->d_name + len - 4, ".xml") == 0) {
            char full[1024];
            snprintf(full, sizeof(full), "%s/%s", dir_path, ent->d_name);
            if (pc_scan_lensfun_file(full, lens_model, focal, aperture, out)) {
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
    return pc_lens_match_profile_ex(camera_make, camera_model, lens_model, focal_mm, 0.0, out_profile);
}

pc_status_t pc_lens_match_profile_ex(const char *camera_make, const char *camera_model,
                                     const char *lens_model, double focal_mm, double aperture,
                                     pc_lens_profile_t *out_profile) {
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
        if (pc_scan_lensfun_dir(user_dir, query, (float)focal_mm, (float)aperture, out_profile)) return PC_OK;
    }
    if (pc_scan_lensfun_dir("/opt/homebrew/share/lensfun", query, (float)focal_mm, (float)aperture, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/local/share/lensfun", query, (float)focal_mm, (float)aperture, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/share/lensfun/version_2", query, (float)focal_mm, (float)aperture, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/share/lensfun/version_1", query, (float)focal_mm, (float)aperture, out_profile)) return PC_OK;
    if (pc_scan_lensfun_dir("/usr/share/lensfun", query, (float)focal_mm, (float)aperture, out_profile)) return PC_OK;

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
    int is_linear;
} pc_lens_ctx_t;

static void pc_lens_rows(int y0, int y1, void *arg) {
    pc_lens_ctx_t *ctx = (pc_lens_ctx_t *)arg;
    int w = ctx->w, h = ctx->h;
    float cx = (float)(w - 1) * 0.5f;
    float cy = (float)(h - 1) * 0.5f;
    float half_diag = sqrtf(cx * cx + cy * cy);
    if (half_diag < 1.0f) half_diag = 1.0f;
    /* Barrel correction reads past the frame between its corners: zoom in just enough to stay inside */
    float fit = 1.0f;
    for (int i = 0; i <= 32; i++) {
        float edge = fminf(cx, cy) / half_diag;
        float r = edge + (1.0f - edge) * (float)i / 32.0f;
        fit = fmaxf(fit, ((ctx->a * r + ctx->b) * r + ctx->c) * r + ctx->d);
    }

    for (int y = y0; y < y1; y++) {
        float ny = ((float)y - cy) / half_diag;
        float *drow = ctx->dst + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float nx = ((float)x - cx) / half_diag;
            float r2 = nx * nx + ny * ny;
            float r = sqrtf(r2);
            float poly = (((ctx->a * r + ctx->b) * r + ctx->c) * r + ctx->d) / fit;
            float sx_g = cx + nx * poly * half_diag;
            float sy_g = cy + ny * poly * half_diag;
            float sx_r = cx + nx * poly * ctx->vr * half_diag;
            float sy_r = cy + ny * poly * ctx->vr * half_diag;
            float sx_b = cx + nx * poly * ctx->vb * half_diag;
            float sy_b = cy + ny * poly * ctx->vb * half_diag;

            float rr = pc_sample_chan_bilinear(ctx->src, w, h, sx_r, sy_r, 0);
            float gg = pc_sample_chan_bilinear(ctx->src, w, h, sx_g, sy_g, 1);
            float bb = pc_sample_chan_bilinear(ctx->src, w, h, sx_b, sy_b, 2);

            float s2 = r2 * poly * poly; /* falloff belongs to the place the light came from */
            float vig = 1.0f + s2 * (ctx->k1 + s2 * (ctx->k2 + s2 * ctx->k3));
            float gain = (vig > 0.25f) ? (1.0f / vig) : 4.0f;
            gain = pc_clampf(gain, 0.5f, 4.0f);
            if (!ctx->is_linear) gain = powf(gain, 1.0f / 2.2f); /* light falloff is linear */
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
        k1, k2, k3, vr, vb, img->is_linear
    };
    pc_parallel_rows(img->height, pc_lens_rows, &ctx);
    free(src_copy);
    return PC_OK;
}
