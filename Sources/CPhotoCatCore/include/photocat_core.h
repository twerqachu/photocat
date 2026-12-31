#ifndef PHOTOCAT_CORE_H
#define PHOTOCAT_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * Status codes
 * ============================================================================ */

typedef enum pc_status {
    PC_OK = 0,
    PC_ERR_IO = 1,
    PC_ERR_UNSUPPORTED = 2,
    PC_ERR_DECODE = 3,
    PC_ERR_ENCODE = 4,
    PC_ERR_DB = 5,
    PC_ERR_MEMORY = 6,
    PC_ERR_INVALID_ARG = 7
} pc_status_t;

/* ============================================================================
 * Tool enable bitmask flags
 * ============================================================================ */

enum {
    PC_TOOL_DEVELOP       = (1u << 0),
    PC_TOOL_ENHANCE       = (1u << 1),
    PC_TOOL_CROP          = (1u << 2),
    PC_TOOL_STRUCTURE     = (1u << 3),
    PC_TOOL_COLOR         = (1u << 4),
    PC_TOOL_BW            = (1u << 5),
    PC_TOOL_DETAILS       = (1u << 6),
    PC_TOOL_DENOISE       = (1u << 7),
    PC_TOOL_VIGNETTE      = (1u << 8),
    PC_TOOL_RELIGHT       = (1u << 9),
    PC_TOOL_ATMOSPHERE    = (1u << 10),
    PC_TOOL_GOLDEN_HOUR   = (1u << 11),
    PC_TOOL_LANDSCAPE     = PC_TOOL_GOLDEN_HOUR,
    PC_TOOL_DRAMATIC      = (1u << 12),
    PC_TOOL_CALIBRATION   = (1u << 13),
    PC_TOOL_MOOD          = (1u << 14),
    PC_TOOL_TONING        = (1u << 15),
    PC_TOOL_GRAIN         = (1u << 16),
    PC_TOOL_SUNRAYS       = (1u << 17),
    PC_TOOL_MATTE         = (1u << 18),
    PC_TOOL_GLOW          = (1u << 19),
    PC_TOOL_HIGH_KEY      = (1u << 20),
    PC_TOOL_SUPERCONTRAST = (1u << 21),
    PC_TOOL_COLOR_HARMONY = (1u << 22),
    PC_TOOL_DODGE_BURN    = (1u << 23),
    PC_TOOL_AI_RETOUCH    = (1u << 24),
    PC_TOOL_PORTRAIT      = (1u << 25),
    PC_TOOL_POINT_COLOR   = (1u << 26),
    PC_TOOL_MASKS         = (1u << 27),
    PC_TOOL_LENS_BLUR     = (1u << 28),
    PC_TOOL_ERASE         = (1u << 29),
    PC_TOOL_AI_DENOISE    = (1u << 30),
    PC_TOOL_ALL           = 0xFFFFFFFFu
};

/* AI Retouch styles (RSFNet ICCV 2023, SepLUT ECCV 2022, AdaInt CVPR 2022) */
enum {
    PC_RSFNET_NONE        = 0,
    PC_RSFNET_PPR10K_A    = 1,
    PC_RSFNET_PPR10K_B    = 2,
    PC_RSFNET_PPR10K_C    = 3,
    PC_RSFNET_FIVEK       = 4,
    PC_AI_SEPLUT_PPR10K_A = 5,
    PC_AI_SEPLUT_FIVEK    = 6,
    PC_AI_ADAINT_PPR10K_A = 7,
    PC_AI_ADAINT_FIVEK    = 8
};

/* Glow types (Luminar Neo Glow tool) */
enum {
    PC_GLOW_SOFT_FOCUS = 0,
    PC_GLOW_GLOW = 1,
    PC_GLOW_ORTON = 2,
    PC_GLOW_ORTON_SOFT = 3
};

#define PC_MAX_DB_STROKES 64

typedef struct pc_db_stroke {
    float x;        /* 0..1 normalized */
    float y;        /* 0..1 normalized */
    float radius;   /* 0.01..0.35 relative to min dimension */
    float strength; /* -1..+1 (>0 Lighten/Dodge, <0 Darken/Burn) */
} pc_db_stroke_t;

#define PC_MAX_HEAL_SPOTS 32

typedef struct pc_heal_spot {
    float x;        /* 0..1 normalized top-left origin */
    float y;        /* 0..1 normalized top-left origin */
    float radius;   /* relative to min(width, height) */
    float strength; /* 0..1 */
} pc_heal_spot_t;

#define PC_MAX_POINT_COLORS 4

typedef struct pc_point_color {
    int enabled;
    float src_h;   /* 0..360 deg */
    float src_s;   /* 0..1 */
    float src_l;   /* 0..1 */
    float range;   /* 10..100, default 45 */
    float shift_h; /* -100..+100 */
    float shift_s; /* -100..+100 */
    float shift_l; /* -100..+100 */
} pc_point_color_t;

/* Local Mask Types & Combine Ops */
enum {
    PC_MASK_BRUSH       = 0,
    PC_MASK_LINEAR      = 1,
    PC_MASK_RADIAL      = 2,
    PC_MASK_LUMA_RANGE  = 3,
    PC_MASK_COLOR_RANGE = 4,
    PC_MASK_AI_SUBJECT  = 5,
    PC_MASK_AI_SKY      = 6,
    PC_MASK_AI_DEPTH    = 7
};

enum {
    PC_MASK_OP_ADD       = 0,
    PC_MASK_OP_SUBTRACT  = 1,
    PC_MASK_OP_INTERSECT = 2
};

#define PC_MAX_MASKS 10
#define PC_MAX_MASK_STROKES 16

typedef struct pc_mask_stroke {
    float x;       /* 0..1 */
    float y;       /* 0..1 */
    float radius;  /* 0.01..0.35 relative to min dim */
    float feather; /* 0..1 */
    int erase;     /* 0=add, 1=erase */
} pc_mask_stroke_t;

typedef struct pc_mask_layer {
    uint32_t id;
    int enabled;
    int type;            /* PC_MASK_* */
    int inverted;
    int combine_op;      /* PC_MASK_OP_* */
    float opacity;       /* 0..100, default 100 */
    float feather;       /* 0..100, default 40 */
    float x0, y0;        /* Linear start / Radial center */
    float x1, y1;        /* Linear end */
    float rx, ry;        /* Radial radii */
    float angle;         /* Radial tilt in degrees, clockwise */
    float range_min;     /* 0..1 (luma or depth) */
    float range_max;     /* 0..1 */
    float range_hue;     /* 0..360 (color range) */
    float range_hue_width; /* 5..180 */
    int stroke_count;
    pc_mask_stroke_t strokes[PC_MAX_MASK_STROKES];
    /* Local adjustments */
    float exposure;      /* -3..+3 EV */
    float contrast;      /* -100..+100 */
    float highlights;    /* -100..+100 */
    float shadows;       /* -100..+100 */
    float temperature;   /* -100..+100 */
    float tint;          /* -100..+100 */
    float saturation;    /* -100..+100 */
    float structure;     /* -100..+100 */
    float sharpen;       /* 0..100 */
    float denoise;       /* 0..100 */
    float whites;        /* -100..+100 */
    float blacks;        /* -100..+100 */
    float dehaze;        /* 0..100 */
    float vibrance;      /* -100..+100 */
    int is_auto;         /* 0=manual, 1=auto-generated */
    int luma_use_base;   /* 1=guided base luma (halo-free, preserves micro-contrast) */
    char name[32];
} pc_mask_layer_t;

