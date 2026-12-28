#include "pc_internal.h"

#include <onnxruntime_c_api.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>

static pthread_mutex_t g_ai_init_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_ai_cache_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_apn_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_3dlut_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_geoclip_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_rsfnet_sess_mu[4] = {
    PTHREAD_MUTEX_INITIALIZER, PTHREAD_MUTEX_INITIALIZER,
    PTHREAD_MUTEX_INITIALIZER, PTHREAD_MUTEX_INITIALIZER
};
static pthread_mutex_t g_lut_sess_mu[4] = {
    PTHREAD_MUTEX_INITIALIZER, PTHREAD_MUTEX_INITIALIZER,
    PTHREAD_MUTEX_INITIALIZER, PTHREAD_MUTEX_INITIALIZER
};

static _Atomic int g_avail_apn = 0;
static _Atomic int g_avail_3dlut = 0;
static _Atomic int g_avail_geoclip = 0;
static _Atomic int g_avail_retouch[9] = {0};
static _Atomic int g_avail_any_retouch = 0;
static const OrtApi *g_ort = NULL;
static OrtEnv *g_env = NULL;
static OrtMemoryInfo *g_mem_info = NULL;

static OrtSession *g_apn_session = NULL;
static OrtSession *g_lut_session = NULL;
static OrtSession *g_geoclip_vis_session = NULL;
static OrtSession *g_geoclip_head_session = NULL;
static OrtSession *g_rsfnet_sessions[4] = {NULL, NULL, NULL, NULL};
static OrtSession *g_lut_retouch_sessions[4] = {NULL, NULL, NULL, NULL};
static char g_models_dir[1024] = {0};
static int pc_ai_has_geoclip_locked(void);
static int pc_ai_has_retouch_model_locked(int style);

typedef struct {
    int valid;
    int style;
    int src_w, src_h;
    uint64_t hash;
    uint64_t last_use;
    int k_ch;
    int hm, wm;
    int ww, hh;
    int pad_left, pad_top;
    int eff_w, eff_h;
    float shift[3];
    float *pix_masks;
    int fitted_valid;
    pc_edit_params_t fitted_sliders;
} pc_rsfnet_cache_entry_t;

typedef struct {
    int valid;
    int style;
    int src_w, src_h;
    uint64_t hash;
    uint64_t last_use;
    int is_adaint; /* 0 = SepLUT (1D+3D), 1 = AdaInt (vertices+3D) */
    int d1;
    int d3;
    float *aux;   /* [3 * d1] */
    float *lut3d; /* [3 * d3 * d3 * d3] */
    int fitted_valid;
    pc_edit_params_t fitted_sliders;
} pc_lut_retouch_cache_entry_t;

#define PC_RSFNET_CACHE_SIZE 4
static pc_rsfnet_cache_entry_t g_rsfnet_cache[PC_RSFNET_CACHE_SIZE];
static pc_lut_retouch_cache_entry_t g_lut_retouch_cache[PC_RSFNET_CACHE_SIZE];
static uint64_t g_rsfnet_lru_clock = 0;

static int g_lut_dim = 0;
static int g_lut_count = 0;
static float *g_lut_basis = NULL; /* [count][3][dim][dim][dim] */

static const char *k_scene_labels[10] = {
    "Human", "Face", "Skin", "Portrait", "Indoor",
    "Outdoor", "Night", "Low Light", "Backlit", "HDR"
};

static int pc_check_ort(OrtStatus *st) {
    if (!st) return 1;
    if (g_ort) g_ort->ReleaseStatus(st);
    return 0;
}

static void pc_ai_cleanup_locked(void) {
    atomic_store_explicit(&g_avail_apn, 0, memory_order_release);
    atomic_store_explicit(&g_avail_3dlut, 0, memory_order_release);
    atomic_store_explicit(&g_avail_geoclip, 0, memory_order_release);
    atomic_store_explicit(&g_avail_any_retouch, 0, memory_order_release);
    for (int i = 0; i < 9; i++) {
        atomic_store_explicit(&g_avail_retouch[i], 0, memory_order_release);
    }
    if (g_ort) {
        if (g_apn_session) { g_ort->ReleaseSession(g_apn_session); g_apn_session = NULL; }
        if (g_lut_session) { g_ort->ReleaseSession(g_lut_session); g_lut_session = NULL; }
        if (g_geoclip_vis_session) { g_ort->ReleaseSession(g_geoclip_vis_session); g_geoclip_vis_session = NULL; }
        if (g_geoclip_head_session) { g_ort->ReleaseSession(g_geoclip_head_session); g_geoclip_head_session = NULL; }
        for (int i = 0; i < 4; i++) {
            if (g_rsfnet_sessions[i]) { g_ort->ReleaseSession(g_rsfnet_sessions[i]); g_rsfnet_sessions[i] = NULL; }
            if (g_lut_retouch_sessions[i]) { g_ort->ReleaseSession(g_lut_retouch_sessions[i]); g_lut_retouch_sessions[i] = NULL; }
        }
        if (g_mem_info) { g_ort->ReleaseMemoryInfo(g_mem_info); g_mem_info = NULL; }
        if (g_env) { g_ort->ReleaseEnv(g_env); g_env = NULL; }
    }
    for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
        free(g_rsfnet_cache[i].pix_masks);
        memset(&g_rsfnet_cache[i], 0, sizeof(g_rsfnet_cache[i]));
        free(g_lut_retouch_cache[i].aux);
        free(g_lut_retouch_cache[i].lut3d);
        memset(&g_lut_retouch_cache[i], 0, sizeof(g_lut_retouch_cache[i]));
    }
    free(g_lut_basis);
    g_lut_basis = NULL;
    g_lut_dim = 0;
    g_lut_count = 0;
}

static int pc_load_3dlut_basis(const char *path) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return 0;

    uint8_t magic[8];
    uint32_t hdr[4] = {0};
    if (fread(magic, 1, 8, fp) != 8 || memcmp(magic, "IAD3DLUT", 8) != 0 ||
        fread(hdr, sizeof(uint32_t), 4, fp) != 4) {
        fclose(fp);
        return 0;
    }

    uint32_t version = hdr[0];
    uint32_t dim = hdr[1];
    uint32_t count = hdr[2];
    if (version != 1 || dim < 2 || dim > 65 || count < 1 || count > 16) {
        fclose(fp);
        return 0;
    }

    size_t nfloats = (size_t)count * 3 * (size_t)dim * (size_t)dim * (size_t)dim;
    float *buf = (float *)malloc(nfloats * sizeof(float));
    if (!buf) {
        fclose(fp);
        return 0;
    }

    size_t rd = fread(buf, sizeof(float), nfloats, fp);
    fclose(fp);
    if (rd != nfloats) {
        free(buf);
        return 0;
    }

    free(g_lut_basis);
    g_lut_basis = buf;
    g_lut_dim = (int)dim;
    g_lut_count = (int)count;
    return 1;
}

pc_status_t pc_ai_init(const char *models_dir) {
    if (!models_dir || models_dir[0] == '\0') return PC_ERR_INVALID_ARG;

    pthread_mutex_lock(&g_ai_init_mu);
    pc_copy_str(g_models_dir, sizeof(g_models_dir), models_dir);
    if (g_apn_session != NULL || g_lut_session != NULL) {
        pthread_mutex_unlock(&g_ai_init_mu);
        return PC_OK;
    }

    const OrtApiBase *base = OrtGetApiBase();
    if (!base) {
        pthread_mutex_unlock(&g_ai_init_mu);
        return PC_ERR_UNSUPPORTED;
    }
    g_ort = base->GetApi(ORT_API_VERSION);
    if (!g_ort) {
        pthread_mutex_unlock(&g_ai_init_mu);
        return PC_ERR_UNSUPPORTED;
    }

    if (!pc_check_ort(g_ort->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "photocat", &g_env))) {
        pc_ai_cleanup_locked();
        pthread_mutex_unlock(&g_ai_init_mu);
        return PC_ERR_MEMORY;
    }
    if (!pc_check_ort(g_ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &g_mem_info))) {
        pc_ai_cleanup_locked();
        pthread_mutex_unlock(&g_ai_init_mu);
        return PC_ERR_MEMORY;
    }

    OrtSessionOptions *opts = NULL;
    if (pc_check_ort(g_ort->CreateSessionOptions(&opts)) && opts) {
        (void)pc_check_ort(g_ort->SetIntraOpNumThreads(opts, 4));
        (void)pc_check_ort(g_ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_BASIC));

        char apn_path[1200];
        snprintf(apn_path, sizeof(apn_path), "%s/adaptive_photo_mobile_int8_qdq.onnx", models_dir);
        if (!pc_check_ort(g_ort->CreateSession(g_env, apn_path, opts, &g_apn_session))) {
            g_apn_session = NULL;
        }

        char lut_model_path[1200];
        char lut_bin_path[1200];
        snprintf(lut_model_path, sizeof(lut_model_path), "%s/image_adaptive_3dlut_classifier_srgb.onnx", models_dir);
        snprintf(lut_bin_path, sizeof(lut_bin_path), "%s/image_adaptive_3dlut_luts_srgb.bin", models_dir);
        if (pc_load_3dlut_basis(lut_bin_path)) {
            if (!pc_check_ort(g_ort->CreateSession(g_env, lut_model_path, opts, &g_lut_session))) {
                g_lut_session = NULL;
                free(g_lut_basis);
                g_lut_basis = NULL;
                g_lut_dim = 0;
                g_lut_count = 0;
            }
        }
        g_ort->ReleaseSessionOptions(opts);
    }

    int has_geo = pc_ai_has_geoclip_locked();
    int any_ret = 0;
    for (int s = 1; s <= 8; s++) {
        int h = pc_ai_has_retouch_model_locked(s);
        atomic_store_explicit(&g_avail_retouch[s], h, memory_order_release);
        if (h) any_ret = 1;
    }
    atomic_store_explicit(&g_avail_apn, g_apn_session != NULL ? 1 : 0, memory_order_release);
    atomic_store_explicit(&g_avail_3dlut, (g_lut_session != NULL && g_lut_basis != NULL) ? 1 : 0, memory_order_release);
    atomic_store_explicit(&g_avail_geoclip, has_geo, memory_order_release);
    atomic_store_explicit(&g_avail_any_retouch, any_ret, memory_order_release);

    int ok = (g_apn_session != NULL || g_lut_session != NULL || has_geo || any_ret);
    pthread_mutex_unlock(&g_ai_init_mu);
    return ok ? PC_OK : PC_ERR_IO;
}

void pc_ai_shutdown(void) {
    pthread_mutex_lock(&g_ai_init_mu);
    pthread_mutex_lock(&g_apn_mu);
    pthread_mutex_lock(&g_3dlut_mu);
    pthread_mutex_lock(&g_geoclip_mu);
    for (int i = 0; i < 4; i++) pthread_mutex_lock(&g_rsfnet_sess_mu[i]);
    for (int i = 0; i < 4; i++) pthread_mutex_lock(&g_lut_sess_mu[i]);
    pthread_mutex_lock(&g_ai_cache_mu);
    pc_ai_cleanup_locked();
    pthread_mutex_unlock(&g_ai_cache_mu);
    for (int i = 3; i >= 0; i--) pthread_mutex_unlock(&g_lut_sess_mu[i]);
    for (int i = 3; i >= 0; i--) pthread_mutex_unlock(&g_rsfnet_sess_mu[i]);
    pthread_mutex_unlock(&g_geoclip_mu);
    pthread_mutex_unlock(&g_3dlut_mu);
    pthread_mutex_unlock(&g_apn_mu);
    pthread_mutex_unlock(&g_ai_init_mu);
}

int pc_ai_is_available(void) {
    return atomic_load_explicit(&g_avail_apn, memory_order_acquire);
}

int pc_ai_has_3dlut_model(void) {
    return atomic_load_explicit(&g_avail_3dlut, memory_order_acquire);
}

static int pc_ai_has_geoclip_locked(void) {
    if (g_models_dir[0] == '\0') return 0;
    char vis[1200], head[1200];
    snprintf(vis, sizeof(vis), "%s/geoclip/clip_vision_unnorm_fp16.onnx", g_models_dir);
    snprintf(head, sizeof(head), "%s/geoclip/head.onnx", g_models_dir);
    return (access(vis, R_OK) == 0 && access(head, R_OK) == 0) ? 1 : 0;
}

int pc_ai_has_geoclip(void) {
    return atomic_load_explicit(&g_avail_geoclip, memory_order_acquire);
}

