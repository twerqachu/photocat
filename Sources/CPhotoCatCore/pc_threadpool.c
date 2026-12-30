#include "pc_internal.h"

#include <ctype.h>
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <dispatch/dispatch.h>
#elif defined(_WIN32)
#include <windows.h>
#endif

/* ============================================================================
 * L1-cached sRGB <-> Linear 4096-entry lookup tables
 * ============================================================================ */

float pc_lut_s2l[PC_COLOR_LUT_SIZE + 1];
float pc_lut_l2s[PC_COLOR_LUT_SIZE + 1];
static pthread_once_t g_lut_once = PTHREAD_ONCE_INIT;

static void pc_build_fast_luts(void) {
    const float inv = 1.0f / (float)PC_COLOR_LUT_SIZE;
    for (int i = 0; i <= PC_COLOR_LUT_SIZE; i++) {
        float c = (float)i * inv;
        pc_lut_s2l[i] = pc_srgb_to_linear(c);
        pc_lut_l2s[i] = pc_linear_to_srgb(c);
    }
}

void pc_init_fast_luts(void) {
    pthread_once(&g_lut_once, pc_build_fast_luts);
}

#ifdef __APPLE__
typedef struct {
    int height;
    int chunks;
    pc_row_fn fn;
    void *ctx;
} pc_gcd_ctx_t;

static void pc_gcd_trampoline(void *arg, size_t idx) {
    pc_gcd_ctx_t *g = (pc_gcd_ctx_t *)arg;
    int i = (int)idx;
    int y0 = (int)(((int64_t)i * g->height) / g->chunks);
    int y1 = (int)(((int64_t)(i + 1) * g->height) / g->chunks);
    if (y1 > y0) g->fn(y0, y1, g->ctx);
}

static int pc_num_threads(void) {
    static int cached = 0;
    if (cached <= 0) {
        long n = sysconf(_SC_NPROCESSORS_ONLN);
        if (n < 1) n = 1;
        if (n > 16) n = 16;
        cached = (int)n;
    }
    return cached;
}

void pc_parallel_rows(int height, pc_row_fn fn, void *ctx) {
    if (!fn || height <= 0) return;
    int threads = pc_num_threads();
    if (threads <= 1 || height < 48) {
        fn(0, height, ctx);
        return;
    }
    /* Two chunks per core: GCD hands them out dynamically, so slower cores never hold up a pass */
    int chunks = threads * 2;
    if (chunks > height / 12) chunks = height / 12;
    if (chunks < 2) chunks = 2;
    pc_gcd_ctx_t gc = { height, chunks, fn, ctx };
    dispatch_apply_f((size_t)chunks,
                     dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0),
                     &gc,
                     pc_gcd_trampoline);
}
#else
typedef struct {
    int y0;
    int y1;
    pc_row_fn fn;
    void *ctx;
} pc_worker_job_t;

static void *pc_worker_entry(void *arg) {
    pc_worker_job_t *job = (pc_worker_job_t *)arg;
    job->fn(job->y0, job->y1, job->ctx);
    return NULL;
}

static int pc_num_threads(void) {
#ifdef _WIN32
    SYSTEM_INFO si;
    GetSystemInfo(&si);
    int n = (int)si.dwNumberOfProcessors;
#else
    long n = sysconf(_SC_NPROCESSORS_ONLN);
#endif
    if (n < 1) return 1;
    if (n > 8) return 8;
    return (int)n;
}

