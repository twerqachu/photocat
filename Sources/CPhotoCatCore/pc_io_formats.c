#include "pc_internal.h"

#include <ctype.h>
#include <dlfcn.h>
#include <jpeglib.h>
#include <lcms2.h>
#include <libheif/heif.h>
#include <png.h>
#include <setjmp.h>
#include <tiffio.h>
#include <webp/decode.h>
#include <webp/encode.h>
#include <webp/mux.h>
#include <errno.h>
#include <unistd.h>
#include <zlib.h>
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#endif

static const char *k_std_extensions[] = {
    "jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "avif", "webp", NULL
};

int pc_is_supported_extension(const char *path) {
    if (pc_is_raw_extension(path)) return 1;
    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    if (ext[0] == '\0') return 0;
    for (int i = 0; k_std_extensions[i] != NULL; i++) {
        if (strcmp(ext, k_std_extensions[i]) == 0) return 1;
    }
    return 0;
}

static void pc_upper_format(const char *path, char *out, size_t cap) {
    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    if (strcmp(ext, "jpg") == 0) pc_copy_str(ext, sizeof(ext), "jpeg");
    if (strcmp(ext, "tif") == 0) pc_copy_str(ext, sizeof(ext), "tiff");
    size_t i = 0;
    while (ext[i] && i + 1 < cap) {
        out[i] = (char)toupper((unsigned char)ext[i]);
        i++;
    }
    out[i] = '\0';
}

/* ============================================================================
 * Color Management via LittleCMS2 (lcms2)
 * ============================================================================ */

typedef struct {
    cmsHTRANSFORM xform;
    float *rgba;
    int w;
} pc_icc_rows_ctx_t;

static void pc_icc_rows(int y0, int y1, void *arg) {
    pc_icc_rows_ctx_t *c = (pc_icc_rows_ctx_t *)arg;
    float *p = c->rgba + (size_t)y0 * (size_t)c->w * 4;
    cmsDoTransform(c->xform, p, p, (cmsUInt32Number)((size_t)(y1 - y0) * (size_t)c->w));
}

/* cmsFLAGS_NOCACHE makes the transform safe to share between threads */
#define PC_ICC_FLAGS (cmsFLAGS_COPY_ALPHA | cmsFLAGS_NOCACHE)

void pc_icc_apply_to_srgb(float *rgba, int w, int h, const void *icc_data, size_t icc_len) {
    if (!rgba || !icc_data || icc_len == 0 || w <= 0 || h <= 0) return;

    cmsHPROFILE src_prof = cmsOpenProfileFromMem(icc_data, (cmsUInt32Number)icc_len);
    if (!src_prof) return;
    if (cmsGetColorSpace(src_prof) != cmsSigRgbData) {
        cmsCloseProfile(src_prof);
        return;
    }
    cmsHPROFILE srgb_prof = cmsCreate_sRGBProfile();
    if (!srgb_prof) {
        cmsCloseProfile(src_prof);
        return;
    }

    cmsHTRANSFORM xform = cmsCreateTransform(src_prof, TYPE_RGBA_FLT, srgb_prof, TYPE_RGBA_FLT,
                                            INTENT_PERCEPTUAL, PC_ICC_FLAGS);
    if (xform) {
        pc_icc_rows_ctx_t c = { xform, rgba, w };
        pc_parallel_rows(h, pc_icc_rows, &c);
        cmsDeleteTransform(xform);
    }
    cmsCloseProfile(srgb_prof);
    cmsCloseProfile(src_prof);
}

static cmsHPROFILE pc_create_target_profile(int target_cs) {
    if (target_cs == PC_CS_DISPLAY_P3) {
        cmsCIExyY d65 = {0.3127, 0.3290, 1.0};
        cmsCIExyYTRIPLE p3 = {
            {0.680, 0.320, 1.0},
            {0.265, 0.690, 1.0},
            {0.150, 0.060, 1.0}
        };
        cmsFloat64Number srgb_params[5] = {2.4, 1.0 / 1.055, 0.055 / 1.055, 1.0 / 12.92, 0.04045};
        cmsToneCurve *tc = cmsBuildParametricToneCurve(NULL, 4, srgb_params);
        cmsToneCurve *curves[3] = {tc, tc, tc};
        cmsHPROFILE prof = cmsCreateRGBProfile(&d65, &p3, curves);
        cmsFreeToneCurve(tc);
        return prof;
    }
    if (target_cs == PC_CS_ADOBE_RGB) {
        cmsCIExyY d65 = {0.3127, 0.3290, 1.0};
        cmsCIExyYTRIPLE ad = {
            {0.6400, 0.3300, 1.0},
            {0.2100, 0.7100, 1.0},
            {0.1500, 0.0600, 1.0}
        };
        cmsToneCurve *tc = cmsBuildGamma(NULL, 2.19921875);
        cmsToneCurve *curves[3] = {tc, tc, tc};
        cmsHPROFILE prof = cmsCreateRGBProfile(&d65, &ad, curves);
        cmsFreeToneCurve(tc);
        return prof;
    }
    return cmsCreate_sRGBProfile();
}

void pc_icc_convert_from_srgb(float *rgba, int w, int h, int target_cs) {
    if (!rgba || w <= 0 || h <= 0 || target_cs == PC_CS_SRGB) return;
    cmsHPROFILE src_prof = cmsCreate_sRGBProfile();
    cmsHPROFILE dst_prof = pc_create_target_profile(target_cs);
    if (!src_prof || !dst_prof) {
        if (src_prof) cmsCloseProfile(src_prof);
        if (dst_prof) cmsCloseProfile(dst_prof);
        return;
    }
    cmsHTRANSFORM xform = cmsCreateTransform(src_prof, TYPE_RGBA_FLT, dst_prof, TYPE_RGBA_FLT,
                                            INTENT_PERCEPTUAL, PC_ICC_FLAGS);
    if (xform) {
        pc_icc_rows_ctx_t c = { xform, rgba, w };
        pc_parallel_rows(h, pc_icc_rows, &c);
        cmsDeleteTransform(xform);
    }
    cmsCloseProfile(dst_prof);
    cmsCloseProfile(src_prof);
}

/* Serialized ICC profile of an export color space (malloc'ed) */
static unsigned char *pc_icc_profile_bytes(int target_cs, unsigned int *out_len) {
    *out_len = 0;
    cmsHPROFILE prof = pc_create_target_profile(target_cs);
    if (!prof) return NULL;
    const wchar_t *name = target_cs == PC_CS_DISPLAY_P3 ? L"Display P3"
                        : target_cs == PC_CS_ADOBE_RGB ? L"Adobe RGB (1998) compatible" : L"sRGB";
    cmsMLU *mlu = cmsMLUalloc(NULL, 1);
    if (mlu) {
        cmsMLUsetWide(mlu, "en", "US", name);
        cmsWriteTag(prof, cmsSigProfileDescriptionTag, mlu);
        cmsMLUfree(mlu);
    }
    cmsUInt32Number len = 0;
    unsigned char *buf = NULL;
    if (cmsSaveProfileToMem(prof, NULL, &len) && len > 0) {
        buf = (unsigned char *)malloc(len);
        if (buf && !cmsSaveProfileToMem(prof, buf, &len)) {
            free(buf);
            buf = NULL;
        }
    }
    cmsCloseProfile(prof);
    if (buf) *out_len = len;
    return buf;
}

/* ============================================================================
 * EXIF writer: little-endian TIFF block (IFD0 + Exif IFD + GPS IFD)
 * ============================================================================ */

typedef struct {
    uint8_t *b;
    size_t len, cap;
} pc_exif_buf_t;

static void pc_eb_u16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void pc_eb_u32(uint8_t *p, uint32_t v) { pc_eb_u16(p, v); pc_eb_u16(p + 2, v >> 16); }

static size_t pc_eb_alloc(pc_exif_buf_t *e, size_t n) {
    size_t at = (e->len + 1) & ~(size_t)1;
    if (at + n > e->cap) return 0;
    e->len = at + n;
    return at;
}

typedef struct {
    size_t base; /* offset of the entry count */
    int count;
} pc_eb_ifd_t;

static uint8_t *pc_eb_entry(pc_exif_buf_t *e, pc_eb_ifd_t *d, int tag, int type, uint32_t cnt) {
    uint8_t *p = e->b + d->base + 2 + (size_t)d->count * 12;
    d->count++;
    pc_eb_u16(e->b + d->base, (uint32_t)d->count);
    pc_eb_u16(p, (uint32_t)tag);
    pc_eb_u16(p + 2, (uint32_t)type);
    pc_eb_u32(p + 4, cnt);
    return p + 8;
}

static void pc_eb_ascii(pc_exif_buf_t *e, pc_eb_ifd_t *d, int tag, const char *str) {
    size_t n = str ? strlen(str) : 0;
    if (n == 0) return;
    n++;
    if (n <= 4) {
        memcpy(pc_eb_entry(e, d, tag, 2, (uint32_t)n), str, n);
        return;
    }
    size_t at = pc_eb_alloc(e, n);
    if (!at) return;
    memcpy(e->b + at, str, n);
    pc_eb_u32(pc_eb_entry(e, d, tag, 2, (uint32_t)n), (uint32_t)at);
}

static void pc_eb_rationals(pc_exif_buf_t *e, pc_eb_ifd_t *d, int tag, const uint32_t (*v)[2], int n) {
    size_t at = pc_eb_alloc(e, (size_t)n * 8);
    if (!at) return;
    for (int i = 0; i < n; i++) {
        pc_eb_u32(e->b + at + (size_t)i * 8, v[i][0]);
        pc_eb_u32(e->b + at + (size_t)i * 8 + 4, v[i][1]);
    }
    pc_eb_u32(pc_eb_entry(e, d, tag, 5, (uint32_t)n), (uint32_t)at);
}

static void pc_exposure_rational(double t, uint32_t out[2]) {
    if (t > 0.0 && t < 0.5) {
        double inv = 1.0 / t;
        double r = round(inv);
        if (fabs(inv - r) < 0.02 * inv) { out[0] = 1; out[1] = (uint32_t)r; return; }
    }
    out[0] = (uint32_t)llround(t * 10000.0);
    out[1] = 10000;
}

/* "YYYY-MM-DD HH:MM:SS" (catalog form) -> "YYYY:MM:DD HH:MM:SS" (EXIF form); 0 if not a date */
static int pc_exif_date(const char *src, char out[20]) {
    int y, mo, d, h = 0, mi = 0, se = 0;
    if (!src || sscanf(src, "%4d%*1[-:]%2d%*1[-:]%2d%*1[ T]%2d:%2d:%2d", &y, &mo, &d, &h, &mi, &se) < 3) return 0;
    if (y < 1000 || y > 9999 || mo < 1 || mo > 12 || d < 1 || d > 31 ||
        h < 0 || h > 23 || mi < 0 || mi > 59 || se < 0 || se > 60) return 0;
    snprintf(out, 20, "%04d:%02d:%02d %02d:%02d:%02d", y, mo, d, h, mi, se);
    return 1;
}

static void pc_gps_dms(double v, uint32_t out[3][2]) {
    uint64_t total = (uint64_t)llround(fabs(v) * 3600.0 * 10000.0);
    out[0][0] = (uint32_t)(total / 36000000ULL); out[0][1] = 1;
    out[1][0] = (uint32_t)((total / 600000ULL) % 60ULL); out[1][1] = 1;
    out[2][0] = (uint32_t)(total % 600000ULL); out[2][1] = 10000;
}

