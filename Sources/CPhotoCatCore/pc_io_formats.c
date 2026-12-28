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
                                            INTENT_PERCEPTUAL, cmsFLAGS_COPY_ALPHA);
    if (xform) {
        size_t n = (size_t)w * (size_t)h;
        cmsDoTransform(xform, rgba, rgba, (cmsUInt32Number)n);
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
                                            INTENT_PERCEPTUAL, cmsFLAGS_COPY_ALPHA);
    if (xform) {
        cmsDoTransform(xform, rgba, rgba, (cmsUInt32Number)((size_t)w * (size_t)h));
        cmsDeleteTransform(xform);
    }
    cmsCloseProfile(dst_prof);
    cmsCloseProfile(src_prof);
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

pc_status_t pc_encode_jpeg_file(const pc_image_t *img, const char *path, int quality) {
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
    fclose(fp);
    return PC_OK;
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

static pc_status_t pc_encode_png_file(const pc_image_t *img, const char *path, int bit_depth) {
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
    png_init_io(png, fp);
    png_set_IHDR(png, info, (png_uint_32)img->width, (png_uint_32)img->height,
                 bd, PNG_COLOR_TYPE_RGBA, PNG_INTERLACE_NONE,
                 PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_write_info(png, info);

    size_t rowbytes = (size_t)img->width * 4 * (size_t)(bd == 16 ? 2 : 1);
    png_bytep row = (png_bytep)malloc(rowbytes);
    if (!row) {
        png_destroy_write_struct(&png, &info);
        fclose(fp);
        return PC_ERR_MEMORY;
    }

    for (int y = 0; y < img->height; y++) {
        const float *s = img->pixels + (size_t)y * (size_t)img->width * 4;
        if (bd == 16) {
            uint8_t *d = row;
            for (int x = 0; x < img->width * 4; x++) {
                uint16_t v = (uint16_t)(pc_clampf(s[x], 0.0f, 1.0f) * 65535.0f + 0.5f);
                /* PNG stores 16-bit samples big-endian */
                d[x * 2 + 0] = (uint8_t)(v >> 8);
                d[x * 2 + 1] = (uint8_t)(v & 0xFF);
            }
        } else {
            uint8_t *d = row;
            for (int x = 0; x < img->width * 4; x++) {
                d[x] = (uint8_t)(pc_clampf(s[x], 0.0f, 1.0f) * 255.0f + 0.5f);
            }
        }
        png_write_row(png, row);
    }

    free(row);
    png_write_end(png, NULL);
    png_destroy_write_struct(&png, &info);
    fclose(fp);
    return PC_OK;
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
    TIFFClose(tif);
    *out_img = img;
    return PC_OK;
}

static pc_status_t pc_encode_tiff_file(const pc_image_t *img, const char *path, int bit_depth) {
    TIFF *tif = TIFFOpen(path, "w");
    if (!tif) return PC_ERR_IO;

    int bd = (bit_depth == 16) ? 16 : 8;
    TIFFSetField(tif, TIFFTAG_IMAGEWIDTH, (uint32_t)img->width);
    TIFFSetField(tif, TIFFTAG_IMAGELENGTH, (uint32_t)img->height);
    TIFFSetField(tif, TIFFTAG_SAMPLESPERPIXEL, 4);
    TIFFSetField(tif, TIFFTAG_BITSPERSAMPLE, bd);
    TIFFSetField(tif, TIFFTAG_ORIENTATION, ORIENTATION_TOPLEFT);
    TIFFSetField(tif, TIFFTAG_PLANARCONFIG, PLANARCONFIG_CONTIG);
    TIFFSetField(tif, TIFFTAG_PHOTOMETRIC, PHOTOMETRIC_RGB);
    uint16_t extra = EXTRASAMPLE_UNASSALPHA;
    TIFFSetField(tif, TIFFTAG_EXTRASAMPLES, 1, &extra);
    TIFFSetField(tif, TIFFTAG_COMPRESSION, COMPRESSION_DEFLATE);

    size_t rowbytes = (size_t)img->width * 4 * (size_t)(bd == 16 ? 2 : 1);
    unsigned char *row = (unsigned char *)malloc(rowbytes);
    if (!row) {
        TIFFClose(tif);
        return PC_ERR_MEMORY;
    }

    pc_status_t st = PC_OK;
    for (int y = 0; y < img->height; y++) {
        const float *s = img->pixels + (size_t)y * (size_t)img->width * 4;
        if (bd == 16) {
            uint16_t *d = (uint16_t *)row;
            for (int x = 0; x < img->width * 4; x++) {
                d[x] = (uint16_t)(pc_clampf(s[x], 0.0f, 1.0f) * 65535.0f + 0.5f);
            }
        } else {
            uint8_t *d = (uint8_t *)row;
            for (int x = 0; x < img->width * 4; x++) {
                d[x] = (uint8_t)(pc_clampf(s[x], 0.0f, 1.0f) * 255.0f + 0.5f);
            }
        }
        if (TIFFWriteScanline(tif, row, (uint32_t)y, 0) < 0) {
            st = PC_ERR_ENCODE;
            break;
        }
    }

    free(row);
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
} pc_heif_api_t;

static pc_heif_api_t g_heif = {0};

static int pc_heif_ensure_loaded(void) {
    if (g_heif.attempted) return g_heif.available;
    g_heif.attempted = 1;

    void *lib = dlopen("/opt/homebrew/opt/libheif/lib/libheif.1.dylib", RTLD_LAZY | RTLD_LOCAL);
    if (!lib) lib = dlopen("libheif.1.dylib", RTLD_LAZY | RTLD_LOCAL);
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
    free(buf);
    if (!rgba) return PC_ERR_DECODE;

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create(w, h, &img);
    if (st == PC_OK) {
        size_t n = (size_t)w * (size_t)h * 4;
        const float inv = 1.0f / 255.0f;
        for (size_t i = 0; i < n; i++) img->pixels[i] = (float)rgba[i] * inv;
        *out_img = img;
    }
    WebPFree(rgba);
    return st;
}

static pc_status_t pc_encode_webp_file(const pc_image_t *img, const char *path, int quality) {
    pc_rgba8_t *u8 = NULL;
    pc_status_t st = pc_image_to_rgba8(img, &u8);
    if (st != PC_OK) return st;

    uint8_t *out_buf = NULL;
    size_t out_size = WebPEncodeRGBA(u8->pixels, u8->width, u8->height,
                                     u8->width * 4, (float)pc_clampi(quality, 1, 100), &out_buf);
    pc_rgba8_free(u8);
    if (out_size == 0 || !out_buf) return PC_ERR_ENCODE;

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
    } else {
        st = pc_image_clone(img, &work);
    }
    if (st != PC_OK) return st;

    if (opts->color_space != PC_CS_SRGB) {
        pc_icc_convert_from_srgb(work->pixels, work->width, work->height, opts->color_space);
    }

    int quality = opts->quality > 0 ? opts->quality : 92;
    switch (opts->format) {
        case PC_EXPORT_JPEG:
            st = pc_encode_jpeg_file(work, dst_path, quality);
            break;
        case PC_EXPORT_PNG:
            st = pc_encode_png_file(work, dst_path, opts->bit_depth);
            break;
        case PC_EXPORT_TIFF:
            st = pc_encode_tiff_file(work, dst_path, opts->bit_depth);
            break;
        case PC_EXPORT_WEBP:
            st = pc_encode_webp_file(work, dst_path, quality);
            break;
        default:
            st = PC_ERR_UNSUPPORTED;
            break;
    }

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
    pc_image_t *fallback_img;
};

pc_status_t pc_zoom_source_open(const char *path, pc_zoom_source_t **out_src) {
    if (!path || !out_src) return PC_ERR_INVALID_ARG;
    *out_src = NULL;

    pc_zoom_source_t *s = (pc_zoom_source_t *)calloc(1, sizeof(*s));
    if (!s) return PC_ERR_MEMORY;
    s->orientation = 1;

    if (pc_is_raw_extension(path)) {
        unsigned char *bytes = NULL;
        size_t len = 0;
        int flip = 0;
        if (pc_raw_extract_jpeg_thumb_bytes(path, &bytes, &len, &flip) == PC_OK && bytes && len > 0) {
            int rw = 0, rh = 0, ori = 1;
            if (pc_jpeg_probe_mem_header(bytes, len, &rw, &rh, &ori) == PC_OK) {
                if (ori <= 1) {
                    if (flip == 3) ori = 3;
                    else if (flip == 5) ori = 6;
                    else if (flip == 6) ori = 8;
                }
                int longest = rw > rh ? rw : rh;
                if (longest >= 2400) {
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
            }
            free(bytes);
        }

        /* Fallback when RAW lacks a high-res embedded JPEG preview */
        pc_image_t *fb = NULL;
        pc_status_t st = pc_raw_load_image(path, 3600, 1, &fb);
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