#define PC_MAX_ERASE_STROKES 32

typedef struct pc_erase_stroke {
    float x;
    float y;
    float radius;
} pc_erase_stroke_t;

typedef struct pc_lens_profile {
    int found;
    char matched_name[96];
    float a, b, c;       /* PTLens radial distortion */
    float k1, k2, k3;    /* Vignetting polynomial */
    float vr, vb;        /* Radial TCA multipliers */
} pc_lens_profile_t;

typedef struct pc_face_geom {
    int valid;
    float fx, fy, fw, fh;         /* face bounding box, normalized top-left */
    float lex, ley, lerx, lery;   /* left eye ellipse */
    float rex, rey, rerx, rery;   /* right eye ellipse */
    float mx, my, mrx, mry;       /* mouth ellipse */
    float nx, ny, nrx, nry;       /* nose/nostrils ellipse */
} pc_face_geom_t;

typedef struct pc_portrait_analysis {
    int is_portrait;
    int blemish_count;
    pc_heal_spot_t blemishes[PC_MAX_HEAL_SPOTS];
    float blemish_confidence[PC_MAX_HEAL_SPOTS];
    float eye_dimness;        /* 0..1 */
    float undereye_darkness;  /* 0..1 */
    float skin_unevenness;    /* 0..1 */
    float face_underexposure; /* 0..1 */
} pc_portrait_analysis_t;

/* Atmosphere modes */
enum {
    PC_ATMO_FOG = 0,
    PC_ATMO_LAYERED_FOG = 1,
    PC_ATMO_MIST = 2,
    PC_ATMO_HAZE = 3
};

/* Built-in Mood LUT IDs */
enum {
    PC_LUT_NONE = 0,
    PC_LUT_TEAL_ORANGE = 1,
    PC_LUT_WARM_FILM = 2,
    PC_LUT_NORDIC_COOL = 3,
    PC_LUT_MOODY_FOREST = 4,
    PC_LUT_GOLDEN_SUNSET = 5,
    PC_LUT_MATTE_NOIR = 6
};

/* Export formats, resize modes, color spaces */
enum {
    PC_EXPORT_JPEG = 0,
    PC_EXPORT_PNG = 1,
    PC_EXPORT_TIFF = 2,
    PC_EXPORT_WEBP = 3,
    PC_EXPORT_HEIC_HDR = 4
};

enum {
    PC_RESIZE_NONE = 0,
    PC_RESIZE_LONG_EDGE = 1,
    PC_RESIZE_SHORT_EDGE = 2,
    PC_RESIZE_SCALE_PCT = 3
};

enum {
    PC_CS_SRGB = 0,
    PC_CS_DISPLAY_P3 = 1,
    PC_CS_ADOBE_RGB = 2
};

/* Library views */
enum {
    PC_VIEW_ALL = 0,
    PC_VIEW_RECENT = 1,
    PC_VIEW_FAVORITES = 2,
    PC_VIEW_RAW = 3,
    PC_VIEW_EDITED = 4,
    PC_VIEW_PICKS = 5,
    PC_VIEW_REJECTED = 6,
    PC_VIEW_FOLDER = 7,
    PC_VIEW_ALBUM = 8
};

/* Sort fields */
enum {
    PC_SORT_ADDED = 0,
    PC_SORT_DATE_TAKEN = 1,
    PC_SORT_NAME = 2,
    PC_SORT_RATING = 3,
    PC_SORT_SIZE = 4
};

/* Flag values */
enum {
    PC_FLAG_REJECTED = -1,
    PC_FLAG_NONE = 0,
    PC_FLAG_PICKED = 1
};

/* ============================================================================
 * Image & Metadata Structs
 * ============================================================================ */

typedef struct pc_image {
    int width;
    int height;
    int is_linear; /* 0 = display-referred sRGB [0..1], 1 = scene-referred linear sRGB [0..4+] */
    float *pixels; /* Interleaved RGBA float32 */
} pc_image_t;

typedef struct pc_rgba8 {
    int width;
    int height;
    uint8_t *pixels; /* Interleaved RGBA uint8 sRGB */
} pc_rgba8_t;

typedef struct pc_exif {
    char camera_make[64];
    char camera_model[64];
    char lens_model[96];
    char date_taken[32];
    char format_name[16];
    int width;
    int height;
    int orientation;
    int is_raw;
    int iso;
    double exposure_time;
    double aperture;
    double focal_length;
    int64_t file_size;
    int64_t mtime;
    int has_gps;
    double gps_lat;
    double gps_lon;
} pc_exif_t;

/* ============================================================================
 * Complete Luminar Neo-style Edit Parameters (pure POD struct)
 * ============================================================================ */