static uint8_t *pc_build_exif_tiff(const pc_exif_t *ex, size_t *out_len) {
    *out_len = 0;
    if (!ex) return NULL;
    pc_exif_buf_t e = { (uint8_t *)calloc(1, 4096), 8, 4096 };
    if (!e.b) return NULL;
    memcpy(e.b, "II\x2A\0\x08\0\0\0", 8);

    /* Tags inside each IFD must be ascending. Room for the maximum number of entries is reserved up front. */
    pc_eb_ifd_t ifd0 = { pc_eb_alloc(&e, 2 + 8 * 12 + 4), 0 };
    pc_eb_ascii(&e, &ifd0, 0x010F, ex->camera_make);
    pc_eb_ascii(&e, &ifd0, 0x0110, ex->camera_model);
    pc_eb_u16(pc_eb_entry(&e, &ifd0, 0x0112, 3, 1), 1); /* pixels are already upright */
    pc_eb_ascii(&e, &ifd0, 0x0131, "PhotoCat");
    char date[20];
    int has_date = pc_exif_date(ex->date_taken, date);

    pc_eb_ifd_t sub = { pc_eb_alloc(&e, 2 + 8 * 12 + 4), 0 };
    pc_eb_u32(pc_eb_entry(&e, &ifd0, 0x8769, 4, 1), (uint32_t)sub.base);
    uint32_t r[3][2];
    if (ex->exposure_time > 0.0 && ex->exposure_time < 100000.0) {
        pc_exposure_rational(ex->exposure_time, r[0]);
        pc_eb_rationals(&e, &sub, 0x829A, (const uint32_t (*)[2])r, 1);
    }
    if (ex->aperture > 0.0 && ex->aperture < 1000.0) {
        r[0][0] = (uint32_t)llround(ex->aperture * 100.0); r[0][1] = 100;
        pc_eb_rationals(&e, &sub, 0x829D, (const uint32_t (*)[2])r, 1);
    }
    if (ex->iso > 0 && ex->iso <= 65535) pc_eb_u16(pc_eb_entry(&e, &sub, 0x8827, 3, 1), (uint32_t)ex->iso);
    memcpy(pc_eb_entry(&e, &sub, 0x9000, 7, 4), "0232", 4);
    if (has_date) pc_eb_ascii(&e, &sub, 0x9003, date);
    if (ex->focal_length > 0.0 && ex->focal_length < 100000.0) {
        r[0][0] = (uint32_t)llround(ex->focal_length * 100.0); r[0][1] = 100;
        pc_eb_rationals(&e, &sub, 0x920A, (const uint32_t (*)[2])r, 1);
    }
    pc_eb_ascii(&e, &sub, 0xA434, ex->lens_model);

    if (ex->has_gps) {
        pc_eb_ifd_t gps = { pc_eb_alloc(&e, 2 + 5 * 12 + 4), 0 };
        pc_eb_u32(pc_eb_entry(&e, &ifd0, 0x8825, 4, 1), (uint32_t)gps.base);
        memcpy(pc_eb_entry(&e, &gps, 0x0000, 1, 4), "\x02\x03\0\0", 4);
        pc_eb_ascii(&e, &gps, 0x0001, ex->gps_lat < 0.0 ? "S" : "N");
        pc_gps_dms(ex->gps_lat, r);
        pc_eb_rationals(&e, &gps, 0x0002, (const uint32_t (*)[2])r, 3);
        pc_eb_ascii(&e, &gps, 0x0003, ex->gps_lon < 0.0 ? "W" : "E");
        pc_gps_dms(ex->gps_lon, r);
        pc_eb_rationals(&e, &gps, 0x0004, (const uint32_t (*)[2])r, 3);
    }
    *out_len = e.len;
    return e.b;
}

/* Metadata embedded into an exported file; any part may be absent */
typedef struct {
    const unsigned char *icc;
    unsigned int icc_len;
    const uint8_t *exif_tiff; /* TIFF block without the "Exif\0\0" prefix */
    size_t exif_len;
    const pc_exif_t *exif;
} pc_file_meta_t;

static int pc_image_is_opaque(const pc_image_t *img) {
    size_t n = (size_t)img->width * (size_t)img->height;
    for (size_t i = 0; i < n; i++) {
        if (img->pixels[i * 4 + 3] < 0.9999f) return 0;
    }
    return 1;
}

/* ============================================================================
 * EXIF Orientation Transform (1..8)
 * ============================================================================ */

void pc_apply_orientation(pc_image_t **img_ptr, int orientation) {
    if (!img_ptr || !*img_ptr || orientation <= 1 || orientation > 8) return;
    pc_image_t *src = *img_ptr;
    int sw = src->width, sh = src->height;
    int swap = (orientation >= 5 && orientation <= 8);
    int dw = swap ? sh : sw;
    int dh = swap ? sw : sh;

    pc_image_t *dst = NULL;
    if (pc_image_create(dw, dh, &dst) != PC_OK) return;

    for (int sy = 0; sy < sh; sy++) {
        for (int sx = 0; sx < sw; sx++) {
            int dx = sx, dy = sy;
            switch (orientation) {
                case 2: dx = sw - 1 - sx; dy = sy; break;
                case 3: dx = sw - 1 - sx; dy = sh - 1 - sy; break;
                case 4: dx = sx; dy = sh - 1 - sy; break;
                case 5: dx = sy; dy = sx; break;
                case 6: dx = sh - 1 - sy; dy = sx; break;
                case 7: dx = sh - 1 - sy; dy = sw - 1 - sx; break;
                case 8: dx = sy; dy = sw - 1 - sx; break;
                default: break;
            }
            memcpy(dst->pixels + ((size_t)dy * (size_t)dw + (size_t)dx) * 4,
                   src->pixels + ((size_t)sy * (size_t)sw + (size_t)sx) * 4,
                   4 * sizeof(float));
        }
    }

    dst->is_linear = src->is_linear;
    pc_image_free(src);
    *img_ptr = dst;
}

/* ============================================================================
 * Pure-C JPEG EXIF APP1 parser
 * ============================================================================ */