void pc_parallel_rows(int height, pc_row_fn fn, void *ctx) {
    if (!fn || height <= 0) return;

    int threads = pc_num_threads();
    if (threads <= 1 || height < 64) {
        fn(0, height, ctx);
        return;
    }
    if (threads > height) threads = height;

    pthread_t tids[8];
    pc_worker_job_t jobs[8];

    for (int i = 0; i < threads; i++) {
        int y0 = (i * height) / threads;
        int y1 = ((i + 1) * height) / threads;
        jobs[i].y0 = y0;
        jobs[i].y1 = y1;
        jobs[i].fn = fn;
        jobs[i].ctx = ctx;

        if (i == threads - 1) {
            fn(y0, y1, ctx);
        } else {
            if (pthread_create(&tids[i], NULL, pc_worker_entry, &jobs[i]) != 0) {
                fn(y0, y1, ctx);
                tids[i] = 0;
            }
        }
    }

    for (int i = 0; i < threads - 1; i++) {
        if (tids[i] != 0) {
            pthread_join(tids[i], NULL);
        }
    }
}
#endif

/* ============================================================================
 * O(W*H) Sliding-window box blur
 * ============================================================================ */

typedef struct {
    const float *src;
    float *dst;
    int w;
    int h;
    int r;
    int channels;
} pc_blur_ctx_t;

static void pc_blur_h_rows(int y0, int y1, void *arg) {
    pc_blur_ctx_t *c = (pc_blur_ctx_t *)arg;
    int w = c->w;
    int r = c->r;
    int ch = c->channels;
    float inv = 1.0f / (float)(2 * r + 1);

    for (int y = y0; y < y1; y++) {
        const float *srow = c->src + (size_t)y * (size_t)w * (size_t)ch;
        float *drow = c->dst + (size_t)y * (size_t)w * (size_t)ch;

        for (int k = 0; k < ch; k++) {
            float sum = srow[k] * (float)(r + 1);
            for (int i = 1; i <= r; i++) {
                int ix = i < w ? i : w - 1;
                sum += srow[(size_t)ix * (size_t)ch + k];
            }
            for (int x = 0; x < w; x++) {
                drow[(size_t)x * (size_t)ch + k] = sum * inv;
                int x_add = x + r + 1;
                if (x_add >= w) x_add = w - 1;
                int x_sub = x - r;
                if (x_sub < 0) x_sub = 0;
                sum += srow[(size_t)x_add * (size_t)ch + k] - srow[(size_t)x_sub * (size_t)ch + k];
            }
        }
    }
}

/* Tiled row-major vertical box blur: sequential cache-line sweeps & NEON vectorization */
static void pc_blur_v_tiled(int x0, int x1, void *arg) {
    pc_blur_ctx_t *c = (pc_blur_ctx_t *)arg;
    int w = c->w;
    int h = c->h;
    int r = c->r;
    int ch = c->channels;
    int tw = x1 - x0;
    if (tw <= 0 || h <= 0) return;

    size_t stride = (size_t)w * (size_t)ch;
    size_t off = (size_t)x0 * (size_t)ch;
    size_t len = (size_t)tw * (size_t)ch;
    float inv = 1.0f / (float)(2 * r + 1);

    float *sum = (float *)malloc(len * sizeof(float));
    if (!sum) return;

    const float *row0 = c->src + off;
    float mul0 = (float)(r + 1);
    for (size_t i = 0; i < len; i++) {
        sum[i] = row0[i] * mul0;
    }
    for (int k = 1; k <= r; k++) {
        int iy = k < h ? k : h - 1;
        const float *rk = c->src + (size_t)iy * stride + off;
        for (size_t i = 0; i < len; i++) {
            sum[i] += rk[i];
        }
    }

    for (int y = 0; y < h; y++) {
        float *drow = c->dst + (size_t)y * stride + off;
        for (size_t i = 0; i < len; i++) {
            drow[i] = sum[i] * inv;
        }
        int y_add = y + r + 1;
        if (y_add >= h) y_add = h - 1;
        int y_sub = y - r;
        if (y_sub < 0) y_sub = 0;
        const float *radd = c->src + (size_t)y_add * stride + off;
        const float *rsub = c->src + (size_t)y_sub * stride + off;
        for (size_t i = 0; i < len; i++) {
            sum[i] += radd[i] - rsub[i];
        }
    }

    free(sum);
}