typedef struct pc_edit_params {
    uint32_t enabled_tools;

    /* Develop */
    float exposure;     /* -5..+5 EV */
    float contrast;     /* -100..+100 */
    float highlights;   /* -100..+100 */
    float shadows;      /* -100..+100 */
    float whites;       /* -100..+100 */
    float blacks;       /* -100..+100 */
    float temperature;  /* -100..+100 */
    float tint;         /* -100..+100 */
    float curve_rgb[5]; /* y values at x = {0, 0.25, 0.5, 0.75, 1.0} */
    float curve_r[5];
    float curve_g[5];
    float curve_b[5];

    /* Enhance */
    float accent;       /* 0..100 */
    float sky_enhancer; /* 0..100 */

    /* Crop & Rotate */
    float crop_x;       /* 0..1 */
    float crop_y;       /* 0..1 */
    float crop_w;       /* 0..1 */
    float crop_h;       /* 0..1 */
    float straighten;   /* -45..+45 deg */
    int rotate_steps;   /* 0..3 x 90 deg CW */
    int flip_h;         /* 0 or 1 */
    int flip_v;         /* 0 or 1 */

    /* Structure */
    float structure_amount; /* -100..+100 */
    float structure_boost;  /* 0..100 */

    /* Color & HSL (Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta) */
    float saturation;       /* -100..+100 */
    float vibrance;         /* -100..+100 */
    float remove_color_cast;/* 0..100 */
    float hsl_hue[8];       /* -100..+100 */
    float hsl_sat[8];       /* -100..+100 */
    float hsl_lum[8];       /* -100..+100 */

    /* Black & White */
    int bw_enabled;         /* 0 or 1 */
    float bw_lum[8];        /* -100..+100 */
    float bw_sat[8];        /* 0..100 */

    /* Develop Sharpness, Noise Reduction, Optics, Transform */
    float dev_sharpen;              /* 0..100 */
    float dev_sharpen_radius;       /* 0..100, default 50 */
    float dev_sharpen_masking;      /* 0..100 */
    float dev_denoise_luma;         /* 0..100 */
    float dev_denoise_color;        /* 0..100 */
    float dev_denoise_boost;        /* 0..100 */
    float optics_distortion;        /* -100..+100 */
    float optics_devignette;        /* 0..100 */
    float optics_vignette_midpoint; /* 0..100, default 50 */
    float optics_ca;                /* 0..100 */
    float transform_vertical;       /* -100..+100 */
    float transform_horizontal;     /* -100..+100 */
    float transform_aspect;         /* -100..+100 */

    /* Details */
    float details_small;    /* -100..+100 */
    float details_medium;   /* -100..+100 */
    float details_large;    /* -100..+100 */
    float details_masking;  /* 0..100 */
    float sharpen_amount;   /* 0..100 */
    float sharpen_radius;   /* 0..100, default 50 */
    float sharpen_masking;  /* 0..100 */

    /* Denoise */
    float denoise_luma;     /* 0..100 */
    float denoise_color;    /* 0..100 */
    float denoise_boost;    /* 0..100 */

    /* Vignette */
    float vignette_amount;      /* -100..+100 */
    float vignette_size;        /* 0..100, default 50 */
    float vignette_roundness;   /* -100..+100, default 0 */
    float vignette_feather;     /* 0..100, default 50 */
    float vignette_inner_light; /* 0..100, default 0 */
    float vignette_center_x;    /* 0..1, default 0.5 */
    float vignette_center_y;    /* 0..1, default 0.5 */

    /* Relight */
    float relight_near;        /* -100..+100 */
    float relight_far;         /* -100..+100 */
    float relight_depth;       /* 0..100, default 50 */
    float relight_dehalo;      /* 0..100, default 30 */
    float relight_warmth_near; /* -100..+100 */
    float relight_warmth_far;  /* -100..+100 */

    /* Atmosphere */
    float atmosphere_amount;    /* 0..100 */
    float atmosphere_depth;     /* 0..100, default 50 */
    float atmosphere_lightness; /* 0..100, default 60 */
    int atmosphere_mode;        /* 0=Fog, 1=LayeredFog, 2=Mist, 3=Haze */

    /* Landscape */
    float golden_hour;          /* 0..100 */
    float dehaze;               /* 0..100 */
    float foliage_enhancer;     /* 0..100 */
    float foliage_hue;          /* -100..+100 */

    /* Sunrays */
    float sun_amount;           /* 0..100 */
    float sun_look;             /* 0..100, default 50 */
    float sun_length;           /* 0..100, default 50 */
    float sun_penetration;      /* 0..100, default 50 */
    float sun_radius;           /* 0..100, default 35 */
    float sun_glow_radius;      /* 0..100, default 45 */
    float sun_glow_amount;      /* 0..100, default 50 */
    float sun_rays_number;      /* 0..100, default 45 */
    float sun_randomize;        /* 0..100 */
    float sun_warmth;           /* 0..100, default 50 */
    float sun_rays_warmth;      /* 0..100, default 50 */
    float sun_center_x;         /* 0..1, default 0.5 */
    float sun_center_y;         /* 0..1, default 0.25 */

    /* Dramatic */
    float dramatic_amount;         /* 0..100 */
    float dramatic_local_contrast; /* 0..100, default 35 */
    float dramatic_brightness;     /* -100..+100 */
    float dramatic_saturation;     /* -100..+100 */

    /* Glow (independent Luminar Neo tool) */
    int glow_type;             /* PC_GLOW_* */
    float glow_amount;         /* 0..100 */
    float glow_softness;       /* 0..100, default 50 */
    float glow_brightness;     /* -100..+100 */
    float glow_contrast;       /* -100..+100 */
    float glow_warmth;         /* -100..+100 */

    /* Matte */
    float matte_amount;        /* 0..100 */
    float matte_fade;          /* 0..100, default 40 */
    float matte_contrast;      /* -100..+100 */
    float matte_vividness;     /* 0..100, default 50 */
    float matte_tone_range;    /* 0..100, default 50 */
    float matte_tone_hue;      /* 0..360 */
    float matte_tone_sat;      /* 0..100 */

    /* High Key (Portrait) */
    float highkey_amount;      /* 0..100 */
    float highkey_standard;    /* 0..100, default 50 */
    float highkey_dynamic;     /* 0..100 */
    float highkey_blacks;      /* -100..+100 */
    float highkey_glow;        /* 0..100 */
    float highkey_saturation;  /* -100..+100 */
    float highkey_contrast;    /* -100..+100 */

    /* Mood (3D LUT) */
    int lut_builtin_id;   /* 0=None, 1..6 built-in */
    char lut_path[512];   /* optional external .cube file */
    float lut_amount;     /* 0..100 */
    float lut_contrast;   /* -100..+100 */
    float lut_saturation; /* -100..+100 */

    /* Split Toning */
    float toning_amount;         /* 0..100, default 100 */
    float toning_highlights_hue; /* 0..360 */
    float toning_highlights_sat; /* 0..100 */
    float toning_shadows_hue;    /* 0..360 */
    float toning_shadows_sat;    /* 0..100 */
    float toning_balance;        /* -100..+100 */

    /* Film Grain */
    float grain_amount;    /* 0..100 */
    float grain_size;      /* 0..100, default 25 */
    float grain_roughness; /* 0..100, default 50 */

    /* Supercontrast (Professional) */
    float sc_highlights;         /* 0..100 */
    float sc_highlights_balance; /* -100..+100 */
    float sc_midtones;           /* 0..100 */
    float sc_midtones_balance;   /* -100..+100 */
    float sc_shadows;            /* 0..100 */
    float sc_shadows_balance;    /* -100..+100 */

    /* Color Harmony (Professional) */
    float ch_brilliance;      /* 0..100 */
    float ch_warmth;          /* -100..+100 */
    float ch_contrast_amount; /* 0..100 */
    float ch_contrast_hue;    /* 0..360 */
    float ch_split_warm;      /* -100..+100 */
    float ch_split_cool;      /* -100..+100 */
    float ch_bal_sh[3];       /* Cyan-Red, Magenta-Green, Yellow-Blue (-100..100) */
    float ch_bal_mid[3];
    float ch_bal_hi[3];

    /* Dodge & Burn (Professional) */
    float dodge_burn_amount; /* 0..100, default 100 */
    int dodge_burn_count;    /* 0..PC_MAX_DB_STROKES */
    pc_db_stroke_t dodge_burn_strokes[PC_MAX_DB_STROKES];

    /* AI Retouch (RSFNet / SepLUT / AdaInt) */
    int rsfnet_style;        /* PC_RSFNET_* / PC_AI_* */
    float rsfnet_amount;     /* 0..100, default 100 */
    int ai_sliders_applied;  /* 1 if fitted Develop/Color sliders are active in params */
    float ai_base[10];       /* fitted baseline: exp, con, hi, sh, wh, bl, temp, tint, sat, vib */

    /* Portrait Retouch (Frequency-Separated Heal + Localized Face Tools) */
    pc_face_geom_t portrait_face;
    float portrait_blemish_amount; /* 0..100, default 100 */
    int heal_spot_count;           /* 0..PC_MAX_HEAL_SPOTS */
    pc_heal_spot_t heal_spots[PC_MAX_HEAL_SPOTS];
    float portrait_skin_smooth;    /* 0..100 */
    float portrait_eye_enhance;    /* 0..100 */
    float portrait_undereye;       /* 0..100 */
    float portrait_face_light;     /* 0..100 */

    /* Camera Calibration (RGB Primaries) */
    float cal_shadow_tint; /* -100..+100 */
    float cal_red_hue;     /* -100..+100 */
    float cal_red_sat;     /* -100..+100 */
    float cal_green_hue;   /* -100..+100 */
    float cal_green_sat;   /* -100..+100 */
    float cal_blue_hue;    /* -100..+100 */
    float cal_blue_sat;    /* -100..+100 */

    /* Point Color (selective HSL) */
    pc_point_color_t point_colors[PC_MAX_POINT_COLORS];

    /* Local Masking Engine */
    int mask_count;
    pc_mask_layer_t masks[PC_MAX_MASKS];

    /* AI Lens Blur (Depth Anything V2) */
    float lens_blur_amount;      /* 0..100 */
    float lens_blur_focus_x;     /* 0..1, default 0.5 */
    float lens_blur_focus_y;     /* 0..1, default 0.5 */
    float lens_blur_focus_depth; /* 0..1, or < 0 to sample at focus_x/focus_y */
    float lens_blur_focus_range; /* 0..100, default 25 */
    float lens_blur_bokeh_boost; /* 0..100, default 30 */

    /* GenErase (LaMa ONNX) */
    int erase_stroke_count;
    pc_erase_stroke_t erase_strokes[PC_MAX_ERASE_STROKES];

    /* AI Neural Denoise (SCUNet ONNX) */
    float ai_denoise_amount; /* 0..100 */

    /* Auto Lens Profile (PTLens / lensfun compatible) */
    int optics_auto_profile;
    float optics_profile_a;
    float optics_profile_b;
    float optics_profile_c;
    float optics_profile_k1;
    float optics_profile_k2;
    float optics_profile_k3;
    float optics_profile_vr;
    float optics_profile_vb;
    char optics_profile_name[96];

    /* Smart HDR Fusion (Mertens Laplacian Exposure Fusion on single linear RAW) */
    float hdr_fusion;    /* 0..100 */

    /* Preset Metadata (UI/storage; pipeline applies exact parameter values) */
    float preset_amount; /* 0.0..1.0, default 1.0 */
} pc_edit_params_t;