static uint16_t pc_read_u16(const uint8_t *p, int le) {
    return le ? (uint16_t)(p[0] | ((uint16_t)p[1] << 8))
              : (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
}

static uint32_t pc_read_u32(const uint8_t *p, int le) {
    return le ? ((uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24))
              : (((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3]);
}

static double pc_read_rational(const uint8_t *tiff, size_t len, uint32_t off, int le) {
    if ((size_t)off + 8 > len) return 0.0;
    uint32_t num = pc_read_u32(tiff + off, le);
    uint32_t den = pc_read_u32(tiff + off + 4, le);
    if (den == 0) return 0.0;
    return (double)num / (double)den;
}

static void pc_read_ascii(const uint8_t *tiff, size_t len, uint32_t count, uint32_t val_off,
                          const uint8_t *inline_ptr, char *dst, size_t dst_cap) {
    if (!dst || dst_cap == 0) return;
    const uint8_t *src = (count <= 4) ? inline_ptr : ((size_t)val_off + count <= len ? tiff + val_off : NULL);
    if (!src) return;
    size_t n = count < dst_cap - 1 ? count : dst_cap - 1;
    memcpy(dst, src, n);
    dst[n] = '\0';
    /* Trim trailing whitespace */
    while (n > 0 && (dst[n - 1] == ' ' || dst[n - 1] == '\0' || dst[n - 1] == '\r' || dst[n - 1] == '\n')) {
        dst[--n] = '\0';
    }
}

static void pc_parse_gps_ifd(const uint8_t *tiff, size_t len, uint32_t ifd_off, int le, pc_exif_t *exif) {
    if ((size_t)ifd_off + 2 > len) return;
    uint16_t entries = pc_read_u16(tiff + ifd_off, le);
    size_t pos = (size_t)ifd_off + 2;
    char lat_ref = 'N', lon_ref = 'E';
    double lat = 0.0, lon = 0.0;
    int got_lat = 0, got_lon = 0;

    for (uint16_t i = 0; i < entries; i++) {
        if (pos + 12 > len) break;
        const uint8_t *e = tiff + pos;
        uint16_t tag = pc_read_u16(e, le);
        uint16_t type = pc_read_u16(e + 2, le);
        uint32_t count = pc_read_u32(e + 4, le);
        uint32_t val_off = pc_read_u32(e + 8, le);

        if (tag == 0x0001 && type == 2 && count >= 1) {
            char tmp[8] = {0};
            pc_read_ascii(tiff, len, count, val_off, e + 8, tmp, sizeof(tmp));
            if (tmp[0]) lat_ref = tmp[0];
        } else if (tag == 0x0003 && type == 2 && count >= 1) {
            char tmp[8] = {0};
            pc_read_ascii(tiff, len, count, val_off, e + 8, tmp, sizeof(tmp));
            if (tmp[0]) lon_ref = tmp[0];
        } else if ((tag == 0x0002 || tag == 0x0004) && type == 5 && count >= 3) {
            if ((size_t)val_off + 24 <= len) {
                double d = pc_read_rational(tiff, len, val_off, le);
                double m = pc_read_rational(tiff, len, val_off + 8, le);
                double s = pc_read_rational(tiff, len, val_off + 16, le);
                double dec = d + m / 60.0 + s / 3600.0;
                if (tag == 0x0002) { lat = dec; got_lat = 1; }
                else { lon = dec; got_lon = 1; }
            }
        }
        pos += 12;
    }

    if (got_lat && got_lon) {
        if (lat_ref == 'S' || lat_ref == 's') lat = -lat;
        if (lon_ref == 'W' || lon_ref == 'w') lon = -lon;
        if (isfinite(lat) && isfinite(lon) && fabs(lat) <= 90.0 && fabs(lon) <= 180.0 &&
            (fabs(lat) > 1e-6 || fabs(lon) > 1e-6)) {
            exif->has_gps = 1;
            exif->gps_lat = lat;
            exif->gps_lon = lon;
        }
    }
}

static void pc_parse_exif_ifd(const uint8_t *tiff, size_t len, uint32_t ifd_off, int le,
                              pc_exif_t *exif, int depth) {
    if (depth > 2 || (size_t)ifd_off + 2 > len) return;
    uint16_t entries = pc_read_u16(tiff + ifd_off, le);
    size_t pos = (size_t)ifd_off + 2;

    for (uint16_t i = 0; i < entries; i++) {
        if (pos + 12 > len) break;
        const uint8_t *e = tiff + pos;
        uint16_t tag = pc_read_u16(e, le);
        uint16_t type = pc_read_u16(e + 2, le);
        uint32_t count = pc_read_u32(e + 4, le);
        uint32_t val_off = pc_read_u32(e + 8, le);

        switch (tag) {
            case 0x010F: /* Make */
                if (type == 2) pc_read_ascii(tiff, len, count, val_off, e + 8, exif->camera_make, sizeof(exif->camera_make));
                break;
            case 0x0110: /* Model */
                if (type == 2) pc_read_ascii(tiff, len, count, val_off, e + 8, exif->camera_model, sizeof(exif->camera_model));
                break;
            case 0x0112: /* Orientation */
                if (type == 3) exif->orientation = (int)pc_read_u16(e + 8, le);
                break;
            case 0x829A: /* ExposureTime */
                if (type == 5) exif->exposure_time = pc_read_rational(tiff, len, val_off, le);
                break;
            case 0x829D: /* FNumber */
                if (type == 5) exif->aperture = pc_read_rational(tiff, len, val_off, le);
                break;
            case 0x8827: /* ISOSpeedRatings */
                if (type == 3) exif->iso = (int)pc_read_u16(e + 8, le);
                else if (type == 4) exif->iso = (int)val_off;
                break;
            case 0x9003: /* DateTimeOriginal */
                if (type == 2) {
                    pc_read_ascii(tiff, len, count, val_off, e + 8, exif->date_taken, sizeof(exif->date_taken));
                    if (strlen(exif->date_taken) >= 10 && exif->date_taken[4] == ':' && exif->date_taken[7] == ':') {
                        exif->date_taken[4] = '-';
                        exif->date_taken[7] = '-';
                    }
                }
                break;
            case 0x920A: /* FocalLength */
                if (type == 5) exif->focal_length = pc_read_rational(tiff, len, val_off, le);
                break;
            case 0xA434: /* LensModel */
                if (type == 2) pc_read_ascii(tiff, len, count, val_off, e + 8, exif->lens_model, sizeof(exif->lens_model));
                break;
            case 0x8769: /* ExifIFD pointer */
                pc_parse_exif_ifd(tiff, len, val_off, le, exif, depth + 1);
                break;
            case 0x8825: /* GPSInfoIFD pointer */
                pc_parse_gps_ifd(tiff, len, val_off, le, exif);
                break;
            default:
                break;
        }
        pos += 12;
    }
}

static void pc_parse_exif_app1(const uint8_t *data, size_t len, pc_exif_t *exif) {
    if (!data || len < 14 || !exif) return;
    if (memcmp(data, "Exif\0\0", 6) != 0) return;
    const uint8_t *tiff = data + 6;
    size_t tlen = len - 6;

    int le = 0;
    if (tiff[0] == 'I' && tiff[1] == 'I') le = 1;
    else if (tiff[0] == 'M' && tiff[1] == 'M') le = 0;
    else return;

    if (pc_read_u16(tiff + 2, le) != 42) return;
    uint32_t ifd0 = pc_read_u32(tiff + 4, le);
    pc_parse_exif_ifd(tiff, tlen, ifd0, le, exif, 0);
}

/* ============================================================================
 * libjpeg decode (with safe setjmp error manager + ICC extraction)
 * ============================================================================ */

typedef struct {
    struct jpeg_error_mgr pub;
    jmp_buf setjmp_buf;
} pc_jpeg_err_t;

static void pc_jpeg_error_exit(j_common_ptr cinfo) {
    pc_jpeg_err_t *err = (pc_jpeg_err_t *)cinfo->err;
    longjmp(err->setjmp_buf, 1);
}

static pc_status_t pc_extract_jpeg_icc(struct jpeg_decompress_struct *cinfo, unsigned char **out_buf, unsigned int *out_len) {
    *out_buf = NULL;
    *out_len = 0;
    /* Concatenate APP2 ICC_PROFILE chunks */
    unsigned int total_len = 0;
    int num_markers = 0;
    const unsigned char *chunks[256] = {0};
    unsigned int chunk_lens[256] = {0};

    for (jpeg_saved_marker_ptr m = cinfo->marker_list; m != NULL; m = m->next) {
        if (m->marker == JPEG_APP0 + 2 && m->data_length >= 14 &&
            memcmp(m->data, "ICC_PROFILE\0", 12) == 0) {
            int seq = m->data[12];
            int total = m->data[13];
            if (seq >= 1 && seq <= 255 && total >= 1 && total <= 255) {
                chunks[seq - 1] = m->data + 14;
                chunk_lens[seq - 1] = m->data_length - 14;
                total_len += chunk_lens[seq - 1];
                if (total > num_markers) num_markers = total;
            }
        }
    }
    if (num_markers == 0 || total_len == 0) return PC_ERR_UNSUPPORTED;

    unsigned char *buf = (unsigned char *)malloc(total_len);
    if (!buf) return PC_ERR_MEMORY;
    unsigned int off = 0;
    for (int i = 0; i < num_markers; i++) {
        if (!chunks[i]) {
            free(buf);
            return PC_ERR_DECODE;
        }
        memcpy(buf + off, chunks[i], chunk_lens[i]);
        off += chunk_lens[i];
    }
    *out_buf = buf;
    *out_len = off;
    return PC_OK;
}

static pc_status_t pc_decode_jpeg_common(struct jpeg_decompress_struct *cinfo,
                                         pc_exif_t *opt_exif,
                                         int max_dim,
                                         int *out_orientation_applied,
                                         pc_image_t **out_img) {
    jpeg_save_markers(cinfo, JPEG_APP0 + 1, 0xFFFF);
    jpeg_save_markers(cinfo, JPEG_APP0 + 2, 0xFFFF);

    if (out_orientation_applied) *out_orientation_applied = 0;

    if (jpeg_read_header(cinfo, TRUE) != JPEG_HEADER_OK) {
        return PC_ERR_DECODE;
    }

    int orientation = 1;
    if (opt_exif) {
        for (jpeg_saved_marker_ptr m = cinfo->marker_list; m != NULL; m = m->next) {
            if (m->marker == JPEG_APP0 + 1) {
                pc_parse_exif_app1(m->data, m->data_length, opt_exif);
            }
        }
        if (opt_exif->orientation >= 1 && opt_exif->orientation <= 8) {
            orientation = opt_exif->orientation;
        }
    } else {
        pc_exif_t tmp_exif;
        memset(&tmp_exif, 0, sizeof(tmp_exif));
        for (jpeg_saved_marker_ptr m = cinfo->marker_list; m != NULL; m = m->next) {
            if (m->marker == JPEG_APP0 + 1) {
                pc_parse_exif_app1(m->data, m->data_length, &tmp_exif);
            }
        }
        if (tmp_exif.orientation >= 1 && tmp_exif.orientation <= 8) {
            orientation = tmp_exif.orientation;
        }
    }

    if (!out_img) {
        if (opt_exif) {
            opt_exif->width = (int)cinfo->image_width;
            opt_exif->height = (int)cinfo->image_height;
            if (orientation >= 5 && orientation <= 8) {
                int t = opt_exif->width;
                opt_exif->width = opt_exif->height;
                opt_exif->height = t;
            }
        }
        return PC_OK;
    }

    /* Use libjpeg-turbo DCT downscaling when decoding thumbnails/proxies */
    if (max_dim > 0) {
        unsigned int longest = cinfo->image_width > cinfo->image_height ? cinfo->image_width : cinfo->image_height;
        unsigned int target = (unsigned int)max_dim;
        unsigned int denom = 1;
        if (longest / 8 >= target) denom = 8;
        else if (longest / 4 >= target) denom = 4;
        else if (longest / 2 >= target) denom = 2;
        cinfo->scale_num = 1;
        cinfo->scale_denom = denom;
    }

    cinfo->out_color_space = JCS_RGB;
    jpeg_start_decompress(cinfo);

    int w = (int)cinfo->output_width;
    int h = (int)cinfo->output_height;
    int row_stride = w * 3;

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create(w, h, &img);
    if (st != PC_OK) {
        jpeg_abort_decompress(cinfo);
        return st;
    }

    JSAMPROW row_buf = (JSAMPROW)malloc((size_t)row_stride);
    if (!row_buf) {
        pc_image_free(img);
        jpeg_abort_decompress(cinfo);
        return PC_ERR_MEMORY;
    }

    const float inv = 1.0f / 255.0f;
    while (cinfo->output_scanline < cinfo->output_height) {
        int y = (int)cinfo->output_scanline;
        jpeg_read_scanlines(cinfo, &row_buf, 1);
        float *dst = img->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            dst[x * 4 + 0] = (float)row_buf[x * 3 + 0] * inv;
            dst[x * 4 + 1] = (float)row_buf[x * 3 + 1] * inv;
            dst[x * 4 + 2] = (float)row_buf[x * 3 + 2] * inv;
            dst[x * 4 + 3] = 1.0f;
        }
    }
    free(row_buf);

    /* Skip expensive full-image ICC transform for small thumbnails */
    if (!(max_dim > 0 && max_dim <= 400)) {
        unsigned char *icc = NULL;
        unsigned int icc_len = 0;
        if (pc_extract_jpeg_icc(cinfo, &icc, &icc_len) == PC_OK) {
            pc_icc_apply_to_srgb(img->pixels, w, h, icc, icc_len);
            free(icc);
        }
    }

    jpeg_finish_decompress(cinfo);

    if (orientation > 1) {
        pc_apply_orientation(&img, orientation);
        if (out_orientation_applied) *out_orientation_applied = 1;
    }
    *out_img = img;
    return PC_OK;
}

pc_status_t pc_decode_jpeg_mem_scaled(const unsigned char *buf, size_t len, int max_dim, int *out_oriented, pc_image_t **out_img) {
    if (!buf || len == 0 || !out_img) return PC_ERR_INVALID_ARG;
    *out_img = NULL;

    struct jpeg_decompress_struct cinfo;
    pc_jpeg_err_t jerr;
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pc_jpeg_error_exit;

    if (setjmp(jerr.setjmp_buf)) {
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_DECODE;
    }

    jpeg_create_decompress(&cinfo);
    jpeg_mem_src(&cinfo, (const unsigned char *)buf, (unsigned long)len);
    pc_status_t st = pc_decode_jpeg_common(&cinfo, NULL, max_dim, out_oriented, out_img);
    jpeg_destroy_decompress(&cinfo);
    return st;
}

pc_status_t pc_decode_jpeg_mem(const unsigned char *buf, size_t len, pc_image_t **out_img) {
    return pc_decode_jpeg_mem_scaled(buf, len, 0, NULL, out_img);
}

static pc_status_t pc_load_jpeg_file(const char *path, pc_exif_t *opt_exif, int max_dim, pc_image_t **out_img) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return PC_ERR_IO;

    struct jpeg_decompress_struct cinfo;
    pc_jpeg_err_t jerr;
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pc_jpeg_error_exit;

    if (setjmp(jerr.setjmp_buf)) {
        jpeg_destroy_decompress(&cinfo);
        fclose(fp);
        return PC_ERR_DECODE;
    }

    jpeg_create_decompress(&cinfo);
    jpeg_stdio_src(&cinfo, fp);
    pc_status_t st = pc_decode_jpeg_common(&cinfo, opt_exif, max_dim, NULL, out_img);
    jpeg_destroy_decompress(&cinfo);
    fclose(fp);
    return st;
}

static pc_status_t pc_encode_jpeg_meta(const pc_image_t *img, const char *path, int quality, const pc_file_meta_t *meta) {
    if (!img || !img->pixels || !path) return PC_ERR_INVALID_ARG;
    FILE *fp = fopen(path, "wb");
    if (!fp) return PC_ERR_IO;

    struct jpeg_compress_struct cinfo;
    pc_jpeg_err_t jerr;
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pc_jpeg_error_exit;

    if (setjmp(jerr.setjmp_buf)) {
        jpeg_destroy_compress(&cinfo);
        fclose(fp);
        return PC_ERR_ENCODE;
    }

    jpeg_create_compress(&cinfo);
    jpeg_stdio_dest(&cinfo, fp);

    cinfo.image_width = (JDIMENSION)img->width;
    cinfo.image_height = (JDIMENSION)img->height;
    cinfo.input_components = 3;
    cinfo.in_color_space = JCS_RGB;

    jpeg_set_defaults(&cinfo);
    jpeg_set_quality(&cinfo, pc_clampi(quality, 1, 100), TRUE);
    jpeg_start_compress(&cinfo, TRUE);
    if (meta && meta->exif_tiff && meta->exif_len + 6 <= 65533) {
        jpeg_write_m_header(&cinfo, JPEG_APP0 + 1, (unsigned int)(meta->exif_len + 6));
        for (int i = 0; i < 6; i++) jpeg_write_m_byte(&cinfo, "Exif\0\0"[i]);
        for (size_t i = 0; i < meta->exif_len; i++) jpeg_write_m_byte(&cinfo, meta->exif_tiff[i]);
    }
    if (meta && meta->icc && meta->icc_len > 0) jpeg_write_icc_profile(&cinfo, meta->icc, meta->icc_len);

    unsigned char *row = (unsigned char *)malloc((size_t)img->width * 3);
    if (!row) {
        jpeg_destroy_compress(&cinfo);
        fclose(fp);
        return PC_ERR_MEMORY;
    }

    for (int y = 0; y < img->height; y++) {
        const float *s = img->pixels + (size_t)y * (size_t)img->width * 4;
        for (int x = 0; x < img->width; x++) {
            row[x * 3 + 0] = (unsigned char)(pc_clampf(s[x * 4 + 0], 0.0f, 1.0f) * 255.0f + 0.5f);
            row[x * 3 + 1] = (unsigned char)(pc_clampf(s[x * 4 + 1], 0.0f, 1.0f) * 255.0f + 0.5f);
            row[x * 3 + 2] = (unsigned char)(pc_clampf(s[x * 4 + 2], 0.0f, 1.0f) * 255.0f + 0.5f);
        }
        JSAMPROW rp = row;
        jpeg_write_scanlines(&cinfo, &rp, 1);
    }

    free(row);
    jpeg_finish_compress(&cinfo);
    jpeg_destroy_compress(&cinfo);
    return fclose(fp) == 0 ? PC_OK : PC_ERR_IO;
}

pc_status_t pc_encode_jpeg_file(const pc_image_t *img, const char *path, int quality) {
    return pc_encode_jpeg_meta(img, path, quality, NULL);
}

/* ============================================================================
 * libpng decode & encode (8/16-bit + ICC profile)
 * ============================================================================ */