typedef struct {
    const float *src_rgba;
    float *dst_rgb;
    int w;
} pc_unpack_rgb_ctx_t;

static void pc_unpack_rgb_rows(int y0, int y1, void *arg) {
    pc_unpack_rgb_ctx_t *u = (pc_unpack_rgb_ctx_t *)arg;
    int w = u->w;
    for (int y = y0; y < y1; y++) {
        const float *s = u->src_rgba + (size_t)y * (size_t)w * 4;
        float *d = u->dst_rgb + (size_t)y * (size_t)w * 3;
        for (int x = 0; x < w; x++) {
            d[x * 3 + 0] = s[x * 4 + 0];
            d[x * 3 + 1] = s[x * 4 + 1];
            d[x * 3 + 2] = s[x * 4 + 2];
        }
    }
}

void pc_blur_rgb_plane(const float *src_rgba, float *dst_rgb, int w, int h, int radius, int passes) {
    if (!src_rgba || !dst_rgb || w <= 0 || h <= 0) return;
    size_t n = (size_t)w * (size_t)h;

    if (n >= 48000 && radius > 0 && passes > 0 &&
        pc_gpu_blur_rgb_plane(src_rgba, dst_rgb, w, h, radius, passes)) {
        return;
    }

    pc_unpack_rgb_ctx_t uc = { src_rgba, dst_rgb, w };
    pc_parallel_rows(h, pc_unpack_rgb_rows, &uc);

    if (radius <= 0 || passes <= 0) return;
    if (radius > w - 1) radius = w - 1;
    if (radius > h - 1) radius = h - 1;
    if (radius <= 0) return;

    float *tmp = (float *)malloc(n * 3 * sizeof(float));
    if (!tmp) return;

    for (int p = 0; p < passes; p++) {
        pc_blur_ctx_t hc = { dst_rgb, tmp, w, h, radius, 3 };
        pc_parallel_rows(h, pc_blur_h_rows, &hc);
        pc_blur_ctx_t vc = { tmp, dst_rgb, w, h, radius, 3 };
        pc_parallel_rows(w, pc_blur_v_tiled, &vc);
    }

    free(tmp);
}

void pc_blur_scalar_plane(const float *src, float *dst, int w, int h, int radius, int passes) {
    if (!src || !dst || w <= 0 || h <= 0) return;
    size_t n = (size_t)w * (size_t)h;
    if (dst != src) memcpy(dst, src, n * sizeof(float));

    if (radius <= 0 || passes <= 0) return;
    if (radius > w - 1) radius = w - 1;
    if (radius > h - 1) radius = h - 1;
    if (radius <= 0) return;

    float *tmp = (float *)malloc(n * sizeof(float));
    if (!tmp) return;

    for (int p = 0; p < passes; p++) {
        pc_blur_ctx_t hc = { dst, tmp, w, h, radius, 1 };
        pc_parallel_rows(h, pc_blur_h_rows, &hc);
        pc_blur_ctx_t vc = { tmp, dst, w, h, radius, 1 };
        pc_parallel_rows(w, pc_blur_v_tiled, &vc);
    }

    free(tmp);
}

/* ============================================================================
 * Fast Guided Filter O(W*H) (He & Sun 2015) for halo-free edge-aware filtering
 * ============================================================================ */

static void pc_box_blur_scalar_1pass(const float *src, float *dst, float *tmp, int w, int h, int r) {
    if (r <= 0 || w <= 1 || h <= 1) {
        if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }
    int rr = r;
    if (rr > w - 1) rr = w - 1;
    if (rr > h - 1) rr = h - 1;
    if (rr <= 0) {
        if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }
    pc_blur_ctx_t hc = { src, tmp, w, h, rr, 1 };
    pc_parallel_rows(h, pc_blur_h_rows, &hc);
    pc_blur_ctx_t vc = { tmp, dst, w, h, rr, 1 };
    pc_parallel_rows(w, pc_blur_v_tiled, &vc);
}