static const char *pc_retouch_model_relpath(int style) {
    switch (style) {
        case PC_RSFNET_PPR10K_A:    return "rsfnet/rsfnet_ppr10k_a.onnx";
        case PC_RSFNET_PPR10K_B:    return "rsfnet/rsfnet_ppr10k_b.onnx";
        case PC_RSFNET_PPR10K_C:    return "rsfnet/rsfnet_ppr10k_c.onnx";
        case PC_RSFNET_FIVEK:       return "rsfnet/rsfnet_fivek.onnx";
        case PC_AI_SEPLUT_PPR10K_A: return "lut_models/seplut_ppr10k_a.onnx";
        case PC_AI_SEPLUT_FIVEK:    return "lut_models/seplut_fivek.onnx";
        case PC_AI_ADAINT_PPR10K_A: return "lut_models/adaint_ppr10k_a.onnx";
        case PC_AI_ADAINT_FIVEK:    return "lut_models/adaint_fivek.onnx";
        default:                    return NULL;
    }
}

static int pc_ai_has_retouch_model_locked(int style) {
    if (g_models_dir[0] == '\0') return 0;
    const char *rel = pc_retouch_model_relpath(style);
    if (!rel) return 0;
    char p[1200];
    snprintf(p, sizeof(p), "%s/%s", g_models_dir, rel);
    return access(p, R_OK) == 0 ? 1 : 0;
}

int pc_ai_has_retouch_model(int style) {
    if (style < 1 || style > 8) return 0;
    return atomic_load_explicit(&g_avail_retouch[style], memory_order_acquire);
}

int pc_ai_has_rsfnet(void) {
    return atomic_load_explicit(&g_avail_any_retouch, memory_order_acquire);
}

/* Pack pc_image_t resized to target_w x target_h into float32 NCHW [0,1] */
static pc_status_t pc_pack_nchw(const pc_image_t *img, int target_w, int target_h, float **out_buf) {
    pc_image_t *small = NULL;
    pc_status_t st = pc_image_resize(img, target_w, target_h, &small);
    if (st != PC_OK) return st;

    size_t plane = (size_t)target_w * (size_t)target_h;
    float *nchw = (float *)malloc(plane * 3 * sizeof(float));
    if (!nchw) {
        pc_image_free(small);
        return PC_ERR_MEMORY;
    }

    for (size_t i = 0; i < plane; i++) {
        nchw[0 * plane + i] = pc_clampf(small->pixels[i * 4 + 0], 0.0f, 1.0f);
        nchw[1 * plane + i] = pc_clampf(small->pixels[i * 4 + 1], 0.0f, 1.0f);
        nchw[2 * plane + i] = pc_clampf(small->pixels[i * 4 + 2], 0.0f, 1.0f);
    }
    pc_image_free(small);
    *out_buf = nchw;
    return PC_OK;
}

/* Run AdaptivePhotoNet once for a concrete style_id in [0..5] */
static pc_status_t pc_run_apn_locked(const float *nchw, int64_t style_id, float out_recipe[21], float out_scene[10]) {
    if (!g_ort || !g_apn_session || !g_mem_info) return PC_ERR_UNSUPPORTED;

    int64_t img_shape[4] = {1, 3, 224, 224};
    int64_t style_shape[1] = {1};
    int64_t style_val = style_id;

    OrtValue *in_img = NULL;
    OrtValue *in_style = NULL;
    if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem_info, (void *)nchw, (size_t)(3 * 224 * 224) * sizeof(float),
            img_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_img))) {
        return PC_ERR_DECODE;
    }
    if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem_info, &style_val, sizeof(int64_t),
            style_shape, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in_style))) {
        g_ort->ReleaseValue(in_img);
        return PC_ERR_DECODE;
    }

    const char *in_names[2] = {"image", "style_id"};
    const OrtValue *in_vals[2] = {in_img, in_style};
    const char *out_names[2] = {"recipe_vector", "scene_probs"};
    OrtValue *out_vals[2] = {NULL, NULL};

    int ok = pc_check_ort(g_ort->Run(g_apn_session, NULL, in_names, in_vals, 2, out_names, 2, out_vals));
    g_ort->ReleaseValue(in_img);
    g_ort->ReleaseValue(in_style);
    if (!ok || !out_vals[0] || !out_vals[1]) {
        if (out_vals[0]) g_ort->ReleaseValue(out_vals[0]);
        if (out_vals[1]) g_ort->ReleaseValue(out_vals[1]);
        return PC_ERR_DECODE;
    }

    float *rec_ptr = NULL;
    float *scn_ptr = NULL;
    if (pc_check_ort(g_ort->GetTensorMutableData(out_vals[0], (void **)&rec_ptr)) &&
        pc_check_ort(g_ort->GetTensorMutableData(out_vals[1], (void **)&scn_ptr)) &&
        rec_ptr && scn_ptr) {
        memcpy(out_recipe, rec_ptr, 21 * sizeof(float));
        memcpy(out_scene, scn_ptr, 10 * sizeof(float));
    } else {
        ok = 0;
    }

    g_ort->ReleaseValue(out_vals[0]);
    g_ort->ReleaseValue(out_vals[1]);
    return ok ? PC_OK : PC_ERR_DECODE;
}

static float pc_atan2_deg(float s, float c) {
    float deg = atan2f(s, c) * (180.0f / 3.14159265f);
    if (deg < 0.0f) deg += 360.0f;
    return deg;
}

static void pc_map_recipe_to_params(const float r[21], int chosen_style, pc_edit_params_t *out) {
    pc_edit_params_default(out);

    /* Recipe dims per AdaptivePhotoNet recipe_schema.json:
     * 0: exposure_ev [-2, 2]
     * 1: temperature [-1, 1]
     * 2: tint [-1, 1]
     * 3: shadows [-1, 1]
     * 4: highlights [-1, 1]
     * 5: contrast [-1, 1]
     * 6..10: tone_curve_0..4 [0, 1]
     * 11: shadow_tone_strength [0, 0.3]
     * 12: highlight_tone_strength [0, 0.3]
     * 13: saturation [-1, 1]
     * 14: vibrance [-1, 1]
     * 15: fade [0, 1]
     * 16: vignette [0, 1]
     * 17,18: shadow_tone_hue [sin, cos]
     * 19,20: highlight_tone_hue [sin, cos]
     */
    out->exposure = pc_clampf(r[0], -1.8f, 1.8f);
    out->temperature = pc_clampf(r[1] * 65.0f, -65.0f, 65.0f);
    out->tint = pc_clampf(r[2] * 50.0f, -50.0f, 50.0f);
    out->shadows = pc_clampf(r[3] * 85.0f, -85.0f, 85.0f);
    out->highlights = pc_clampf(r[4] * 85.0f, -85.0f, 85.0f);
    out->contrast = pc_clampf(r[5] * 65.0f, -65.0f, 65.0f);

    /* Keep curve gentle & strictly monotonic */
    float fade = pc_clampf(r[15], 0.0f, 0.35f);
    float c0 = pc_clampf(fmaxf(r[6], fade * 0.25f), 0.0f, 0.14f);
    float c1 = pc_clampf(r[7], c0 + 0.08f, 0.45f);
    float c2 = pc_clampf(r[8], c1 + 0.12f, 0.72f);
    float c3 = pc_clampf(r[9], c2 + 0.10f, 0.90f);
    float c4 = pc_clampf(r[10], c3 + 0.05f, 1.0f);
    out->curve_rgb[0] = c0;
    out->curve_rgb[1] = c1;
    out->curve_rgb[2] = c2;
    out->curve_rgb[3] = c3;
    out->curve_rgb[4] = c4;

    out->toning_shadows_sat = pc_clampf((r[11] / 0.30f) * 38.0f, 0.0f, 45.0f);
    out->toning_highlights_sat = pc_clampf((r[12] / 0.30f) * 34.0f, 0.0f, 42.0f);
    out->toning_shadows_hue = pc_atan2_deg(r[17], r[18]);
    out->toning_highlights_hue = pc_atan2_deg(r[19], r[20]);

    out->saturation = pc_clampf(r[13] * 65.0f, -65.0f, 65.0f);
    out->vibrance = pc_clampf(r[14] * 70.0f, -65.0f, 70.0f);
    out->vignette_amount = -pc_clampf(r[16] * 50.0f, 0.0f, 48.0f);

    /* Subtle tasteful finishing touch matching the chosen adaptive style */
    out->sharpen_amount = (chosen_style == PC_AI_STYLE_PORTRAIT) ? 8.0f : 14.0f;
    if (chosen_style == PC_AI_STYLE_FILM) {
        out->grain_amount = 10.0f;
        out->grain_size = 20.0f;
    } else if (chosen_style == PC_AI_STYLE_VIVID) {
        out->accent = 16.0f;
    } else if (chosen_style == PC_AI_STYLE_NATURAL) {
        out->accent = 12.0f;
    }
}

static void pc_build_scene_summary(const float probs[10], char *out, size_t cap) {
    out[0] = '\0';
    int written = 0;
    for (int i = 0; i < 10; i++) {
        if (probs[i] >= 0.45f) {
            size_t len = strlen(out);
            snprintf(out + len, cap - len, "%s%s", written > 0 ? " · " : "", k_scene_labels[i]);
            written++;
            if (written >= 4) break;
        }
    }
    if (written == 0) {
        /* Fallback to top 2 highest probabilities */
        int b1 = 0, b2 = 1;
        if (probs[b2] > probs[b1]) { int t = b1; b1 = b2; b2 = t; }
        for (int i = 2; i < 10; i++) {
            if (probs[i] > probs[b1]) { b2 = b1; b1 = i; }
            else if (probs[i] > probs[b2]) { b2 = i; }
        }
        snprintf(out, cap, "%s · %s", k_scene_labels[b1], k_scene_labels[b2]);
    }
}

pc_status_t pc_ai_predict_params(const pc_image_t *img, int style_id, pc_ai_prediction_t *out_pred) {
    if (!img || !img->pixels || !out_pred) return PC_ERR_INVALID_ARG;
    memset(out_pred, 0, sizeof(*out_pred));
    pc_edit_params_default(&out_pred->params);

    float *nchw = NULL;
    pc_status_t st = pc_pack_nchw(img, 224, 224, &nchw);
    if (st != PC_OK) return st;

    float recipe[21] = {0};
    float scene[10] = {0};
    int chosen = style_id;

    pthread_mutex_lock(&g_apn_mu);
    if (!g_apn_session) {
        pthread_mutex_unlock(&g_apn_mu);
        free(nchw);
        return PC_ERR_UNSUPPORTED;
    }

    if (style_id == PC_AI_STYLE_AUTO) {
        st = pc_run_apn_locked(nchw, PC_AI_STYLE_NATURAL, recipe, scene);
        if (st == PC_OK) {
            chosen = PC_AI_STYLE_NATURAL;
            if (scene[3] > 0.55f || scene[1] > 0.55f) {
                chosen = PC_AI_STYLE_PORTRAIT;
            } else if (scene[6] > 0.55f) {
                chosen = PC_AI_STYLE_MOODY;
            } else if (scene[5] > 0.60f && scene[8] < 0.45f) {
                chosen = PC_AI_STYLE_VIVID;
            }
            if (chosen != PC_AI_STYLE_NATURAL) {
                st = pc_run_apn_locked(nchw, chosen, recipe, scene);
            }
        }
    } else {
        chosen = pc_clampi(style_id, 0, 5);
        st = pc_run_apn_locked(nchw, chosen, recipe, scene);
    }
    pthread_mutex_unlock(&g_apn_mu);
    free(nchw);

    if (st != PC_OK) return st;

    out_pred->chosen_style = chosen;
    memcpy(out_pred->scene_probs, scene, sizeof(scene));
    pc_map_recipe_to_params(recipe, chosen, &out_pred->params);
    pc_build_scene_summary(scene, out_pred->scene_summary, sizeof(out_pred->scene_summary));
    return PC_OK;
}

