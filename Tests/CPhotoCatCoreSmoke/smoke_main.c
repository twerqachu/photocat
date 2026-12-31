#include "photocat_core.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <direct.h>
#define SMOKE_MKDIR(p) _mkdir(p)
#else
#include <sys/stat.h>
#define SMOKE_MKDIR(p) mkdir((p), 0755)
#endif

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s (line %d)\n", msg, __LINE__); \
        return 1; \
    } \
} while (0)

/* Internal (pc_internal.h) */
pc_status_t pc_demosaic_ahd(uint16_t (*image)[4], int w, int h, uint32_t filters, const float rgb_cam[3][4]);

/* An RGGB mosaic of a smooth picture must come back within a small error, across tile borders too */
static int smoke_demosaic(void) {
    const int w = 1100, h = 700;
    const uint32_t rggb = 0x94949494u;
    static const float cam[3][4] = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}};
    uint16_t (*im)[4] = calloc((size_t)w * (size_t)h, sizeof(*im));
    if (!im) return -1;
    for (int pass = 0; pass < 2; pass++) {
        int worst = 0;
        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int want[3] = { 8000 + x * 20, 12000 + y * 25, 30000 - x * 10 };
                uint16_t *px = im[(size_t)y * (size_t)w + (size_t)x];
                if (pass == 0) {
                    int c = (int)(rggb >> (((y << 1 & 14) | (x & 1)) << 1) & 3);
                    px[c] = (uint16_t)want[c];
                } else {
                    for (int c = 0; c < 3; c++) {
                        int e = abs((int)px[c] - want[c]);
                        if (e > worst) worst = e;
                    }
                }
            }
        }
        if (pass == 0 && pc_demosaic_ahd(im, w, h, rggb, cam) != PC_OK) { free(im); return -1; }
        if (pass == 1) { free(im); return worst; }
    }
    return -1;
}

static const char *smoke_platform(void) {
#if defined(__APPLE__)
    return "macOS";
#elif defined(_WIN32)
    return "Windows";
#elif defined(__linux__)
    return "Linux";
#else
    return "Unix";
#endif
}