typedef struct {
    const float *guide;
    const float *mean_a;
    const float *mean_b;
    float *dst;
    int w, h;
    int sw, sh;
} pc_gf_up_ctx_t;

static void pc_gf_upsample_rows(int y0, int y1, void *arg) {
    pc_gf_up_ctx_t *c = (pc_gf_up_ctx_t *)arg;
    int w = c->w, h = c->h, sw = c->sw, sh = c->sh;
    float sx = (sw > 1) ? ((float)(sw - 1) / (float)pc_clampi(w - 1, 1, w)) : 0.0f;
    float sy = (sh > 1) ? ((float)(sh - 1) / (float)pc_clampi(h - 1, 1, h)) : 0.0f;

    for (int y = y0; y < y1; y++) {
        float fy = (float)y * sy;
        int iy0 = pc_clampi((int)floorf(fy), 0, sh - 1);
        int iy1 = iy0 + 1 < sh ? iy0 + 1 : iy0;
        float ty = fy - (float)iy0;
        const float *a0 = c->mean_a + (size_t)iy0 * (size_t)sw;
        const float *a1 = c->mean_a + (size_t)iy1 * (size_t)sw;
        const float *b0 = c->mean_b + (size_t)iy0 * (size_t)sw;
        const float *b1 = c->mean_b + (size_t)iy1 * (size_t)sw;
        const float *grow = c->guide + (size_t)y * (size_t)w;
        float *drow = c->dst + (size_t)y * (size_t)w;

        for (int x = 0; x < w; x++) {
            float fx = (float)x * sx;
            int ix0 = pc_clampi((int)floorf(fx), 0, sw - 1);
            int ix1 = ix0 + 1 < sw ? ix0 + 1 : ix0;
            float tx = fx - (float)ix0;

            float ma = pc_lerpf(pc_lerpf(a0[ix0], a0[ix1], tx), pc_lerpf(a1[ix0], a1[ix1], tx), ty);
            float mb = pc_lerpf(pc_lerpf(b0[ix0], b0[ix1], tx), pc_lerpf(b1[ix0], b1[ix1], tx), ty);
            drow[x] = ma * grow[x] + mb;
        }
    }
}

typedef struct {
    const float *guide;
    const float *src;
    float *I;
    float *p;
    int w, h, sw, sh, self_guided;
} pc_gf_down_ctx_t;

static void pc_gf_downsample_rows(int y0, int y1, void *arg) {
    pc_gf_down_ctx_t *c = (pc_gf_down_ctx_t *)arg;
    int w = c->w, h = c->h, sw = c->sw, sh = c->sh;
    for (int dy = y0; dy < y1; dy++) {
        int sy0 = (dy * h) / sh;
        int sy1 = ((dy + 1) * h) / sh;
        if (sy1 <= sy0) sy1 = sy0 + 1;
        if (sy1 > h) sy1 = h;
        for (int dx = 0; dx < sw; dx++) {
            int sx0 = (dx * w) / sw;
            int sx1 = ((dx + 1) * w) / sw;
            if (sx1 <= sx0) sx1 = sx0 + 1;
            if (sx1 > w) sx1 = w;
            float si = 0.0f, sp = 0.0f;
            int cnt = 0;
            for (int sy = sy0; sy < sy1; sy++) {
                const float *gr = c->guide + (size_t)sy * (size_t)w;
                const float *sr = c->src + (size_t)sy * (size_t)w;
                for (int sx = sx0; sx < sx1; sx++) {
                    si += gr[sx];
                    if (!c->self_guided) sp += sr[sx];
                    cnt++;
                }
            }
            float inv = 1.0f / (float)cnt;
            c->I[(size_t)dy * (size_t)sw + (size_t)dx] = si * inv;
            if (!c->self_guided) c->p[(size_t)dy * (size_t)sw + (size_t)dx] = sp * inv;
        }
    }
}

