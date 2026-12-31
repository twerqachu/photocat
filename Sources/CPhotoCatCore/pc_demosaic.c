#include "pc_internal.h"

/* ============================================================================
 * Adaptive Homogeneity-Directed demosaic on all cores.
 *
 * The same algorithm as dcraw / LibRaw quality 3 (Hirakawa & Parks, implemented there by Paul Lee and
 * Dave Coffin) with the same integer arithmetic, so the result matches
 * apart from a few pixels per hundred thousand that rounding tips to the other direction. LibRaw works through its tiles on
 * one thread; the tiles do not depend on each other, so here they are spread over the thread pool.
 * ============================================================================ */

#define TS 512                 /* tile side */
#define TILE_STEP (TS - 6)     /* tiles overlap by the 3 px that each stage loses at its edge */
#define TILE_UNITS 256         /* pc_parallel_rows runs short ranges on one thread */

typedef struct pc_ahd_ctx {
    uint16_t (*image)[4];
    int w, h;
    uint32_t filters;
    int tiles_x, tiles_y;
    float xyz_cam[3][3];
    const float *cbrt_lut;
    _Atomic int failed;
} pc_ahd_ctx_t;

typedef struct pc_ahd_tile {
    uint16_t rgb[2][TS][TS][3];
    int16_t lab[2][TS][TS][3];
    uint8_t homo[TS][TS][2];
} pc_ahd_tile_t;

#define FC(row, col) ((ctx->filters >> ((((row) << 1 & 14) | ((col) & 1)) << 1)) & 3)