int main(void) {
    printf("PhotoCat C11 Core Smoke Test — platform=%s gpu=%s\n",
           smoke_platform(), pc_gpu_device_name());

    const char *dir = "photocat_smoke_tmp";
    SMOKE_MKDIR(dir);

    /* 1. Image creation & synthetic gradient */
    pc_image_t *img = NULL;
    CHECK(pc_image_create(160, 120, &img) == PC_OK && img != NULL, "pc_image_create");
    for (int y = 0; y < img->height; y++) {
        for (int x = 0; x < img->width; x++) {
            size_t idx = ((size_t)y * (size_t)img->width + (size_t)x) * 4;
            img->pixels[idx + 0] = (float)x / 159.0f;
            img->pixels[idx + 1] = (float)y / 119.0f;
            img->pixels[idx + 2] = 0.5f + 0.4f * sinf((float)x * 0.08f);
            img->pixels[idx + 3] = 1.0f;
        }
    }

    /* 2. Resize */
    pc_image_t *resized = NULL;
    CHECK(pc_image_resize(img, 80, 60, &resized) == PC_OK && resized != NULL, "pc_image_resize");
    CHECK(resized->width == 80 && resized->height == 60, "resized dims");
    pc_image_free(resized);

    /* 3. Histogram, Vectorscope, HSL sample */
    pc_histogram_t hist;
    CHECK(pc_compute_histogram(img, &hist) == PC_OK, "pc_compute_histogram");
    uint32_t vgrid[64 * 64] = {0};
    uint32_t vmax = 0;
    CHECK(pc_compute_vectorscope(img, vgrid, &vmax) == PC_OK && vmax > 0, "pc_compute_vectorscope");
    float sh = 0, ss = 0, sl = 0;
    CHECK(pc_sample_hsl_at(img, 0.75f, 0.25f, &sh, &ss, &sl) == PC_OK, "pc_sample_hsl_at");

    /* 4. Edit pipeline: Develop + Calibration + Point Color + Masks + Structure */
    pc_edit_params_t *p = (pc_edit_params_t *)calloc(1, sizeof(*p));
    pc_edit_params_t *p2 = (pc_edit_params_t *)calloc(1, sizeof(*p2));
    CHECK(p && p2, "alloc params");
    pc_edit_params_default(p);
    p->enabled_tools |= PC_TOOL_DEVELOP | PC_TOOL_CALIBRATION | PC_TOOL_POINT_COLOR |
                        PC_TOOL_MASKS | PC_TOOL_STRUCTURE;
    p->exposure = 0.45f;
    p->contrast = 18.0f;
    p->structure_amount = 20.0f;
    p->cal_shadow_tint = 15.0f;
    p->cal_blue_hue = -25.0f;
    p->point_colors[0].enabled = 1;
    p->point_colors[0].src_h = sh;
    p->point_colors[0].src_s = ss;
    p->point_colors[0].src_l = sl;
    p->point_colors[0].range = 40.0f;
    p->point_colors[0].shift_h = 35.0f;
    p->mask_count = 1;
    p->masks[0].id = 42;
    p->masks[0].enabled = 1;
    p->masks[0].type = PC_MASK_RADIAL;
    p->masks[0].opacity = 100.0f;
    p->masks[0].feather = 30.0f;
    p->masks[0].x0 = 0.5f;
    p->masks[0].y0 = 0.5f;
    p->masks[0].rx = 0.4f;
    p->masks[0].ry = 0.4f;
    p->masks[0].exposure = 0.6f;

    pc_image_t *out = NULL;
    CHECK(pc_process_image(img, p, 0, &out) == PC_OK && out != NULL, "pc_process_image");
    CHECK(fabsf(out->pixels[0] - img->pixels[0]) > 0.005f ||
          fabsf(out->pixels[40 * 160 * 4 + 80 * 4] - img->pixels[40 * 160 * 4 + 80 * 4]) > 0.01f,
          "pipeline modified pixels");

    /* Mask overlay */
    pc_rgba8_t *overlay = NULL;
    CHECK(pc_mask_render_overlay(img, p, 0, &overlay) == PC_OK && overlay != NULL, "pc_mask_render_overlay");
    CHECK(overlay->width == 160 && overlay->height == 120, "overlay dims");
    pc_rgba8_free(overlay);

    /* 5. JSON round-trip */
    char *json = NULL;
    CHECK(pc_edit_params_to_json(p, &json) == PC_OK && json != NULL, "pc_edit_params_to_json");
    CHECK(pc_edit_params_from_json(json, p2) == PC_OK, "pc_edit_params_from_json");
    CHECK(fabsf(p2->exposure - 0.45f) < 0.001f && p2->mask_count == 1, "json round-trip");
    pc_free_string(json);

    /* 6. Lens profile lookup & apply */
    pc_lens_profile_t lp;
    CHECK(pc_lens_match_profile("Sony", "ILCE-7CR", "FE 24-70mm F2.8 GM II", 35.0, &lp) == PC_OK,
          "pc_lens_match_profile");
    CHECK(lp.found == 1, "built-in Sony 24-70 profile found");
    p->optics_auto_profile = 1;
    p->optics_profile_a = lp.a;
    p->optics_profile_b = lp.b;
    p->optics_profile_c = lp.c;
    p->optics_profile_k1 = lp.k1;
    p->optics_profile_k2 = lp.k2;
    p->optics_profile_vr = lp.vr;
    p->optics_profile_vb = lp.vb;
    CHECK(pc_lens_apply_in_place(out, p) == PC_OK, "pc_lens_apply_in_place");

    /* 7. Export & reload JPEG / PNG / TIFF / WebP */
    const struct { const char *name; int fmt; } fmts[] = {
        { "photocat_smoke_tmp/test.jpg",  PC_EXPORT_JPEG },
        { "photocat_smoke_tmp/test.png",  PC_EXPORT_PNG  },
        { "photocat_smoke_tmp/test.tiff", PC_EXPORT_TIFF },
        { "photocat_smoke_tmp/test.webp", PC_EXPORT_WEBP },
    };
    for (int i = 0; i < 4; i++) {
        pc_export_options_t opt = { fmts[i].fmt, 90, 8, PC_RESIZE_NONE, 0, PC_CS_SRGB };
        CHECK(pc_image_export(out, fmts[i].name, &opt) == PC_OK, "pc_image_export");
        pc_image_t *reloaded = NULL;
        CHECK(pc_image_load(fmts[i].name, 0, 0, &reloaded) == PC_OK && reloaded != NULL, "pc_image_load");
        CHECK(reloaded->width == 160 && reloaded->height == 120, "reloaded dims");
        pc_image_free(reloaded);
    }

    /* 8. XMP Sidecar write/read round-trip */
    CHECK(pc_xmp_write_sidecar("photocat_smoke_tmp/test.jpg", p, 5, 1, 1, 1, 46.54, 12.13) == PC_OK,
          "pc_xmp_write_sidecar");
    int rating = 0, flag = 0, fav = 0, has_gps = 0;
    double lat = 0, lon = 0;
    pc_edit_params_default(p2);
    CHECK(pc_xmp_read_sidecar("photocat_smoke_tmp/test.jpg", p2, &rating, &flag, &fav, &has_gps, &lat, &lon) == PC_OK,
          "pc_xmp_read_sidecar");
    if (!(rating == 5 && flag == 1 && fav == 1 && has_gps == 1)) {
        fprintf(stderr, "XMP got: rating=%d flag=%d fav=%d has_gps=%d lat=%f lon=%f\n",
                rating, flag, fav, has_gps, lat, lon);
        FILE *xf = fopen("photocat_smoke_tmp/test.xmp", "rb");
        if (xf) {
            char xbuf[2048];
            size_t xn = fread(xbuf, 1, sizeof(xbuf) - 1, xf);
            fclose(xf);
            xbuf[xn] = '\0';
            fprintf(stderr, "XMP file:\n%s\n", xbuf);
        }
    }
    CHECK(rating == 5 && flag == 1 && fav == 1 && has_gps == 1, "xmp metadata");
    CHECK(fabsf(p2->exposure - 0.45f) < 0.01f, "xmp exposure");

    /* 9. SQLite Catalog + Virtual Copy */
    pc_catalog_t *cat = NULL;
    CHECK(pc_catalog_open("photocat_smoke_tmp/catalog.sqlite3", "photocat_smoke_tmp/thumbs", &cat) == PC_OK,
          "pc_catalog_open");
    int64_t id1 = 0, id_copy = 0;
    CHECK(pc_catalog_import_path(cat, "photocat_smoke_tmp/test.jpg", &id1) == PC_OK && id1 > 0,
          "pc_catalog_import_path");
    CHECK(pc_catalog_create_virtual_copy(cat, id1, "B&W Copy", &id_copy) == PC_OK && id_copy > 0 && id_copy != id1,
          "pc_catalog_create_virtual_copy");
    pc_catalog_close(cat);

    /* 10. Demosaic */
    int worst = smoke_demosaic();
    if (worst < 0 || worst > 60) fprintf(stderr, "demosaic error: %d of 65535\n", worst);
    CHECK(worst >= 0 && worst <= 60, "pc_demosaic_ahd");

    free(p);
    free(p2);
    pc_image_free(out);
    pc_image_free(img);

    printf("ALL C11 SMOKE CHECKS PASSED (%s)\n", smoke_platform());
    return 0;
}