/* ============================================================================
 * Analysis & Export Structs
 * ============================================================================ */

typedef struct pc_histogram {
    uint32_t r[256];
    uint32_t g[256];
    uint32_t b[256];
    uint32_t luma[256];
    uint32_t max_count;
    float shadow_clip_pct;
    float highlight_clip_pct;
} pc_histogram_t;

typedef struct pc_scene_analysis {
    float mean_luma;
    float dynamic_range;
    float warmth;
    float saturation;
    float sky_ratio;
    float foliage_ratio;
    float skin_ratio;
    int is_low_key;
    int is_high_key;
    int is_landscape_like;
    int is_portrait_like;
    char summary[128];
} pc_scene_analysis_t;

typedef struct pc_export_options {
    int format;       /* PC_EXPORT_* */
    int quality;      /* 1..100 */
    int bit_depth;    /* 8 or 16 */
    int resize_mode;  /* PC_RESIZE_* */
    int resize_value; /* px or percent */
    int color_space;  /* PC_CS_* */
} pc_export_options_t;

/* ============================================================================
 * Catalog Records & Queries
 * ============================================================================ */

typedef struct pc_photo_record {
    int64_t id;
    char path[1024];
    char folder_path[1024];
    char filename[256];
    char format_name[16];
    int is_raw;
    int width;
    int height;
    int64_t file_size;
    int64_t mtime;
    char camera_make[64];
    char camera_model[64];
    char lens_model[96];
    int iso;
    double exposure_time;
    double aperture;
    double focal_length;
    char date_taken[32];
    int rating;
    int flag;
    int is_favorite;
    int is_edited;
    int64_t active_preset_id;
    float preset_amount;
    char thumb_path[1024];
    int64_t added_at;
    int has_gps;
    double gps_lat;
    double gps_lon;
    int geo_source;       /* 0=none, 1=EXIF, 2=GeoCLIP AI, 3=Manual */
    float geo_confidence; /* 0..1 */
    char location_country[64];
    char location_city[96];
    char location_label[160];
    int ai_analyzed;
    char ai_category[64];
    char ai_tags[256];
    char ai_lighting[32];
    int ai_face_count;
    int ai_eyes_closed;
    float ai_sharpness;
    float ai_aesthetic;
    char ai_quality_bucket[32];
    int ai_burst_group;
    int ai_is_burst_best;
    int64_t parent_photo_id;
    char copy_name[64];
} pc_photo_record_t;

typedef struct pc_photo_ai {
    int analyzed;
    char category[64];
    char tags[256];
    char lighting[32];
    int face_count;
    int eyes_closed;
    float sharpness;
    float aesthetic;
    char quality_bucket[32];
    int burst_group;
    int is_burst_best;
} pc_photo_ai_t;

typedef struct pc_ai_group {
    char label[64];
    int photo_count;
} pc_ai_group_t;

typedef struct pc_ai_summary {
    int analyzed_count;
    int best_count;
    int blurry_count;
    int blinked_count;
    int duplicates_count;
    int burst_groups_count;
} pc_ai_summary_t;

typedef struct pc_location_group {
    char label[160];
    char country[64];
    char city[96];
    double lat;
    double lon;
    int count;
    int ai_count;
} pc_location_group_t;

