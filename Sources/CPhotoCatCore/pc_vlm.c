#define _DARWIN_C_SOURCE

#include "photocat_core.h"

#include "ggml.h"
#include "ggml-backend.h"
#include "llama.h"
#include "mtmd.h"
#include "mtmd-helper.h"

#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static const char *const kVlmSystemPrompt =
    "You are an expert photo retoucher & colorist. Look directly at the image pixels and telemetry, "
    "identify what the photo actually shows (subject, setting, lighting, color cast, flaws), and return "
    "ONLY a single compact JSON object with these keys and real numeric values chosen for THIS specific photo:\n\n"
    "Keys:\n"
    "- \"scene\": short description of what is in the photo (2-5 words)\n"
    "- \"diagnosis\": 1 short sentence describing actual lighting, color cast, highlights/shadows, and subject flaws visible in the image\n"
    "- \"plan\": 1 short sentence describing how you will improve it\n"
    "- \"base_model\": choose one from [\"adaint_ppr10k_a\",\"adaint_fivek\",\"seplut_fivek\",\"none\"]\n"
    "  - adaint_ppr10k_a -> ONLY when a person is a main subject\n"
    "  - adaint_fivek -> everything without people: landscapes, snow, forests, animals, travel, architecture\n"
    "  - seplut_fivek -> night or very dark scenes without people\n"
    "  - none -> pure white-box sliders\n"
    "- \"base_amount\": integer 65..95 when base_model != \"none\", else 0\n"
    "- \"adjustments\": object with integer/float keys chosen for this photo:\n"
    "  - \"exposure\" (-1.2 to 1.2; keep subtle -0.3..0.3 when base_model != \"none\")\n"
    "  - \"contrast\" (-30 to 45)\n"
    "  - \"highlights\" (-75 to 30; negative to protect snow/sky)\n"
    "  - \"shadows\" (-20 to 65; positive to open dark areas)\n"
    "  - \"whites\" (-45 to 35)\n"
    "  - \"blacks\" (-35 to 35)\n"
    "  - \"hdr_fusion\" (0 to 70; only for extreme high-DR backlit/sunset/window scenes)\n"
    "  - \"temperature\" (-40 to 40; +warmer, -cooler)\n"
    "  - \"tint\" (-20 to 20; +magenta, -green)\n"
    "  - \"saturation\" (-35 to 30; <=10 for portraits)\n"
    "  - \"vibrance\" (-15 to 40)\n"
    "  - \"structure\" (-15 to 35; low for soft portraits, higher for mountains/architecture)\n"
    "  - \"sharpen\" (0 to 35)\n"
    "  - \"dehaze\" (0 to 35; useful for misty mountains/landscapes)\n"
    "  - \"golden_hour\" (0 to 40)\n"
    "  - \"accent\" (0 to 40)\n"
    "  - \"relight_near\" (-30 to 45)\n"
    "  - \"relight_far\" (-35 to 25)\n"
    "  - \"vignette\" (-40 to 0)\n"
    "  - \"sc_midtones\" (0 to 30)\n"
    "  - \"portrait_blemishes\" (true if is_portrait and blemish_count > 0, else false)\n"
    "  - \"portrait_skin_smooth\" (0 to 45 if portrait, else 0)\n"
    "  - \"portrait_eye_enhance\" (0 to 50 if portrait, else 0)\n"
    "  - \"portrait_undereye\" (0 to 45 if portrait, else 0)\n"
    "  - \"portrait_face_light\" (0 to 45 if portrait, else 0)\n"
    "- \"layers\": optional array (0 to 4 items) of local adjustment layers driven by the image and `zones` telemetry (area_pct, p50, p95, clip_pct):\n"
    "  Each item is an object with:\n"
    "  - \"target\": one of [\"sky\",\"subject\",\"background\",\"foreground\",\"highlights\",\"shadows\",\"radial_light\"]\n"
    "  - \"reason\": short 2-4 word label\n"
    "  - optional numeric keys: \"exposure\" (-1.8..1.5), \"highlights\" (-85..40), \"shadows\" (-30..75), \"whites\" (-50..35), \"blacks\" (-40..35), \"contrast\" (-30..45), \"temperature\" (-40..40), \"saturation\" (-35..30), \"vibrance\" (-20..40), \"structure\" (-20..35), \"dehaze\" (0..35), \"opacity\" (30..100), and for \"radial_light\" optional \"x\"/\"y\" (0..1)\n\n"
    "Include ONLY JSON, no markdown fences, no commentary. Tailor every number to this exact photo.";