pc_status_t pc_ai_generate_adaptive_cube(const pc_image_t *img, const char *out_cube_path, float *out_weights3) {
    if (!img || !img->pixels || !out_cube_path) return PC_ERR_INVALID_ARG;

    float *nchw = NULL;
    pc_status_t st = pc_pack_nchw(img, 256, 256, &nchw);
    if (st != PC_OK) return st;

    pthread_mutex_lock(&g_3dlut_mu);
    if (!g_lut_session || !g_lut_basis || g_lut_dim < 2 || g_lut_count < 1) {
        pthread_mutex_unlock(&g_3dlut_mu);
        free(nchw);
        return PC_ERR_UNSUPPORTED;
    }

    int64_t img_shape[4] = {1, 3, 256, 256};
    OrtValue *in_img = NULL;
    if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem_info, (void *)nchw, (size_t)(3 * 256 * 256) * sizeof(float),
            img_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_img))) {
        pthread_mutex_unlock(&g_3dlut_mu);
        free(nchw);
        return PC_ERR_DECODE;
    }

    const char *in_names[1] = {"input"};
    const OrtValue *in_vals[1] = {in_img};
    const char *out_names[1] = {"weights"};
    OrtValue *out_vals[1] = {NULL};

    int ok = pc_check_ort(g_ort->Run(g_lut_session, NULL, in_names, in_vals, 1, out_names, 1, out_vals));
    g_ort->ReleaseValue(in_img);
    free(nchw);

    if (!ok || !out_vals[0]) {
        if (out_vals[0]) g_ort->ReleaseValue(out_vals[0]);
        pthread_mutex_unlock(&g_3dlut_mu);
        return PC_ERR_DECODE;
    }

    float *w_ptr = NULL;
    float weights[16] = {0};
    int count = g_lut_count;
    int dim = g_lut_dim;
    if (pc_check_ort(g_ort->GetTensorMutableData(out_vals[0], (void **)&w_ptr)) && w_ptr) {
        for (int i = 0; i < count; i++) weights[i] = w_ptr[i];
    } else {
        ok = 0;
    }
    g_ort->ReleaseValue(out_vals[0]);

    if (!ok) {
        pthread_mutex_unlock(&g_3dlut_mu);
        return PC_ERR_DECODE;
    }
    if (out_weights3) {
        for (int i = 0; i < 3 && i < count; i++) out_weights3[i] = weights[i];
    }

    /* Fuse basis LUTs into a standard Adobe .cube file (R fastest, then G, then B).
     * Basis layout verified as [count][out_channel][b][g][r]. */
    FILE *fp = fopen(out_cube_path, "wb");
    if (!fp) {
        pthread_mutex_unlock(&g_3dlut_mu);
        return PC_ERR_IO;
    }
    fprintf(fp, "TITLE \"PhotoCat AI Adaptive 3DLUT\"\n");
    fprintf(fp, "LUT_3D_SIZE %d\n", dim);
    fprintf(fp, "DOMAIN_MIN 0.0 0.0 0.0\n");
    fprintf(fp, "DOMAIN_MAX 1.0 1.0 1.0\n");

    size_t d = (size_t)dim;
    size_t plane = d * d * d;
    size_t lut_stride = 3 * plane;

    for (size_t ib = 0; ib < d; ib++) {
        for (size_t ig = 0; ig < d; ig++) {
            for (size_t ir = 0; ir < d; ir++) {
                size_t p = (ib * d + ig) * d + ir;
                float vr = 0.0f, vg = 0.0f, vb = 0.0f;
                for (int k = 0; k < count; k++) {
                    const float *L = g_lut_basis + (size_t)k * lut_stride;
                    float wk = weights[k];
                    vr += wk * L[0 * plane + p];
                    vg += wk * L[1 * plane + p];
                    vb += wk * L[2 * plane + p];
                }
                fprintf(fp, "%.5f %.5f %.5f\n",
                        pc_clampf(vr, 0.0f, 1.0f),
                        pc_clampf(vg, 0.0f, 1.0f),
                        pc_clampf(vb, 0.0f, 1.0f));
            }
        }
    }

    fclose(fp);
    pthread_mutex_unlock(&g_3dlut_mu);
    return PC_OK;
}

/* ============================================================================
 * GeoCLIP ONNX Visual Geolocation (lazy-loaded CLIP ViT-L/14 + 100K GPS head)
 * ============================================================================ */

static double pc_haversine_km(double lat1, double lon1, double lat2, double lon2) {
    const double R = 6371.0;
    const double d2r = 3.14159265358979323846 / 180.0;
    double dlat = (lat2 - lat1) * d2r;
    double dlon = (lon2 - lon1) * d2r;
    double a = sin(dlat * 0.5) * sin(dlat * 0.5)
             + cos(lat1 * d2r) * cos(lat2 * d2r) * sin(dlon * 0.5) * sin(dlon * 0.5);
    double c = 2.0 * atan2(sqrt(a), sqrt(fmax(0.0, 1.0 - a)));
    return R * c;
}

static int pc_ensure_geoclip_locked(void) {
    if (g_geoclip_vis_session && g_geoclip_head_session) return 1;
    if (!g_ort || !g_env || !g_mem_info || !pc_ai_has_geoclip_locked()) return 0;

    OrtSessionOptions *opts = NULL;
    if (!pc_check_ort(g_ort->CreateSessionOptions(&opts)) || !opts) return 0;
    (void)pc_check_ort(g_ort->SetIntraOpNumThreads(opts, 4));
    (void)pc_check_ort(g_ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_BASIC));

    char vis[1200], head[1200];
    snprintf(vis, sizeof(vis), "%s/geoclip/clip_vision_unnorm_fp16.onnx", g_models_dir);
    snprintf(head, sizeof(head), "%s/geoclip/head.onnx", g_models_dir);

    if (!g_geoclip_vis_session) {
        if (!pc_check_ort(g_ort->CreateSession(g_env, vis, opts, &g_geoclip_vis_session))) {
            g_geoclip_vis_session = NULL;
        }
    }
    if (g_geoclip_vis_session && !g_geoclip_head_session) {
        if (!pc_check_ort(g_ort->CreateSession(g_env, head, opts, &g_geoclip_head_session))) {
            g_geoclip_head_session = NULL;
        }
    }
    g_ort->ReleaseSessionOptions(opts);
    return (g_geoclip_vis_session && g_geoclip_head_session) ? 1 : 0;
}

static pc_status_t pc_ai_geoclip_embed_locked(const pc_image_t *img, float out_feats[768]) {
    /* CLIP preprocessing: resize shortest side to 224, center-crop 224x224, normalize */
    int sw = img->width, sh = img->height;
    if (sw <= 0 || sh <= 0) return PC_ERR_INVALID_ARG;
    int min_side = sw < sh ? sw : sh;
    float scale = 224.0f / (float)min_side;
    int rw = pc_clampi((int)roundf((float)sw * scale), 224, 4096);
    int rh = pc_clampi((int)roundf((float)sh * scale), 224, 4096);

    pc_image_t *resized = NULL;
    pc_status_t st = pc_image_resize(img, rw, rh, &resized);
    if (st != PC_OK) return st;

    int x0 = (rw - 224) / 2;
    int y0 = (rh - 224) / 2;
    const size_t plane = 224 * 224;
    float *nchw = (float *)malloc(plane * 3 * sizeof(float));
    if (!nchw) { pc_image_free(resized); return PC_ERR_MEMORY; }

    static const float mean[3] = {0.48145466f, 0.4578275f, 0.40821073f};
    static const float std_[3] = {0.26862954f, 0.26130258f, 0.27577711f};

    for (int y = 0; y < 224; y++) {
        const float *row = resized->pixels + ((size_t)(y0 + y) * (size_t)rw + (size_t)x0) * 4;
        for (int x = 0; x < 224; x++) {
            float r = row[x * 4 + 0], g = row[x * 4 + 1], b = row[x * 4 + 2];
            if (resized->is_linear) {
                pc_filmic_shoulder_rgb(r, g, b, &r, &g, &b);
                r = pc_linear_to_srgb_fast(r);
                g = pc_linear_to_srgb_fast(g);
                b = pc_linear_to_srgb_fast(b);
            } else {
                r = pc_clampf(r, 0.0f, 1.0f);
                g = pc_clampf(g, 0.0f, 1.0f);
                b = pc_clampf(b, 0.0f, 1.0f);
            }
            size_t idx = (size_t)y * 224 + (size_t)x;
            nchw[0 * plane + idx] = (r - mean[0]) / std_[0];
            nchw[1 * plane + idx] = (g - mean[1]) / std_[1];
            nchw[2 * plane + idx] = (b - mean[2]) / std_[2];
        }
    }
    pc_image_free(resized);

    if (!pc_ensure_geoclip_locked()) {
        free(nchw);
        return PC_ERR_UNSUPPORTED;
    }

    int64_t vis_shape[4] = {1, 3, 224, 224};
    OrtValue *in_vis = NULL;
    if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem_info, nchw, plane * 3 * sizeof(float), vis_shape, 4,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_vis))) {
        free(nchw);
        return PC_ERR_DECODE;
    }

    const char *vis_in_names[1] = {"pixel_values"};
    const char *vis_out_names[1] = {"image_features"};
    OrtValue *vis_out[1] = {NULL};
    int ok = pc_check_ort(g_ort->Run(g_geoclip_vis_session, NULL, vis_in_names,
                                     (const OrtValue *const *)&in_vis, 1,
                                     vis_out_names, 1, vis_out));
    g_ort->ReleaseValue(in_vis);
    free(nchw);

    if (!ok || !vis_out[0]) {
        if (vis_out[0]) g_ort->ReleaseValue(vis_out[0]);
        return PC_ERR_DECODE;
    }

    float *fp_ptr = NULL;
    if (pc_check_ort(g_ort->GetTensorMutableData(vis_out[0], (void **)&fp_ptr)) && fp_ptr) {
        memcpy(out_feats, fp_ptr, 768 * sizeof(float));
    } else {
        ok = 0;
    }
    g_ort->ReleaseValue(vis_out[0]);
    return ok ? PC_OK : PC_ERR_DECODE;
}

pc_status_t pc_ai_clip_embed(const pc_image_t *img, float out_embed768[768]) {
    if (!img || !img->pixels || !out_embed768) return PC_ERR_INVALID_ARG;
    pc_init_fast_luts();
    pthread_mutex_lock(&g_geoclip_mu);
    pc_status_t st = pc_ai_geoclip_embed_locked(img, out_embed768);
    pthread_mutex_unlock(&g_geoclip_mu);
    if (st != PC_OK) return st;

    double norm2 = 0.0;
    for (int i = 0; i < 768; i++) norm2 += (double)out_embed768[i] * (double)out_embed768[i];
    if (norm2 > 1e-12) {
        float inv = (float)(1.0 / sqrt(norm2));
        for (int i = 0; i < 768; i++) out_embed768[i] *= inv;
    }
    return PC_OK;
}

pc_status_t pc_ai_geolocate(const pc_image_t *img, pc_geo_prediction_t *out_pred) {
    if (!img || !img->pixels || !out_pred) return PC_ERR_INVALID_ARG;
    memset(out_pred, 0, sizeof(*out_pred));
    pc_init_fast_luts();

    float feats[768];
    pthread_mutex_lock(&g_geoclip_mu);
    pc_status_t est = pc_ai_geoclip_embed_locked(img, feats);
    if (est != PC_OK) {
        pthread_mutex_unlock(&g_geoclip_mu);
        return est;
    }

    int64_t h_shape[2] = {1, 768};
    OrtValue *in_head = NULL;
    if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
            g_mem_info, feats, 768 * sizeof(float), h_shape, 2,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_head))) {
        pthread_mutex_unlock(&g_geoclip_mu);
        return PC_ERR_DECODE;
    }

    const char *h_in_names[1] = {"image_features"};
    const char *h_out_names[2] = {"topk_coords", "topk_probs"};
    OrtValue *h_out[2] = {NULL, NULL};
    int ok = pc_check_ort(g_ort->Run(g_geoclip_head_session, NULL, h_in_names,
                                     (const OrtValue *const *)&in_head, 1,
                                     h_out_names, 2, h_out));
    g_ort->ReleaseValue(in_head);

    if (!ok || !h_out[0] || !h_out[1]) {
        if (h_out[0]) g_ort->ReleaseValue(h_out[0]);
        if (h_out[1]) g_ort->ReleaseValue(h_out[1]);
        pthread_mutex_unlock(&g_geoclip_mu);
        return PC_ERR_DECODE;
    }

    float *coords = NULL;
    float *probs = NULL;
    if (pc_check_ort(g_ort->GetTensorMutableData(h_out[0], (void **)&coords)) &&
        pc_check_ort(g_ort->GetTensorMutableData(h_out[1], (void **)&probs)) &&
        coords && probs) {
        for (int i = 0; i < 20; i++) {
            out_pred->topk_coords[i][0] = coords[i * 2 + 0];
            out_pred->topk_coords[i][1] = coords[i * 2 + 1];
            out_pred->topk_probs[i] = probs[i];
        }
    } else {
        ok = 0;
    }
    g_ort->ReleaseValue(h_out[0]);
    g_ort->ReleaseValue(h_out[1]);
    pthread_mutex_unlock(&g_geoclip_mu);

    if (!ok) return PC_ERR_DECODE;

    double lat0 = (double)out_pred->topk_coords[0][0];
    double lon0 = (double)out_pred->topk_coords[0][1];
    out_pred->lat = pc_clampf((float)lat0, -90.0f, 90.0f);
    out_pred->lon = pc_clampf((float)lon0, -180.0f, 180.0f);

    double wsum = 0.0, dsum = 0.0;
    float top5_p = 0.0f;
    for (int i = 0; i < 20; i++) {
        float pr = fmaxf(0.0f, out_pred->topk_probs[i]);
        if (i < 5) top5_p += pr;
        double d = pc_haversine_km(lat0, lon0, out_pred->topk_coords[i][0], out_pred->topk_coords[i][1]);
        dsum += d * (double)pr;
        wsum += (double)pr;
    }
    float spread = (wsum > 1e-6) ? (float)(dsum / wsum) : 2000.0f;
    out_pred->spread_km = spread;
    out_pred->confidence = pc_clampf(expf(-spread / 650.0f) * (0.4f + 0.6f * pc_clampf(top5_p, 0.0f, 1.0f)), 0.0f, 1.0f);
    return PC_OK;
}