typedef struct pc_trip_group {
    char title[192];
    char location_label[160];
    char start_date[16];
    char end_date[16];
    double lat;
    double lon;
    int count;
} pc_trip_group_t;

typedef struct pc_geo_prediction {
    double lat;
    double lon;
    float confidence;
    float spread_km;
    float topk_coords[20][2];
    float topk_probs[20];
} pc_geo_prediction_t;

typedef struct pc_folder_record {
    char path[1024];
    char name[256];
    int photo_count;
} pc_folder_record_t;

typedef struct pc_album_record {
    int64_t id;
    char name[256];
    int photo_count;
    int64_t created_at;
} pc_album_record_t;

typedef struct pc_preset_record {
    int64_t id;
    char name[128];
    char category[64];
    char tags[256];
    char description[256];
    int is_builtin;
    int is_favorite;
    pc_edit_params_t params;
    int64_t created_at;
} pc_preset_record_t;

typedef struct pc_photo_query {
    int view;               /* PC_VIEW_* */
    char folder_path[1024]; /* used when view == PC_VIEW_FOLDER */
    int64_t album_id;       /* used when view == PC_VIEW_ALBUM */
    char search[256];       /* matches filename, camera, lens, format */
    int min_rating;         /* 0..5 */
    int flag_filter;        /* -2 = any, -1 = rejected, 0 = unflagged, 1 = picked */
    int raw_only;           /* 0 or 1 */
    int edited_only;        /* 0 or 1 */
    int sort_field;         /* PC_SORT_* */
    int sort_desc;          /* 0 or 1 */
    char location_filter[160];
    char trip_start_date[16];
    char trip_end_date[16];
    char ai_category_filter[64];
    char ai_quality_filter[32];
    char ai_lighting_filter[32];
} pc_photo_query_t;

typedef struct pc_catalog pc_catalog_t;
typedef struct pc_lut3d pc_lut3d_t;

typedef void (*pc_progress_fn)(int current, int total, const char *path, void *user_data);

/* ============================================================================
 * Error Helper
 * ============================================================================ */

const char *pc_status_string(pc_status_t status);

/* ============================================================================
 * Image Lifecycle & Analysis API
 * ============================================================================ */

pc_status_t pc_image_create(int width, int height, pc_image_t **out_img);
pc_status_t pc_image_clone(const pc_image_t *src, pc_image_t **out_img);
void pc_image_free(pc_image_t *img);

pc_status_t pc_image_resize(const pc_image_t *src, int dst_w, int dst_h, pc_image_t **out_dst);
pc_status_t pc_image_to_rgba8(const pc_image_t *src, pc_rgba8_t **out_rgba8);
pc_status_t pc_image_to_rgba8_clipping(const pc_image_t *src, int highlight_clip, pc_rgba8_t **out_rgba8);
pc_status_t pc_image_to_rgba8_ex(const pc_image_t *src, int highlight_clip,
                                 int focus_mask, float focus_threshold,
                                 pc_rgba8_t **out_rgba8);
void pc_rgba8_free(pc_rgba8_t *img);

pc_status_t pc_compute_histogram(const pc_image_t *img, pc_histogram_t *out_hist);
pc_status_t pc_compute_vectorscope(const pc_image_t *img, uint32_t out_grid64[64 * 64], uint32_t *out_max);
pc_status_t pc_sample_hsl_at(const pc_image_t *img, float nx, float ny, float *out_h, float *out_s, float *out_l);
pc_status_t pc_image_to_rgba16f(const pc_image_t *src, uint16_t **out_rgba16f, int *out_w, int *out_h);
pc_status_t pc_analyze_scene(const pc_image_t *img, pc_scene_analysis_t *out_scene);
pc_status_t pc_estimate_wb_from_point(const pc_image_t *img, float nx, float ny,
                                      float *out_temp, float *out_tint, float out_sample_rgb[3]);
pc_status_t pc_estimate_auto_wb(const pc_image_t *img, float *out_temp, float *out_tint);
pc_status_t pc_extract_palette(const pc_image_t *img, int count, float *out_rgb_triplets);

/* ============================================================================
 * Image I/O API (LibRaw, libjpeg, libpng, libtiff, libheif, libwebp, lcms2)
 * ============================================================================ */

int pc_is_raw_extension(const char *path);
int pc_is_supported_extension(const char *path);

/* AI Adaptive Style IDs (AdaptivePhotoNet) */
enum {
    PC_AI_STYLE_AUTO = -1,
    PC_AI_STYLE_NATURAL = 0,
    PC_AI_STYLE_VIVID = 1,
    PC_AI_STYLE_CINEMA = 2,
    PC_AI_STYLE_PORTRAIT = 3,
    PC_AI_STYLE_FILM = 4,
    PC_AI_STYLE_MOODY = 5
};

/* Scene probabilities order:
 * 0=Human, 1=Face, 2=Skin, 3=Portrait, 4=Indoor,
 * 5=Outdoor, 6=Night, 7=Low Light, 8=Backlit, 9=HDR */
typedef struct pc_ai_prediction {
    pc_edit_params_t params;
    int chosen_style;
    float scene_probs[10];
    char scene_summary[160];
} pc_ai_prediction_t;

pc_status_t pc_image_probe_exif(const char *path, pc_exif_t *out_exif);
pc_status_t pc_image_load(const char *path, int max_dim, int half_size_raw, pc_image_t **out_img);
pc_status_t pc_image_load_fast_preview(const char *path, int max_dim, pc_image_t **out_img);
pc_status_t pc_image_load_thumbnail(const char *path, int max_dim, pc_image_t **out_img);
pc_status_t pc_image_export(const pc_image_t *img, const char *dst_path, const pc_export_options_t *opts);
/* Also writes camera, exposure, date and GPS from `exif` (may be NULL). The matching ICC profile is always embedded. */
pc_status_t pc_image_export_ex(const pc_image_t *img, const char *dst_path,
                               const pc_export_options_t *opts, const pc_exif_t *exif);

/* ============================================================================
 * Neural Photo Enhancement API (ONNX Runtime C API)
 * ============================================================================ */

pc_status_t pc_ai_init(const char *models_dir);
void pc_ai_shutdown(void);
int pc_ai_is_available(void);
int pc_ai_has_3dlut_model(void);
int pc_ai_has_geoclip(void);
int pc_ai_has_rsfnet(void);
int pc_ai_has_retouch_model(int style);
pc_status_t pc_ai_predict_params(const pc_image_t *img, int style_id, pc_ai_prediction_t *out_pred);
pc_status_t pc_ai_generate_adaptive_cube(const pc_image_t *img, const char *out_cube_path, float *out_weights3);
pc_status_t pc_ai_geolocate(const pc_image_t *img, pc_geo_prediction_t *out_pred);
pc_status_t pc_ai_clip_embed(const pc_image_t *img, float out_embed768[768]);
int pc_ai_has_aesthetic_model(void);
pc_status_t pc_ai_predict_aesthetic(const pc_image_t *img,
                                    float *out_score_10,
                                    float *out_embed768_opt);