static pthread_mutex_t g_vlm_mutex = PTHREAD_MUTEX_INITIALIZER;
static bool g_vlm_backend_ready = false;
static struct llama_model *g_vlm_model = NULL;
static struct llama_context *g_vlm_ctx = NULL;
static mtmd_context *g_vlm_mtmd = NULL;
static char g_loaded_model_path[2048];
static char g_loaded_mmproj_path[2048];
static char g_last_err[1024];

static void vlm_set_err(char *out_err, size_t out_err_len, const char *fmt, ...) {
    if (!out_err || out_err_len == 0) return;
    va_list args;
    va_start(args, fmt);
    vsnprintf(out_err, out_err_len, fmt, args);
    va_end(args);
}

static void vlm_log_callback(enum ggml_log_level level, const char *text, void *user_data) {
    (void)user_data;
    if (!text || text[0] == '\0') return;
    if (level == GGML_LOG_LEVEL_ERROR) {
        size_t n = strlen(text);
        while (n > 0 && (text[n - 1] == '\n' || text[n - 1] == '\r')) {
            n--;
        }
        if (n >= sizeof(g_last_err)) n = sizeof(g_last_err) - 1;
        memcpy(g_last_err, text, n);
        g_last_err[n] = '\0';
    }
}

static double vlm_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

typedef struct pc_sb {
    char *data;
    size_t len;
    size_t cap;
} pc_sb_t;

static void sb_free(pc_sb_t *sb) {
    free(sb->data);
    sb->data = NULL;
    sb->len = 0;
    sb->cap = 0;
}

static bool sb_append_n(pc_sb_t *sb, const char *s, size_t n) {
    if (n == 0) return true;
    size_t needed = sb->len + n + 1;
    if (needed > sb->cap) {
        size_t new_cap = sb->cap == 0 ? 4096 : sb->cap;
        while (new_cap < needed) {
            new_cap *= 2;
        }
        char *tmp = (char *)realloc(sb->data, new_cap);
        if (!tmp) return false;
        sb->data = tmp;
        sb->cap = new_cap;
    }
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
    return true;
}

static bool sb_append(pc_sb_t *sb, const char *s) {
    if (!s) return true;
    return sb_append_n(sb, s, strlen(s));
}

static void vlm_free_locked(void) {
    if (g_vlm_mtmd) {
        mtmd_free(g_vlm_mtmd);
        g_vlm_mtmd = NULL;
    }
    if (g_vlm_ctx) {
        llama_free(g_vlm_ctx);
        g_vlm_ctx = NULL;
    }
    if (g_vlm_model) {
        llama_model_free(g_vlm_model);
        g_vlm_model = NULL;
    }
    g_loaded_model_path[0] = '\0';
    g_loaded_mmproj_path[0] = '\0';
}