/* ============================================================================
 * RSFNet (ICCV 2023, PPR10K) Local White-Box Color Retouching
 * ============================================================================ */

static uint64_t pc_rsfnet_image_hash(const pc_image_t *img) {
    size_t n = (size_t)img->width * (size_t)img->height;
    if (n == 0) return 0;
    uint64_t h = 1469598103934665603ULL;
    h ^= (uint64_t)img->width;  h *= 1099511628211ULL;
    h ^= (uint64_t)img->height; h *= 1099511628211ULL;
    size_t step = n > 256 ? n / 256 : 1;
    for (size_t i = 0; i < n; i += step) {
        const float *px = img->pixels + i * 4;
        uint32_t qr = (uint32_t)pc_clampi((int)(px[0] * 1023.0f + 0.5f), 0, 1023);
        uint32_t qg = (uint32_t)pc_clampi((int)(px[1] * 1023.0f + 0.5f), 0, 1023);
        uint32_t qb = (uint32_t)pc_clampi((int)(px[2] * 1023.0f + 0.5f), 0, 1023);
        h ^= ((uint64_t)qr << 20) | ((uint64_t)qg << 10) | (uint64_t)qb;
        h *= 1099511628211ULL;
    }
    return h;
}

static int pc_reflect_index(int i, int n) {
    if (n <= 1) return 0;
    while (i < 0 || i >= n) {
        if (i < 0) i = -i;
        if (i >= n) i = 2 * n - 2 - i;
    }
    return i;
}

static int pc_ensure_rsfnet_locked(int style) {
    int idx = style - 1;
    if (idx < 0 || idx > 3) return 0;
    if (g_rsfnet_sessions[idx]) return 1;
    if (!g_ort || !g_env || !g_mem_info || g_models_dir[0] == '\0') return 0;

    const char *rel = pc_retouch_model_relpath(style);
    if (!rel) return 0;
    char model_path[1200];
    snprintf(model_path, sizeof(model_path), "%s/%s", g_models_dir, rel);
    if (access(model_path, R_OK) != 0) return 0;

    OrtSessionOptions *opts = NULL;
    if (!pc_check_ort(g_ort->CreateSessionOptions(&opts)) || !opts) return 0;
    (void)pc_check_ort(g_ort->SetIntraOpNumThreads(opts, 4));
    (void)pc_check_ort(g_ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_BASIC));

    OrtSession *sess = NULL;
    if (pc_check_ort(g_ort->CreateSession(g_env, model_path, opts, &sess)) && sess) {
        g_rsfnet_sessions[idx] = sess;
    }
    g_ort->ReleaseSessionOptions(opts);
    return g_rsfnet_sessions[idx] != NULL;
}

static int pc_ensure_lut_retouch_locked(int style) {
    int idx = style - 5;
    if (idx < 0 || idx > 3) return 0;
    if (g_lut_retouch_sessions[idx]) return 1;
    if (!g_ort || !g_env || !g_mem_info || g_models_dir[0] == '\0') return 0;

    const char *rel = pc_retouch_model_relpath(style);
    if (!rel) return 0;
    char model_path[1200];
    snprintf(model_path, sizeof(model_path), "%s/%s", g_models_dir, rel);
    if (access(model_path, R_OK) != 0) return 0;

    OrtSessionOptions *opts = NULL;
    if (!pc_check_ort(g_ort->CreateSessionOptions(&opts)) || !opts) return 0;
    (void)pc_check_ort(g_ort->SetIntraOpNumThreads(opts, 4));
    (void)pc_check_ort(g_ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_BASIC));

    OrtSession *sess = NULL;
    if (pc_check_ort(g_ort->CreateSession(g_env, model_path, opts, &sess)) && sess) {
        g_lut_retouch_sessions[idx] = sess;
    }
    g_ort->ReleaseSessionOptions(opts);
    return g_lut_retouch_sessions[idx] != NULL;
}

static inline float pc_leaky_relu(float x, float neg_slope) {
    return x >= 0.0f ? x : x * neg_slope;
}

static inline float pc_rsfnet_lab_l01(float r, float g, float b) {
    float sr = pc_clampf(r, 0.0f, 1.0f);
    float sg = pc_clampf(g, 0.0f, 1.0f);
    float sb = pc_clampf(b, 0.0f, 1.0f);
    float lr = sr > 0.04045f ? powf((sr + 0.055f) / 1.055f, 2.4f) : sr / 12.92f;
    float lg = sg > 0.04045f ? powf((sg + 0.055f) / 1.055f, 2.4f) : sg / 12.92f;
    float lb = sb > 0.04045f ? powf((sb + 0.055f) / 1.055f, 2.4f) : sb / 12.92f;
    float Y = 0.2126729f * lr + 0.7151522f * lg + 0.0721750f * lb;
    float fy = (Y > 0.008856f) ? cbrtf(Y) : (7.787f * Y + 16.0f / 116.0f);
    return (116.0f * fy - 16.0f) * 0.01f;
}

static inline float pc_sample_plane_bilinear(const float *plane, int w, int h, float fx, float fy) {
    float cx = pc_clampf(fx, 0.0f, (float)(w - 1));
    float cy = pc_clampf(fy, 0.0f, (float)(h - 1));
    int x0 = (int)floorf(cx);
    int y0 = (int)floorf(cy);
    int x1 = x0 + 1 < w ? x0 + 1 : x0;
    int y1 = y0 + 1 < h ? y0 + 1 : y0;
    float tx = cx - (float)x0;
    float ty = cy - (float)y0;
    float v00 = plane[(size_t)y0 * (size_t)w + (size_t)x0];
    float v10 = plane[(size_t)y0 * (size_t)w + (size_t)x1];
    float v01 = plane[(size_t)y1 * (size_t)w + (size_t)x0];
    float v11 = plane[(size_t)y1 * (size_t)w + (size_t)x1];
    float top = v00 + (v10 - v00) * tx;
    float bot = v01 + (v11 - v01) * tx;
    return top + (bot - top) * ty;
}

typedef struct {
    const pc_image_t *src;
    pc_image_t *dst;
    const float *pix_masks;
    int k_ch, hm, wm;
    int ww, hh;
    int pad_left, pad_top;
    int eff_w, eff_h;
    float shift[3];
    float mean_val;
    float amount;
} pc_rsfnet_render_ctx_t;

static void pc_rsfnet_render_rows(int y0, int y1, void *arg) {
    const pc_rsfnet_render_ctx_t *c = (const pc_rsfnet_render_ctx_t *)arg;
    int w = c->src->width;
    int h = c->src->height;
    int wm = c->wm, hm = c->hm;
    size_t plane_sz = (size_t)wm * (size_t)hm;
    float sx = (float)c->eff_w / (float)w * ((float)wm / (float)c->ww);
    float sy = (float)c->eff_h / (float)h * ((float)hm / (float)c->hh);
    float ox = (float)c->pad_left * ((float)wm / (float)c->ww) - 0.5f;
    float oy = (float)c->pad_top * ((float)hm / (float)c->hh) - 0.5f;
    float mean_v = c->mean_val;
    float amt = c->amount;
    float s0 = c->shift[0], s1 = c->shift[1], s2 = c->shift[2];

    const float k_temp_r_pos = (253.0f - 128.0f) / 128.0f;
    const float k_temp_r_neg = (128.0f - 104.0f) / (253.0f - 128.0f);
    const float k_temp_g_pos = (99.0f - 128.0f) / 128.0f;
    const float k_temp_b_pos = (16.0f - 128.0f) / 128.0f;
    const float k_temp_b_neg = (128.0f - 180.0f) / (16.0f - 128.0f);

    for (int y = y0; y < y1; y++) {
        float fy = ((float)y + 0.5f) * sy + oy;
        size_t row_off = (size_t)y * (size_t)w * 4;
        const float *srow = c->src->pixels + row_off;
        float *drow = c->dst->pixels + row_off;

        for (int x = 0; x < w; x++) {
            float fx = ((float)x + 0.5f) * sx + ox;
            float r = srow[x * 4 + 0];
            float g = srow[x * 4 + 1];
            float b = srow[x * 4 + 2];
            float a = srow[x * 4 + 3];

            float kp[13];
            for (int k = 0; k < c->k_ch; k++) {
                kp[k] = pc_sample_plane_bilinear(c->pix_masks + (size_t)k * plane_sz, wm, hm, fx, fy);
            }

            float contrast = kp[0];
            float saturation = (kp[1] + 1.0f) * 0.5f;
            float hue = (kp[2] + 1.0f) * 0.5f;
            float temp = (kp[3] + 1.0f) * 0.5f;

            float L01 = pc_rsfnet_lab_l01(r, g, b);

            /* Contrast + Saturation */
            float dr = contrast * (r - mean_v) + (2.0f * saturation - 1.0f) * (r - L01);
            float dg = contrast * (g - mean_v) + (2.0f * saturation - 1.0f) * (g - L01);
            float db = contrast * (b - mean_v) + (2.0f * saturation - 1.0f) * (b - L01);

            /* Hue */
            float h_d = (hue - 0.5f) * 2.0f;
            dr += r * h_d * 0.10f;
            db += b * h_d * 0.10f;
            dg += g * (-h_d) * 0.05f;

            /* Temperature (exact RSFNet asymmetric leaky ReLU) */
            float t_d = (temp - 0.5f) * 2.0f;
            dr += r * pc_leaky_relu(t_d * k_temp_r_pos, k_temp_r_neg);
            dg += g * pc_leaky_relu(t_d * k_temp_g_pos, 0.0f);
            db += b * pc_leaky_relu(t_d * k_temp_b_pos, k_temp_b_neg);

            /* Lift, Gamma, Gain */
            float mr = 0.25f - (r - 0.5f) * (r - 0.5f);
            float mg = 0.25f - (g - 0.5f) * (g - 0.5f);
            float mb = 0.25f - (b - 0.5f) * (b - 0.5f);
            if (c->k_ch == 13) {
                dr += 2.0f * kp[4] * (1.0f - r) + kp[7]  * 7.2f * mr + 2.0f * kp[10] * r;
                dg += 2.0f * kp[5] * (1.0f - g) + kp[8]  * 7.2f * mg + 2.0f * kp[11] * g;
                db += 2.0f * kp[6] * (1.0f - b) + kp[9]  * 7.2f * mb + 2.0f * kp[12] * b;
            } else {
                float lift = kp[4], gamma = kp[5], gain = kp[6];
                dr += 2.0f * lift * (1.0f - r) + gamma * 7.2f * mr + 2.0f * gain * r;
                dg += 2.0f * lift * (1.0f - g) + gamma * 7.2f * mg + 2.0f * gain * g;
                db += 2.0f * lift * (1.0f - b) + gamma * 7.2f * mb + 2.0f * gain * b;
            }

            /* Global Shift */
            dr += s0; dg += s1; db += s2;

            drow[x * 4 + 0] = pc_clampf(r + amt * dr, 0.0f, 1.0f);
            drow[x * 4 + 1] = pc_clampf(g + amt * dg, 0.0f, 1.0f);
            drow[x * 4 + 2] = pc_clampf(b + amt * db, 0.0f, 1.0f);
            drow[x * 4 + 3] = a;
        }
    }
}

/* ============================================================================
 * Deterministic Develop + Color Slider Fitter (resolution-independent <=192px)
 * ============================================================================ */