typedef struct {
    const float *a;
    const float *b;
    float *out;
    int w;
} pc_gf_mul_ctx_t;

static void pc_gf_mul_rows(int y0, int y1, void *arg) {
    pc_gf_mul_ctx_t *m = (pc_gf_mul_ctx_t *)arg;
    int w = m->w;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        const float *ar = m->a + off;
        const float *br = m->b + off;
        float *or_ = m->out + off;
        for (int x = 0; x < w; x++) or_[x] = ar[x] * br[x];
    }
}

typedef struct {
    const float *mean_I;
    const float *mean_p;
    const float *corr_I;
    const float *corr_Ip;
    float *a_buf;
    float *b_buf;
    int w;
    int self_guided;
    float eps;
} pc_gf_ab_ctx_t;

static void pc_gf_ab_rows(int y0, int y1, void *arg) {
    pc_gf_ab_ctx_t *c = (pc_gf_ab_ctx_t *)arg;
    int w = c->w;
    float e = c->eps;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            size_t i = off + (size_t)x;
            float mi = c->mean_I[i];
            float mp = c->mean_p[i];
            float var_I = fmaxf(0.0f, c->corr_I[i] - mi * mi);
            float cov_Ip = c->self_guided ? var_I : (c->corr_Ip[i] - mi * mp);
            float av = cov_Ip / (var_I + e);
            c->a_buf[i] = av;
            c->b_buf[i] = mp - av * mi;
        }
    }
}

typedef struct {
    const float *guide;
    const float *mean_a;
    const float *mean_b;
    float *dst;
    int w;
} pc_gf_apply_ctx_t;

static void pc_gf_apply_rows(int y0, int y1, void *arg) {
    pc_gf_apply_ctx_t *c = (pc_gf_apply_ctx_t *)arg;
    int w = c->w;
    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w;
        for (int x = 0; x < w; x++) {
            size_t i = off + (size_t)x;
            c->dst[i] = c->mean_a[i] * c->guide[i] + c->mean_b[i];
        }
    }
}