static inline int pc_clip16(int v) { return v < 0 ? 0 : (v > 65535 ? 65535 : v); }
static inline int pc_mini(int a, int b) { return a < b ? a : b; }
static inline int pc_maxi(int a, int b) { return a > b ? a : b; }
static inline int pc_between(int v, int a, int b) {
    int lo = pc_mini(a, b), hi = pc_maxi(a, b);
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline void pc_ahd_lab(const pc_ahd_ctx_t *ctx, const uint16_t rgb[3], int16_t lab[3]) {
    float xyz[3];
    for (int i = 0; i < 3; i++) {
        float v = 0.5f;
        for (int c = 0; c < 3; c++) v += ctx->xyz_cam[i][c] * rgb[c];
        xyz[i] = ctx->cbrt_lut[pc_clip16((int)v)];
    }
    lab[0] = (int16_t)(64 * (116 * xyz[1] - 16));
    lab[1] = (int16_t)(64 * 500 * (xyz[0] - xyz[1]));
    lab[2] = (int16_t)(64 * 200 * (xyz[1] - xyz[2]));
}

static void pc_ahd_border(const pc_ahd_ctx_t *ctx, int border) {
    for (int row = 0; row < ctx->h; row++) {
        for (int col = 0; col < ctx->w; col++) {
            if (col == border && row >= border && row < ctx->h - border) col = ctx->w - border;
            uint32_t sum[8] = {0};
            for (int y = row - 1; y <= row + 1; y++) {
                for (int x = col - 1; x <= col + 1; x++) {
                    if (y < 0 || x < 0 || y >= ctx->h || x >= ctx->w) continue;
                    int f = (int)FC(y, x);
                    sum[f] += ctx->image[(size_t)y * (size_t)ctx->w + (size_t)x][f];
                    sum[f + 4]++;
                }
            }
            int f = (int)FC(row, col);
            uint16_t *px = ctx->image[(size_t)row * (size_t)ctx->w + (size_t)col];
            for (int c = 0; c < 3; c++) {
                if (c != f && sum[c + 4]) px[c] = (uint16_t)(sum[c] / sum[c + 4]);
            }
        }
    }
}

static void pc_ahd_one_tile(const pc_ahd_ctx_t *ctx, pc_ahd_tile_t *t, int top, int left) {
    const int w = ctx->w, h = ctx->h;

    /* Green, once along rows and once along columns */
    for (int row = top; row < pc_mini(top + TS, h - 2); row++) {
        int col = left + (int)(FC(row, left) & 1);
        for (int c = (int)FC(row, col); col < pc_mini(left + TS, w - 2); col += 2) {
            uint16_t (*pix)[4] = ctx->image + (size_t)row * (size_t)w + (size_t)col;
            int v = ((pix[-1][1] + pix[0][c] + pix[1][1]) * 2 - pix[-2][c] - pix[2][c]) >> 2;
            t->rgb[0][row - top][col - left][1] = (uint16_t)pc_between(v, pix[-1][1], pix[1][1]);
            v = ((pix[-w][1] + pix[0][c] + pix[w][1]) * 2 - pix[-2 * w][c] - pix[2 * w][c]) >> 2;
            t->rgb[1][row - top][col - left][1] = (uint16_t)pc_between(v, pix[-w][1], pix[w][1]);
        }
    }

    /* Red and blue from the colour differences, then CIELab */
    for (int d = 0; d < 2; d++) {
        for (int row = top + 1; row < pc_mini(top + TS - 1, h - 3); row++) {
            for (int col = left + 1; col < pc_mini(left + TS - 1, w - 3); col++) {
                uint16_t (*pix)[4] = ctx->image + (size_t)row * (size_t)w + (size_t)col;
                uint16_t (*rix)[3] = &t->rgb[d][row - top][col - left];
                int c = 2 - (int)FC(row, col), v;
                if (c == 1) {
                    c = (int)FC(row + 1, col);
                    v = pix[0][1] + ((pix[-1][2 - c] + pix[1][2 - c] - rix[-1][1] - rix[1][1]) >> 1);
                    rix[0][2 - c] = (uint16_t)pc_clip16(v);
                    v = pix[0][1] + ((pix[-w][c] + pix[w][c] - rix[-TS][1] - rix[TS][1]) >> 1);
                } else {
                    v = rix[0][1] + ((pix[-w - 1][c] + pix[-w + 1][c] + pix[w - 1][c] + pix[w + 1][c]
                                      - rix[-TS - 1][1] - rix[-TS + 1][1] - rix[TS - 1][1] - rix[TS + 1][1] + 1) >> 2);
                }
                rix[0][c] = (uint16_t)pc_clip16(v);
                c = (int)FC(row, col);
                rix[0][c] = pix[0][c];
                pc_ahd_lab(ctx, rix[0], t->lab[d][row - top][col - left]);
            }
        }
    }

    /* How many neighbours look alike, for each direction */
    static const int kDir[4] = { -1, 1, -TS, TS };
    memset(t->homo, 0, sizeof(t->homo));
    for (int tr = 2; tr < pc_mini(TS - 2, h - 4 - top); tr++) {
        for (int tc = 2; tc < pc_mini(TS - 2, w - 4 - left); tc++) {
            int ld[2][4], abd[2][4];
            for (int d = 0; d < 2; d++) {
                int16_t (*lix)[3] = &t->lab[d][tr][tc];
                for (int i = 0; i < 4; i++) {
                    int16_t *nb = lix[kDir[i]];
                    int da = lix[0][1] - nb[1], db = lix[0][2] - nb[2];
                    ld[d][i] = abs(lix[0][0] - nb[0]);
                    abd[d][i] = (int)((uint32_t)da * (uint32_t)da + (uint32_t)db * (uint32_t)db);
                }
            }
            /* unsigned, as in LibRaw: the squares can exceed 31 bits */
            int leps = pc_mini(pc_maxi(ld[0][0], ld[0][1]), pc_maxi(ld[1][2], ld[1][3]));
            uint32_t a0 = (uint32_t)abd[0][0] > (uint32_t)abd[0][1] ? (uint32_t)abd[0][0] : (uint32_t)abd[0][1];
            uint32_t a1 = (uint32_t)abd[1][2] > (uint32_t)abd[1][3] ? (uint32_t)abd[1][2] : (uint32_t)abd[1][3];
            uint32_t abeps = a0 < a1 ? a0 : a1;
            for (int d = 0; d < 2; d++) {
                int cnt = 0;
                for (int i = 0; i < 4; i++) cnt += (ld[d][i] <= leps) & ((uint32_t)abd[d][i] <= abeps);
                t->homo[tr][tc][d] = (uint8_t)cnt;
            }
        }
    }

    /* Keep the direction with the more even surroundings */
    for (int tr = 3; tr < pc_mini(TS - 3, h - 5 - top); tr++) {
        uint16_t (*out)[4] = ctx->image + (size_t)(top + tr) * (size_t)w + (size_t)left;
        for (int tc = 3; tc < pc_mini(TS - 3, w - 5 - left); tc++) {
            int hm[2] = {0, 0};
            for (int i = tr - 1; i <= tr + 1; i++) {
                for (int j = tc - 1; j <= tc + 1; j++) {
                    hm[0] += t->homo[i][j][0];
                    hm[1] += t->homo[i][j][1];
                }
            }
            const uint16_t *a = t->rgb[0][tr][tc], *b = t->rgb[1][tr][tc];
            /* The sensor's own value stays as it is: neighbouring tiles may be reading it */
            int own = (int)FC(top + tr, left + tc);
            for (int c = 0; c < 3; c++) {
                if (c == own) continue;
                out[tc][c] = hm[0] != hm[1] ? (hm[1] > hm[0] ? b[c] : a[c]) : (uint16_t)((a[c] + b[c]) >> 1);
            }
        }
    }
}

static void pc_ahd_units(int u0, int u1, void *arg) {
    pc_ahd_ctx_t *ctx = (pc_ahd_ctx_t *)arg;
    pc_ahd_tile_t *t = NULL;
    for (int u = u0; u < u1; u++) {
        if (u % TILE_UNITS != 0) continue;
        if (!t && !(t = (pc_ahd_tile_t *)calloc(1, sizeof(*t)))) { ctx->failed = 1; return; }
        int i = u / TILE_UNITS;
        pc_ahd_one_tile(ctx, t, 2 + (i / ctx->tiles_x) * TILE_STEP, 2 + (i % ctx->tiles_x) * TILE_STEP);
    }
    free(t);
}

pc_status_t pc_demosaic_ahd(uint16_t (*image)[4], int w, int h, uint32_t filters, const float rgb_cam[3][4]) {
    if (!image || w < 32 || h < 32 || filters <= 1000) return PC_ERR_INVALID_ARG;
    static const double kXyzRgb[3][3] = {
        { 0.4124564, 0.3575761, 0.1804375 },
        { 0.2126729, 0.7151522, 0.0721750 },
        { 0.0193339, 0.1191920, 0.9503041 }
    };
    static const float kD65[3] = { 0.95047f, 1.0f, 1.08883f };

    float *lut = (float *)malloc(0x10000 * sizeof(float));
    if (!lut) return PC_ERR_MEMORY;
    for (int i = 0; i < 0x10000; i++) {
        float r = (float)i / 65535.0f;
        lut[i] = (float)(r > 0.008856 ? pow((double)r, 1.0 / 3.0) : 7.787 * r + 16.0 / 116.0);
    }

    pc_ahd_ctx_t ctx = { image, w, h, filters, 0, 0, {{0}}, lut, 0 };
    for (int i = 0; i < 3; i++) {
        for (int j = 0; j < 3; j++) {
            for (int k = 0; k < 3; k++) ctx.xyz_cam[i][j] += (float)(kXyzRgb[i][k] * rgb_cam[k][j] / kD65[i]);
        }
    }
    pc_ahd_border(&ctx, 5);
    ctx.tiles_x = (w - 7 + TILE_STEP - 1) / TILE_STEP;
    ctx.tiles_y = (h - 7 + TILE_STEP - 1) / TILE_STEP;
    pc_parallel_rows(ctx.tiles_x * ctx.tiles_y * TILE_UNITS, pc_ahd_units, &ctx);
    free(lut);
    return ctx.failed ? PC_ERR_MEMORY : PC_OK;
}