static pc_status_t pc_load_png_file(const char *path, pc_exif_t *opt_exif, pc_image_t **out_img) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return PC_ERR_IO;

    png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png) { fclose(fp); return PC_ERR_MEMORY; }
    png_infop info = png_create_info_struct(png);
    if (!info) { png_destroy_read_struct(&png, NULL, NULL); fclose(fp); return PC_ERR_MEMORY; }

    if (setjmp(png_jmpbuf(png))) {
        png_destroy_read_struct(&png, &info, NULL);
        fclose(fp);
        return PC_ERR_DECODE;
    }

    png_init_io(png, fp);
    png_read_info(png, info);

    int w = (int)png_get_image_width(png, info);
    int h = (int)png_get_image_height(png, info);
    int bit_depth = png_get_bit_depth(png, info);
    int color_type = png_get_color_type(png, info);

    if (!out_img) {
        if (opt_exif) { opt_exif->width = w; opt_exif->height = h; }
        png_destroy_read_struct(&png, &info, NULL);
        fclose(fp);
        return PC_OK;
    }

    if (color_type == PNG_COLOR_TYPE_PALETTE) png_set_palette_to_rgb(png);
    if (color_type == PNG_COLOR_TYPE_GRAY && bit_depth < 8) png_set_expand_gray_1_2_4_to_8(png);
    if (png_get_valid(png, info, PNG_INFO_tRNS)) png_set_tRNS_to_alpha(png);
    if (color_type == PNG_COLOR_TYPE_GRAY || color_type == PNG_COLOR_TYPE_GRAY_ALPHA) png_set_gray_to_rgb(png);
    if (!(color_type & PNG_COLOR_MASK_ALPHA)) png_set_filler(png, 0xFFFF, PNG_FILLER_AFTER);
    if (bit_depth == 16) png_set_swap(png);

    png_read_update_info(png, info);
    int final_depth = png_get_bit_depth(png, info);
    size_t rowbytes = png_get_rowbytes(png, info);

    pc_image_t *img = NULL;
    if (pc_image_create(w, h, &img) != PC_OK) {
        png_destroy_read_struct(&png, &info, NULL);
        fclose(fp);
        return PC_ERR_MEMORY;
    }

    png_bytep row = (png_bytep)malloc(rowbytes);
    if (!row) {
        pc_image_free(img);
        png_destroy_read_struct(&png, &info, NULL);
        fclose(fp);
        return PC_ERR_MEMORY;
    }

    for (int y = 0; y < h; y++) {
        png_read_row(png, row, NULL);
        float *dst = img->pixels + (size_t)y * (size_t)w * 4;
        if (final_depth == 16) {
            const uint16_t *s16 = (const uint16_t *)row;
            const float inv = 1.0f / 65535.0f;
            for (int x = 0; x < w * 4; x++) dst[x] = (float)s16[x] * inv;
        } else {
            const uint8_t *s8 = (const uint8_t *)row;
            const float inv = 1.0f / 255.0f;
            for (int x = 0; x < w * 4; x++) dst[x] = (float)s8[x] * inv;
        }
    }
    free(row);

    png_charp icc_name = NULL;
    int comp_type = 0;
    png_bytep icc_data = NULL;
    png_uint_32 icc_len = 0;
    if (png_get_iCCP(png, info, &icc_name, &comp_type, &icc_data, &icc_len) == PNG_INFO_iCCP) {
        pc_icc_apply_to_srgb(img->pixels, w, h, icc_data, (size_t)icc_len);
    }

    png_read_end(png, NULL);
    png_destroy_read_struct(&png, &info, NULL);
    fclose(fp);
    *out_img = img;
    return PC_OK;
}

static pc_status_t pc_encode_png_file(const pc_image_t *img, const char *path, int bit_depth, const pc_file_meta_t *meta) {
    FILE *fp = fopen(path, "wb");
    if (!fp) return PC_ERR_IO;

    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png) { fclose(fp); return PC_ERR_MEMORY; }
    png_infop info = png_create_info_struct(png);
    if (!info) { png_destroy_write_struct(&png, NULL); fclose(fp); return PC_ERR_MEMORY; }

    if (setjmp(png_jmpbuf(png))) {
        png_destroy_write_struct(&png, &info);
        fclose(fp);
        return PC_ERR_ENCODE;
    }

    int bd = (bit_depth == 16) ? 16 : 8;
    int ch = pc_image_is_opaque(img) ? 3 : 4;
    png_init_io(png, fp);
    /* Photos gain ~1% from higher levels and the adaptive filter search, at 5-10x the time */
    png_set_compression_level(png, 2);
    png_set_filter(png, PNG_FILTER_TYPE_BASE, bd == 16 ? PNG_FILTER_UP : PNG_FILTER_SUB);
    png_set_IHDR(png, info, (png_uint_32)img->width, (png_uint_32)img->height,
                 bd, ch == 3 ? PNG_COLOR_TYPE_RGB : PNG_COLOR_TYPE_RGBA, PNG_INTERLACE_NONE,
                 PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    if (meta && meta->icc && meta->icc_len > 0) {
        png_set_iCCP(png, info, "ICC Profile", PNG_COMPRESSION_TYPE_BASE, meta->icc, meta->icc_len);
    }
    if (meta && meta->exif_tiff && meta->exif_len > 0) {
        png_set_eXIf_1(png, info, (png_uint_32)meta->exif_len, (png_bytep)meta->exif_tiff);
    }
    png_write_info(png, info);

    size_t rowbytes = (size_t)img->width * (size_t)ch * (size_t)(bd == 16 ? 2 : 1);
    png_bytep row = (png_bytep)malloc(rowbytes);
    if (!row) {
        png_destroy_write_struct(&png, &info);
        fclose(fp);
        return PC_ERR_MEMORY;
    }

    for (int y = 0; y < img->height; y++) {
        const float *s = img->pixels + (size_t)y * (size_t)img->width * 4;
        uint8_t *d = row;
        for (int x = 0; x < img->width; x++) {
            for (int k = 0; k < ch; k++) {
                float f = pc_clampf(s[x * 4 + k], 0.0f, 1.0f);
                if (bd == 16) {
                    uint16_t v = (uint16_t)(f * 65535.0f + 0.5f);
                    *d++ = (uint8_t)(v >> 8); /* PNG stores 16-bit samples big-endian */
                    *d++ = (uint8_t)(v & 0xFF);
                } else {
                    *d++ = (uint8_t)(f * 255.0f + 0.5f);
                }
            }
        }
        png_write_row(png, row);
    }

    free(row);
    png_write_end(png, NULL);
    png_destroy_write_struct(&png, &info);
    return fclose(fp) == 0 ? PC_OK : PC_ERR_IO;
}

/* ============================================================================
 * libtiff decode & encode
 * ============================================================================ */

static pc_status_t pc_load_tiff_file(const char *path, pc_exif_t *opt_exif, pc_image_t **out_img) {
    TIFF *tif = TIFFOpen(path, "r");
    if (!tif) return PC_ERR_DECODE;

    uint32_t w = 0, h = 0;
    TIFFGetField(tif, TIFFTAG_IMAGEWIDTH, &w);
    TIFFGetField(tif, TIFFTAG_IMAGELENGTH, &h);

    if (opt_exif) {
        opt_exif->width = (int)w;
        opt_exif->height = (int)h;
        char *str = NULL;
        if (TIFFGetField(tif, TIFFTAG_MAKE, &str) && str) pc_copy_str(opt_exif->camera_make, sizeof(opt_exif->camera_make), str);
        if (TIFFGetField(tif, TIFFTAG_MODEL, &str) && str) pc_copy_str(opt_exif->camera_model, sizeof(opt_exif->camera_model), str);
    }

    if (!out_img) {
        TIFFClose(tif);
        return (w > 0 && h > 0) ? PC_OK : PC_ERR_DECODE;
    }

    if (w == 0 || h == 0) {
        TIFFClose(tif);
        return PC_ERR_DECODE;
    }

    size_t n = (size_t)w * (size_t)h;
    uint32_t *raster = (uint32_t *)malloc(n * sizeof(uint32_t));
    if (!raster) {
        TIFFClose(tif);
        return PC_ERR_MEMORY;
    }

    if (!TIFFReadRGBAImageOriented(tif, w, h, raster, ORIENTATION_TOPLEFT, 0)) {
        free(raster);
        TIFFClose(tif);
        return PC_ERR_DECODE;
    }

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create((int)w, (int)h, &img);
    if (st != PC_OK) {
        free(raster);
        TIFFClose(tif);
        return st;
    }

    const float inv = 1.0f / 255.0f;
    for (size_t i = 0; i < n; i++) {
        uint32_t px = raster[i];
        img->pixels[i * 4 + 0] = (float)TIFFGetR(px) * inv;
        img->pixels[i * 4 + 1] = (float)TIFFGetG(px) * inv;
        img->pixels[i * 4 + 2] = (float)TIFFGetB(px) * inv;
        img->pixels[i * 4 + 3] = (float)TIFFGetA(px) * inv;
    }

    free(raster);
    uint32_t icc_len = 0;
    void *icc_data = NULL;
    if (TIFFGetField(tif, TIFFTAG_ICCPROFILE, &icc_len, &icc_data) && icc_data && icc_len > 0) {
        pc_icc_apply_to_srgb(img->pixels, (int)w, (int)h, icc_data, (size_t)icc_len);
    }
    TIFFClose(tif);
    *out_img = img;
    return PC_OK;
}

/* Strips are deflated in parallel, then written in order */
typedef struct {
    const pc_image_t *img;
    int bd, ch, rps;
    int first;       /* strip number of out[0] */
    uint8_t **out;   /* stays NULL for a strip that failed */
    uLongf *out_len;
} pc_tiff_strips_ctx_t;

static void pc_tiff_strip(pc_tiff_strips_ctx_t *c, int slot) {
    int w = c->img->width, h = c->img->height, ch = c->ch;
    int y0 = (c->first + slot) * c->rps;
    int y1 = y0 + c->rps < h ? y0 + c->rps : h;
    size_t bps = c->bd == 16 ? 2 : 1;
    size_t rowbytes = (size_t)w * (size_t)ch * bps;
    size_t raw_len = rowbytes * (size_t)(y1 - y0);
    uint8_t *raw = (uint8_t *)malloc(raw_len);
    uLongf cap = compressBound((uLong)raw_len);
    uint8_t *out = (uint8_t *)malloc(cap);
    if (!raw || !out) { free(raw); free(out); return; }
    for (int y = y0; y < y1; y++) {
        const float *s = c->img->pixels + (size_t)y * (size_t)w * 4;
        uint8_t *row = raw + (size_t)(y - y0) * rowbytes;
        /* Horizontal differencing (PREDICTOR_HORIZONTAL) */
        uint32_t prev[4] = {0, 0, 0, 0};
        for (int x = 0; x < w; x++) {
            for (int k = 0; k < ch; k++) {
                float f = pc_clampf(s[x * 4 + k], 0.0f, 1.0f);
                size_t i = (size_t)x * (size_t)ch + (size_t)k;
                if (c->bd == 16) {
                    uint32_t v = (uint32_t)(f * 65535.0f + 0.5f);
                    ((uint16_t *)row)[i] = (uint16_t)(v - prev[k]);
                    prev[k] = v;
                } else {
                    uint32_t v = (uint32_t)(f * 255.0f + 0.5f);
                    row[i] = (uint8_t)(v - prev[k]);
                    prev[k] = v;
                }
            }
        }
    }
    if (compress2(out, &cap, raw, (uLong)raw_len, 3) == Z_OK) {
        c->out[slot] = out;
        c->out_len[slot] = cap;
    } else {
        free(out);
    }
    free(raw);
}

/* pc_parallel_rows runs short ranges on one thread, so each strip is presented as many "rows" */
#define PC_TIFF_STRIP_UNITS 12
static void pc_tiff_strip_units(int u0, int u1, void *arg) {
    pc_tiff_strips_ctx_t *c = (pc_tiff_strips_ctx_t *)arg;
    for (int u = u0; u < u1; u++) {
        if (u % PC_TIFF_STRIP_UNITS == 0) pc_tiff_strip(c, u / PC_TIFF_STRIP_UNITS);
    }
}