pc_status_t pc_ai_apply_rsfnet(const pc_image_t *src, int style, float amount_01, pc_image_t **out_dst);
pc_status_t pc_ai_estimate_retouch_sliders(const pc_image_t *src, int style, pc_edit_params_t *out_sliders);
int pc_ai_has_inpaint_model(void);
pc_status_t pc_ai_inpaint_rgb8(const uint8_t *rgb_chw, const uint8_t *mask_1ch, int w, int h, uint8_t *out_rgb_chw);
int pc_ai_has_depth_model(void);
pc_status_t pc_ai_predict_depth(const pc_image_t *img, float *out_depth, int dst_w, int dst_h);
int pc_ai_has_lama_model(void);
pc_status_t pc_ai_inpaint_lama_rgb8(const uint8_t *rgb_chw, const uint8_t *mask_1ch, int w, int h, uint8_t *out_rgb_chw);
int pc_ai_has_denoise_model(void);
pc_status_t pc_ai_denoise_neural(const pc_image_t *src, float amount_01, pc_image_t **out_dst);
int pc_ai_has_superres_model(void);
pc_status_t pc_ai_super_resolution(const pc_image_t *src, int scale, pc_image_t **out_dst);

/* Local Masks AI Alpha Registry & Overlay */
void pc_mask_set_ai_alpha(uint32_t mask_id, const uint8_t *alpha, int w, int h);
/* 1 when the subject alpha for this mask is loaded (it is not stored in the catalog) */
int pc_mask_has_ai_alpha(uint32_t mask_id);
void pc_mask_clear_ai_alphas(void);
pc_status_t pc_mask_render_overlay(const pc_image_t *img, const pc_edit_params_t *params,
                                   int active_mask_index, pc_rgba8_t **out_overlay);

/* Zone Analysis & Deterministic Auto Multi-Layer Solver */
typedef struct pc_zone_stats {
    float area_frac;    /* 0..1 fraction of image area */
    float mean_luma;    /* perceptual [0..1] */
    float p10;          /* perceptual [0..1] */
    float p50;          /* perceptual [0..1] */
    float p95;          /* perceptual [0..1] */
    float hi_clip_pct;  /* 0..100 (% linear > 1.0 or sRGB > 0.98) */
    float sh_clip_pct;  /* 0..100 (% perceptual < 0.04) */
    float contrast_iqr; /* p95 - p10 */
} pc_zone_stats_t;

typedef struct pc_auto_layers_report {
    pc_zone_stats_t sky;
    pc_zone_stats_t subject;
    pc_zone_stats_t background;
    pc_zone_stats_t foreground;
    pc_zone_stats_t highlights;
    pc_zone_stats_t shadows;
    float light_cx;     /* 0..1 brightness centroid X */
    float light_cy;     /* 0..1 brightness centroid Y */
    int layers_added;
    char summary[192];
} pc_auto_layers_report_t;

pc_status_t pc_analyze_zones(const pc_image_t *img,
                             const pc_edit_params_t *params_opt,
                             uint32_t subject_mask_id,
                             pc_auto_layers_report_t *out_report);

pc_status_t pc_auto_generate_layers(const pc_image_t *img,
                                    int iso,
                                    uint32_t subject_mask_id,
                                    const pc_face_geom_t *face_opt,
                                    pc_edit_params_t *inout_params,
                                    pc_auto_layers_report_t *out_report_opt);

/* Pure C11 Lens Profiles (built-in + lensfun XML scanner) */
pc_status_t pc_lens_match_profile(const char *camera_make, const char *camera_model,
                                  const char *lens_model, double focal_mm,
                                  pc_lens_profile_t *out_profile);
pc_status_t pc_lens_match_profile_ex(const char *camera_make, const char *camera_model,
                                     const char *lens_model, double focal_mm, double aperture,
                                     pc_lens_profile_t *out_profile);
/* Correction data written by the camera for this shot (Sony ARW); out_profile->found = 0 when there is none */
pc_status_t pc_lens_read_embedded_profile(const char *photo_path, pc_lens_profile_t *out_profile);
pc_status_t pc_lens_apply_in_place(pc_image_t *img, const pc_edit_params_t *params);

/* Adobe-compatible XMP Sidecars */
pc_status_t pc_xmp_sidecar_path(const char *photo_path, char *out_path, size_t cap);
pc_status_t pc_xmp_write_sidecar(const char *photo_path, const pc_edit_params_t *params,
                                 int rating, int flag, int is_favorite,
                                 int has_gps, double gps_lat, double gps_lon);
pc_status_t pc_xmp_read_sidecar(const char *photo_path, pc_edit_params_t *inout_params,
                                int *out_rating, int *out_flag, int *out_favorite,
                                int *out_has_gps, double *out_lat, double *out_lon);

/* ============================================================================
 * Native C Vision-Language Model API (llama.cpp + libmtmd + Metal)
 * ============================================================================ */

typedef void (*pc_vlm_status_fn)(const char *message, void *user_data);

pc_status_t pc_vlm_init(const char *model_path, const char *mmproj_path,
                        char *out_err, size_t out_err_len);
void pc_vlm_shutdown(void);
int pc_vlm_is_loaded(void);
pc_status_t pc_vlm_analyze(const pc_image_t *img,
                           const char *user_prompt,
                           const char *telemetry_json,
                           char *out_json, size_t out_json_len,
                           double *out_infer_ms,
                           pc_vlm_status_fn status_cb, void *status_user_data,
                           char *out_err, size_t out_err_len);

/* ============================================================================
 * Metal GPU Acceleration API
 * ============================================================================ */

int pc_gpu_is_available(void);
const char *pc_gpu_device_name(void);
void pc_gpu_set_enabled(int enabled);

/* ============================================================================
 * 3D LUT API
 * ============================================================================ */

pc_status_t pc_lut_load_cube(const char *path, pc_lut3d_t **out_lut);
pc_status_t pc_lut_get_builtin(int builtin_id, pc_lut3d_t **out_lut);
void pc_lut_eval_rgb(const pc_lut3d_t *lut, float r, float g, float b, float *out_r, float *out_g, float *out_b);
void pc_lut_free(pc_lut3d_t *lut);
const char *pc_lut_builtin_name(int builtin_id);

/* ============================================================================
 * Processing Pipeline & Params API
 * ============================================================================ */