static int pc_cmp_float(const void *a, const void *b) {
    float fa = *(const float *)a;
    float fb = *(const float *)b;
    return (fa > fb) - (fa < fb);
}

static float pc_round_step(float v, float step) {
    return roundf(v / step) * step;
}

static void pc_ai_fit_develop_color_sliders(const pc_image_t *orig_srgb,
                                            const pc_image_t *ai_srgb,
                                            pc_edit_params_t *out_fitted) {
    pc_edit_params_default(out_fitted);
    if (!orig_srgb || !ai_srgb || !orig_srgb->pixels || !ai_srgb->pixels) return;

    int w = orig_srgb->width, h = orig_srgb->height;
    if (w <= 0 || h <= 0 || ai_srgb->width != w || ai_srgb->height != h) return;

    const int max_side = 192;
    int longest = w > h ? w : h;
    int fw = w, fh = h;
    pc_image_t *o_s = NULL, *a_s = NULL;
    const pc_image_t *op = orig_srgb, *ap = ai_srgb;

    if (longest > max_side) {
        float sc = (float)max_side / (float)longest;
        fw = pc_clampi((int)roundf((float)w * sc), 16, max_side);
        fh = pc_clampi((int)roundf((float)h * sc), 16, max_side);
        if (pc_image_resize(orig_srgb, fw, fh, &o_s) == PC_OK &&
            pc_image_resize(ai_srgb, fw, fh, &a_s) == PC_OK) {
            op = o_s;
            ap = a_s;
        }
    }

    size_t n = (size_t)op->width * (size_t)op->height;
    float *o_luma = (float *)malloc(n * sizeof(float));
    float *a_luma = (float *)malloc(n * sizeof(float));
    if (!o_luma || !a_luma) {
        free(o_luma); free(a_luma);
        pc_image_free(o_s); pc_image_free(a_s);
        return;
    }

    double sum_dtemp = 0.0, sum_dtint = 0.0, w_wb = 0.0;
    double sum_o_c = 0.0, sum_a_c = 0.0;
    double sum_o_clow = 0.0, sum_a_clow = 0.0, w_clow = 0.0;
    double sum_o_chi = 0.0, sum_a_chi = 0.0, w_chi = 0.0;
    double sum_log_ratio = 0.0; uint64_t n_mid = 0;

    for (size_t i = 0; i < n; i++) {
        float or_ = pc_clampf(op->pixels[i * 4 + 0], 0.0f, 1.0f);
        float og  = pc_clampf(op->pixels[i * 4 + 1], 0.0f, 1.0f);
        float ob  = pc_clampf(op->pixels[i * 4 + 2], 0.0f, 1.0f);
        float ar  = pc_clampf(ap->pixels[i * 4 + 0], 0.0f, 1.0f);
        float ag  = pc_clampf(ap->pixels[i * 4 + 1], 0.0f, 1.0f);
        float ab  = pc_clampf(ap->pixels[i * 4 + 2], 0.0f, 1.0f);

        float ol = pc_luma(or_, og, ob);
        float al = pc_luma(ar, ag, ab);
        o_luma[i] = ol;
        a_luma[i] = al;

        float olr = pc_srgb_to_linear_fast(or_), olg = pc_srgb_to_linear_fast(og), olb = pc_srgb_to_linear_fast(ob);
        float alr = pc_srgb_to_linear_fast(ar), alg = pc_srgb_to_linear_fast(ag), alb = pc_srgb_to_linear_fast(ab);
        float oy = pc_luma(olr, olg, olb);
        float ay = pc_luma(alr, alg, alb);

        if (oy > 0.02f && oy < 0.72f && ay > 0.005f) {
            sum_log_ratio += (double)log2f(ay / oy);
            n_mid++;
        }

        if (ol > 0.14f && ol < 0.88f) {
            float o_rb = logf((olr + 1e-3f) / (olb + 1e-3f));
            float a_rb = logf((alr + 1e-3f) / (alb + 1e-3f));
            float o_gm = logf((olg + 1e-3f) / (sqrtf((olr + 1e-3f) * (olb + 1e-3f))));
            float a_gm = logf((alg + 1e-3f) / (sqrtf((alr + 1e-3f) * (alb + 1e-3f))));
            sum_dtemp += (double)(a_rb - o_rb);
            sum_dtint += (double)(a_gm - o_gm);
            w_wb += 1.0;
        }

        float oL, oa, oB, aL, aa, aB;
        pc_linear_rgb_to_oklab(olr, olg, olb, &oL, &oa, &oB);
        pc_linear_rgb_to_oklab(alr, alg, alb, &aL, &aa, &aB);
        float oC = sqrtf(oa * oa + oB * oB);
        float aC = sqrtf(aa * aa + aB * aB);
        if (oL > 0.12f && oL < 0.92f && oC > 0.015f) {
            sum_o_c += (double)oC;
            sum_a_c += (double)aC;
            if (oC < 0.10f) {
                sum_o_clow += (double)oC; sum_a_clow += (double)aC; w_clow += 1.0;
            } else if (oC > 0.13f) {
                sum_o_chi += (double)oC; sum_a_chi += (double)aC; w_chi += 1.0;
            }
        }
    }

    float o_sort[5] = {0}, a_sort[5] = {0};
    qsort(o_luma, n, sizeof(float), pc_cmp_float);
    qsort(a_luma, n, sizeof(float), pc_cmp_float);
    float q_pos[5] = {0.05f, 0.15f, 0.50f, 0.85f, 0.95f};
    for (int q = 0; q < 5; q++) {
        size_t idx = (size_t)pc_clampi((int)(q_pos[q] * (float)(n - 1)), 0, (int)n - 1);
        o_sort[q] = o_luma[idx];
        a_sort[q] = a_luma[idx];
    }

    /* Zone-residual shadows/highlights (paired comparison after exposure+contrast) */
    float raw_ev = (n_mid > 0) ? (float)(sum_log_ratio / (double)n_mid) : 0.0f;
    float exp_ev = pc_clampf(raw_ev * 0.88f, -2.0f, 2.0f);
    if (fabsf(exp_ev) < 0.03f) exp_ev = 0.0f;
    exp_ev = pc_round_step(exp_ev, 0.05f);

    float o_span = fmaxf(0.08f, o_sort[3] - o_sort[1]);
    float a_span = fmaxf(0.08f, a_sort[3] - a_sort[1]);
    float contrast = pc_clampf(log2f(a_span / o_span) * 90.0f, -60.0f, 60.0f);
    if (fabsf(contrast) < 1.5f) contrast = 0.0f;
    contrast = roundf(contrast);

    float exp_gain_srgb = powf(2.0f, exp_ev / 2.2f);
    float con_slope = powf(2.0f, contrast / 90.0f);
    double sum_sh = 0.0, w_sh = 0.0, sum_hi = 0.0, w_hi = 0.0;
    for (size_t i = 0; i < n; i++) {
        float ol = pc_clampf(op->pixels[i * 4 + 0] * 0.2126f + op->pixels[i * 4 + 1] * 0.7152f + op->pixels[i * 4 + 2] * 0.0722f, 0.0f, 1.0f);
        float al = pc_clampf(ap->pixels[i * 4 + 0] * 0.2126f + ap->pixels[i * 4 + 1] * 0.7152f + ap->pixels[i * 4 + 2] * 0.0722f, 0.0f, 1.0f);
        float pred = pc_clampf((ol * exp_gain_srgb - o_sort[2] * exp_gain_srgb) * con_slope + a_sort[2], 0.0f, 1.0f);
        float res = al - pred;
        if (ol < 0.30f) { sum_sh += (double)res; w_sh += 1.0; }
        else if (ol > 0.68f) { sum_hi += (double)res; w_hi += 1.0; }
    }

    float shadows = (w_sh > 10.0) ? pc_clampf((float)(sum_sh / w_sh) * 320.0f, -80.0f, 80.0f) : 0.0f;
    float highlights = (w_hi > 10.0) ? pc_clampf((float)(sum_hi / w_hi) * 320.0f, -80.0f, 80.0f) : 0.0f;
    if (fabsf(shadows) < 1.5f) shadows = 0.0f;
    if (fabsf(highlights) < 1.5f) highlights = 0.0f;
    shadows = roundf(shadows);
    highlights = roundf(highlights);

    float pred_b = pc_clampf((o_sort[0] * exp_gain_srgb - o_sort[2] * exp_gain_srgb) * con_slope + a_sort[2], 0.0f, 1.0f);
    float pred_w = pc_clampf((o_sort[4] * exp_gain_srgb - o_sort[2] * exp_gain_srgb) * con_slope + a_sort[2], 0.0f, 1.0f);
    float blacks = pc_clampf((a_sort[0] - pred_b) * 280.0f, -60.0f, 60.0f);
    float whites = pc_clampf((a_sort[4] - pred_w) * 280.0f, -60.0f, 60.0f);
    if (fabsf(blacks) < 1.5f) blacks = 0.0f;
    if (fabsf(whites) < 1.5f) whites = 0.0f;
    blacks = roundf(blacks);
    whites = roundf(whites);

    float temp = (w_wb > 10.0) ? pc_clampf((float)(sum_dtemp / w_wb) * 82.0f, -65.0f, 65.0f) : 0.0f;
    float tint = (w_wb > 10.0) ? pc_clampf((float)(-sum_dtint / w_wb) * 110.0f, -50.0f, 50.0f) : 0.0f;
    if (fabsf(temp) < 1.5f) temp = 0.0f;
    if (fabsf(tint) < 1.5f) tint = 0.0f;
    temp = roundf(temp);
    tint = roundf(tint);

    float sat = 0.0f, vib = 0.0f;
    if (sum_o_c > 1e-3) {
        float ratio_all = (float)(sum_a_c / sum_o_c);
        sat = pc_clampf((ratio_all - 1.0f) * 85.0f, -55.0f, 55.0f);
        if (w_clow > 10.0 && w_chi > 10.0 && sum_o_clow > 1e-3 && sum_o_chi > 1e-3) {
            float r_low = (float)(sum_a_clow / sum_o_clow);
            float r_hi  = (float)(sum_a_chi / sum_o_chi);
            vib = pc_clampf((r_low - r_hi) * 95.0f, -50.0f, 50.0f);
        }
    }
    if (fabsf(sat) < 1.5f) sat = 0.0f;
    if (fabsf(vib) < 1.5f) vib = 0.0f;
    sat = roundf(sat);
    vib = roundf(vib);

    free(o_luma); free(a_luma);
    pc_image_free(o_s); pc_image_free(a_s);

    out_fitted->exposure = exp_ev;
    out_fitted->contrast = contrast;
    out_fitted->highlights = highlights;
    out_fitted->shadows = shadows;
    out_fitted->whites = whites;
    out_fitted->blacks = blacks;
    out_fitted->temperature = temp;
    out_fitted->tint = tint;
    out_fitted->saturation = sat;
    out_fitted->vibrance = vib;

    if (exp_ev != 0.0f || contrast != 0.0f || highlights != 0.0f ||
        shadows != 0.0f || whites != 0.0f || blacks != 0.0f ||
        temp != 0.0f || tint != 0.0f) {
        out_fitted->enabled_tools |= PC_TOOL_DEVELOP;
    }
    if (sat != 0.0f || vib != 0.0f) {
        out_fitted->enabled_tools |= PC_TOOL_COLOR;
    }
}

/* ============================================================================
 * SepLUT (ECCV 2022) & AdaInt (CVPR 2022) Parallel C11 Evaluators
 * ============================================================================ */

static inline float pc_sample_1d_lut(const float *lut1d_c, int d1, float x) {
    float fx = pc_clampf(x, 0.0f, 1.0f) * (float)(d1 - 1);
    int i0 = pc_clampi((int)floorf(fx), 0, d1 - 1);
    int i1 = (i0 + 1 < d1) ? (i0 + 1) : i0;
    float t = fx - (float)i0;
    return lut1d_c[i0] + (lut1d_c[i1] - lut1d_c[i0]) * t;
}

static inline float pc_remap_adaint_coord(const float *verts_c, int d, float x) {
    float v = pc_clampf(x, 0.0f, 1.0f);
    int lo = 0, hi = d - 2;
    while (lo < hi) {
        int mid = (lo + hi + 1) >> 1;
        if (verts_c[mid] <= v) lo = mid;
        else hi = mid - 1;
    }
    float v0 = verts_c[lo];
    float v1 = verts_c[lo + 1];
    float frac = pc_clampf((v - v0) / fmaxf(v1 - v0, 1e-6f), 0.0f, 1.0f);
    return pc_clampf(((float)lo + frac) / (float)(d - 1), 0.0f, 1.0f);
}