void pc_guided_filter_scalar(const float *guide, const float *src, float *dst,
                             int w, int h, int radius, float eps) {
    if (!guide || !src || !dst || w <= 0 || h <= 0) return;
    if (radius <= 0 || w < 4 || h < 4) {
        if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }
    if ((size_t)w * (size_t)h >= 48000 && radius < 8 &&
        pc_gpu_guided_filter_scalar(guide, src, dst, w, h, radius, eps)) {
        return;
    }

    int self_guided = (guide == src);
    int s = 1;
    if (radius >= 160 && w >= 2048 && h >= 2048) s = 16;
    else if (radius >= 80 && w >= 1024 && h >= 1024) s = 8;
    else if (radius >= 20 && w >= 256 && h >= 256) s = 4;
    else if (radius >= 8 && w >= 64 && h >= 64) s = 2;

    int sw = (s > 1) ? ((w + s - 1) / s) : w;
    int sh = (s > 1) ? ((h + s - 1) / s) : h;
    if (sw < 4) sw = 4;
    if (sh < 4) sh = 4;
    int r_sub = (s > 1) ? pc_clampi(radius / s, 1, (sw < sh ? sw : sh) - 1)
                        : pc_clampi(radius, 1, (w < h ? w : h) - 1);
    size_t sn = (size_t)sw * (size_t)sh;

    size_t nbuf = self_guided ? 6 : 9;
    float *pool = (float *)malloc(sn * nbuf * sizeof(float));
    if (!pool) {
        if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }

    float *I      = pool + sn * 0;
    float *tmp    = pool + sn * 1;
    float *mean_I = pool + sn * 2;
    float *corr_I = pool + sn * 3;
    float *a_buf  = pool + sn * 4;
    float *b_buf  = pool + sn * 5;
    float *p      = self_guided ? I : (pool + sn * 6);
    float *mean_p = self_guided ? mean_I : (pool + sn * 7);
    float *corr_Ip = self_guided ? corr_I : (pool + sn * 8);

    if (s == 1) {
        memcpy(I, guide, sn * sizeof(float));
        if (!self_guided) memcpy(p, src, sn * sizeof(float));
    } else {
        pc_gf_down_ctx_t dc = { guide, src, I, p, w, h, sw, sh, self_guided };
        pc_parallel_rows(sh, pc_gf_downsample_rows, &dc);
    }

    /* mean_I = box(I), corr_I = box(I*I) */
    pc_box_blur_scalar_1pass(I, mean_I, tmp, sw, sh, r_sub);
    pc_gf_mul_ctx_t mc = { I, I, a_buf, sw };
    pc_parallel_rows(sh, pc_gf_mul_rows, &mc);
    pc_box_blur_scalar_1pass(a_buf, corr_I, tmp, sw, sh, r_sub);

    if (!self_guided) {
        pc_box_blur_scalar_1pass(p, mean_p, tmp, sw, sh, r_sub);
        pc_gf_mul_ctx_t mp = { I, p, a_buf, sw };
        pc_parallel_rows(sh, pc_gf_mul_rows, &mp);
        pc_box_blur_scalar_1pass(a_buf, corr_Ip, tmp, sw, sh, r_sub);
    }

    pc_gf_ab_ctx_t ac = { mean_I, mean_p, corr_I, corr_Ip, a_buf, b_buf, sw, self_guided, fmaxf(eps, 1e-6f) };
    pc_parallel_rows(sh, pc_gf_ab_rows, &ac);

    /* mean_a -> mean_I (reuse), mean_b -> corr_I (reuse) */
    pc_box_blur_scalar_1pass(a_buf, mean_I, tmp, sw, sh, r_sub);
    pc_box_blur_scalar_1pass(b_buf, corr_I, tmp, sw, sh, r_sub);

    if (s == 1) {
        pc_gf_apply_ctx_t ap = { guide, mean_I, corr_I, dst, w };
        pc_parallel_rows(h, pc_gf_apply_rows, &ap);
    } else {
        pc_gf_up_ctx_t up = { guide, mean_I, corr_I, dst, w, h, sw, sh };
        pc_parallel_rows(h, pc_gf_upsample_rows, &up);
    }

    free(pool);
}

/* ============================================================================
 * Separable O(W*H) Sliding-Window Minimum Filter (for Dark Channel Prior)
 * ============================================================================ */

typedef struct {
    const float *src;
    float *dst;
    int w, h, r;
} pc_erode_ctx_t;

static void pc_erode_h_rows(int y0, int y1, void *arg) {
    pc_erode_ctx_t *c = (pc_erode_ctx_t *)arg;
    int w = c->w, r = c->r;
    int *dq = (int *)malloc((size_t)(w + 2) * sizeof(int));
    if (!dq) return;

    for (int y = y0; y < y1; y++) {
        const float *srow = c->src + (size_t)y * (size_t)w;
        float *drow = c->dst + (size_t)y * (size_t)w;
        int head = 0, tail = 0;

        /* Preload [0 .. min(r, w-1)] */
        int init_end = r < w ? r : (w - 1);
        for (int x = 0; x <= init_end; x++) {
            float v = srow[x];
            while (tail > head && srow[dq[tail - 1]] >= v) tail--;
            dq[tail++] = x;
        }
        for (int x = 0; x < w; x++) {
            int add = x + r;
            if (x > 0 && add < w) {
                float v = srow[add];
                while (tail > head && srow[dq[tail - 1]] >= v) tail--;
                dq[tail++] = add;
            }
            int min_x = x - r;
            while (head < tail && dq[head] < min_x) head++;
            drow[x] = srow[dq[head]];
        }
    }
    free(dq);
}