static void pc_tiff_set_exif(TIFF *tif, const pc_exif_t *ex) {
    char date[20];
    uint64_t exif_off = 0, gps_off = 0;
    /* The main directory goes first in the file; it is rewritten at the end with the two offsets */
    if (!TIFFWriteDirectory(tif)) return;

    TIFFCreateEXIFDirectory(tif);
    if (pc_exif_date(ex->date_taken, date)) TIFFSetField(tif, EXIFTAG_DATETIMEORIGINAL, date);
    if (ex->exposure_time > 0.0) TIFFSetField(tif, EXIFTAG_EXPOSURETIME, ex->exposure_time);
    if (ex->aperture > 0.0) TIFFSetField(tif, EXIFTAG_FNUMBER, ex->aperture);
    if (ex->focal_length > 0.0) TIFFSetField(tif, EXIFTAG_FOCALLENGTH, ex->focal_length);
    if (ex->iso > 0 && ex->iso <= 65535) {
        uint16_t iso = (uint16_t)ex->iso;
        TIFFSetField(tif, EXIFTAG_ISOSPEEDRATINGS, 1, &iso);
    }
    if (ex->lens_model[0]) TIFFSetField(tif, EXIFTAG_LENSMODEL, ex->lens_model);
    TIFFWriteCustomDirectory(tif, &exif_off);

    if (ex->has_gps) {
        TIFFCreateGPSDirectory(tif);
        double lat = fabs(ex->gps_lat), lon = fabs(ex->gps_lon);
        double dlat[3] = { floor(lat), floor(fmod(lat * 60.0, 60.0)), fmod(lat * 3600.0, 60.0) };
        double dlon[3] = { floor(lon), floor(fmod(lon * 60.0, 60.0)), fmod(lon * 3600.0, 60.0) };
        TIFFSetField(tif, GPSTAG_VERSIONID, "\2\3\0\0");
        TIFFSetField(tif, GPSTAG_LATITUDEREF, ex->gps_lat < 0.0 ? "S" : "N");
        TIFFSetField(tif, GPSTAG_LATITUDE, dlat);
        TIFFSetField(tif, GPSTAG_LONGITUDEREF, ex->gps_lon < 0.0 ? "W" : "E");
        TIFFSetField(tif, GPSTAG_LONGITUDE, dlon);
        TIFFWriteCustomDirectory(tif, &gps_off);
    }

    if (TIFFSetDirectory(tif, 0)) {
        if (exif_off) TIFFSetField(tif, TIFFTAG_EXIFIFD, exif_off);
        if (gps_off) TIFFSetField(tif, TIFFTAG_GPSIFD, gps_off);
        TIFFRewriteDirectory(tif);
    }
}

static pc_status_t pc_encode_tiff_file(const pc_image_t *img, const char *path, int bit_depth, const pc_file_meta_t *meta) {
    TIFF *tif = TIFFOpen(path, "w");
    if (!tif) return PC_ERR_IO;

    int bd = (bit_depth == 16) ? 16 : 8;
    int ch = pc_image_is_opaque(img) ? 3 : 4;
    int rps = 64;
    TIFFSetField(tif, TIFFTAG_IMAGEWIDTH, (uint32_t)img->width);
    TIFFSetField(tif, TIFFTAG_IMAGELENGTH, (uint32_t)img->height);
    TIFFSetField(tif, TIFFTAG_SAMPLESPERPIXEL, ch);
    TIFFSetField(tif, TIFFTAG_BITSPERSAMPLE, bd);
    TIFFSetField(tif, TIFFTAG_ORIENTATION, ORIENTATION_TOPLEFT);
    TIFFSetField(tif, TIFFTAG_PLANARCONFIG, PLANARCONFIG_CONTIG);
    TIFFSetField(tif, TIFFTAG_PHOTOMETRIC, PHOTOMETRIC_RGB);
    TIFFSetField(tif, TIFFTAG_ROWSPERSTRIP, (uint32_t)rps);
    if (ch == 4) {
        uint16_t extra = EXTRASAMPLE_UNASSALPHA;
        TIFFSetField(tif, TIFFTAG_EXTRASAMPLES, 1, &extra);
    }
    TIFFSetField(tif, TIFFTAG_COMPRESSION, COMPRESSION_ADOBE_DEFLATE);
    TIFFSetField(tif, TIFFTAG_PREDICTOR, PREDICTOR_HORIZONTAL);
    if (meta && meta->icc && meta->icc_len > 0) TIFFSetField(tif, TIFFTAG_ICCPROFILE, (uint32_t)meta->icc_len, meta->icc);
    if (meta && meta->exif) {
        TIFFSetField(tif, TIFFTAG_SOFTWARE, "PhotoCat");
        if (meta->exif->camera_make[0]) TIFFSetField(tif, TIFFTAG_MAKE, meta->exif->camera_make);
        if (meta->exif->camera_model[0]) TIFFSetField(tif, TIFFTAG_MODEL, meta->exif->camera_model);
    }

    enum { BATCH = 32 };
    int strips = (img->height + rps - 1) / rps;
    pc_status_t st = PC_OK;
    for (int first = 0; first < strips && st == PC_OK; first += BATCH) {
        uint8_t *out[BATCH] = {0};
        uLongf out_len[BATCH] = {0};
        int cnt = strips - first < BATCH ? strips - first : BATCH;
        pc_tiff_strips_ctx_t c = { img, bd, ch, rps, first, out, out_len };
        pc_parallel_rows(cnt * PC_TIFF_STRIP_UNITS, pc_tiff_strip_units, &c);
        for (int i = 0; i < cnt; i++) {
            if (st == PC_OK && (!out[i] ||
                TIFFWriteRawStrip(tif, (uint32_t)(first + i), out[i], (tmsize_t)out_len[i]) < 0)) {
                st = PC_ERR_ENCODE;
            }
            free(out[i]);
        }
    }

    if (st == PC_OK && meta && meta->exif) pc_tiff_set_exif(tif, meta->exif);
    TIFFClose(tif);
    return st;
}

/* ============================================================================
 * libheif dynamic loader (HEIC / HEIF / AVIF) with macOS ImageIO fallback
 * ============================================================================ */

typedef struct {
    int attempted;
    int available;
    struct heif_context *(*context_alloc)(void);
    void (*context_free)(struct heif_context *);
    struct heif_error (*context_read_from_file)(struct heif_context *, const char *, const struct heif_reading_options *);
    struct heif_error (*context_get_primary_image_handle)(struct heif_context *, struct heif_image_handle **);
    int (*image_handle_get_width)(const struct heif_image_handle *);
    int (*image_handle_get_height)(const struct heif_image_handle *);
    void (*image_handle_release)(const struct heif_image_handle *);
    struct heif_error (*decode_image)(const struct heif_image_handle *, struct heif_image **, enum heif_colorspace, enum heif_chroma, const struct heif_decoding_options *);
    const uint8_t *(*image_get_plane_readonly)(const struct heif_image *, enum heif_channel, int *);
    void (*image_release)(const struct heif_image *);
    /* Optional: absent symbols only mean the file is treated as sRGB */
    size_t (*get_icc_size)(const struct heif_image_handle *);
    struct heif_error (*get_icc)(const struct heif_image_handle *, void *);
} pc_heif_api_t;

static pc_heif_api_t g_heif = {0};

static int pc_heif_ensure_loaded(void) {
    if (g_heif.attempted) return g_heif.available;
    g_heif.attempted = 1;

    const char *candidates[] = {
        "/opt/homebrew/opt/libheif/lib/libheif.1.dylib",
        "/usr/local/opt/libheif/lib/libheif.1.dylib",
        "libheif.1.dylib",
        "libheif.so.1",
        "libheif.so",
        "libheif-1.dll",
        "libheif.dll",
        NULL
    };
    void *lib = NULL;
    for (int i = 0; candidates[i] && !lib; i++) {
        lib = dlopen(candidates[i], RTLD_LAZY | RTLD_LOCAL);
    }
    if (!lib) return 0;

    #define LOAD_SYM(field, sym) do { \
        void *s = dlsym(lib, sym); \
        if (!s) { dlclose(lib); return 0; } \
        memcpy(&g_heif.field, &s, sizeof(s)); \
    } while (0)

    LOAD_SYM(context_alloc, "heif_context_alloc");
    LOAD_SYM(context_free, "heif_context_free");
    LOAD_SYM(context_read_from_file, "heif_context_read_from_file");
    LOAD_SYM(context_get_primary_image_handle, "heif_context_get_primary_image_handle");
    LOAD_SYM(image_handle_get_width, "heif_image_handle_get_width");
    LOAD_SYM(image_handle_get_height, "heif_image_handle_get_height");
    LOAD_SYM(image_handle_release, "heif_image_handle_release");
    LOAD_SYM(decode_image, "heif_decode_image");
    LOAD_SYM(image_get_plane_readonly, "heif_image_get_plane_readonly");
    LOAD_SYM(image_release, "heif_image_release");
    #undef LOAD_SYM
    void *opt = dlsym(lib, "heif_image_handle_get_raw_color_profile_size");
    memcpy(&g_heif.get_icc_size, &opt, sizeof(opt));
    opt = dlsym(lib, "heif_image_handle_get_raw_color_profile");
    memcpy(&g_heif.get_icc, &opt, sizeof(opt));

    g_heif.available = 1;
    return 1;
}

#ifdef __APPLE__
static pc_status_t pc_load_heif_imageio(const char *path, pc_exif_t *opt_exif, pc_image_t **out_img) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *)path, (CFIndex)strlen(path), false);
    if (!url) return PC_ERR_IO;

    CGImageSourceRef src = CGImageSourceCreateWithURL(url, NULL);
    CFRelease(url);
    if (!src) return PC_ERR_DECODE;

    int w = 0, h = 0;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    if (props) {
        CFNumberRef wnum = (CFNumberRef)CFDictionaryGetValue(props, kCGImagePropertyPixelWidth);
        CFNumberRef hnum = (CFNumberRef)CFDictionaryGetValue(props, kCGImagePropertyPixelHeight);
        if (wnum) CFNumberGetValue(wnum, kCFNumberIntType, &w);
        if (hnum) CFNumberGetValue(hnum, kCFNumberIntType, &h);
        if (opt_exif) {
            CFNumberRef ori = (CFNumberRef)CFDictionaryGetValue(props, kCGImagePropertyOrientation);
            if (ori) CFNumberGetValue(ori, kCFNumberIntType, &opt_exif->orientation);
            CFDictionaryRef gps = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyGPSDictionary);
            if (gps) {
                CFNumberRef latN = (CFNumberRef)CFDictionaryGetValue(gps, kCGImagePropertyGPSLatitude);
                CFNumberRef lonN = (CFNumberRef)CFDictionaryGetValue(gps, kCGImagePropertyGPSLongitude);
                CFStringRef latR = (CFStringRef)CFDictionaryGetValue(gps, kCGImagePropertyGPSLatitudeRef);
                CFStringRef lonR = (CFStringRef)CFDictionaryGetValue(gps, kCGImagePropertyGPSLongitudeRef);
                double lat = 0.0, lon = 0.0;
                if (latN && lonN &&
                    CFNumberGetValue(latN, kCFNumberDoubleType, &lat) &&
                    CFNumberGetValue(lonN, kCFNumberDoubleType, &lon)) {
                    char rbuf[8] = {0};
                    if (latR && CFStringGetCString(latR, rbuf, sizeof(rbuf), kCFStringEncodingUTF8) &&
                        (rbuf[0] == 'S' || rbuf[0] == 's')) lat = -lat;
                    rbuf[0] = '\0';
                    if (lonR && CFStringGetCString(lonR, rbuf, sizeof(rbuf), kCFStringEncodingUTF8) &&
                        (rbuf[0] == 'W' || rbuf[0] == 'w')) lon = -lon;
                    if (isfinite(lat) && isfinite(lon) && fabs(lat) <= 90.0 && fabs(lon) <= 180.0 &&
                        (fabs(lat) > 1e-6 || fabs(lon) > 1e-6)) {
                        opt_exif->has_gps = 1;
                        opt_exif->gps_lat = lat;
                        opt_exif->gps_lon = lon;
                    }
                }
            }
        }
        CFRelease(props);
    }

    if (opt_exif) {
        opt_exif->width = w;
        opt_exif->height = h;
    }

    if (!out_img) {
        CFRelease(src);
        return (w > 0 && h > 0) ? PC_OK : PC_ERR_DECODE;
    }

    CGImageRef cg = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    CFRelease(src);
    if (!cg) return PC_ERR_DECODE;

    w = (int)CGImageGetWidth(cg);
    h = (int)CGImageGetHeight(cg);
    if (w <= 0 || h <= 0) {
        CGImageRelease(cg);
        return PC_ERR_DECODE;
    }

    uint8_t *rgba = (uint8_t *)calloc((size_t)w * (size_t)h * 4, 1);
    if (!rgba) {
        CGImageRelease(cg);
        return PC_ERR_MEMORY;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(
        rgba, (size_t)w, (size_t)h, 8, (size_t)w * 4, cs,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        free(rgba);
        CGImageRelease(cg);
        return PC_ERR_DECODE;
    }

    CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), cg);
    CGContextRelease(ctx);
    CGImageRelease(cg);

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create(w, h, &img);
    if (st == PC_OK) {
        size_t n = (size_t)w * (size_t)h;
        const float inv = 1.0f / 255.0f;
        for (size_t i = 0; i < n; i++) {
            float a = (float)rgba[i * 4 + 3] * inv;
            float r = (float)rgba[i * 4 + 0] * inv;
            float g = (float)rgba[i * 4 + 1] * inv;
            float b = (float)rgba[i * 4 + 2] * inv;
            if (a > 1e-4f && a < 0.999f) {
                r /= a; g /= a; b /= a;
            }
            img->pixels[i * 4 + 0] = pc_clampf(r, 0.0f, 1.0f);
            img->pixels[i * 4 + 1] = pc_clampf(g, 0.0f, 1.0f);
            img->pixels[i * 4 + 2] = pc_clampf(b, 0.0f, 1.0f);
            img->pixels[i * 4 + 3] = a;
        }
        *out_img = img;
    }
    free(rgba);
    return st;
}
#endif