void pc_edit_params_default(pc_edit_params_t *out_params);
int pc_edit_params_is_identity(const pc_edit_params_t *params);
void pc_edit_params_blend(const pc_edit_params_t *base,
                          const pc_edit_params_t *target,
                          float amount,
                          pc_edit_params_t *out_params);

/* Local edits are stored in coordinates of the frame as shown (cropped, rotated, lens-corrected).
 * photo_w/photo_h: size of the uncropped photo at any scale. */

/* After a geometry change in `params`: moves the local edits so that they stay on the same place of the photo.
 * `before` holds the geometry they were placed in, NULL for the whole photo. Does nothing (returns 0) if the
 * geometry is the same or the edits themselves differ from `before`, i.e. were already placed anew. */
int pc_edit_params_follow_geometry(pc_edit_params_t *params, const pc_edit_params_t *before,
                                   int photo_w, int photo_h);
/* Switches the crop tool off and moves the local edits to match */
void pc_edit_params_uncrop(pc_edit_params_t *params, int photo_w, int photo_h);
/* Whole-photo coordinates -> coordinates in the frame of `params` */
void pc_edit_params_place_point(const pc_edit_params_t *params, int photo_w, int photo_h, float *x, float *y);
void pc_edit_params_place_face(const pc_edit_params_t *params, int photo_w, int photo_h, pc_face_geom_t *face);

pc_status_t pc_process_image(const pc_image_t *src,
                             const pc_edit_params_t *params,
                             int apply_crop,
                             pc_image_t **out_dst);
/* For slider drags: like pc_process_image, but neural retouch masks may come from an earlier frame of
 * the same photo. Always follow a drag with pc_process_image for the exact result. */
pc_status_t pc_process_image_interactive(const pc_image_t *src,
                                         const pc_edit_params_t *params,
                                         int apply_crop,
                                         pc_image_t **out_dst);

/* JSON serialization (caller must free *out_json using pc_free_string) */
pc_status_t pc_edit_params_to_json(const pc_edit_params_t *params, char **out_json);
pc_status_t pc_edit_params_from_json(const char *json, pc_edit_params_t *out_params);
void pc_free_string(char *str);

/* Scene-based preset recommendation (returns count written to out_ids) */
int pc_recommend_presets(const pc_scene_analysis_t *scene,
                         const pc_preset_record_t *presets,
                         int preset_count,
                         int64_t *out_ids,
                         int max_out);

/* ============================================================================
 * SQLite3 Catalog & Presets API
 * ============================================================================ */

pc_status_t pc_catalog_open(const char *db_path, const char *thumb_dir, pc_catalog_t **out_cat);
void pc_catalog_close(pc_catalog_t *cat);

/* Importing */
pc_status_t pc_prepare_import(const char *path,
                              const char *thumb_dir,
                              pc_exif_t *out_exif,
                              char *out_thumb_path,
                              size_t thumb_path_cap);
pc_status_t pc_catalog_upsert_prepared(pc_catalog_t *cat,
                                       const char *path,
                                       const pc_exif_t *exif,
                                       const char *thumb_path,
                                       int64_t *out_photo_id);
pc_status_t pc_catalog_import_path(pc_catalog_t *cat, const char *path, int64_t *out_photo_id);
pc_status_t pc_catalog_import_folder(pc_catalog_t *cat,
                                     const char *folder_path,
                                     int recursive,
                                     pc_progress_fn progress_cb,
                                     void *user_data,
                                     int *out_imported_count);

/* Photos CRUD */
pc_status_t pc_catalog_query_photos(pc_catalog_t *cat,
                                    const pc_photo_query_t *query,
                                    pc_photo_record_t **out_records,
                                    int *out_count);
pc_status_t pc_catalog_get_photo(pc_catalog_t *cat, int64_t photo_id, pc_photo_record_t *out_record);
pc_status_t pc_catalog_remove_photo(pc_catalog_t *cat, int64_t photo_id);
pc_status_t pc_catalog_set_rating(pc_catalog_t *cat, int64_t photo_id, int rating);
pc_status_t pc_catalog_set_flag(pc_catalog_t *cat, int64_t photo_id, int flag);
pc_status_t pc_catalog_set_favorite(pc_catalog_t *cat, int64_t photo_id, int is_favorite);

pc_status_t pc_catalog_save_edits(pc_catalog_t *cat,
                                  int64_t photo_id,
                                  const pc_edit_params_t *params,
                                  int64_t active_preset_id,
                                  float preset_amount);
pc_status_t pc_catalog_load_edits(pc_catalog_t *cat,
                                  int64_t photo_id,
                                  pc_edit_params_t *out_params,
                                  int64_t *out_preset_id,
                                  float *out_preset_amount);

/* Folders & Albums */
pc_status_t pc_catalog_list_folders(pc_catalog_t *cat, pc_folder_record_t **out_folders, int *out_count);
pc_status_t pc_catalog_list_albums(pc_catalog_t *cat, pc_album_record_t **out_albums, int *out_count);
pc_status_t pc_catalog_create_album(pc_catalog_t *cat, const char *name, int64_t *out_album_id);
pc_status_t pc_catalog_rename_album(pc_catalog_t *cat, int64_t album_id, const char *new_name);
pc_status_t pc_catalog_delete_album(pc_catalog_t *cat, int64_t album_id);
pc_status_t pc_catalog_add_photo_to_album(pc_catalog_t *cat, int64_t album_id, int64_t photo_id);
pc_status_t pc_catalog_remove_photo_from_album(pc_catalog_t *cat, int64_t album_id, int64_t photo_id);

/* Counts for sidebar smart views */
pc_status_t pc_catalog_get_counts(pc_catalog_t *cat,
                                  int *out_all,
                                  int *out_recent,
                                  int *out_favorites,
                                  int *out_raw,
                                  int *out_edited,
                                  int *out_picks,
                                  int *out_rejected);

/* Presets CRUD */
pc_status_t pc_catalog_list_presets(pc_catalog_t *cat, pc_preset_record_t **out_presets, int *out_count);
pc_status_t pc_catalog_save_preset(pc_catalog_t *cat,
                                   const char *name,
                                   const char *category,
                                   const char *tags,
                                   const char *description,
                                   const pc_edit_params_t *params,
                                   int64_t *out_preset_id);
pc_status_t pc_catalog_update_preset(pc_catalog_t *cat,
                                     int64_t preset_id,
                                     const char *name,
                                     const char *category,
                                     const char *tags,
                                     const char *description,
                                     const pc_edit_params_t *params);
pc_status_t pc_catalog_delete_preset(pc_catalog_t *cat, int64_t preset_id);
pc_status_t pc_catalog_set_preset_favorite(pc_catalog_t *cat, int64_t preset_id, int is_favorite);

pc_status_t pc_preset_export_file(const pc_preset_record_t *preset, const char *dst_path);
pc_status_t pc_preset_import_file(const char *src_path, pc_preset_record_t *out_preset);