static void pc_erode_v_cols(int x0, int x1, void *arg) {
    pc_erode_ctx_t *c = (pc_erode_ctx_t *)arg;
    int w = c->w, h = c->h, r = c->r;
    int *dq = (int *)malloc((size_t)(h + 2) * sizeof(int));
    if (!dq) return;

    for (int x = x0; x < x1; x++) {
        int head = 0, tail = 0;
        int init_end = r < h ? r : (h - 1);
        for (int y = 0; y <= init_end; y++) {
            float v = c->src[(size_t)y * (size_t)w + (size_t)x];
            while (tail > head && c->src[(size_t)dq[tail - 1] * (size_t)w + (size_t)x] >= v) tail--;
            dq[tail++] = y;
        }
        for (int y = 0; y < h; y++) {
            int add = y + r;
            if (y > 0 && add < h) {
                float v = c->src[(size_t)add * (size_t)w + (size_t)x];
                while (tail > head && c->src[(size_t)dq[tail - 1] * (size_t)w + (size_t)x] >= v) tail--;
                dq[tail++] = add;
            }
            int min_y = y - r;
            while (head < tail && dq[head] < min_y) head++;
            c->dst[(size_t)y * (size_t)w + (size_t)x] = c->src[(size_t)dq[head] * (size_t)w + (size_t)x];
        }
    }
    free(dq);
}

void pc_erode_scalar_plane(const float *src, float *dst, int w, int h, int radius) {
    if (!src || !dst || w <= 0 || h <= 0) return;
    if (radius <= 0 || w < 2 || h < 2) {
        if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }
    int r = radius;
    if (r > w - 1) r = w - 1;
    if (r > h - 1) r = h - 1;

    float *tmp = (float *)malloc((size_t)w * (size_t)h * sizeof(float));
    if (!tmp) {
        if (src != dst) memcpy(dst, src, (size_t)w * (size_t)h * sizeof(float));
        return;
    }
    pc_erode_ctx_t hc = { src, tmp, w, h, r };
    pc_parallel_rows(h, pc_erode_h_rows, &hc);
    pc_erode_ctx_t vc = { tmp, dst, w, h, r };
    pc_parallel_rows(w, pc_erode_v_cols, &vc);
    free(tmp);
}

/* ============================================================================
 * Misc string & filesystem helpers
 * ============================================================================ */

int pc_strcasecmp(const char *a, const char *b) {
    if (!a && !b) return 0;
    if (!a) return -1;
    if (!b) return 1;
    while (*a && *b) {
        int ca = tolower((unsigned char)*a);
        int cb = tolower((unsigned char)*b);
        if (ca != cb) return ca - cb;
        a++;
        b++;
    }
    return tolower((unsigned char)*a) - tolower((unsigned char)*b);
}

int pc_strcasestr_match(const char *haystack, const char *needle) {
    if (!needle || needle[0] == '\0') return 1;
    if (!haystack) return 0;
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

const char *pc_get_extension_lower(const char *path, char *buf, size_t buf_size) {
    if (!path || !buf || buf_size == 0) return "";
    buf[0] = '\0';
    const char *slash = strrchr(path, '/');
    const char *base = slash ? slash + 1 : path;
    const char *dot = strrchr(base, '.');
    if (!dot || dot[1] == '\0') return buf;
    dot++;
    size_t i = 0;
    while (dot[i] && i + 1 < buf_size) {
        buf[i] = (char)tolower((unsigned char)dot[i]);
        i++;
    }
    buf[i] = '\0';
    return buf;
}

int pc_file_stat(const char *path, int64_t *out_size, int64_t *out_mtime) {
    struct stat st;
    if (stat(path, &st) != 0) return -1;
    if (out_size) *out_size = (int64_t)st.st_size;
    if (out_mtime) *out_mtime = (int64_t)st.st_mtime;
    return 0;
}