static pc_status_t pc_load_heif_file(const char *path, pc_exif_t *opt_exif, pc_image_t **out_img) {
    if (pc_heif_ensure_loaded()) {
        struct heif_context *ctx = g_heif.context_alloc();
        if (!ctx) return PC_ERR_MEMORY;

        struct heif_error err = g_heif.context_read_from_file(ctx, path, NULL);
        if (err.code != heif_error_Ok) {
            g_heif.context_free(ctx);
            return PC_ERR_DECODE;
        }

        struct heif_image_handle *handle = NULL;
        err = g_heif.context_get_primary_image_handle(ctx, &handle);
        if (err.code != heif_error_Ok || !handle) {
            g_heif.context_free(ctx);
            return PC_ERR_DECODE;
        }

        int w = g_heif.image_handle_get_width(handle);
        int h = g_heif.image_handle_get_height(handle);
        if (opt_exif) {
            opt_exif->width = w;
            opt_exif->height = h;
        }

        if (!out_img) {
            g_heif.image_handle_release(handle);
            g_heif.context_free(ctx);
            return (w > 0 && h > 0) ? PC_OK : PC_ERR_DECODE;
        }

        struct heif_image *himg = NULL;
        err = g_heif.decode_image(handle, &himg, heif_colorspace_RGB, heif_chroma_interleaved_RGBA, NULL);
        if (err.code != heif_error_Ok || !himg) {
            g_heif.image_handle_release(handle);
            g_heif.context_free(ctx);
            return PC_ERR_DECODE;
        }

        int stride = 0;
        const uint8_t *data = g_heif.image_get_plane_readonly(himg, heif_channel_interleaved, &stride);
        if (!data) {
            g_heif.image_release(himg);
            g_heif.image_handle_release(handle);
            g_heif.context_free(ctx);
            return PC_ERR_DECODE;
        }

        pc_image_t *img = NULL;
        pc_status_t st = pc_image_create(w, h, &img);
        if (st == PC_OK) {
            const float inv = 1.0f / 255.0f;
            for (int y = 0; y < h; y++) {
                const uint8_t *srow = data + (size_t)y * (size_t)stride;
                float *drow = img->pixels + (size_t)y * (size_t)w * 4;
                for (int x = 0; x < w * 4; x++) {
                    drow[x] = (float)srow[x] * inv;
                }
            }
            size_t icc_len = (g_heif.get_icc_size && g_heif.get_icc) ? g_heif.get_icc_size(handle) : 0;
            void *icc = icc_len > 0 ? malloc(icc_len) : NULL;
            if (icc && g_heif.get_icc(handle, icc).code == heif_error_Ok) {
                pc_icc_apply_to_srgb(img->pixels, w, h, icc, icc_len);
            }
            free(icc);
            *out_img = img;
        }

        g_heif.image_release(himg);
        g_heif.image_handle_release(handle);
        g_heif.context_free(ctx);
        return st;
    }

#ifdef __APPLE__
    return pc_load_heif_imageio(path, opt_exif, out_img);
#else
    return PC_ERR_UNSUPPORTED;
#endif
}

/* ============================================================================
 * libwebp decode & encode
 * ============================================================================ */

static unsigned char *pc_read_whole_file(const char *path, size_t *out_len) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz <= 0) { fclose(fp); return NULL; }
    unsigned char *buf = (unsigned char *)malloc((size_t)sz);
    if (!buf) { fclose(fp); return NULL; }
    size_t rd = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    if (rd != (size_t)sz) { free(buf); return NULL; }
    *out_len = (size_t)sz;
    return buf;
}

static pc_status_t pc_load_webp_file(const char *path, pc_exif_t *opt_exif, pc_image_t **out_img) {
    size_t len = 0;
    unsigned char *buf = pc_read_whole_file(path, &len);
    if (!buf) return PC_ERR_IO;

    int w = 0, h = 0;
    if (!WebPGetInfo(buf, len, &w, &h)) {
        free(buf);
        return PC_ERR_DECODE;
    }
    if (opt_exif) {
        opt_exif->width = w;
        opt_exif->height = h;
    }
    if (!out_img) {
        free(buf);
        return PC_OK;
    }

    uint8_t *rgba = WebPDecodeRGBA(buf, len, &w, &h);
    if (!rgba) { free(buf); return PC_ERR_DECODE; }

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create(w, h, &img);
    if (st == PC_OK) {
        size_t n = (size_t)w * (size_t)h * 4;
        const float inv = 1.0f / 255.0f;
        for (size_t i = 0; i < n; i++) img->pixels[i] = (float)rgba[i] * inv;
        WebPData file = { buf, len }, icc = { NULL, 0 };
        WebPMux *mux = WebPMuxCreate(&file, 0);
        if (mux) {
            if (WebPMuxGetChunk(mux, "ICCP", &icc) == WEBP_MUX_OK && icc.size > 0) {
                pc_icc_apply_to_srgb(img->pixels, w, h, icc.bytes, icc.size);
            }
            WebPMuxDelete(mux);
        }
        *out_img = img;
    }
    free(buf);
    WebPFree(rgba);
    return st;
}

static pc_status_t pc_encode_webp_file(const pc_image_t *img, const char *path, int quality, const pc_file_meta_t *meta) {
    pc_rgba8_t *u8 = NULL;
    pc_status_t st = pc_image_to_rgba8(img, &u8);
    if (st != PC_OK) return st;

    /* Method 2 makes files of the same size as the default 4 on photos, in half the time */
    WebPConfig cfg;
    WebPPicture pic;
    WebPMemoryWriter mw;
    if (!WebPConfigInit(&cfg) || !WebPPictureInit(&pic)) { pc_rgba8_free(u8); return PC_ERR_ENCODE; }
    cfg.quality = (float)pc_clampi(quality, 1, 100);
    cfg.method = 2;
    cfg.thread_level = 1;
    WebPMemoryWriterInit(&mw);
    pic.width = u8->width;
    pic.height = u8->height;
    pic.writer = WebPMemoryWrite;
    pic.custom_ptr = &mw;
    int ok = WebPPictureImportRGBA(&pic, u8->pixels, u8->width * 4);
    pc_rgba8_free(u8);
    ok = ok && WebPEncode(&cfg, &pic);
    WebPPictureFree(&pic);
    if (!ok || mw.size == 0) { WebPMemoryWriterClear(&mw); return PC_ERR_ENCODE; }
    uint8_t *out_buf = mw.mem;
    size_t out_size = mw.size;

    if (meta && (meta->icc_len > 0 || meta->exif_len > 0)) {
        WebPData raw = { out_buf, out_size }, muxed = { NULL, 0 };
        WebPMux *mux = WebPMuxCreate(&raw, 0);
        if (mux) {
            WebPData icc = { meta->icc, meta->icc_len }, exif = { meta->exif_tiff, meta->exif_len };
            if (icc.size > 0) WebPMuxSetChunk(mux, "ICCP", &icc, 0);
            if (exif.size > 0) WebPMuxSetChunk(mux, "EXIF", &exif, 0);
            if (WebPMuxAssemble(mux, &muxed) == WEBP_MUX_OK && muxed.size > 0) {
                WebPFree(out_buf);
                out_buf = (uint8_t *)muxed.bytes;
                out_size = muxed.size;
            }
            WebPMuxDelete(mux);
        }
    }

    FILE *fp = fopen(path, "wb");
    if (!fp) {
        WebPFree(out_buf);
        return PC_ERR_IO;
    }
    size_t wr = fwrite(out_buf, 1, out_size, fp);
    fclose(fp);
    WebPFree(out_buf);
    return (wr == out_size) ? PC_OK : PC_ERR_IO;
}

/* ============================================================================
 * Unified Public I/O Entry Points
 * ============================================================================ */

pc_status_t pc_image_probe_exif(const char *path, pc_exif_t *out_exif) {
    if (!path || !out_exif) return PC_ERR_INVALID_ARG;
    if (pc_is_raw_extension(path)) {
        return pc_raw_probe_exif(path, out_exif);
    }

    memset(out_exif, 0, sizeof(*out_exif));
    out_exif->orientation = 1;
    pc_upper_format(path, out_exif->format_name, sizeof(out_exif->format_name));
    if (pc_file_stat(path, &out_exif->file_size, &out_exif->mtime) != 0) {
        return PC_ERR_IO;
    }

    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    if (strcmp(ext, "jpg") == 0 || strcmp(ext, "jpeg") == 0) {
        return pc_load_jpeg_file(path, out_exif, 0, NULL);
    } else if (strcmp(ext, "png") == 0) {
        return pc_load_png_file(path, out_exif, NULL);
    } else if (strcmp(ext, "tif") == 0 || strcmp(ext, "tiff") == 0) {
        return pc_load_tiff_file(path, out_exif, NULL);
    } else if (strcmp(ext, "heic") == 0 || strcmp(ext, "heif") == 0 || strcmp(ext, "avif") == 0) {
        return pc_load_heif_file(path, out_exif, NULL);
    } else if (strcmp(ext, "webp") == 0) {
        return pc_load_webp_file(path, out_exif, NULL);
    }
    return PC_ERR_UNSUPPORTED;
}

static pc_status_t pc_downscale_max_dim(pc_image_t **img_ptr, int max_dim) {
    if (!img_ptr || !*img_ptr || max_dim <= 0) return PC_OK;
    pc_image_t *img = *img_ptr;
    int longest = img->width > img->height ? img->width : img->height;
    if (longest <= max_dim) return PC_OK;
    float s = (float)max_dim / (float)longest;
    int dw = (int)roundf((float)img->width * s);
    int dh = (int)roundf((float)img->height * s);
    if (dw < 1) dw = 1;
    if (dh < 1) dh = 1;
    pc_image_t *out = NULL;
    pc_status_t st = pc_image_resize(img, dw, dh, &out);
    if (st != PC_OK) return st;
    pc_image_free(img);
    *img_ptr = out;
    return PC_OK;
}

pc_status_t pc_image_load(const char *path, int max_dim, int half_size_raw, pc_image_t **out_img) {
    if (!path || !out_img) return PC_ERR_INVALID_ARG;
    *out_img = NULL;

    if (pc_is_raw_extension(path)) {
        return pc_raw_load_image(path, max_dim, half_size_raw, out_img);
    }

    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    pc_image_t *img = NULL;
    pc_status_t st = PC_ERR_UNSUPPORTED;

    if (strcmp(ext, "jpg") == 0 || strcmp(ext, "jpeg") == 0) {
        st = pc_load_jpeg_file(path, NULL, max_dim, &img);
    } else if (strcmp(ext, "png") == 0) {
        st = pc_load_png_file(path, NULL, &img);
    } else if (strcmp(ext, "tif") == 0 || strcmp(ext, "tiff") == 0) {
        st = pc_load_tiff_file(path, NULL, &img);
    } else if (strcmp(ext, "heic") == 0 || strcmp(ext, "heif") == 0 || strcmp(ext, "avif") == 0) {
        st = pc_load_heif_file(path, NULL, &img);
    } else if (strcmp(ext, "webp") == 0) {
        st = pc_load_webp_file(path, NULL, &img);
    }

    if (st != PC_OK) return st;
    st = pc_downscale_max_dim(&img, max_dim);
    if (st != PC_OK) {
        pc_image_free(img);
        return st;
    }
    *out_img = img;
    return PC_OK;
}