pc_status_t pc_vlm_init(const char *model_path, const char *mmproj_path,
                        char *out_err, size_t out_err_len) {
    if (out_err && out_err_len > 0) out_err[0] = '\0';
    if (!model_path || !mmproj_path || model_path[0] == '\0' || mmproj_path[0] == '\0') {
        vlm_set_err(out_err, out_err_len, "Invalid VLM model paths");
        return PC_ERR_INVALID_ARG;
    }

    pthread_mutex_lock(&g_vlm_mutex);

    if (g_vlm_model && g_vlm_ctx && g_vlm_mtmd &&
        strcmp(g_loaded_model_path, model_path) == 0 &&
        strcmp(g_loaded_mmproj_path, mmproj_path) == 0) {
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_OK;
    }

    vlm_free_locked();
    g_last_err[0] = '\0';

    if (access(model_path, R_OK) != 0) {
        vlm_set_err(out_err, out_err_len, "VLM model file not readable: %s", model_path);
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_IO;
    }
    if (access(mmproj_path, R_OK) != 0) {
        vlm_set_err(out_err, out_err_len, "VLM mmproj file not readable: %s", mmproj_path);
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_IO;
    }

    if (!g_vlm_backend_ready) {
        llama_log_set(vlm_log_callback, NULL);
        mtmd_helper_log_set(vlm_log_callback, NULL);
        ggml_backend_load_all();
        if (ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU) == NULL) {
            ggml_backend_load_all_from_path("/opt/homebrew/opt/ggml/libexec");
        }
        llama_backend_init();
        g_vlm_backend_ready = true;
    }

    struct llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = 999;
    mparams.load_mode = LLAMA_LOAD_MODE_MMAP;

    g_vlm_model = llama_model_load_from_file(model_path, mparams);
    if (!g_vlm_model) {
        vlm_set_err(out_err, out_err_len, "Failed to load VLM model%s%s",
                    g_last_err[0] ? ": " : "", g_last_err);
        vlm_free_locked();
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_DECODE;
    }

    struct llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = 4096;
    cparams.n_batch = 512;
    cparams.n_ubatch = 512;
    cparams.n_threads = 4;
    cparams.n_threads_batch = 4;
    cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;

    g_vlm_ctx = llama_init_from_model(g_vlm_model, cparams);
    if (!g_vlm_ctx) {
        vlm_set_err(out_err, out_err_len, "Failed to initialize VLM context%s%s",
                    g_last_err[0] ? ": " : "", g_last_err);
        vlm_free_locked();
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_DECODE;
    }

    struct mtmd_context_params vparams = mtmd_context_params_default();
    vparams.use_gpu = true;
    vparams.n_threads = 4;
    vparams.warmup = false;
    vparams.image_max_tokens = 512;

    g_vlm_mtmd = mtmd_init_from_file(mmproj_path, g_vlm_model, vparams);
    if (!g_vlm_mtmd) {
        vlm_set_err(out_err, out_err_len, "Failed to load VLM vision projector%s%s",
                    g_last_err[0] ? ": " : "", g_last_err);
        vlm_free_locked();
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_DECODE;
    }

    if (!mtmd_support_vision(g_vlm_mtmd)) {
        vlm_set_err(out_err, out_err_len, "Loaded mmproj does not support vision input");
        vlm_free_locked();
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_DECODE;
    }

    snprintf(g_loaded_model_path, sizeof(g_loaded_model_path), "%s", model_path);
    snprintf(g_loaded_mmproj_path, sizeof(g_loaded_mmproj_path), "%s", mmproj_path);

    pthread_mutex_unlock(&g_vlm_mutex);
    return PC_OK;
}

void pc_vlm_shutdown(void) {
    pthread_mutex_lock(&g_vlm_mutex);
    vlm_free_locked();
    pthread_mutex_unlock(&g_vlm_mutex);
}

int pc_vlm_is_loaded(void) {
    pthread_mutex_lock(&g_vlm_mutex);
    int loaded = (g_vlm_model != NULL && g_vlm_ctx != NULL && g_vlm_mtmd != NULL) ? 1 : 0;
    pthread_mutex_unlock(&g_vlm_mutex);
    return loaded;
}