static inline void pc_sample_3d_lut_cbgr(const float *lut3d, int d,
                                         float r, float g, float b,
                                         float *out_r, float *out_g, float *out_b) {
    float sc = (float)(d - 1);
    float fr = pc_clampf(r, 0.0f, 1.0f) * sc;
    float fg = pc_clampf(g, 0.0f, 1.0f) * sc;
    float fb = pc_clampf(b, 0.0f, 1.0f) * sc;

    int r0 = pc_clampi((int)floorf(fr), 0, d - 1);
    int g0 = pc_clampi((int)floorf(fg), 0, d - 1);
    int b0 = pc_clampi((int)floorf(fb), 0, d - 1);
    int r1 = r0 + 1 < d ? r0 + 1 : r0;
    int g1 = g0 + 1 < d ? g0 + 1 : g0;
    int b1 = b0 + 1 < d ? b0 + 1 : b0;

    float dr = fr - (float)r0;
    float dg = fg - (float)g0;
    float db = fb - (float)b0;

    size_t d_sz = (size_t)d;
    size_t plane = d_sz * d_sz * d_sz;
    size_t row = d_sz;
    size_t slice = d_sz * d_sz;

    size_t i000 = (size_t)b0 * slice + (size_t)g0 * row + (size_t)r0;
    size_t i001 = (size_t)b0 * slice + (size_t)g0 * row + (size_t)r1;
    size_t i010 = (size_t)b0 * slice + (size_t)g1 * row + (size_t)r0;
    size_t i011 = (size_t)b0 * slice + (size_t)g1 * row + (size_t)r1;
    size_t i100 = (size_t)b1 * slice + (size_t)g0 * row + (size_t)r0;
    size_t i101 = (size_t)b1 * slice + (size_t)g0 * row + (size_t)r1;
    size_t i110 = (size_t)b1 * slice + (size_t)g1 * row + (size_t)r0;
    size_t i111 = (size_t)b1 * slice + (size_t)g1 * row + (size_t)r1;

    float res[3];
    for (int c = 0; c < 3; c++) {
        const float *L = lut3d + (size_t)c * plane;
        float c00 = L[i000] + (L[i001] - L[i000]) * dr;
        float c01 = L[i010] + (L[i011] - L[i010]) * dr;
        float c10 = L[i100] + (L[i101] - L[i100]) * dr;
        float c11 = L[i110] + (L[i111] - L[i110]) * dr;
        float c0 = c00 + (c01 - c00) * dg;
        float c1 = c10 + (c11 - c10) * dg;
        res[c] = c0 + (c1 - c0) * db;
    }
    *out_r = res[0];
    *out_g = res[1];
    *out_b = res[2];
}

typedef struct {
    const pc_image_t *src;
    pc_image_t *dst;
    int is_adaint;
    int d1;
    int d3;
    const float *aux;
    const float *lut3d;
    float amount;
} pc_lut_retouch_ctx_t;

static inline float pc_ai_soft_clip(float v) {
    if (v <= 0.0f) return 0.0f;
    if (v <= 0.86f) return v;
    return 0.86f + 0.14f * tanhf((v - 0.86f) / 0.14f);
}

typedef struct {
    const pc_image_t *orig;
    pc_image_t *ai;
    const float *L_orig;
    const float *L_ai;
    const float *B_orig;
    const float *B_ai;
    float black_pull;
} pc_ai_refine_ctx_t;

static void pc_ai_refine_luma_rows(int y0, int y1, void *arg) {
    const pc_ai_refine_ctx_t *c = (const pc_ai_refine_ctx_t *)arg;
    int w = c->ai->width;
    float *lo = (float *)c->L_orig;
    float *la = (float *)c->L_ai;
    float pull = c->black_pull;
    for (int y = y0; y < y1; y++) {
        size_t row = (size_t)y * (size_t)w;
        const float *op = c->orig->pixels + row * 4;
        float *ap = c->ai->pixels + row * 4;
        for (int x = 0; x < w; x++) {
            float ol = pc_luma(pc_clampf(op[x * 4 + 0], 0.0f, 1.0f),
                               pc_clampf(op[x * 4 + 1], 0.0f, 1.0f),
                               pc_clampf(op[x * 4 + 2], 0.0f, 1.0f));
            float ar = pc_clampf(ap[x * 4 + 0], 0.0f, 1.0f);
            float ag = pc_clampf(ap[x * 4 + 1], 0.0f, 1.0f);
            float ab = pc_clampf(ap[x * 4 + 2], 0.0f, 1.0f);
            float al = pc_luma(ar, ag, ab);
            if (pull > 1e-4f && al > 1e-4f) {
                float u = 1.0f - pc_smoothstep(0.0f, 0.36f, al);
                float nl = fmaxf(0.0f, al - pull * u * u);
                float sc = nl / al;
                ar = pc_clampf(ar * sc, 0.0f, 1.0f);
                ag = pc_clampf(ag * sc, 0.0f, 1.0f);
                ab = pc_clampf(ab * sc, 0.0f, 1.0f);
                ap[x * 4 + 0] = ar;
                ap[x * 4 + 1] = ag;
                ap[x * 4 + 2] = ab;
                al = nl;
            }
            lo[row + (size_t)x] = ol;
            la[row + (size_t)x] = al;
        }
    }
}

static void pc_ai_refine_detail_rows(int y0, int y1, void *arg) {
    const pc_ai_refine_ctx_t *c = (const pc_ai_refine_ctx_t *)arg;
    int w = c->ai->width;
    for (int y = y0; y < y1; y++) {
        size_t row = (size_t)y * (size_t)w;
        float *ap = c->ai->pixels + row * 4;
        for (int x = 0; x < w; x++) {
            size_t i = row + (size_t)x;
            float l_o = c->L_orig[i];
            float l_a = c->L_ai[i];
            float hf_orig = l_o - c->B_orig[i];
            float hf_ai = l_a - c->B_ai[i];
            float tex_mask = pc_smoothstep(0.0025f, 0.016f, fabsf(hf_orig));
            float d_luma = pc_clampf((hf_orig - hf_ai) * 0.80f + hf_orig * 0.22f * tex_mask, -0.075f, 0.075f);
            float l_final = pc_clampf(l_a + d_luma, 0.0f, 1.0f);
            if (l_a > 1e-4f) {
                float gain = pc_clampf(l_final / l_a, 0.72f, 1.38f);
                ap[x * 4 + 0] = pc_clampf(ap[x * 4 + 0] * gain, 0.0f, 1.0f);
                ap[x * 4 + 1] = pc_clampf(ap[x * 4 + 1] * gain, 0.0f, 1.0f);
                ap[x * 4 + 2] = pc_clampf(ap[x * 4 + 2] * gain, 0.0f, 1.0f);
            }
        }
    }
}

static void pc_ai_refine_crisp_output(const pc_image_t *orig_srgb, pc_image_t *ai_srgb) {
    if (!orig_srgb || !ai_srgb || !orig_srgb->pixels || !ai_srgb->pixels) return;
    int w = ai_srgb->width, h = ai_srgb->height;
    if (w <= 0 || h <= 0 || orig_srgb->width != w || orig_srgb->height != h) return;
    size_t n = (size_t)w * (size_t)h;

    /* 1. Smart Anti-Haze Black-Point Anchor (removes milky lifted shadows) */
    size_t step = n > 16000 ? n / 16000 : 1;
    uint32_t o_hist[256] = {0}, a_hist[256] = {0};
    uint64_t total = 0;
    for (size_t i = 0; i < n; i += step) {
        const float *op = orig_srgb->pixels + i * 4;
        const float *ap = ai_srgb->pixels + i * 4;
        float ol = pc_luma(pc_clampf(op[0], 0.0f, 1.0f), pc_clampf(op[1], 0.0f, 1.0f), pc_clampf(op[2], 0.0f, 1.0f));
        float al = pc_luma(pc_clampf(ap[0], 0.0f, 1.0f), pc_clampf(ap[1], 0.0f, 1.0f), pc_clampf(ap[2], 0.0f, 1.0f));
        o_hist[pc_clampi((int)(ol * 255.0f + 0.5f), 0, 255)]++;
        a_hist[pc_clampi((int)(al * 255.0f + 0.5f), 0, 255)]++;
        total++;
    }
    float orig_p02 = 0.0f, ai_p02 = 0.0f;
    if (total > 0) {
        uint64_t tgt = total / 50;
        uint64_t ao = 0, aa = 0;
        int go = 0, ga = 0;
        for (int b = 0; b < 256; b++) {
            ao += o_hist[b]; aa += a_hist[b];
            if (!go && ao >= tgt) { orig_p02 = (float)b / 255.0f; go = 1; }
            if (!ga && aa >= tgt) { ai_p02 = (float)b / 255.0f; ga = 1; }
            if (go && ga) break;
        }
    }
    float lift = ai_p02 - orig_p02;
    float black_pull = (lift > 0.015f) ? (lift - fminf(0.016f, lift * 0.18f)) : 0.0f;

    /* 2. Zero-Halo Fine-Detail Preservation via small-radius guided filter */
    float *L_orig = (float *)malloc(n * sizeof(float));
    float *L_ai   = (float *)malloc(n * sizeof(float));
    float *B_orig = (float *)malloc(n * sizeof(float));
    float *B_ai   = (float *)malloc(n * sizeof(float));
    if (!L_orig || !L_ai || !B_orig || !B_ai) {
        free(L_orig); free(L_ai); free(B_orig); free(B_ai);
        return;
    }

    pc_ai_refine_ctx_t rctx = {
        .orig = orig_srgb, .ai = ai_srgb,
        .L_orig = L_orig, .L_ai = L_ai,
        .B_orig = B_orig, .B_ai = B_ai,
        .black_pull = black_pull
    };
    pc_parallel_rows(h, pc_ai_refine_luma_rows, &rctx);

    int r = pc_clampi((w > h ? w : h) / 360, 1, 3);
    pc_guided_filter_scalar(L_orig, L_orig, B_orig, w, h, r, 0.008f);
    pc_guided_filter_scalar(L_ai, L_ai, B_ai, w, h, r, 0.008f);
    pc_parallel_rows(h, pc_ai_refine_detail_rows, &rctx);

    free(L_orig); free(L_ai); free(B_orig); free(B_ai);
}

static void pc_lut_retouch_rows(int y0, int y1, void *arg) {
    const pc_lut_retouch_ctx_t *c = (const pc_lut_retouch_ctx_t *)arg;
    int w = c->src->width;
    const float *a0 = c->aux;
    const float *a1 = c->aux + (size_t)c->d1;
    const float *a2 = c->aux + (size_t)c->d1 * 2;
    float amt = c->amount;

    for (int y = y0; y < y1; y++) {
        size_t off = (size_t)y * (size_t)w * 4;
        const float *srow = c->src->pixels + off;
        float *drow = c->dst->pixels + off;
        for (int x = 0; x < w; x++) {
            float r = srow[x * 4 + 0];
            float g = srow[x * 4 + 1];
            float b = srow[x * 4 + 2];
            float a = srow[x * 4 + 3];
            float mr, mg, mb;
            if (c->is_adaint) {
                mr = pc_remap_adaint_coord(a0, c->d1, r);
                mg = pc_remap_adaint_coord(a1, c->d1, g);
                mb = pc_remap_adaint_coord(a2, c->d1, b);
            } else {
                mr = pc_sample_1d_lut(a0, c->d1, r);
                mg = pc_sample_1d_lut(a1, c->d1, g);
                mb = pc_sample_1d_lut(a2, c->d1, b);
            }
            float or_, og, ob;
            pc_sample_3d_lut_cbgr(c->lut3d, c->d3, mr, mg, mb, &or_, &og, &ob);
            or_ = pc_ai_soft_clip(or_);
            og  = pc_ai_soft_clip(og);
            ob  = pc_ai_soft_clip(ob);
            drow[x * 4 + 0] = pc_clampf(r + amt * (or_ - r), 0.0f, 1.0f);
            drow[x * 4 + 1] = pc_clampf(g + amt * (og - g), 0.0f, 1.0f);
            drow[x * 4 + 2] = pc_clampf(b + amt * (ob - b), 0.0f, 1.0f);
            drow[x * 4 + 3] = a;
        }
    }
}