pc_status_t pc_image_load_fast_preview(const char *path, int max_dim, pc_image_t **out_img) {
    if (!path || !out_img) return PC_ERR_INVALID_ARG;
    int target = max_dim > 0 ? max_dim : 1400;
    if (pc_is_raw_extension(path)) {
        return pc_raw_probe_and_thumb(path, target, 1, NULL, out_img);
    }
    return pc_image_load(path, target, 1, out_img);
}

pc_status_t pc_image_load_thumbnail(const char *path, int max_dim, pc_image_t **out_img) {
    if (!path || !out_img) return PC_ERR_INVALID_ARG;
    int target = max_dim > 0 ? max_dim : 360;
    if (pc_is_raw_extension(path)) {
        return pc_raw_load_thumbnail(path, target, out_img);
    }
    return pc_image_load(path, target, 1, out_img);
}

pc_status_t pc_image_export(const pc_image_t *img, const char *dst_path, const pc_export_options_t *opts) {
    return pc_image_export_ex(img, dst_path, opts, NULL);
}

pc_status_t pc_image_export_ex(const pc_image_t *img, const char *dst_path,
                               const pc_export_options_t *opts, const pc_exif_t *exif) {
    if (!img || !img->pixels || !dst_path || !opts) return PC_ERR_INVALID_ARG;

    pc_image_t *work = NULL;
    pc_status_t st = PC_OK;

    int dw = img->width, dh = img->height;
    if (opts->resize_mode == PC_RESIZE_LONG_EDGE && opts->resize_value > 0) {
        int longest = dw > dh ? dw : dh;
        if (longest > opts->resize_value) {
            float s = (float)opts->resize_value / (float)longest;
            dw = (int)roundf((float)dw * s);
            dh = (int)roundf((float)dh * s);
        }
    } else if (opts->resize_mode == PC_RESIZE_SHORT_EDGE && opts->resize_value > 0) {
        int shortest = dw < dh ? dw : dh;
        if (shortest > opts->resize_value) {
            float s = (float)opts->resize_value / (float)shortest;
            dw = (int)roundf((float)dw * s);
            dh = (int)roundf((float)dh * s);
        }
    } else if (opts->resize_mode == PC_RESIZE_SCALE_PCT && opts->resize_value > 0 && opts->resize_value != 100) {
        float s = (float)opts->resize_value / 100.0f;
        dw = (int)roundf((float)dw * s);
        dh = (int)roundf((float)dh * s);
    }
    if (dw < 1) dw = 1;
    if (dh < 1) dh = 1;

    if (dw != img->width || dh != img->height) {
        st = pc_image_resize(img, dw, dh, &work);
    } else if (opts->color_space != PC_CS_SRGB) {
        st = pc_image_clone(img, &work); /* converted in place below */
    }
    if (st != PC_OK) return st;
    const pc_image_t *final = work ? work : img;

    if (opts->color_space != PC_CS_SRGB) {
        pc_icc_convert_from_srgb(work->pixels, work->width, work->height, opts->color_space);
    }

    pc_file_meta_t meta;
    memset(&meta, 0, sizeof(meta));
    unsigned char *icc = pc_icc_profile_bytes(opts->color_space, &meta.icc_len);
    meta.icc = icc;
    uint8_t *exif_tiff = pc_build_exif_tiff(exif, &meta.exif_len);
    meta.exif_tiff = exif_tiff;
    meta.exif = exif;

    /* Encode next to the destination and rename, so a failed export never leaves or replaces a file */
    size_t plen = strlen(dst_path) + 32;
    char *tmp_path = (char *)malloc(plen);
    if (!tmp_path) {
        free(icc); free(exif_tiff);
        pc_image_free(work);
        return PC_ERR_MEMORY;
    }
    snprintf(tmp_path, plen, "%s.%d.part", dst_path, (int)getpid());

    int quality = opts->quality > 0 ? opts->quality : 92;
    switch (opts->format) {
        case PC_EXPORT_JPEG: st = pc_encode_jpeg_meta(final, tmp_path, quality, &meta); break;
        case PC_EXPORT_PNG:  st = pc_encode_png_file(final, tmp_path, opts->bit_depth, &meta); break;
        case PC_EXPORT_TIFF: st = pc_encode_tiff_file(final, tmp_path, opts->bit_depth, &meta); break;
        case PC_EXPORT_WEBP: st = pc_encode_webp_file(final, tmp_path, quality, &meta); break;
        case PC_EXPORT_HEIC_HDR: {
#ifdef __APPLE__
            uint16_t *f16 = NULL;
            int hw = 0, hh = 0;
            st = pc_image_to_rgba16f(final, &f16, &hw, &hh);
            if (st == PC_OK && f16) {
                size_t bytes = (size_t)hw * (size_t)hh * 8;
                CFDataRef data = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)f16, (CFIndex)bytes);
                CGDataProviderRef prov = data ? CGDataProviderCreateWithCFData(data) : NULL;
                CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearDisplayP3);
                CGBitmapInfo bi = (CGBitmapInfo)kCGBitmapFloatComponents | (CGBitmapInfo)kCGBitmapByteOrder16Little | (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
                CGImageRef cg = (prov && cs) ? CGImageCreate((size_t)hw, (size_t)hh, 16, 64, (size_t)hw * 8, cs, bi, prov, NULL, false, kCGRenderingIntentDefault) : NULL;
                CFStringRef url_str = CFStringCreateWithCString(kCFAllocatorDefault, tmp_path, kCFStringEncodingUTF8);
                CFURLRef url = url_str ? CFURLCreateWithFileSystemPath(kCFAllocatorDefault, url_str, kCFURLPOSIXPathStyle, false) : NULL;
                CGImageDestinationRef dest = url ? CGImageDestinationCreateWithURL(url, CFSTR("public.heic"), 1, NULL) : NULL;
                if (cg && dest) {
                    float qf = (float)quality / 100.0f;
                    CFNumberRef qn = CFNumberCreate(kCFAllocatorDefault, kCFNumberFloatType, &qf);
                    CFMutableDictionaryRef props = CFDictionaryCreateMutable(kCFAllocatorDefault, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
                    if (qn && props) CFDictionarySetValue(props, kCGImageDestinationLossyCompressionQuality, qn);
                    CGImageDestinationAddImage(dest, cg, props);
                    st = CGImageDestinationFinalize(dest) ? PC_OK : PC_ERR_ENCODE;
                    if (props) CFRelease(props);
                    if (qn) CFRelease(qn);
                } else {
                    st = PC_ERR_ENCODE;
                }
                if (dest) CFRelease(dest);
                if (url) CFRelease(url);
                if (url_str) CFRelease(url_str);
                if (cg) CGImageRelease(cg);
                if (cs) CGColorSpaceRelease(cs);
                if (prov) CGDataProviderRelease(prov);
                if (data) CFRelease(data);
                free(f16);
            }
#else
            st = PC_ERR_UNSUPPORTED;
#endif
            break;
        }
        default:             st = PC_ERR_UNSUPPORTED; break;
    }
    if (st == PC_OK && rename(tmp_path, dst_path) != 0) st = PC_ERR_IO;
    if (st != PC_OK) unlink(tmp_path);

    free(tmp_path);
    free(icc);
    free(exif_tiff);
    pc_image_free(work);
    return st;
}

/* ============================================================================
 * Fast Viewport-ROI Partial-DCT JPEG Decoder & Zoom Source
 * ============================================================================ */

static void pc_inv_orient_uv(int ori, float u, float v, float *ru, float *rv) {
    switch (ori) {
        case 2: *ru = 1.0f - u; *rv = v; break;
        case 3: *ru = 1.0f - u; *rv = 1.0f - v; break;
        case 4: *ru = u; *rv = 1.0f - v; break;
        case 5: *ru = v; *rv = u; break;
        case 6: *ru = v; *rv = 1.0f - u; break;
        case 7: *ru = 1.0f - v; *rv = 1.0f - u; break;
        case 8: *ru = 1.0f - v; *rv = u; break;
        default: *ru = u; *rv = v; break;
    }
}

static int pc_jpeg_extract_orientation(struct jpeg_decompress_struct *cinfo) {
    pc_exif_t tmp_exif;
    memset(&tmp_exif, 0, sizeof(tmp_exif));
    for (jpeg_saved_marker_ptr m = cinfo->marker_list; m != NULL; m = m->next) {
        if (m->marker == JPEG_APP0 + 1) {
            pc_parse_exif_app1(m->data, m->data_length, &tmp_exif);
        }
    }
    if (tmp_exif.orientation >= 1 && tmp_exif.orientation <= 8) {
        return tmp_exif.orientation;
    }
    return 1;
}

pc_status_t pc_jpeg_probe_mem_header(const unsigned char *buf, size_t len,
                                     int *out_raw_w, int *out_raw_h,
                                     int *out_exif_ori) {
    if (!buf || len == 0 || !out_raw_w || !out_raw_h || !out_exif_ori) {
        return PC_ERR_INVALID_ARG;
    }
    *out_raw_w = 0;
    *out_raw_h = 0;
    *out_exif_ori = 1;

    struct jpeg_decompress_struct cinfo;
    pc_jpeg_err_t jerr;
    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pc_jpeg_error_exit;

    if (setjmp(jerr.setjmp_buf)) {
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_DECODE;
    }

    jpeg_create_decompress(&cinfo);
    jpeg_mem_src(&cinfo, (const unsigned char *)buf, (unsigned long)len);
    jpeg_save_markers(&cinfo, JPEG_APP0 + 1, 0xFFFF);

    if (jpeg_read_header(&cinfo, TRUE) != JPEG_HEADER_OK) {
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_DECODE;
    }

    *out_raw_w = (int)cinfo.image_width;
    *out_raw_h = (int)cinfo.image_height;
    *out_exif_ori = pc_jpeg_extract_orientation(&cinfo);

    jpeg_destroy_decompress(&cinfo);
    return (*out_raw_w > 0 && *out_raw_h > 0) ? PC_OK : PC_ERR_DECODE;
}