pc_status_t pc_vlm_analyze(const pc_image_t *img,
                           const char *user_prompt,
                           const char *telemetry_json,
                           char *out_json, size_t out_json_len,
                           double *out_infer_ms,
                           pc_vlm_status_fn status_cb, void *status_user_data,
                           char *out_err, size_t out_err_len) {
    if (out_err && out_err_len > 0) out_err[0] = '\0';
    if (out_infer_ms) *out_infer_ms = 0.0;
    if (!img || !img->pixels || img->width <= 0 || img->height <= 0 ||
        !out_json || out_json_len < 2) {
        vlm_set_err(out_err, out_err_len, "Invalid arguments to pc_vlm_analyze");
        return PC_ERR_INVALID_ARG;
    }
    out_json[0] = '\0';

    pthread_mutex_lock(&g_vlm_mutex);

    if (!g_vlm_model || !g_vlm_ctx || !g_vlm_mtmd) {
        vlm_set_err(out_err, out_err_len, "VLM model is not loaded");
        pthread_mutex_unlock(&g_vlm_mutex);
        return PC_ERR_DECODE;
    }
    g_last_err[0] = '\0';

    pc_status_t status = PC_OK;
    pc_image_t *resized = NULL;
    pc_rgba8_t *rgba8 = NULL;
    unsigned char *rgb24 = NULL;
    mtmd_bitmap *bitmap = NULL;
    mtmd_input_chunks *chunks = NULL;
    struct llama_sampler *smpl = NULL;
    struct llama_batch_ext *batch = NULL;
    pc_sb_t prompt_sb = {0};
    pc_sb_t out_sb = {0};

    const pc_image_t *work_img = img;
    int max_dim = img->width > img->height ? img->width : img->height;
    if (max_dim > 512) {
        float scale = 512.0f / (float)max_dim;
        int dst_w = (int)((float)img->width * scale + 0.5f);
        int dst_h = (int)((float)img->height * scale + 0.5f);
        if (dst_w < 1) dst_w = 1;
        if (dst_h < 1) dst_h = 1;
        status = pc_image_resize(img, dst_w, dst_h, &resized);
        if (status != PC_OK || !resized) {
            vlm_set_err(out_err, out_err_len, "Failed to resize image for VLM");
            status = status == PC_OK ? PC_ERR_DECODE : status;
            goto cleanup;
        }
        work_img = resized;
    }

    status = pc_image_to_rgba8(work_img, &rgba8);
    if (status != PC_OK || !rgba8 || !rgba8->pixels) {
        vlm_set_err(out_err, out_err_len, "Failed to convert image to RGBA8 for VLM");
        status = status == PC_OK ? PC_ERR_DECODE : status;
        goto cleanup;
    }

    size_t npx = (size_t)rgba8->width * (size_t)rgba8->height;
    rgb24 = (unsigned char *)malloc(npx * 3);
    if (!rgb24) {
        vlm_set_err(out_err, out_err_len, "Out of memory allocating RGB24 buffer");
        status = PC_ERR_MEMORY;
        goto cleanup;
    }
    for (size_t i = 0; i < npx; i++) {
        rgb24[i * 3 + 0] = rgba8->pixels[i * 4 + 0];
        rgb24[i * 3 + 1] = rgba8->pixels[i * 4 + 1];
        rgb24[i * 3 + 2] = rgba8->pixels[i * 4 + 2];
    }

    bitmap = mtmd_bitmap_init((uint32_t)rgba8->width, (uint32_t)rgba8->height, rgb24);
    if (!bitmap) {
        vlm_set_err(out_err, out_err_len, "Failed to create multimodal bitmap");
        status = PC_ERR_DECODE;
        goto cleanup;
    }

    const char *goal = (user_prompt && user_prompt[0] != '\0')
        ? user_prompt
        : "Best natural editorial retouch.";
    const char *tel = (telemetry_json && telemetry_json[0] != '\0')
        ? telemetry_json
        : "{}";
    const char *marker = mtmd_default_marker();

    bool ok_prompt =
        sb_append(&prompt_sb, "<|im_start|>user\n") &&
        sb_append(&prompt_sb, marker) &&
        sb_append(&prompt_sb, "\n") &&
        sb_append(&prompt_sb, kVlmSystemPrompt) &&
        sb_append(&prompt_sb, "\n\nTelemetry: ") &&
        sb_append(&prompt_sb, tel) &&
        sb_append(&prompt_sb, "\nUser goal: ") &&
        sb_append(&prompt_sb, goal) &&
        sb_append(&prompt_sb, "\n\nReturn JSON only.<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n");
    if (!ok_prompt) {
        vlm_set_err(out_err, out_err_len, "Out of memory building VLM prompt");
        status = PC_ERR_MEMORY;
        goto cleanup;
    }

    /* Reset both KV cache and recurrent state (Qwen3.5 hybrid DeltaNet) */
    llama_memory_clear(llama_get_memory(g_vlm_ctx), true);

    chunks = mtmd_input_chunks_init();
    if (!chunks) {
        vlm_set_err(out_err, out_err_len, "Failed to allocate input chunks");
        status = PC_ERR_MEMORY;
        goto cleanup;
    }

    struct mtmd_input_text input_text = {
        .text = prompt_sb.data,
        .text_len = prompt_sb.len,
        .add_special = true,
        .parse_special = true
    };
    const mtmd_bitmap *bm_arr[1] = { bitmap };
    int32_t tok_rc = mtmd_tokenize(g_vlm_mtmd, chunks, &input_text, bm_arr, 1);
    if (tok_rc != 0) {
        vlm_set_err(out_err, out_err_len, "mtmd_tokenize failed (%d)%s%s",
                    tok_rc, g_last_err[0] ? ": " : "", g_last_err);
        status = PC_ERR_DECODE;
        goto cleanup;
    }

    if (status_cb) {
        status_cb("Looking at the photo...", status_user_data);
    }

    double t0 = vlm_now_ms();
    llama_pos n_past = 0;
    int32_t eval_rc = mtmd_helper_eval_chunks(g_vlm_mtmd, g_vlm_ctx, chunks, 0, 0, 512, true, &n_past);
    if (eval_rc != 0) {
        vlm_set_err(out_err, out_err_len, "mtmd_helper_eval_chunks failed (%d)%s%s",
                    eval_rc, g_last_err[0] ? ": " : "", g_last_err);
        status = PC_ERR_DECODE;
        goto cleanup;
    }

    struct llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    smpl = llama_sampler_chain_init(sparams);
    if (!smpl) {
        vlm_set_err(out_err, out_err_len, "Failed to create sampler chain");
        status = PC_ERR_DECODE;
        goto cleanup;
    }
    llama_sampler_chain_add(smpl, llama_sampler_init_temp(0.15f));
    llama_sampler_chain_add(smpl, llama_sampler_init_top_p(0.95f, 1));
    llama_sampler_chain_add(smpl, llama_sampler_init_dist(42));

    batch = llama_batch_ext_init(g_vlm_ctx);
    if (!batch) {
        vlm_set_err(out_err, out_err_len, "Failed to create llama batch");
        status = PC_ERR_DECODE;
        goto cleanup;
    }

    const struct llama_vocab *vocab = llama_model_get_vocab(g_vlm_model);
    const int max_tokens = 720;
    bool json_started = false;
    bool in_string = false;
    bool escape = false;
    int brace_depth = 0;

    for (int step = 0; step < max_tokens; step++) {
        llama_token tok = llama_sampler_sample(smpl, g_vlm_ctx, -1);
        if (llama_vocab_is_eog(vocab, tok)) {
            break;
        }

        char piece[256];
        int32_t piece_len = llama_token_to_piece(vocab, tok, piece, (int32_t)sizeof(piece), 0, false);
        if (piece_len > 0) {
            if (!sb_append_n(&out_sb, piece, (size_t)piece_len)) {
                vlm_set_err(out_err, out_err_len, "Out of memory collecting VLM output");
                status = PC_ERR_MEMORY;
                goto cleanup;
            }
            for (int32_t i = 0; i < piece_len; i++) {
                char ch = piece[i];
                if (!json_started) {
                    if (ch == '{') {
                        json_started = true;
                        brace_depth = 1;
                    }
                    continue;
                }
                if (in_string) {
                    if (escape) {
                        escape = false;
                    } else if (ch == '\\') {
                        escape = true;
                    } else if (ch == '"') {
                        in_string = false;
                    }
                } else {
                    if (ch == '"') {
                        in_string = true;
                    } else if (ch == '{') {
                        brace_depth++;
                    } else if (ch == '}') {
                        brace_depth--;
                        if (brace_depth == 0) {
                            break;
                        }
                    }
                }
            }
            if (json_started && brace_depth == 0) {
                break;
            }
        }

        llama_batch_ext_clear(batch);
        int32_t bidx = llama_batch_ext_add_token(batch, 0, tok);
        if (bidx < 0) {
            vlm_set_err(out_err, out_err_len, "llama_batch_ext_add_token failed (%d)", bidx);
            status = PC_ERR_DECODE;
            goto cleanup;
        }
        llama_pos pos = n_past++;
        llama_batch_ext_set_pos(batch, bidx, &pos);
        llama_batch_ext_set_output_logits(batch, bidx, true);

        int32_t dec_rc = llama_process(g_vlm_ctx, LLAMA_PROCESS_TYPE_DECODE, batch);
        if (dec_rc != 0) {
            vlm_set_err(out_err, out_err_len, "llama_process decode failed (%d)%s%s",
                        dec_rc, g_last_err[0] ? ": " : "", g_last_err);
            status = PC_ERR_DECODE;
            goto cleanup;
        }
    }

    double infer_ms = vlm_now_ms() - t0;
    if (out_infer_ms) *out_infer_ms = infer_ms;

    if (!out_sb.data || out_sb.len == 0) {
        vlm_set_err(out_err, out_err_len, "VLM produced empty output");
        status = PC_ERR_DECODE;
        goto cleanup;
    }

    size_t copy_len = out_sb.len;
    if (copy_len >= out_json_len) copy_len = out_json_len - 1;
    memcpy(out_json, out_sb.data, copy_len);
    out_json[copy_len] = '\0';

cleanup:
    sb_free(&out_sb);
    sb_free(&prompt_sb);
    if (batch) llama_batch_ext_free(batch);
    if (smpl) llama_sampler_free(smpl);
    if (chunks) mtmd_input_chunks_free(chunks);
    if (bitmap) mtmd_bitmap_free(bitmap);
    free(rgb24);
    if (rgba8) pc_rgba8_free(rgba8);
    if (resized) pc_image_free(resized);

    pthread_mutex_unlock(&g_vlm_mutex);
    return status;
}