static pc_status_t pc_ai_apply_rsfnet_core(const pc_image_t *src, int style, float amount_01,
                                           pc_image_t **out_dst, pc_edit_params_t *out_fitted) {
    int w = src->width, h = src->height;
    size_t n = (size_t)w * (size_t)h;
    uint64_t hash = pc_rsfnet_image_hash(src);

    int k_ch = 0, hm = 0, wm = 0, ww = 0, hh = 0, pad_left = 0, pad_top = 0, eff_w = 0, eff_h = 0;
    float shift[3] = {0};
    float *masks_copy = NULL;
    int fitted_valid = 0;
    pc_edit_params_t fitted;
    pc_edit_params_default(&fitted);

    pthread_mutex_lock(&g_ai_cache_mu);
    int hit = -1;
    for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
        if (g_rsfnet_cache[i].valid &&
            g_rsfnet_cache[i].style == style &&
            g_rsfnet_cache[i].src_w == w &&
            g_rsfnet_cache[i].src_h == h &&
            g_rsfnet_cache[i].hash == hash &&
            g_rsfnet_cache[i].pix_masks != NULL) {
            hit = i;
            break;
        }
    }
    if (hit >= 0) {
        pc_rsfnet_cache_entry_t *e = &g_rsfnet_cache[hit];
        e->last_use = ++g_rsfnet_lru_clock;
        k_ch = e->k_ch; hm = e->hm; wm = e->wm;
        ww = e->ww; hh = e->hh;
        pad_left = e->pad_left; pad_top = e->pad_top;
        eff_w = e->eff_w; eff_h = e->eff_h;
        shift[0] = e->shift[0]; shift[1] = e->shift[1]; shift[2] = e->shift[2];
        fitted_valid = e->fitted_valid;
        if (fitted_valid) fitted = e->fitted_sliders;
        size_t total = (size_t)k_ch * (size_t)hm * (size_t)wm;
        masks_copy = (float *)malloc(total * sizeof(float));
        if (masks_copy) memcpy(masks_copy, e->pix_masks, total * sizeof(float));
    }
    pthread_mutex_unlock(&g_ai_cache_mu);

    if (hit < 0) {
        const int max_side = 512;
        int longest = w > h ? w : h;
        if (longest > max_side) {
            float sc = (float)max_side / (float)longest;
            eff_w = pc_clampi((int)roundf((float)w * sc), 32, max_side);
            eff_h = pc_clampi((int)roundf((float)h * sc), 32, max_side);
        } else {
            eff_w = w;
            eff_h = h;
        }
        ww = ((eff_w + 31) / 32) * 32;
        hh = ((eff_h + 31) / 32) * 32;
        pad_left = (ww - eff_w) / 2;
        pad_top = (hh - eff_h) / 2;

        pc_image_t *small = NULL;
        pc_status_t st = (eff_w == w && eff_h == h)
            ? pc_image_clone(src, &small)
            : pc_image_resize(src, eff_w, eff_h, &small);
        if (st != PC_OK || !small) {
            return st != PC_OK ? st : PC_ERR_MEMORY;
        }

        size_t in_plane = (size_t)ww * (size_t)hh;
        float *nchw = (float *)malloc(in_plane * 3 * sizeof(float));
        if (!nchw) {
            pc_image_free(small);
            return PC_ERR_MEMORY;
        }
        for (int py = 0; py < hh; py++) {
            int sy = pc_reflect_index(py - pad_top, eff_h);
            for (int px = 0; px < ww; px++) {
                int sx = pc_reflect_index(px - pad_left, eff_w);
                const float *p = small->pixels + ((size_t)sy * (size_t)eff_w + (size_t)sx) * 4;
                size_t oi = (size_t)py * (size_t)ww + (size_t)px;
                nchw[0 * in_plane + oi] = pc_clampf(p[0], 0.0f, 1.0f) * 2.0f - 1.0f;
                nchw[1 * in_plane + oi] = pc_clampf(p[1], 0.0f, 1.0f) * 2.0f - 1.0f;
                nchw[2 * in_plane + oi] = pc_clampf(p[2], 0.0f, 1.0f) * 2.0f - 1.0f;
            }
        }
        pc_image_free(small);

        pthread_mutex_lock(&g_rsfnet_sess_mu[style - 1]);
        if (!pc_ensure_rsfnet_locked(style)) {
            pthread_mutex_unlock(&g_rsfnet_sess_mu[style - 1]);
            free(nchw);
            return PC_ERR_UNSUPPORTED;
        }

        int64_t in_shape[4] = {1, 3, hh, ww};
        OrtValue *in_tensor = NULL;
        if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
                g_mem_info, nchw, in_plane * 3 * sizeof(float), in_shape, 4,
                ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_tensor))) {
            pthread_mutex_unlock(&g_rsfnet_sess_mu[style - 1]);
            free(nchw);
            return PC_ERR_DECODE;
        }

        const char *in_names[1] = {"image"};
        const char *out_names[2] = {"pix_masks", "shift"};
        OrtValue *outs[2] = {NULL, NULL};
        int ok = pc_check_ort(g_ort->Run(g_rsfnet_sessions[style - 1], NULL, in_names,
                                         (const OrtValue *const *)&in_tensor, 1,
                                         out_names, 2, outs));
        g_ort->ReleaseValue(in_tensor);
        free(nchw);

        if (!ok || !outs[0] || !outs[1]) {
            if (outs[0]) g_ort->ReleaseValue(outs[0]);
            if (outs[1]) g_ort->ReleaseValue(outs[1]);
            pthread_mutex_unlock(&g_rsfnet_sess_mu[style - 1]);
            return PC_ERR_DECODE;
        }

        OrtTensorTypeAndShapeInfo *info = NULL;
        int64_t dims[4] = {0};
        size_t ndims = 0;
        if (pc_check_ort(g_ort->GetTensorTypeAndShape(outs[0], &info)) && info) {
            (void)pc_check_ort(g_ort->GetDimensionsCount(info, &ndims));
            if (ndims == 4) (void)pc_check_ort(g_ort->GetDimensions(info, dims, 4));
            g_ort->ReleaseTensorTypeAndShapeInfo(info);
        }

        float *m_ptr = NULL;
        float *s_ptr = NULL;
        float *stored = NULL;
        if (ndims == 4 && (dims[1] == 13 || dims[1] == 7) && dims[2] > 0 && dims[3] > 0 &&
            pc_check_ort(g_ort->GetTensorMutableData(outs[0], (void **)&m_ptr)) &&
            pc_check_ort(g_ort->GetTensorMutableData(outs[1], (void **)&s_ptr)) &&
            m_ptr && s_ptr) {
            k_ch = (int)dims[1];
            hm = (int)dims[2];
            wm = (int)dims[3];
            shift[0] = s_ptr[0];
            shift[1] = s_ptr[1];
            shift[2] = s_ptr[2];
            size_t total = (size_t)k_ch * (size_t)hm * (size_t)wm;
            stored = (float *)malloc(total * sizeof(float));
            masks_copy = (float *)malloc(total * sizeof(float));
            if (stored && masks_copy) {
                memcpy(stored, m_ptr, total * sizeof(float));
                memcpy(masks_copy, m_ptr, total * sizeof(float));
            } else {
                free(stored); stored = NULL;
                free(masks_copy); masks_copy = NULL;
            }
        }
        g_ort->ReleaseValue(outs[0]);
        g_ort->ReleaseValue(outs[1]);
        pthread_mutex_unlock(&g_rsfnet_sess_mu[style - 1]);

        if (!stored || !masks_copy) {
            free(stored);
            free(masks_copy);
            return PC_ERR_DECODE;
        }

        pthread_mutex_lock(&g_ai_cache_mu);
        int slot = 0;
        uint64_t oldest = UINT64_MAX;
        for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
            if (!g_rsfnet_cache[i].valid) { slot = i; break; }
            if (g_rsfnet_cache[i].last_use < oldest) {
                oldest = g_rsfnet_cache[i].last_use;
                slot = i;
            }
        }
        free(g_rsfnet_cache[slot].pix_masks);
        memset(&g_rsfnet_cache[slot], 0, sizeof(g_rsfnet_cache[slot]));
        g_rsfnet_cache[slot].valid = 1;
        g_rsfnet_cache[slot].style = style;
        g_rsfnet_cache[slot].src_w = w;
        g_rsfnet_cache[slot].src_h = h;
        g_rsfnet_cache[slot].hash = hash;
        g_rsfnet_cache[slot].last_use = ++g_rsfnet_lru_clock;
        g_rsfnet_cache[slot].k_ch = k_ch;
        g_rsfnet_cache[slot].hm = hm;
        g_rsfnet_cache[slot].wm = wm;
        g_rsfnet_cache[slot].ww = ww;
        g_rsfnet_cache[slot].hh = hh;
        g_rsfnet_cache[slot].pad_left = pad_left;
        g_rsfnet_cache[slot].pad_top = pad_top;
        g_rsfnet_cache[slot].eff_w = eff_w;
        g_rsfnet_cache[slot].eff_h = eff_h;
        g_rsfnet_cache[slot].shift[0] = shift[0];
        g_rsfnet_cache[slot].shift[1] = shift[1];
        g_rsfnet_cache[slot].shift[2] = shift[2];
        g_rsfnet_cache[slot].pix_masks = stored;
        pthread_mutex_unlock(&g_ai_cache_mu);
    }

    if (!masks_copy) return PC_ERR_MEMORY;

    double sum = 0.0;
    size_t step = n > 60000 ? n / 30000 : 1;
    uint64_t cnt = 0;
    for (size_t i = 0; i < n; i += step) {
        const float *px = src->pixels + i * 4;
        sum += (double)px[0] + (double)px[1] + (double)px[2];
        cnt++;
    }
    float mean_val = cnt > 0 ? (float)(sum / (3.0 * (double)cnt)) : 0.5f;

    int need_fit = (out_fitted != NULL && !fitted_valid);

    pc_image_t *full_dst = NULL;
    pc_status_t st = pc_image_create(w, h, &full_dst);
    if (st != PC_OK) {
        free(masks_copy);
        return st;
    }

    pc_rsfnet_render_ctx_t rctx = {
        .src = src, .dst = full_dst,
        .pix_masks = masks_copy,
        .k_ch = k_ch, .hm = hm, .wm = wm,
        .ww = ww, .hh = hh,
        .pad_left = pad_left, .pad_top = pad_top,
        .eff_w = eff_w, .eff_h = eff_h,
        .shift = {shift[0], shift[1], shift[2]},
        .mean_val = mean_val,
        .amount = 1.0f
    };
    pc_parallel_rows(h, pc_rsfnet_render_rows, &rctx);
    free(masks_copy);
    full_dst->is_linear = 0;

    pc_ai_refine_crisp_output(src, full_dst);

    if (need_fit) {
        pc_ai_fit_develop_color_sliders(src, full_dst, &fitted);
        pthread_mutex_lock(&g_ai_cache_mu);
        for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
            if (g_rsfnet_cache[i].valid && g_rsfnet_cache[i].style == style &&
                g_rsfnet_cache[i].src_w == w && g_rsfnet_cache[i].src_h == h &&
                g_rsfnet_cache[i].hash == hash) {
                g_rsfnet_cache[i].fitted_valid = 1;
                g_rsfnet_cache[i].fitted_sliders = fitted;
                break;
            }
        }
        pthread_mutex_unlock(&g_ai_cache_mu);
    }

    if (amount_01 < 0.999f) {
        for (size_t i = 0; i < n; i++) {
            full_dst->pixels[i * 4 + 0] = pc_clampf(src->pixels[i * 4 + 0] + amount_01 * (full_dst->pixels[i * 4 + 0] - src->pixels[i * 4 + 0]), 0.0f, 1.0f);
            full_dst->pixels[i * 4 + 1] = pc_clampf(src->pixels[i * 4 + 1] + amount_01 * (full_dst->pixels[i * 4 + 1] - src->pixels[i * 4 + 1]), 0.0f, 1.0f);
            full_dst->pixels[i * 4 + 2] = pc_clampf(src->pixels[i * 4 + 2] + amount_01 * (full_dst->pixels[i * 4 + 2] - src->pixels[i * 4 + 2]), 0.0f, 1.0f);
        }
    }

    if (out_fitted) *out_fitted = fitted;
    *out_dst = full_dst;
    return PC_OK;
}

