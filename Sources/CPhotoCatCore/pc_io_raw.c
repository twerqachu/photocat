#include "pc_internal.h"

#include <ctype.h>
#include <libraw/libraw.h>
#include <time.h>

static const char *k_raw_extensions[] = {
    "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "dng",
    "raf", "orf", "rw2", "pef", "srw", "3fr", "erf", "kdc",
    "dcr", "mos", "mef", "raw", "iiq", "x3f", NULL
};

int pc_is_raw_extension(const char *path) {
    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    if (ext[0] == '\0') return 0;
    for (int i = 0; k_raw_extensions[i] != NULL; i++) {
        if (strcmp(ext, k_raw_extensions[i]) == 0) return 1;
    }
    return 0;
}

static void pc_upper_ext(const char *path, char *out, size_t cap) {
    char ext[16];
    pc_get_extension_lower(path, ext, sizeof(ext));
    size_t i = 0;
    while (ext[i] && i + 1 < cap) {
        out[i] = (char)toupper((unsigned char)ext[i]);
        i++;
    }
    out[i] = '\0';
}

static void pc_fill_exif_from_libraw(libraw_data_t *lr, const char *path, pc_exif_t *out_exif) {
    memset(out_exif, 0, sizeof(*out_exif));
    out_exif->is_raw = 1;
    pc_upper_ext(path, out_exif->format_name, sizeof(out_exif->format_name));
    pc_file_stat(path, &out_exif->file_size, &out_exif->mtime);

    pc_copy_str(out_exif->camera_make, sizeof(out_exif->camera_make), lr->idata.make);
    pc_copy_str(out_exif->camera_model, sizeof(out_exif->camera_model), lr->idata.model);
    if (lr->lens.Lens[0] != '\0') {
        pc_copy_str(out_exif->lens_model, sizeof(out_exif->lens_model), lr->lens.Lens);
    }
    out_exif->iso = (int)lr->other.iso_speed;
    out_exif->exposure_time = (double)lr->other.shutter;
    out_exif->aperture = (double)lr->other.aperture;
    out_exif->focal_length = (double)lr->other.focal_len;
    if (lr->sizes.raw_inset_crops[0].cwidth > 0 && lr->sizes.raw_inset_crops[0].cheight > 0) {
        out_exif->width = (int)lr->sizes.raw_inset_crops[0].cwidth;
        out_exif->height = (int)lr->sizes.raw_inset_crops[0].cheight;
    } else {
        out_exif->width = lr->sizes.iwidth > 0 ? lr->sizes.iwidth : lr->sizes.width;
        out_exif->height = lr->sizes.iheight > 0 ? lr->sizes.iheight : lr->sizes.height;
    }
    out_exif->orientation = lr->sizes.flip;

    /* Swap dimensions if rotated 90 or 270 deg */
    if (lr->sizes.flip == 5 || lr->sizes.flip == 6) {
        int tmp = out_exif->width;
        out_exif->width = out_exif->height;
        out_exif->height = tmp;
    }

    if (lr->other.timestamp > 0) {
        time_t t = (time_t)lr->other.timestamp;
        struct tm tmb;
#ifdef _WIN32
        if (localtime_s(&tmb, &t) == 0) {
#else
        if (localtime_r(&t, &tmb) != NULL) {
#endif
            strftime(out_exif->date_taken, sizeof(out_exif->date_taken), "%Y-%m-%d %H:%M:%S", &tmb);
        }
    }

    if (lr->other.parsed_gps.gpsparsed) {
        const libraw_gps_info_t *g = &lr->other.parsed_gps;
        double lat = (double)g->latitude[0] + (double)g->latitude[1] / 60.0 + (double)g->latitude[2] / 3600.0;
        double lon = (double)g->longitude[0] + (double)g->longitude[1] / 60.0 + (double)g->longitude[2] / 3600.0;
        if (g->latref == 'S' || g->latref == 's') lat = -lat;
        if (g->longref == 'W' || g->longref == 'w') lon = -lon;
        if (isfinite(lat) && isfinite(lon) && fabs(lat) <= 90.0 && fabs(lon) <= 180.0 &&
            (fabs(lat) > 1e-6 || fabs(lon) > 1e-6)) {
            out_exif->has_gps = 1;
            out_exif->gps_lat = lat;
            out_exif->gps_lon = lon;
        }
    }
}

pc_status_t pc_raw_probe_exif(const char *path, pc_exif_t *out_exif) {
    return pc_raw_probe_and_thumb(path, 0, 0, out_exif, NULL);
}

static pc_status_t pc_convert_libraw_mem_image(const libraw_processed_image_t *mem, pc_image_t **out_img) {
    if (!mem || !out_img) return PC_ERR_INVALID_ARG;
    if (mem->type != LIBRAW_IMAGE_BITMAP || mem->width == 0 || mem->height == 0) {
        return PC_ERR_DECODE;
    }

    int w = (int)mem->width;
    int h = (int)mem->height;
    int colors = (int)mem->colors;
    int bits = (int)mem->bits;

    pc_image_t *img = NULL;
    pc_status_t st = pc_image_create(w, h, &img);
    if (st != PC_OK) return st;

    size_t n = (size_t)w * (size_t)h;
    if (bits == 16) {
        const uint16_t *src = (const uint16_t *)mem->data;
        const float inv = 1.0f / 65535.0f;
        for (size_t i = 0; i < n; i++) {
            float *d = img->pixels + i * 4;
            if (colors >= 3) {
                d[0] = (float)src[i * (size_t)colors + 0] * inv;
                d[1] = (float)src[i * (size_t)colors + 1] * inv;
                d[2] = (float)src[i * (size_t)colors + 2] * inv;
            } else {
                float v = (float)src[i * (size_t)colors] * inv;
                d[0] = d[1] = d[2] = v;
            }
            d[3] = 1.0f;
        }
    } else if (bits == 8) {
        const uint8_t *src = (const uint8_t *)mem->data;
        const float inv = 1.0f / 255.0f;
        for (size_t i = 0; i < n; i++) {
            float *d = img->pixels + i * 4;
            if (colors >= 3) {
                d[0] = (float)src[i * (size_t)colors + 0] * inv;
                d[1] = (float)src[i * (size_t)colors + 1] * inv;
                d[2] = (float)src[i * (size_t)colors + 2] * inv;
            } else {
                float v = (float)src[i * (size_t)colors] * inv;
                d[0] = d[1] = d[2] = v;
            }
            d[3] = 1.0f;
        }
    } else {
        pc_image_free(img);
        return PC_ERR_DECODE;
    }

    *out_img = img;
    return PC_OK;
}

static pc_status_t pc_scale_if_needed(pc_image_t **img_ptr, int max_dim) {
    if (!img_ptr || !*img_ptr || max_dim <= 0) return PC_OK;
    pc_image_t *img = *img_ptr;
    int longest = img->width > img->height ? img->width : img->height;
    if (longest <= max_dim) return PC_OK;

    float scale = (float)max_dim / (float)longest;
    int dw = (int)roundf((float)img->width * scale);
    int dh = (int)roundf((float)img->height * scale);
    if (dw < 1) dw = 1;
    if (dh < 1) dh = 1;

    pc_image_t *scaled = NULL;
    pc_status_t st = pc_image_resize(img, dw, dh, &scaled);
    if (st != PC_OK) return st;
    pc_image_free(img);
    *img_ptr = scaled;
    return PC_OK;
}

pc_status_t pc_raw_probe_and_thumb(const char *path, int max_dim, int load_thumb, pc_exif_t *out_exif, pc_image_t **out_thumb) {
    if (!path) return PC_ERR_INVALID_ARG;
    if (out_thumb) *out_thumb = NULL;

    libraw_data_t *lr = libraw_init(0);
    if (!lr) return PC_ERR_MEMORY;

    if (libraw_open_file(lr, path) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    if (out_exif) {
        pc_fill_exif_from_libraw(lr, path, out_exif);
    }

    pc_image_t *img = NULL;
    if (load_thumb && out_thumb) {
        int target = max_dim > 0 ? max_dim : 360;
        if (libraw_unpack_thumb(lr) == LIBRAW_SUCCESS) {
            int errc = 0;
            libraw_processed_image_t *thumb = libraw_dcraw_make_mem_thumb(lr, &errc);
            if (thumb && errc == LIBRAW_SUCCESS) {
                if (thumb->type == LIBRAW_IMAGE_JPEG) {
                    int jpeg_oriented = 0;
                    if (pc_decode_jpeg_mem_scaled(thumb->data, thumb->data_size, target, &jpeg_oriented, &img) == PC_OK) {
                        if (!jpeg_oriented) {
                            int flip = lr->sizes.flip;
                            if (flip == 3) pc_apply_orientation(&img, 3);
                            else if (flip == 5) pc_apply_orientation(&img, 6);
                            else if (flip == 6) pc_apply_orientation(&img, 8);
                        }
                    }
                } else if (thumb->type == LIBRAW_IMAGE_BITMAP) {
                    pc_convert_libraw_mem_image(thumb, &img);
                }
                libraw_dcraw_clear_mem(thumb);
            }
        }
    }

    libraw_close(lr);

    if (load_thumb && out_thumb) {
        int target = max_dim > 0 ? max_dim : 360;
        if (img) {
            pc_scale_if_needed(&img, target);
            *out_thumb = img;
            return PC_OK;
        }
        /* Fallback to half-size RAW demosaic only if no embedded thumb existed */
        return pc_raw_load_image(path, target, 1, out_thumb);
    }
    return PC_OK;
}

pc_status_t pc_raw_load_thumbnail(const char *path, int max_dim, pc_image_t **out_img) {
    if (!path || !out_img) return PC_ERR_INVALID_ARG;
    return pc_raw_probe_and_thumb(path, max_dim, 1, NULL, out_img);
}

pc_status_t pc_raw_extract_jpeg_thumb_bytes(const char *path,
                                            unsigned char **out_bytes,
                                            size_t *out_len,
                                            int *out_libraw_flip) {
    if (!path || !out_bytes || !out_len) return PC_ERR_INVALID_ARG;
    *out_bytes = NULL;
    *out_len = 0;
    if (out_libraw_flip) *out_libraw_flip = 0;

    libraw_data_t *lr = libraw_init(0);
    if (!lr) return PC_ERR_MEMORY;

    if (libraw_open_file(lr, path) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    int flip = lr->sizes.flip;
    if (libraw_unpack_thumb(lr) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    int errc = 0;
    libraw_processed_image_t *thumb = libraw_dcraw_make_mem_thumb(lr, &errc);
    if (!thumb || errc != LIBRAW_SUCCESS || thumb->type != LIBRAW_IMAGE_JPEG || thumb->data_size == 0) {
        if (thumb) libraw_dcraw_clear_mem(thumb);
        libraw_close(lr);
        return PC_ERR_UNSUPPORTED;
    }

    unsigned char *copy = (unsigned char *)malloc((size_t)thumb->data_size);
    if (!copy) {
        libraw_dcraw_clear_mem(thumb);
        libraw_close(lr);
        return PC_ERR_MEMORY;
    }
    memcpy(copy, thumb->data, (size_t)thumb->data_size);
    *out_bytes = copy;
    *out_len = (size_t)thumb->data_size;
    if (out_libraw_flip) *out_libraw_flip = flip;

    libraw_dcraw_clear_mem(thumb);
    libraw_close(lr);
    return PC_OK;
}

typedef struct {
    pc_image_t *img;
    float scale;
} pc_raw_scale_ctx_t;

static void pc_raw_scale_rows(int y0, int y1, void *arg) {
    pc_raw_scale_ctx_t *c = (pc_raw_scale_ctx_t *)arg;
    int w = c->img->width;
    float s = c->scale;
    for (int y = y0; y < y1; y++) {
        float *row = c->img->pixels + (size_t)y * (size_t)w * 4;
        for (int x = 0; x < w; x++) {
            float *p = row + (size_t)x * 4;
            p[0] = fmaxf(0.0f, p[0] * s);
            p[1] = fmaxf(0.0f, p[1] * s);
            p[2] = fmaxf(0.0f, p[2] * s);
            p[3] = 1.0f;
        }
    }
}

static void pc_percentiles_linear_luma(const pc_image_t *img, int is_linear_scale, float scale,
                                       float *out_p50, float *out_p92) {
    if (out_p50) *out_p50 = 0.0f;
    if (out_p92) *out_p92 = 0.0f;
    if (!img || !img->pixels) return;
    size_t n = (size_t)img->width * (size_t)img->height;
    if (n == 0) return;
    size_t step = n > 20000 ? n / 10000 : 1;
    uint32_t bins[128] = {0};
    uint64_t total = 0;
    for (size_t i = 0; i < n; i += step) {
        const float *p = img->pixels + i * 4;
        float r, g, b;
        if (is_linear_scale) {
            r = fmaxf(0.0f, p[0] * scale);
            g = fmaxf(0.0f, p[1] * scale);
            b = fmaxf(0.0f, p[2] * scale);
        } else {
            r = pc_srgb_to_linear(pc_clampf(p[0], 0.0f, 1.0f));
            g = pc_srgb_to_linear(pc_clampf(p[1], 0.0f, 1.0f));
            b = pc_srgb_to_linear(pc_clampf(p[2], 0.0f, 1.0f));
        }
        float y = pc_luma(r, g, b);
        if (y < 1e-4f) continue;
        /* Log2-spaced bins spanning [1/512 .. 2.0] for accurate dark/bright percentiles */
        float norm = (log2f(fmaxf(y, 1.0f / 512.0f)) + 9.0f) / 10.0f;
        int bi = pc_clampi((int)(norm * 127.0f + 0.5f), 0, 127);
        bins[bi]++;
        total++;
    }
    if (total == 0) return;
    uint64_t t50 = total / 2;
    uint64_t t92 = (total * 92) / 100;
    uint64_t acc = 0;
    int got50 = 0;
    int b50 = 64, b92 = 100;
    for (int i = 0; i < 128; i++) {
        acc += bins[i];
        if (!got50 && acc >= t50) { b50 = i; got50 = 1; }
        if (acc >= t92) { b92 = i; break; }
    }
    if (out_p50) *out_p50 = exp2f(((float)b50 / 127.0f) * 10.0f - 9.0f);
    if (out_p92) *out_p92 = exp2f(((float)b92 / 127.0f) * 10.0f - 9.0f);
}

/* LibRaw reports progress at the end of its pre-interpolation stage, when `image` holds the scaled mosaic.
 * That is the place to demosaic it here, with LibRaw's own single-threaded step switched off. */
typedef struct pc_raw_ahd {
    libraw_data_t *lr;
    float exp_shift;
    int done;
} pc_raw_ahd_t;

typedef struct pc_raw_shift_ctx {
    uint16_t (*image)[4];
    int w;
    float shift;
} pc_raw_shift_ctx_t;

static void pc_raw_shift_rows(int y0, int y1, void *arg) {
    pc_raw_shift_ctx_t *c = (pc_raw_shift_ctx_t *)arg;
    uint16_t *px = c->image[(size_t)y0 * (size_t)c->w];
    size_t n = (size_t)(y1 - y0) * (size_t)c->w * 4;
    for (size_t i = 0; i < n; i++) px[i] = (uint16_t)((float)px[i] * c->shift);
}

static int pc_raw_progress(void *data, enum LibRaw_progress stage, int iteration, int expected) {
    pc_raw_ahd_t *a = (pc_raw_ahd_t *)data;
    if (stage == LIBRAW_PROGRESS_PRE_INTERPOLATE && iteration + 1 == expected && !a->done) {
        libraw_data_t *lr = a->lr;
        /* LibRaw lowers the exposure between this point and the demosaic; the order matters for its rounding */
        if (a->exp_shift > 0.0f) {
            pc_raw_shift_ctx_t c = { lr->image, lr->sizes.iwidth, a->exp_shift };
            pc_parallel_rows(lr->sizes.iheight, pc_raw_shift_rows, &c);
            lr->color.data_maximum = (unsigned)((float)lr->color.data_maximum * a->exp_shift);
            lr->color.maximum = (unsigned)((float)lr->color.maximum * a->exp_shift);
        }
        a->done = pc_demosaic_ahd(lr->image, lr->sizes.iwidth, lr->sizes.iheight,
                                  lr->idata.filters, (const float (*)[4])lr->color.rgb_cam) == PC_OK;
    }
    return 0;
}

static int pc_raw_process(libraw_data_t *lr) {
    pc_raw_ahd_t ahd = { lr, 0.0f, 0 };
    int exp_correc = lr->params.exp_correc;
    int bayer_rgb = !lr->params.half_size && lr->params.user_qual == 3 &&
                    lr->idata.filters > 1000 && lr->idata.colors == 3 && !lr->params.four_color_rgb &&
                    (!exp_correc || lr->params.exp_shift <= 1.0f);
    if (bayer_rgb) {
        if (exp_correc) ahd.exp_shift = lr->params.exp_shift;
        lr->params.exp_correc = 0;
        lr->params.no_interpolation = 1;
        libraw_set_progress_handler(lr, pc_raw_progress, &ahd);
    }
    int rc = libraw_dcraw_process(lr);
    libraw_set_progress_handler(lr, NULL, NULL);
    lr->params.no_interpolation = 0;
    lr->params.exp_correc = exp_correc;
    if (bayer_rgb && !ahd.done) rc = libraw_dcraw_process(lr); /* LibRaw's own demosaic */
    return rc;
}

pc_status_t pc_raw_load_image(const char *path, int max_dim, int half_size, pc_image_t **out_img) {
    return pc_raw_load_image_ex(path, max_dim, half_size, out_img, NULL);
}

pc_status_t pc_raw_load_image_ex(const char *path, int max_dim, int half_size,
                                 pc_image_t **out_img, pc_raw_zoom_meta_t *out_meta) {
    if (!path || !out_img) return PC_ERR_INVALID_ARG;
    *out_img = NULL;
    if (out_meta) memset(out_meta, 0, sizeof(*out_meta));

    libraw_data_t *lr = libraw_init(0);
    if (!lr) return PC_ERR_MEMORY;

    if (libraw_open_file(lr, path) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    /* Scene-referred linear 16-bit HDR RAW pipeline with highlight reconstruction */
    lr->params.use_camera_wb = 1;
    lr->params.use_camera_matrix = 1;
    lr->params.output_color = 1;       /* linear sRGB primaries */
    lr->params.output_bps = 16;
    lr->params.gamm[0] = 1.0;          /* linear light (no baked gamma) */
    lr->params.gamm[1] = 1.0;
    lr->params.no_auto_bright = 1;     /* preserve full highlight headroom */
    lr->params.highlight = 5;          /* color-reconstructing highlight recovery */
    lr->params.exp_correc = 1;         /* reserve 1 extra stop [0..2.0] in 16-bit */
    lr->params.exp_shift = 0.5f;
    lr->params.exp_preser = 1.0f;
    lr->params.half_size = (half_size || (max_dim > 0 && max_dim <= 2000)) ? 1 : 0;
    if (!lr->params.half_size) {
        lr->params.user_qual = 3;      /* AHD demosaic */
    }

    /* Apply camera inset cropbox to remove optical-black sensor border (e.g. Sony A7CR) */
    const libraw_image_sizes_t *sz = &lr->sizes;
    int cleft = 0, ctop = 0;
    int cw = sz->iwidth > 0 ? (int)sz->iwidth : (int)sz->width;
    int ch = sz->iheight > 0 ? (int)sz->iheight : (int)sz->height;
    if (sz->raw_inset_crops[0].cwidth > 0 && sz->raw_inset_crops[0].cheight > 0) {
        int il = (int)sz->raw_inset_crops[0].cleft;
        int it = (int)sz->raw_inset_crops[0].ctop;
        int iw = (int)sz->raw_inset_crops[0].cwidth;
        int ih = (int)sz->raw_inset_crops[0].cheight;
        if (il >= 0 && it >= 0 &&
            (sz->raw_width == 0 || il + iw <= sz->raw_width) &&
            (sz->raw_height == 0 || it + ih <= sz->raw_height)) {
            cleft = il; ctop = it; cw = iw; ch = ih;
            lr->params.cropbox[0] = (unsigned int)cleft;
            lr->params.cropbox[1] = (unsigned int)ctop;
            lr->params.cropbox[2] = (unsigned int)cw;
            lr->params.cropbox[3] = (unsigned int)ch;
        }
    }
    int flip = sz->flip;

    /* Extract embedded camera JPEG p50/p92 linear luma to match neutral preview exposure */
    float p50_jpg = 0.0f, p92_jpg = 0.0f;
    if (libraw_unpack_thumb(lr) == LIBRAW_SUCCESS) {
        int terr = 0;
        libraw_processed_image_t *thumb = libraw_dcraw_make_mem_thumb(lr, &terr);
        if (thumb && terr == LIBRAW_SUCCESS) {
            pc_image_t *timg = NULL;
            if (thumb->type == LIBRAW_IMAGE_JPEG) {
                int ori = 0;
                pc_decode_jpeg_mem_scaled(thumb->data, thumb->data_size, 160, &ori, &timg);
            } else if (thumb->type == LIBRAW_IMAGE_BITMAP) {
                pc_convert_libraw_mem_image(thumb, &timg);
            }
            if (timg) {
                pc_percentiles_linear_luma(timg, 0, 1.0f, &p50_jpg, &p92_jpg);
                pc_image_free(timg);
            }
            libraw_dcraw_clear_mem(thumb);
        }
    }

    float baseline_ev = lr->color.dng_levels.baseline_exposure;

    if (libraw_unpack(lr) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    if (pc_raw_process(lr) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    int errc = 0;
    libraw_processed_image_t *mem = libraw_dcraw_make_mem_image(lr, &errc);
    if (!mem || errc != LIBRAW_SUCCESS) {
        if (mem) libraw_dcraw_clear_mem(mem);
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    /* `mem` is a copy: at 60 MP LibRaw's own buffers are 600 MB that need not overlap with the float image */
    libraw_close(lr);
    pc_image_t *img = NULL;
    pc_status_t st = pc_convert_libraw_mem_image(mem, &img);
    libraw_dcraw_clear_mem(mem);

    if (st != PC_OK) return st;

    /* Undo exp_shift=0.5 (x2.0) and apply dual-anchor camera-matched exposure gain */
    float p50_raw = 0.0f, p92_raw = 0.0f;
    pc_percentiles_linear_luma(img, 1, 2.0f, &p50_raw, &p92_raw);
    float base_gain = 1.45f;
    if (p50_jpg > 0.005f && p50_raw > 0.001f && p92_jpg > 0.02f && p92_raw > 0.005f) {
        float g50 = p50_jpg / fmaxf(p50_raw, 0.004f);
        float g92 = p92_jpg / fmaxf(p92_raw, 0.01f);
        base_gain = pc_clampf(0.55f * g50 + 0.45f * g92, 0.65f, 6.5f);
    } else if (baseline_ev != 0.0f && baseline_ev >= -2.0f && baseline_ev <= 3.0f) {
        base_gain = powf(2.0f, baseline_ev);
    }

    float total_scale = 2.0f * base_gain;
    pc_raw_scale_ctx_t sctx = { img, total_scale };
    pc_parallel_rows(img->height, pc_raw_scale_rows, &sctx);
    img->is_linear = 1;

    if (out_meta) {
        pc_copy_str(out_meta->path, sizeof(out_meta->path), path);
        out_meta->cleft = cleft;
        out_meta->ctop = ctop;
        out_meta->cwidth = cw;
        out_meta->cheight = ch;
        out_meta->flip = flip;
        int swap = (flip == 5 || flip == 6);
        out_meta->display_w = swap ? ch : cw;
        out_meta->display_h = swap ? cw : ch;
        out_meta->total_scale = total_scale;
    }

    st = pc_scale_if_needed(&img, max_dim);
    if (st != PC_OK) {
        pc_image_free(img);
        return st;
    }

    *out_img = img;
    return PC_OK;
}

static void pc_inv_libraw_flip_uv(int flip, float u, float v, float *ru, float *rv) {
    switch (flip) {
        case 3: *ru = 1.0f - u; *rv = 1.0f - v; break;
        case 5: *ru = 1.0f - v; *rv = u; break;        /* 90 deg CCW */
        case 6: *ru = v; *rv = 1.0f - u; break;        /* 90 deg CW */
        default: *ru = u; *rv = v; break;
    }
}

pc_status_t pc_raw_load_roi_fullres(const pc_raw_zoom_meta_t *meta,
                                    float norm_x, float norm_y,
                                    float norm_w, float norm_h,
                                    int out_max_dim,
                                    pc_image_t **out_img) {
    if (!meta || meta->path[0] == '\0' || meta->cwidth < 16 || meta->cheight < 16 || !out_img) {
        return PC_ERR_INVALID_ARG;
    }
    *out_img = NULL;

    float u0 = pc_clampf(norm_x, 0.0f, 1.0f);
    float v0 = pc_clampf(norm_y, 0.0f, 1.0f);
    float u1 = pc_clampf(norm_x + norm_w, 0.0f, 1.0f);
    float v1 = pc_clampf(norm_y + norm_h, 0.0f, 1.0f);
    if (u1 <= u0 + 1e-5f || v1 <= v0 + 1e-5f) return PC_ERR_INVALID_ARG;

    float cu[4] = { u0, u1, u0, u1 };
    float cv[4] = { v0, v0, v1, v1 };
    float ru0 = 1.0f, rv0 = 1.0f, ru1 = 0.0f, rv1 = 0.0f;
    for (int i = 0; i < 4; i++) {
        float rx = 0.0f, ry = 0.0f;
        pc_inv_libraw_flip_uv(meta->flip, cu[i], cv[i], &rx, &ry);
        if (rx < ru0) ru0 = rx;
        if (rx > ru1) ru1 = rx;
        if (ry < rv0) rv0 = ry;
        if (ry > rv1) rv1 = ry;
    }
    ru0 = pc_clampf(ru0, 0.0f, 1.0f);
    rv0 = pc_clampf(rv0, 0.0f, 1.0f);
    ru1 = pc_clampf(ru1, 0.0f, 1.0f);
    rv1 = pc_clampf(rv1, 0.0f, 1.0f);

    int max_rx = meta->cleft + meta->cwidth;
    int max_ry = meta->ctop + meta->cheight;
    int rx0 = meta->cleft + (int)floorf(ru0 * (float)meta->cwidth);
    int ry0 = meta->ctop + (int)floorf(rv0 * (float)meta->cheight);
    int rx1 = meta->cleft + (int)ceilf(ru1 * (float)meta->cwidth);
    int ry1 = meta->ctop + (int)ceilf(rv1 * (float)meta->cheight);

    /* Align strictly to 2x2 Bayer mosaic phase boundaries */
    rx0 = (rx0 & ~1);
    ry0 = (ry0 & ~1);
    rx1 = ((rx1 + 1) & ~1);
    ry1 = ((ry1 + 1) & ~1);

    rx0 = pc_clampi(rx0, meta->cleft, max_rx - 16);
    ry0 = pc_clampi(ry0, meta->ctop, max_ry - 16);
    rx1 = pc_clampi(rx1, rx0 + 16, max_rx);
    ry1 = pc_clampi(ry1, ry0 + 16, max_ry);

    libraw_data_t *lr = libraw_init(0);
    if (!lr) return PC_ERR_MEMORY;

    if (libraw_open_file(lr, meta->path) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    lr->params.use_camera_wb = 1;
    lr->params.use_camera_matrix = 1;
    lr->params.output_color = 1;
    lr->params.output_bps = 16;
    lr->params.gamm[0] = 1.0;
    lr->params.gamm[1] = 1.0;
    lr->params.no_auto_bright = 1;
    lr->params.highlight = 5;
    lr->params.exp_correc = 1;
    lr->params.exp_shift = 0.5f;
    lr->params.exp_preser = 1.0f;
    lr->params.half_size = 0;
    lr->params.user_qual = 2;          /* PPG demosaic: crisp & fast on cropbox */
    lr->params.cropbox[0] = (unsigned int)rx0;
    lr->params.cropbox[1] = (unsigned int)ry0;
    lr->params.cropbox[2] = (unsigned int)(rx1 - rx0);
    lr->params.cropbox[3] = (unsigned int)(ry1 - ry0);

    if (libraw_unpack(lr) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }
    if (libraw_dcraw_process(lr) != LIBRAW_SUCCESS) {
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    int errc = 0;
    libraw_processed_image_t *mem = libraw_dcraw_make_mem_image(lr, &errc);
    if (!mem || errc != LIBRAW_SUCCESS) {
        if (mem) libraw_dcraw_clear_mem(mem);
        libraw_close(lr);
        return PC_ERR_DECODE;
    }

    pc_image_t *img = NULL;
    pc_status_t st = pc_convert_libraw_mem_image(mem, &img);
    libraw_dcraw_clear_mem(mem);
    libraw_close(lr);
    if (st != PC_OK) return st;

    pc_raw_scale_ctx_t sctx = { img, meta->total_scale };
    pc_parallel_rows(img->height, pc_raw_scale_rows, &sctx);
    img->is_linear = 1;

    st = pc_scale_if_needed(&img, out_max_dim);
    if (st != PC_OK) {
        pc_image_free(img);
        return st;
    }

    *out_img = img;
    return PC_OK;
}