pc_status_t pc_decode_jpeg_mem_roi(const unsigned char *buf, size_t len,
                                   int exif_orientation_override,
                                   float norm_x, float norm_y,
                                   float norm_w, float norm_h,
                                   int out_max_dim,
                                   pc_image_t **out_img) {
    if (!buf || len == 0 || !out_img) return PC_ERR_INVALID_ARG;
    if (norm_w <= 1e-4f || norm_h <= 1e-4f) return PC_ERR_INVALID_ARG;
    *out_img = NULL;

    float ux0 = pc_clampf(norm_x, 0.0f, 1.0f);
    float vy0 = pc_clampf(norm_y, 0.0f, 1.0f);
    float ux1 = pc_clampf(norm_x + norm_w, 0.0f, 1.0f);
    float vy1 = pc_clampf(norm_y + norm_h, 0.0f, 1.0f);
    if (ux1 <= ux0 + 1e-5f || vy1 <= vy0 + 1e-5f) return PC_ERR_INVALID_ARG;

    struct jpeg_decompress_struct cinfo;
    pc_jpeg_err_t jerr;
    JSAMPROW volatile row_buf = NULL;
    pc_image_t *volatile img_v = NULL;

    cinfo.err = jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = pc_jpeg_error_exit;

    if (setjmp(jerr.setjmp_buf)) {
        if (row_buf) free((void *)row_buf);
        if (img_v) pc_image_free((pc_image_t *)img_v);
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_DECODE;
    }

    jpeg_create_decompress(&cinfo);
    jpeg_mem_src(&cinfo, (const unsigned char *)buf, (unsigned long)len);
    jpeg_save_markers(&cinfo, JPEG_APP0 + 1, 0xFFFF);

    if (jpeg_read_header(&cinfo, TRUE) != JPEG_HEADER_OK) {
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_DECODE;
    }

    int ori = (exif_orientation_override >= 1 && exif_orientation_override <= 8)
        ? exif_orientation_override
        : pc_jpeg_extract_orientation(&cinfo);

    /* Transform all 4 normalized viewport corners into unoriented JPEG coords */
    float cu[4] = { ux0, ux1, ux0, ux1 };
    float cv[4] = { vy0, vy0, vy1, vy1 };
    float ru0 = 1.0f, rv0 = 1.0f, ru1 = 0.0f, rv1 = 0.0f;
    for (int i = 0; i < 4; i++) {
        float rx = 0.0f, ry = 0.0f;
        pc_inv_orient_uv(ori, cu[i], cv[i], &rx, &ry);
        if (rx < ru0) ru0 = rx;
        if (rx > ru1) ru1 = rx;
        if (ry < rv0) rv0 = ry;
        if (ry > rv1) rv1 = ry;
    }
    ru0 = pc_clampf(ru0, 0.0f, 1.0f);
    rv0 = pc_clampf(rv0, 0.0f, 1.0f);
    ru1 = pc_clampf(ru1, 0.0f, 1.0f);
    rv1 = pc_clampf(rv1, 0.0f, 1.0f);

    /* Choose libjpeg-turbo DCT downscale factor while keeping ROI >= out_max_dim */
    unsigned int denom = 1;
    if (out_max_dim > 0) {
        float roi_raw_w = (ru1 - ru0) * (float)cinfo.image_width;
        float roi_raw_h = (rv1 - rv0) * (float)cinfo.image_height;
        float roi_long = roi_raw_w > roi_raw_h ? roi_raw_w : roi_raw_h;
        float target = (float)out_max_dim;
        if (roi_long / 8.0f >= target) denom = 8;
        else if (roi_long / 4.0f >= target) denom = 4;
        else if (roi_long / 2.0f >= target) denom = 2;
    }

    cinfo.scale_num = 1;
    cinfo.scale_denom = denom;
    cinfo.out_color_space = JCS_RGB;
    cinfo.dct_method = JDCT_ISLOW;

    jpeg_start_decompress(&cinfo);

    int ow = (int)cinfo.output_width;
    int oh = (int)cinfo.output_height;
    int cx0 = pc_clampi((int)floorf(ru0 * (float)ow), 0, ow - 1);
    int cy0 = pc_clampi((int)floorf(rv0 * (float)oh), 0, oh - 1);
    int cx1 = pc_clampi((int)ceilf(ru1 * (float)ow), cx0 + 1, ow);
    int cy1 = pc_clampi((int)ceilf(rv1 * (float)oh), cy0 + 1, oh);
    int want_w = cx1 - cx0;
    int want_h = cy1 - cy0;

    /* Partial horizontal crop to iMCU boundary; updates cinfo.output_width */
    JDIMENSION crop_x = (JDIMENSION)cx0;
    JDIMENSION crop_w = (JDIMENSION)want_w;
    jpeg_crop_scanline(&cinfo, &crop_x, &crop_w);

    int out_w_after_crop = (int)cinfo.output_width;
    int left_trim = (int)cx0 - (int)crop_x;
    if (left_trim < 0) left_trim = 0;
    int copy_w = want_w;
    if (left_trim + copy_w > out_w_after_crop) {
        copy_w = out_w_after_crop - left_trim;
    }
    if (copy_w < 1) {
        jpeg_abort_decompress(&cinfo);
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_DECODE;
    }

    /* Allocate scanline buffer strictly AFTER jpeg_crop_scanline */
    JSAMPROW rbuf = (JSAMPROW)malloc((size_t)out_w_after_crop * 3);
    if (!rbuf) {
        jpeg_abort_decompress(&cinfo);
        jpeg_destroy_decompress(&cinfo);
        return PC_ERR_MEMORY;
    }
    row_buf = rbuf;

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create(copy_w, want_h, &img);
    if (st != PC_OK || !img) {
        free(rbuf);
        row_buf = NULL;
        jpeg_abort_decompress(&cinfo);
        jpeg_destroy_decompress(&cinfo);
        return st != PC_OK ? st : PC_ERR_MEMORY;
    }
    img_v = img;

    /* Skip top scanlines without full IDCT / RGB conversion */
    while ((int)cinfo.output_scanline < cy0) {
        JDIMENSION rem = (JDIMENSION)(cy0 - (int)cinfo.output_scanline);
        JDIMENSION skipped = jpeg_skip_scanlines(&cinfo, rem);
        if (skipped == 0) break;
    }

    const float inv = 1.0f / 255.0f;
    int read_rows = 0;
    while (read_rows < want_h && cinfo.output_scanline < cinfo.output_height) {
        JDIMENSION got = jpeg_read_scanlines(&cinfo, &rbuf, 1);
        if (got == 0) break;
        const uint8_t *src = rbuf + (size_t)left_trim * 3;
        float *dst = img->pixels + (size_t)read_rows * (size_t)copy_w * 4;
        for (int x = 0; x < copy_w; x++) {
            dst[x * 4 + 0] = (float)src[x * 3 + 0] * inv;
            dst[x * 4 + 1] = (float)src[x * 3 + 1] * inv;
            dst[x * 4 + 2] = (float)src[x * 3 + 2] * inv;
            dst[x * 4 + 3] = 1.0f;
        }
        read_rows++;
    }
    if (read_rows > 0 && read_rows < want_h) {
        /* Clamp-fill trailing row if image ended slightly early */
        for (int y = read_rows; y < want_h; y++) {
            memcpy(img->pixels + (size_t)y * (size_t)copy_w * 4,
                   img->pixels + (size_t)(read_rows - 1) * (size_t)copy_w * 4,
                   (size_t)copy_w * 4 * sizeof(float));
        }
    }

    free(rbuf);
    row_buf = NULL;
    jpeg_abort_decompress(&cinfo);
    jpeg_destroy_decompress(&cinfo);

    img_v = NULL;
    if (ori > 1) {
        pc_apply_orientation(&img, ori);
    }

    if (out_max_dim > 0) {
        st = pc_downscale_max_dim(&img, out_max_dim);
        if (st != PC_OK) {
            pc_image_free(img);
            return st;
        }
    }

    img->is_linear = 0;
    *out_img = img;
    return PC_OK;
}

struct pc_zoom_source {
    int is_jpeg_mem;
    unsigned char *jpeg_bytes;
    size_t jpeg_len;
    int raw_w;
    int raw_h;
    int orientation;
    int display_w;
    int display_h;
    int has_raw_meta;
    pc_raw_zoom_meta_t raw_meta;
    pc_image_t *fallback_img;
};

pc_status_t pc_zoom_source_open(const char *path, pc_zoom_source_t **out_src) {
    if (!path || !out_src) return PC_ERR_INVALID_ARG;
    *out_src = NULL;

    pc_zoom_source_t *s = (pc_zoom_source_t *)calloc(1, sizeof(*s));
    if (!s) return PC_ERR_MEMORY;
    s->orientation = 1;

    if (pc_is_raw_extension(path)) {
        /* Always use true 16-bit linear LibRaw (matches Develop RAW geometry exactly, no camera JPEG warp) */
        pc_image_t *fb = NULL;
        pc_status_t st = pc_raw_load_image_ex(path, 0, 1, &fb, &s->raw_meta);
        if (st != PC_OK || !fb) {
            free(s);
            return st != PC_OK ? st : PC_ERR_DECODE;
        }
        s->fallback_img = fb;
        s->has_raw_meta = 1;
        s->display_w = s->raw_meta.display_w > 0 ? s->raw_meta.display_w : fb->width;
        s->display_h = s->raw_meta.display_h > 0 ? s->raw_meta.display_h : fb->height;
        *out_src = s;
        return PC_OK;
    }

    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    if (strcmp(ext, "jpg") == 0 || strcmp(ext, "jpeg") == 0) {
        size_t len = 0;
        unsigned char *bytes = pc_read_whole_file(path, &len);
        if (bytes && len > 0) {
            int rw = 0, rh = 0, ori = 1;
            if (pc_jpeg_probe_mem_header(bytes, len, &rw, &rh, &ori) == PC_OK) {
                s->is_jpeg_mem = 1;
                s->jpeg_bytes = bytes;
                s->jpeg_len = len;
                s->raw_w = rw;
                s->raw_h = rh;
                s->orientation = ori;
                int swap = (ori >= 5 && ori <= 8);
                s->display_w = swap ? rh : rw;
                s->display_h = swap ? rw : rh;
                *out_src = s;
                return PC_OK;
            }
            free(bytes);
        }
    }

    pc_image_t *fb = NULL;
    pc_status_t st = pc_image_load(path, 4096, 1, &fb);
    if (st != PC_OK || !fb) {
        free(s);
        return st != PC_OK ? st : PC_ERR_DECODE;
    }
    s->fallback_img = fb;
    s->display_w = fb->width;
    s->display_h = fb->height;
    *out_src = s;
    return PC_OK;
}

void pc_zoom_source_free(pc_zoom_source_t *src) {
    if (!src) return;
    if (src->jpeg_bytes) free(src->jpeg_bytes);
    if (src->fallback_img) pc_image_free(src->fallback_img);
    free(src);
}

int pc_zoom_source_width(const pc_zoom_source_t *src) {
    return src ? src->display_w : 0;
}

int pc_zoom_source_height(const pc_zoom_source_t *src) {
    return src ? src->display_h : 0;
}

pc_status_t pc_zoom_source_decode_roi(const pc_zoom_source_t *src,
                                      float norm_x, float norm_y,
                                      float norm_w, float norm_h,
                                      int out_max_dim,
                                      pc_image_t **out_img) {
    if (!src || !out_img) return PC_ERR_INVALID_ARG;
    if (norm_w <= 1e-4f || norm_h <= 1e-4f) return PC_ERR_INVALID_ARG;
    *out_img = NULL;

    float x0 = pc_clampf(norm_x, 0.0f, 1.0f);
    float y0 = pc_clampf(norm_y, 0.0f, 1.0f);
    float x1 = pc_clampf(norm_x + norm_w, 0.0f, 1.0f);
    float y1 = pc_clampf(norm_y + norm_h, 0.0f, 1.0f);
    if (x1 <= x0 + 1e-5f || y1 <= y0 + 1e-5f) return PC_ERR_INVALID_ARG;

    if (src->is_jpeg_mem && src->jpeg_bytes && src->jpeg_len > 0) {
        return pc_decode_jpeg_mem_roi(src->jpeg_bytes, src->jpeg_len, src->orientation,
                                      x0, y0, x1 - x0, y1 - y0, out_max_dim, out_img);
    }

    if (!src->fallback_img || !src->fallback_img->pixels) return PC_ERR_DECODE;
    const pc_image_t *fb = src->fallback_img;
    int fw = fb->width, fh = fb->height;

    /* For deep zoom on high-MP RAW, demosaic exact full-resolution 16-bit Bayer cropbox on demand */
    if (src->has_raw_meta && out_max_dim > 0 && src->display_w > fw + fw / 2) {
        float half_roi_w = (x1 - x0) * (float)fw;
        float half_roi_h = (y1 - y0) * (float)fh;
        float half_roi_long = half_roi_w > half_roi_h ? half_roi_w : half_roi_h;
        if (half_roi_long < (float)out_max_dim * 1.15f) {
            pc_image_t *full_roi = NULL;
            if (pc_raw_load_roi_fullres(&src->raw_meta, x0, y0, x1 - x0, y1 - y0, out_max_dim, &full_roi) == PC_OK && full_roi) {
                *out_img = full_roi;
                return PC_OK;
            }
        }
    }

    int sx0 = pc_clampi((int)floorf(x0 * (float)fw), 0, fw - 1);
    int sy0 = pc_clampi((int)floorf(y0 * (float)fh), 0, fh - 1);
    int sx1 = pc_clampi((int)ceilf(x1 * (float)fw), sx0 + 1, fw);
    int sy1 = pc_clampi((int)ceilf(y1 * (float)fh), sy0 + 1, fh);
    int sw = sx1 - sx0;
    int sh = sy1 - sy0;

    pc_image_t *crop = NULL;
    pc_status_t st = pc_image_create(sw, sh, &crop);
    if (st != PC_OK || !crop) return st != PC_OK ? st : PC_ERR_MEMORY;
    crop->is_linear = fb->is_linear;

    for (int y = 0; y < sh; y++) {
        memcpy(crop->pixels + (size_t)y * (size_t)sw * 4,
               fb->pixels + ((size_t)(sy0 + y) * (size_t)fw + (size_t)sx0) * 4,
               (size_t)sw * 4 * sizeof(float));
    }

    if (out_max_dim > 0) {
        st = pc_downscale_max_dim(&crop, out_max_dim);
        if (st != PC_OK) {
            pc_image_free(crop);
            return st;
        }
    }

    *out_img = crop;
    return PC_OK;
}