static pc_status_t pc_ai_apply_lut_retouch_core(const pc_image_t *src, int style, float amount_01,
                                                pc_image_t **out_dst, pc_edit_params_t *out_fitted) {
    int idx = style - 5;
    if (idx < 0 || idx > 3) return PC_ERR_INVALID_ARG;
    int is_adaint = (style == PC_AI_ADAINT_PPR10K_A || style == PC_AI_ADAINT_FIVEK) ? 1 : 0;

    int w = src->width, h = src->height;
    size_t n = (size_t)w * (size_t)h;
    uint64_t hash = pc_rsfnet_image_hash(src);

    int d1 = 0, d3 = 0;
    float *aux_copy = NULL, *lut3d_copy = NULL;
    int fitted_valid = 0;
    pc_edit_params_t fitted;
    pc_edit_params_default(&fitted);

    pthread_mutex_lock(&g_ai_cache_mu);
    int hit = -1;
    for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
        if (g_lut_retouch_cache[i].valid &&
            g_lut_retouch_cache[i].style == style &&
            g_lut_retouch_cache[i].src_w == w &&
            g_lut_retouch_cache[i].src_h == h &&
            g_lut_retouch_cache[i].hash == hash &&
            g_lut_retouch_cache[i].aux && g_lut_retouch_cache[i].lut3d) {
            hit = i;
            break;
        }
    }
    if (hit >= 0) {
        pc_lut_retouch_cache_entry_t *e = &g_lut_retouch_cache[hit];
        e->last_use = ++g_rsfnet_lru_clock;
        d1 = e->d1; d3 = e->d3; is_adaint = e->is_adaint;
        fitted_valid = e->fitted_valid;
        if (fitted_valid) fitted = e->fitted_sliders;
        size_t aux_n = (size_t)3 * (size_t)d1;
        size_t lut_n = (size_t)3 * (size_t)d3 * (size_t)d3 * (size_t)d3;
        aux_copy = (float *)malloc(aux_n * sizeof(float));
        lut3d_copy = (float *)malloc(lut_n * sizeof(float));
        if (aux_copy && lut3d_copy) {
            memcpy(aux_copy, e->aux, aux_n * sizeof(float));
            memcpy(lut3d_copy, e->lut3d, lut_n * sizeof(float));
        }
    }
    pthread_mutex_unlock(&g_ai_cache_mu);

    if (hit < 0) {
        float *nchw = NULL;
        pc_status_t st = pc_pack_nchw(src, 256, 256, &nchw);
        if (st != PC_OK) {
            return st;
        }

        pthread_mutex_lock(&g_lut_sess_mu[idx]);
        if (!pc_ensure_lut_retouch_locked(style)) {
            pthread_mutex_unlock(&g_lut_sess_mu[idx]);
            free(nchw);
            return PC_ERR_UNSUPPORTED;
        }
        int64_t in_shape[4] = {1, 3, 256, 256};
        OrtValue *in_tensor = NULL;
        if (!pc_check_ort(g_ort->CreateTensorWithDataAsOrtValue(
                g_mem_info, nchw, (size_t)(3 * 256 * 256) * sizeof(float),
                in_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in_tensor))) {
            pthread_mutex_unlock(&g_lut_sess_mu[idx]);
            free(nchw);
            return PC_ERR_DECODE;
        }

        const char *in_names[1] = {"image"};
        const char *out_names[2] = {is_adaint ? "vertices" : "lut1d", "lut3d"};
        OrtValue *outs[2] = {NULL, NULL};
        int ok = pc_check_ort(g_ort->Run(g_lut_retouch_sessions[idx], NULL, in_names,
                                         (const OrtValue *const *)&in_tensor, 1,
                                         out_names, 2, outs));
        g_ort->ReleaseValue(in_tensor);
        free(nchw);

        if (!ok || !outs[0] || !outs[1]) {
            if (outs[0]) g_ort->ReleaseValue(outs[0]);
            if (outs[1]) g_ort->ReleaseValue(outs[1]);
            pthread_mutex_unlock(&g_lut_sess_mu[idx]);
            return PC_ERR_DECODE;
        }

        OrtTensorTypeAndShapeInfo *i0 = NULL, *i1 = NULL;
        int64_t dims0[3] = {0}, dims1[5] = {0};
        size_t nd0 = 0, nd1 = 0;
        if (pc_check_ort(g_ort->GetTensorTypeAndShape(outs[0], &i0)) && i0) {
            (void)pc_check_ort(g_ort->GetDimensionsCount(i0, &nd0));
            if (nd0 == 3) (void)pc_check_ort(g_ort->GetDimensions(i0, dims0, 3));
            g_ort->ReleaseTensorTypeAndShapeInfo(i0);
        }
        if (pc_check_ort(g_ort->GetTensorTypeAndShape(outs[1], &i1)) && i1) {
            (void)pc_check_ort(g_ort->GetDimensionsCount(i1, &nd1));
            if (nd1 == 5) (void)pc_check_ort(g_ort->GetDimensions(i1, dims1, 5));
            g_ort->ReleaseTensorTypeAndShapeInfo(i1);
        }

        float *p_aux = NULL, *p_3d = NULL;
        float *s_aux = NULL, *s_lut = NULL;
        if (nd0 == 3 && dims0[1] == 3 && dims0[2] >= 2 &&
            nd1 == 5 && dims1[1] == 3 && dims1[2] >= 2 &&
            pc_check_ort(g_ort->GetTensorMutableData(outs[0], (void **)&p_aux)) &&
            pc_check_ort(g_ort->GetTensorMutableData(outs[1], (void **)&p_3d)) &&
            p_aux && p_3d) {
            d1 = (int)dims0[2];
            d3 = (int)dims1[2];
            size_t aux_n = (size_t)3 * (size_t)d1;
            size_t lut_n = (size_t)3 * (size_t)d3 * (size_t)d3 * (size_t)d3;
            s_aux = (float *)malloc(aux_n * sizeof(float));
            s_lut = (float *)malloc(lut_n * sizeof(float));
            aux_copy = (float *)malloc(aux_n * sizeof(float));
            lut3d_copy = (float *)malloc(lut_n * sizeof(float));
            if (s_aux && s_lut && aux_copy && lut3d_copy) {
                memcpy(s_aux, p_aux, aux_n * sizeof(float));
                memcpy(s_lut, p_3d, lut_n * sizeof(float));
                memcpy(aux_copy, p_aux, aux_n * sizeof(float));
                memcpy(lut3d_copy, p_3d, lut_n * sizeof(float));
            } else {
                free(s_aux); s_aux = NULL;
                free(s_lut); s_lut = NULL;
                free(aux_copy); aux_copy = NULL;
                free(lut3d_copy); lut3d_copy = NULL;
            }
        }
        g_ort->ReleaseValue(outs[0]);
        g_ort->ReleaseValue(outs[1]);
        pthread_mutex_unlock(&g_lut_sess_mu[idx]);

        if (!s_aux || !s_lut || !aux_copy || !lut3d_copy) {
            free(s_aux); free(s_lut); free(aux_copy); free(lut3d_copy);
            return PC_ERR_DECODE;
        }

        pthread_mutex_lock(&g_ai_cache_mu);
        int slot = 0;
        uint64_t oldest = UINT64_MAX;
        for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
            if (!g_lut_retouch_cache[i].valid) { slot = i; break; }
            if (g_lut_retouch_cache[i].last_use < oldest) {
                oldest = g_lut_retouch_cache[i].last_use;
                slot = i;
            }
        }
        free(g_lut_retouch_cache[slot].aux);
        free(g_lut_retouch_cache[slot].lut3d);
        memset(&g_lut_retouch_cache[slot], 0, sizeof(g_lut_retouch_cache[slot]));
        g_lut_retouch_cache[slot].valid = 1;
        g_lut_retouch_cache[slot].style = style;
        g_lut_retouch_cache[slot].src_w = w;
        g_lut_retouch_cache[slot].src_h = h;
        g_lut_retouch_cache[slot].hash = hash;
        g_lut_retouch_cache[slot].last_use = ++g_rsfnet_lru_clock;
        g_lut_retouch_cache[slot].is_adaint = is_adaint;
        g_lut_retouch_cache[slot].d1 = d1;
        g_lut_retouch_cache[slot].d3 = d3;
        g_lut_retouch_cache[slot].aux = s_aux;
        g_lut_retouch_cache[slot].lut3d = s_lut;
        pthread_mutex_unlock(&g_ai_cache_mu);
    }

    if (!aux_copy || !lut3d_copy) {
        free(aux_copy); free(lut3d_copy);
        return PC_ERR_MEMORY;
    }

    int need_fit = (out_fitted != NULL && !fitted_valid);

    pc_image_t *dst = NULL;
    pc_status_t st = pc_image_create(w, h, &dst);
    if (st != PC_OK) {
        free(aux_copy); free(lut3d_copy);
        return st;
    }

    pc_lut_retouch_ctx_t lctx = {
        .src = src, .dst = dst,
        .is_adaint = is_adaint,
        .d1 = d1, .d3 = d3,
        .aux = aux_copy, .lut3d = lut3d_copy,
        .amount = 1.0f
    };
    pc_parallel_rows(h, pc_lut_retouch_rows, &lctx);
    free(aux_copy);
    free(lut3d_copy);
    dst->is_linear = 0;

    pc_ai_refine_crisp_output(src, dst);

    if (need_fit) {
        pc_ai_fit_develop_color_sliders(src, dst, &fitted);
        pthread_mutex_lock(&g_ai_cache_mu);
        for (int i = 0; i < PC_RSFNET_CACHE_SIZE; i++) {
            if (g_lut_retouch_cache[i].valid && g_lut_retouch_cache[i].style == style &&
                g_lut_retouch_cache[i].src_w == w && g_lut_retouch_cache[i].src_h == h &&
                g_lut_retouch_cache[i].hash == hash) {
                g_lut_retouch_cache[i].fitted_valid = 1;
                g_lut_retouch_cache[i].fitted_sliders = fitted;
                break;
            }
        }
        pthread_mutex_unlock(&g_ai_cache_mu);
    }

    if (amount_01 < 0.999f) {
        for (size_t i = 0; i < n; i++) {
            dst->pixels[i * 4 + 0] = pc_clampf(src->pixels[i * 4 + 0] + amount_01 * (dst->pixels[i * 4 + 0] - src->pixels[i * 4 + 0]), 0.0f, 1.0f);
            dst->pixels[i * 4 + 1] = pc_clampf(src->pixels[i * 4 + 1] + amount_01 * (dst->pixels[i * 4 + 1] - src->pixels[i * 4 + 1]), 0.0f, 1.0f);
            dst->pixels[i * 4 + 2] = pc_clampf(src->pixels[i * 4 + 2] + amount_01 * (dst->pixels[i * 4 + 2] - src->pixels[i * 4 + 2]), 0.0f, 1.0f);
        }
    }

    if (out_fitted) *out_fitted = fitted;
    *out_dst = dst;
    return PC_OK;
}

pc_status_t pc_ai_apply_retouch_with_fit(const pc_image_t *src, int style, float amount_01,
                                         pc_image_t **out_dst, pc_edit_params_t *out_fitted) {
    if (!src || !src->pixels || !out_dst) return PC_ERR_INVALID_ARG;
    *out_dst = NULL;
    if (style < 1 || style > 8) return PC_ERR_INVALID_ARG;
    float amt = pc_clampf(amount_01, 0.0f, 1.0f);
    if (amt <= 1e-4f && !out_fitted) return pc_image_clone(src, out_dst);
    if (style <= 4) return pc_ai_apply_rsfnet_core(src, style, amt, out_dst, out_fitted);
    return pc_ai_apply_lut_retouch_core(src, style, amt, out_dst, out_fitted);
}

pc_status_t pc_ai_apply_rsfnet(const pc_image_t *src, int style, float amount_01, pc_image_t **out_dst) {
    return pc_ai_apply_retouch_with_fit(src, style, amount_01, out_dst, NULL);
}

pc_status_t pc_ai_estimate_retouch_sliders(const pc_image_t *src, int style, pc_edit_params_t *out_sliders) {
    if (!src || !src->pixels || !out_sliders) return PC_ERR_INVALID_ARG;
    pc_edit_params_default(out_sliders);
    if (style < 1 || style > 8) return PC_ERR_INVALID_ARG;

    pc_image_t *srgb = NULL;
    pc_status_t st = PC_OK;
    if (src->is_linear) {
        pc_edit_params_t neutral;
        pc_edit_params_default(&neutral);
        st = pc_process_image(src, &neutral, 0, &srgb);
    } else {
        st = pc_image_clone(src, &srgb);
    }
    if (st != PC_OK || !srgb) return st != PC_OK ? st : PC_ERR_MEMORY;

    pc_image_t *tmp = NULL;
    st = pc_ai_apply_retouch_with_fit(srgb, style, 1.0f, &tmp, out_sliders);
    pc_image_free(tmp);
    pc_image_free(srgb);
    return st;
}