typedef struct pc_snapshot_record {
    int64_t id;
    int64_t photo_id;
    char name[128];
    pc_edit_params_t params;
    int64_t created_at;
} pc_snapshot_record_t;

/* Snapshots / Virtual Looks CRUD */
pc_status_t pc_catalog_list_snapshots(pc_catalog_t *cat, int64_t photo_id,
                                      pc_snapshot_record_t **out_snaps, int *out_count);
pc_status_t pc_catalog_create_snapshot(pc_catalog_t *cat, int64_t photo_id,
                                       const char *name, const pc_edit_params_t *params,
                                       int64_t *out_id);
pc_status_t pc_catalog_delete_snapshot(pc_catalog_t *cat, int64_t snapshot_id);

/* Portrait Analysis & Frequency-Separated Retouch */
pc_status_t pc_portrait_analyze(const pc_image_t *img,
                                const pc_face_geom_t *face,
                                pc_portrait_analysis_t *out_analysis);
void pc_portrait_apply_in_place(pc_image_t *img, const pc_edit_params_t *params);

/* Full-Resolution Tiled Detail Processing for Zoom */
pc_status_t pc_image_apply_geometry_only(const pc_image_t *src,
                                         const pc_edit_params_t *params,
                                         int apply_crop,
                                         pc_image_t **out_dst);

pc_status_t pc_process_tile(const pc_image_t *full_aligned_src,
                            const pc_image_t *proxy_rendered,
                            const pc_edit_params_t *params,
                            float norm_x, float norm_y,
                            float norm_w, float norm_h,
                            int out_max_dim,
                            int show_clipping,
                            int show_focus_mask,
                            pc_rgba8_t **out_rgba);

/* Fast Viewport-ROI Partial-DCT Zoom Source */
typedef struct pc_zoom_source pc_zoom_source_t;

pc_status_t pc_zoom_source_open(const char *path, pc_zoom_source_t **out_src);
void pc_zoom_source_free(pc_zoom_source_t *src);
int pc_zoom_source_width(const pc_zoom_source_t *src);
int pc_zoom_source_height(const pc_zoom_source_t *src);
pc_status_t pc_zoom_source_decode_roi(const pc_zoom_source_t *src,
                                      float norm_x, float norm_y,
                                      float norm_w, float norm_h,
                                      int out_max_dim,
                                      pc_image_t **out_img);

pc_status_t pc_process_zoom_roi(const pc_image_t *roi_src,
                                const pc_image_t *proxy_rendered,
                                const pc_edit_params_t *params,
                                float norm_x, float norm_y,
                                float norm_w, float norm_h,
                                int show_clipping,
                                int show_focus_mask,
                                pc_rgba8_t **out_rgba);

/* Sky and depth masks for zoomed details: they can only be found on the whole photo, once per edit.
 * `*out` stays NULL when the edit has none. */
typedef struct pc_zoom_masks pc_zoom_masks_t;
pc_status_t pc_zoom_masks_create(const pc_image_t *frame_src, const pc_edit_params_t *params,
                                 int apply_crop, pc_zoom_masks_t **out);
void pc_zoom_masks_free(pc_zoom_masks_t *masks);

/* As pc_process_zoom_roi. `apply_crop` says whether proxy_rendered and norm_* are in the cropped frame */
pc_status_t pc_process_zoom_roi_ex(const pc_image_t *roi_src,
                                   const pc_image_t *proxy_rendered,
                                   const pc_zoom_masks_t *frame_masks,
                                   const pc_edit_params_t *params,
                                   int apply_crop,
                                   float norm_x, float norm_y,
                                   float norm_w, float norm_h,
                                   int show_clipping,
                                   int show_focus_mask,
                                   pc_rgba8_t **out_rgba);

/* Locations, Trips & Reverse-Geocode Cache */
pc_status_t pc_catalog_set_photo_location(pc_catalog_t *cat, int64_t photo_id,
                                          double lat, double lon, int geo_source, float confidence,
                                          const char *country, const char *city, const char *label);
pc_status_t pc_catalog_clear_photo_location(pc_catalog_t *cat, int64_t photo_id);
pc_status_t pc_catalog_list_locations(pc_catalog_t *cat, pc_location_group_t **out_locs, int *out_count);
pc_status_t pc_catalog_list_trips(pc_catalog_t *cat, pc_trip_group_t **out_trips, int *out_count);
pc_status_t pc_catalog_geo_cache_get(pc_catalog_t *cat, double lat, double lon,
                                     char *out_country, size_t ccap,
                                     char *out_city, size_t cicap,
                                     char *out_label, size_t lcap);
typedef struct pc_geo_proto_match {
    int found;
    float similarity;
    double lat;
    double lon;
    char country[64];
    char city[96];
    char label[160];
} pc_geo_proto_match_t;

pc_status_t pc_catalog_geo_cache_put(pc_catalog_t *cat, double lat, double lon,
                                     const char *country, const char *city, const char *label);

/* Few-Shot CLIP Geolocation Prototypes (user corrections override GeoCLIP) */
pc_status_t pc_catalog_geo_proto_add(pc_catalog_t *cat, const float embed768[768],
                                     double lat, double lon,
                                     const char *country, const char *city, const char *label);
pc_status_t pc_catalog_geo_proto_match(pc_catalog_t *cat, const float embed768[768],
                                       float min_cosine, pc_geo_proto_match_t *out_match);
int pc_catalog_geo_proto_count(pc_catalog_t *cat);
pc_status_t pc_catalog_geo_proto_clear(pc_catalog_t *cat);

/* AI Auto-Cataloging Metadata & Smart Criteria Queries */
pc_status_t pc_catalog_set_photo_ai(pc_catalog_t *cat, int64_t photo_id, const pc_photo_ai_t *ai);
pc_status_t pc_catalog_clear_photo_ai(pc_catalog_t *cat, int64_t photo_id);
pc_status_t pc_catalog_list_ai_categories(pc_catalog_t *cat, pc_ai_group_t **out_groups, int *out_count);
pc_status_t pc_catalog_get_ai_summary(pc_catalog_t *cat, pc_ai_summary_t *out_summary);
/* Writes a consistent copy of the open catalog to dst_path, replacing any file there. */
pc_status_t pc_catalog_backup(pc_catalog_t *cat, const char *dst_path);

/* Creates a virtual copy sharing the source file path with independent edits/rating/flag. */
pc_status_t pc_catalog_create_virtual_copy(pc_catalog_t *cat, int64_t photo_id,
                                           const char *copy_name, int64_t *out_copy_id);

void pc_free_records(void *ptr);

#ifdef __cplusplus
}
#endif

#endif /* PHOTOCAT_CORE_H */
