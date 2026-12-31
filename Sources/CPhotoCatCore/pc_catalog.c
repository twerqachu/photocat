#include "pc_internal.h"

#include <dirent.h>
#include <errno.h>
#include <sqlite3.h>
#include <sys/stat.h>
#include <time.h>
#ifdef _WIN32
#include <direct.h>
#define PC_MKDIR(p) _mkdir(p)
#else
#define PC_MKDIR(p) mkdir((p), 0755)
#endif

struct pc_catalog {
    sqlite3 *db;
    char thumb_dir[1024];
};

static uint64_t pc_fnv1a64(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    while (s && *s) {
        h ^= (unsigned char)*s++;
        h *= 1099511628211ULL;
    }
    return h;
}

static void pc_mkdir_p(const char *path) {
    if (!path || path[0] == '\0') return;
    char tmp[1024];
    pc_copy_str(tmp, sizeof(tmp), path);
    size_t len = strlen(tmp);
    if (len > 1 && tmp[len - 1] == '/') tmp[len - 1] = '\0';
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/'
#ifdef _WIN32
            || *p == '\\'
#endif
        ) {
            char sep = *p;
            *p = '\0';
            PC_MKDIR(tmp);
            *p = sep;
        }
    }
    PC_MKDIR(tmp);
}

static void pc_split_path(const char *path, char *folder, size_t fcap, char *name, size_t ncap) {
    const char *slash = strrchr(path, '/');
    if (!slash) {
        pc_copy_str(folder, fcap, ".");
        pc_copy_str(name, ncap, path);
        return;
    }
    if (slash == path) {
        pc_copy_str(folder, fcap, "/");
    } else {
        size_t flen = (size_t)(slash - path);
        if (flen >= fcap) flen = fcap - 1;
        memcpy(folder, path, flen);
        folder[flen] = '\0';
    }
    pc_copy_str(name, ncap, slash + 1);
}

static void pc_basename_only(const char *path, char *out, size_t cap) {
    const char *slash = strrchr(path, '/');
    pc_copy_str(out, cap, slash ? slash + 1 : path);
}

static pc_status_t pc_exec_sql(sqlite3 *db, const char *sql) {
    char *errmsg = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &errmsg);
    if (errmsg) sqlite3_free(errmsg);
    return (rc == SQLITE_OK) ? PC_OK : PC_ERR_DB;
}

static pc_status_t pc_init_schema(sqlite3 *db) {
    const char *schema =
        "PRAGMA journal_mode=WAL;"
        "PRAGMA foreign_keys=ON;"
        "CREATE TABLE IF NOT EXISTS photos ("
        "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "  path TEXT UNIQUE NOT NULL,"
        "  folder_path TEXT NOT NULL,"
        "  filename TEXT NOT NULL,"
        "  format_name TEXT NOT NULL,"
        "  is_raw INTEGER DEFAULT 0,"
        "  width INTEGER DEFAULT 0,"
        "  height INTEGER DEFAULT 0,"
        "  file_size INTEGER DEFAULT 0,"
        "  mtime INTEGER DEFAULT 0,"
        "  camera_make TEXT DEFAULT '',"
        "  camera_model TEXT DEFAULT '',"
        "  lens_model TEXT DEFAULT '',"
        "  iso INTEGER DEFAULT 0,"
        "  exposure_time REAL DEFAULT 0,"
        "  aperture REAL DEFAULT 0,"
        "  focal_length REAL DEFAULT 0,"
        "  date_taken TEXT DEFAULT '',"
        "  rating INTEGER DEFAULT 0,"
        "  flag INTEGER DEFAULT 0,"
        "  is_favorite INTEGER DEFAULT 0,"
        "  is_edited INTEGER DEFAULT 0,"
        "  active_preset_id INTEGER DEFAULT 0,"
        "  preset_amount REAL DEFAULT 1.0,"
        "  edits_json TEXT DEFAULT '',"
        "  thumb_path TEXT DEFAULT '',"
        "  added_at INTEGER DEFAULT 0"
        ");"
        "CREATE TABLE IF NOT EXISTS albums ("
        "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "  name TEXT UNIQUE NOT NULL,"
        "  created_at INTEGER DEFAULT 0"
        ");"
        "CREATE TABLE IF NOT EXISTS album_photos ("
        "  album_id INTEGER NOT NULL REFERENCES albums(id) ON DELETE CASCADE,"
        "  photo_id INTEGER NOT NULL REFERENCES photos(id) ON DELETE CASCADE,"
        "  PRIMARY KEY (album_id, photo_id)"
        ");"
        "CREATE TABLE IF NOT EXISTS presets ("
        "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "  name TEXT NOT NULL,"
        "  category TEXT NOT NULL,"
        "  tags TEXT DEFAULT '',"
        "  description TEXT DEFAULT '',"
        "  is_builtin INTEGER DEFAULT 0,"
        "  is_favorite INTEGER DEFAULT 0,"
        "  edits_json TEXT NOT NULL,"
        "  created_at INTEGER DEFAULT 0,"
        "  UNIQUE(name, is_builtin)"
        ");"
        "CREATE TABLE IF NOT EXISTS snapshots ("
        "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "  photo_id INTEGER NOT NULL REFERENCES photos(id) ON DELETE CASCADE,"
        "  name TEXT NOT NULL,"
        "  edits_json TEXT NOT NULL,"
        "  created_at INTEGER DEFAULT 0"
        ");"
        "CREATE TABLE IF NOT EXISTS geo_cache ("
        "  cell_key TEXT PRIMARY KEY,"
        "  lat REAL DEFAULT 0,"
        "  lon REAL DEFAULT 0,"
        "  country TEXT DEFAULT '',"
        "  city TEXT DEFAULT '',"
        "  label TEXT DEFAULT ''"
        ");"
        "CREATE TABLE IF NOT EXISTS geo_prototypes ("
        "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "  embed BLOB NOT NULL,"
        "  lat REAL DEFAULT 0,"
        "  lon REAL DEFAULT 0,"
        "  country TEXT DEFAULT '',"
        "  city TEXT DEFAULT '',"
        "  label TEXT NOT NULL,"
        "  created_at INTEGER DEFAULT 0"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_photos_folder ON photos(folder_path);"
        "CREATE INDEX IF NOT EXISTS idx_photos_added ON photos(added_at DESC);"
        "CREATE INDEX IF NOT EXISTS idx_snapshots_photo ON snapshots(photo_id, created_at DESC);";

    return pc_exec_sql(db, schema);
}

static int pc_table_has_column(sqlite3 *db, const char *table, const char *col) {
    char sql[128];
    snprintf(sql, sizeof(sql), "PRAGMA table_info(%s);", table);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) return 0;
    int found = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *name = (const char *)sqlite3_column_text(stmt, 1);
        if (name && strcmp(name, col) == 0) { found = 1; break; }
    }
    sqlite3_finalize(stmt);
    return found;
}

static void pc_ensure_geo_columns(sqlite3 *db) {
    static const struct { const char *name; const char *def; } cols[] = {
        { "has_gps",          "INTEGER DEFAULT 0" },
        { "gps_lat",          "REAL DEFAULT 0" },
        { "gps_lon",          "REAL DEFAULT 0" },
        { "geo_source",       "INTEGER DEFAULT 0" },
        { "geo_confidence",   "REAL DEFAULT 0" },
        { "location_country", "TEXT DEFAULT ''" },
        { "location_city",    "TEXT DEFAULT ''" },
        { "location_label",   "TEXT DEFAULT ''" }
    };
    for (size_t i = 0; i < sizeof(cols) / sizeof(cols[0]); i++) {
        if (!pc_table_has_column(db, "photos", cols[i].name)) {
            char sql[256];
            snprintf(sql, sizeof(sql), "ALTER TABLE photos ADD COLUMN %s %s;", cols[i].name, cols[i].def);
            pc_exec_sql(db, sql);
        }
    }
    pc_exec_sql(db, "CREATE INDEX IF NOT EXISTS idx_photos_location ON photos(location_label);");
    pc_exec_sql(db,
                "CREATE TABLE IF NOT EXISTS geo_prototypes ("
                "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "  embed BLOB NOT NULL,"
                "  lat REAL DEFAULT 0,"
                "  lon REAL DEFAULT 0,"
                "  country TEXT DEFAULT '',"
                "  city TEXT DEFAULT '',"
                "  label TEXT NOT NULL,"
                "  created_at INTEGER DEFAULT 0"
                ");");
}

static void pc_ensure_ai_columns(sqlite3 *db) {
    static const struct { const char *name; const char *def; } cols[] = {
        { "ai_analyzed",       "INTEGER DEFAULT 0" },
        { "ai_category",       "TEXT DEFAULT ''" },
        { "ai_tags",           "TEXT DEFAULT ''" },
        { "ai_lighting",       "TEXT DEFAULT ''" },
        { "ai_face_count",     "INTEGER DEFAULT 0" },
        { "ai_eyes_closed",    "INTEGER DEFAULT 0" },
        { "ai_sharpness",      "REAL DEFAULT 0" },
        { "ai_aesthetic",      "REAL DEFAULT 0" },
        { "ai_quality_bucket", "TEXT DEFAULT ''" },
        { "ai_burst_group",    "INTEGER DEFAULT 0" },
        { "ai_is_burst_best",  "INTEGER DEFAULT 0" }
    };
    for (size_t i = 0; i < sizeof(cols) / sizeof(cols[0]); i++) {
        if (!pc_table_has_column(db, "photos", cols[i].name)) {
            char sql[256];
            snprintf(sql, sizeof(sql), "ALTER TABLE photos ADD COLUMN %s %s;", cols[i].name, cols[i].def);
            pc_exec_sql(db, sql);
        }
    }
    pc_exec_sql(db, "CREATE INDEX IF NOT EXISTS idx_photos_ai_category ON photos(ai_category);");
    pc_exec_sql(db, "CREATE INDEX IF NOT EXISTS idx_photos_ai_quality ON photos(ai_quality_bucket);");
}

static int64_t pc_scalar_int64(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    int64_t v = -1;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW) {
        v = sqlite3_column_int64(stmt, 0);
    }
    sqlite3_finalize(stmt);
    return v;
}

/* Copies a catalog that has photos to "<catalog>.before-upgrade" (once). Without a copy there is no upgrade. */
static pc_status_t pc_backup_before_upgrade(sqlite3 *db) {
    const char *file = sqlite3_db_filename(db, "main");
    if (!file || !file[0] || pc_scalar_int64(db, "SELECT COUNT(*) FROM photos;") <= 0) return PC_OK;
    char path[1200];
    if (snprintf(path, sizeof(path), "%s.before-upgrade", file) >= (int)sizeof(path)) return PC_ERR_DB;
    struct stat sb;
    if (stat(path, &sb) == 0) return PC_OK;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, "VACUUM INTO ?1;", -1, &stmt, NULL);
    if (rc == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT);
        rc = sqlite3_step(stmt);
    }
    sqlite3_finalize(stmt);
    if (rc == SQLITE_DONE) return PC_OK;
    remove(path); /* made by this call: it did not exist above */
    return PC_ERR_DB;
}

static void pc_ensure_virtual_copy_columns(sqlite3 *db) {
    /* Rebuild photos table once if path has a single-column UNIQUE constraint so virtual copies share path */
    int needs_rebuild = 0;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, "SELECT sql FROM sqlite_master WHERE type='table' AND name='photos';", -1, &stmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            const char *ddl = (const char *)sqlite3_column_text(stmt, 0);
            if (ddl && strstr(ddl, "path TEXT UNIQUE") != NULL) {
                needs_rebuild = 1;
            }
        }
        sqlite3_finalize(stmt);
    }

    if (needs_rebuild && pc_backup_before_upgrade(db) == PC_OK) {
        const char *new_ddl =
            "CREATE TABLE photos_v2 ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  path TEXT NOT NULL,"
            "  folder_path TEXT NOT NULL,"
            "  filename TEXT NOT NULL,"
            "  format_name TEXT NOT NULL,"
            "  is_raw INTEGER DEFAULT 0,"
            "  width INTEGER DEFAULT 0,"
            "  height INTEGER DEFAULT 0,"
            "  file_size INTEGER DEFAULT 0,"
            "  mtime INTEGER DEFAULT 0,"
            "  camera_make TEXT DEFAULT '',"
            "  camera_model TEXT DEFAULT '',"
            "  lens_model TEXT DEFAULT '',"
            "  iso INTEGER DEFAULT 0,"
            "  exposure_time REAL DEFAULT 0,"
            "  aperture REAL DEFAULT 0,"
            "  focal_length REAL DEFAULT 0,"
            "  date_taken TEXT DEFAULT '',"
            "  rating INTEGER DEFAULT 0,"
            "  flag INTEGER DEFAULT 0,"
            "  is_favorite INTEGER DEFAULT 0,"
            "  is_edited INTEGER DEFAULT 0,"
            "  active_preset_id INTEGER DEFAULT 0,"
            "  preset_amount REAL DEFAULT 1.0,"
            "  edits_json TEXT DEFAULT '',"
            "  thumb_path TEXT DEFAULT '',"
            "  added_at INTEGER DEFAULT 0,"
            "  has_gps INTEGER DEFAULT 0,"
            "  gps_lat REAL DEFAULT 0,"
            "  gps_lon REAL DEFAULT 0,"
            "  geo_source INTEGER DEFAULT 0,"
            "  geo_confidence REAL DEFAULT 0,"
            "  location_country TEXT DEFAULT '',"
            "  location_city TEXT DEFAULT '',"
            "  location_label TEXT DEFAULT '',"
            "  ai_analyzed INTEGER DEFAULT 0,"
            "  ai_category TEXT DEFAULT '',"
            "  ai_tags TEXT DEFAULT '',"
            "  ai_lighting TEXT DEFAULT '',"
            "  ai_face_count INTEGER DEFAULT 0,"
            "  ai_eyes_closed INTEGER DEFAULT 0,"
            "  ai_sharpness REAL DEFAULT 0,"
            "  ai_aesthetic REAL DEFAULT 0,"
            "  ai_quality_bucket TEXT DEFAULT '',"
            "  ai_burst_group INTEGER DEFAULT 0,"
            "  ai_is_burst_best INTEGER DEFAULT 0,"
            "  parent_photo_id INTEGER DEFAULT 0,"
            "  copy_name TEXT DEFAULT '',"
            "  UNIQUE(path, copy_name)"
            ");";
        const char *copy_sql =
            "INSERT INTO photos_v2 ("
            "  id, path, folder_path, filename, format_name, is_raw, width, height, file_size, mtime,"
            "  camera_make, camera_model, lens_model, iso, exposure_time, aperture, focal_length, date_taken,"
            "  rating, flag, is_favorite, is_edited, active_preset_id, preset_amount, edits_json, thumb_path, added_at,"
            "  has_gps, gps_lat, gps_lon, geo_source, geo_confidence, location_country, location_city, location_label,"
            "  ai_analyzed, ai_category, ai_tags, ai_lighting, ai_face_count, ai_eyes_closed,"
            "  ai_sharpness, ai_aesthetic, ai_quality_bucket, ai_burst_group, ai_is_burst_best"
            ") SELECT "
            "  id, path, folder_path, filename, format_name, is_raw, width, height, file_size, mtime,"
            "  camera_make, camera_model, lens_model, iso, exposure_time, aperture, focal_length, date_taken,"
            "  rating, flag, is_favorite, is_edited, active_preset_id, preset_amount, edits_json, thumb_path, added_at,"
            "  has_gps, gps_lat, gps_lon, geo_source, geo_confidence, location_country, location_city, location_label,"
            "  ai_analyzed, ai_category, ai_tags, ai_lighting, ai_face_count, ai_eyes_closed,"
            "  ai_sharpness, ai_aesthetic, ai_quality_bucket, ai_burst_group, ai_is_burst_best"
            " FROM photos;";
        static const char *kIndexes =
            "CREATE INDEX IF NOT EXISTS idx_photos_folder ON photos(folder_path);"
            "CREATE INDEX IF NOT EXISTS idx_photos_added ON photos(added_at DESC);"
            "CREATE INDEX IF NOT EXISTS idx_photos_location ON photos(location_label);"
            "CREATE INDEX IF NOT EXISTS idx_photos_ai_category ON photos(ai_category);"
            "CREATE INDEX IF NOT EXISTS idx_photos_ai_quality ON photos(ai_quality_bucket);";
        /* All or nothing: any failed step leaves the old table exactly as it was */
        pc_exec_sql(db, "PRAGMA foreign_keys=OFF;");
        int64_t before = pc_scalar_int64(db, "SELECT COUNT(*) FROM photos;");
        pc_status_t up = pc_exec_sql(db, "BEGIN IMMEDIATE;");
        if (up == PC_OK) {
            up = pc_exec_sql(db, new_ddl);
            if (up == PC_OK) up = pc_exec_sql(db, copy_sql);
            if (up == PC_OK && pc_scalar_int64(db, "SELECT COUNT(*) FROM photos_v2;") != before) up = PC_ERR_DB;
            if (up == PC_OK) up = pc_exec_sql(db, "DROP TABLE photos;");
            if (up == PC_OK) up = pc_exec_sql(db, "ALTER TABLE photos_v2 RENAME TO photos;");
            if (up == PC_OK) up = pc_exec_sql(db, kIndexes);
            if (up == PC_OK) up = pc_exec_sql(db, "COMMIT;");
            if (up != PC_OK) pc_exec_sql(db, "ROLLBACK;");
        }
        pc_exec_sql(db, "PRAGMA foreign_keys=ON;");
    }

    if (!pc_table_has_column(db, "photos", "parent_photo_id")) {
        pc_exec_sql(db, "ALTER TABLE photos ADD COLUMN parent_photo_id INTEGER DEFAULT 0;");
    }
    if (!pc_table_has_column(db, "photos", "copy_name")) {
        pc_exec_sql(db, "ALTER TABLE photos ADD COLUMN copy_name TEXT DEFAULT '';");
    }
}

/* ============================================================================
 * Seed 24 Luminar Neo-style Built-in Presets across 6 collections
 * ============================================================================ */

static void pc_insert_builtin(pc_catalog_t *cat,
                              const char *name,
                              const char *category,
                              const char *tags,
                              const char *desc,
                              const pc_edit_params_t *params) {
    char *json = NULL;
    if (pc_edit_params_to_json(params, &json) != PC_OK) return;

    const char *sql =
        "INSERT INTO presets (name, category, tags, description, is_builtin, is_favorite, edits_json, created_at)"
        " VALUES (?, ?, ?, ?, 1, 0, ?, ?)"
        " ON CONFLICT(name, is_builtin) DO UPDATE SET"
        " category=excluded.category, tags=excluded.tags, description=excluded.description, edits_json=excluded.edits_json;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 2, category, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 3, tags, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 4, desc, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 5, json, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int64(stmt, 6, (int64_t)time(NULL));
        sqlite3_step(stmt);
        sqlite3_finalize(stmt);
    }
    pc_free_string(json);
}

static void pc_seed_builtin_presets(pc_catalog_t *cat) {
    int uv = 0;
    sqlite3_stmt *uvs = NULL;
    if (sqlite3_prepare_v2(cat->db, "PRAGMA user_version;", -1, &uvs, NULL) == SQLITE_OK) {
        if (sqlite3_step(uvs) == SQLITE_ROW) uv = sqlite3_column_int(uvs, 0);
        sqlite3_finalize(uvs);
    }
    if (uv >= 4) return;
    pc_exec_sql(cat->db, "DELETE FROM presets WHERE is_builtin = 1 AND name IN ('Misty Mountains', 'Dreamy Mystical');");

    pc_edit_params_t p;

    /* 1. Essentials — natural, cohesive, calibrated using the 23 visible Luminar Neo tools */
    pc_edit_params_default(&p);
    p.contrast = 14; p.shadows = 22; p.highlights = -24; p.sc_midtones = 16; p.vibrance = 18;
    p.ch_brilliance = 14; p.sharpen_amount = 16; p.sharpen_masking = 35;
    pc_insert_builtin(cat, "Auto Enhance", "Essentials", "auto balanced clean everyday", "Balanced one-click enhancement with guided HDR tone and Smart Contrast.", &p);

    pc_edit_params_default(&p);
    p.contrast = 26; p.sc_midtones = 24; p.sc_shadows = 16; p.structure_amount = 20; p.highlights = -22;
    p.blacks = -10; p.details_medium = 14; p.sharpen_amount = 20; p.sharpen_masking = 40;
    pc_insert_builtin(cat, "Crisp Contrast", "Essentials", "sharp punchy contrast clarity", "Clean punchy contrast with halo-free guided structure.", &p);

    pc_edit_params_default(&p);
    p.exposure = 0.28f; p.shadows = 32; p.highlights = -22; p.whites = 12; p.temperature = 6;
    p.sc_midtones = 10; p.ch_brilliance = 16; p.vibrance = 12;
    pc_insert_builtin(cat, "Clean Bright", "Essentials", "bright airy clean soft", "Brightens shadows and adds an airy, clean editorial look.", &p);

    pc_edit_params_default(&p);
    p.exposure = -0.18f; p.contrast = 22; p.shadows = -12; p.blacks = -16; p.sc_shadows = 18;
    p.vignette_amount = -20; p.saturation = -8;
    pc_insert_builtin(cat, "Deep Shadows", "Essentials", "moody dark dramatic low-key", "Richer blacks and sculpted shadows for natural depth.", &p);

    /* 2. Landscape */
    pc_edit_params_default(&p);
    p.golden_hour = 32; p.dehaze = 14; p.highlights = -28; p.shadows = 20; p.sc_highlights = 18;
    p.structure_amount = 18; p.vibrance = 16; p.details_large = 12;
    pc_insert_builtin(cat, "Golden Landscape", "Landscape", "landscape golden sunset sky warm", "Warm golden light with crisp highlights and natural texture.", &p);

    pc_edit_params_default(&p);
    p.dehaze = 24; p.highlights = -38; p.shadows = 24; p.sc_highlights = 28; p.sc_midtones = 18;
    p.hsl_lum[5] = -24; p.hsl_sat[5] = 28; p.structure_amount = 20;
    pc_insert_builtin(cat, "Epic Sky", "Landscape", "landscape sky dramatic clouds blue", "Deepens blue skies and pulls dynamic detail from clouds.", &p);

    pc_edit_params_default(&p);
    p.lut_builtin_id = PC_LUT_MOODY_FOREST; p.lut_amount = 48; p.foliage_enhancer = 18; p.foliage_hue = -18;
    p.hsl_sat[3] = -12; p.hsl_lum[3] = -12; p.structure_amount = 14; p.vignette_amount = -18; p.shadows = 14;
    pc_insert_builtin(cat, "Lush Forest", "Landscape", "landscape forest green moody nature", "Refined emerald foliage tones tailored for woodland scenes.", &p);

    /* 3. Cinematic */
    pc_edit_params_default(&p);
    p.lut_builtin_id = PC_LUT_TEAL_ORANGE; p.lut_amount = 54; p.contrast = 14; p.highlights = -24; p.sc_midtones = 14;
    p.vignette_amount = -18; p.details_medium = 10; p.grain_amount = 10;
    pc_insert_builtin(cat, "Teal & Orange", "Cinematic", "cinematic teal orange movie blockbuster", "Classic Hollywood teal shadows and warm skin highlights.", &p);

    pc_edit_params_default(&p);
    p.dramatic_amount = 36; p.dramatic_local_contrast = 42; p.dramatic_saturation = -18; p.structure_amount = 18;
    p.vignette_amount = -24; p.exposure = -0.10f;
    pc_insert_builtin(cat, "Blockbuster Drama", "Cinematic", "cinematic moody dark dramatic night", "Balanced bleach-bypass contrast for cinematic frames.", &p);

    pc_edit_params_default(&p);
    p.lut_builtin_id = PC_LUT_NORDIC_COOL; p.lut_amount = 52; p.temperature = -14; p.saturation = -12;
    p.shadows = 18; p.highlights = -20; p.grain_amount = 12; p.vignette_amount = -16;
    pc_insert_builtin(cat, "Nordic Noir", "Cinematic", "cinematic cool blue nordic moody", "Muted icy blues and crisp contrast inspired by Nordic cinema.", &p);

    pc_edit_params_default(&p);
    p.temperature = -10; p.tint = 16; p.toning_shadows_hue = 210; p.toning_shadows_sat = 32;
    p.toning_highlights_hue = 320; p.toning_highlights_sat = 26; p.glow_type = PC_GLOW_GLOW; p.glow_amount = 26;
    p.contrast = 18; p.highlights = -16;
    pc_insert_builtin(cat, "Neo Tokyo Night", "Cinematic", "cinematic night neon cyber glow", "Cyan shadows, magenta neon highlights, and dreamy night bloom.", &p);

    /* 4. Film */
    pc_edit_params_default(&p);
    p.lut_builtin_id = PC_LUT_WARM_FILM; p.lut_amount = 52; p.temperature = 8; p.shadows = 20; p.highlights = -22;
    p.grain_amount = 14; p.grain_size = 22; p.vibrance = 12;
    pc_insert_builtin(cat, "Portra Warmth", "Film", "film warm soft analog portrait skin", "Creamy highlights, natural pastel skin tones, and fine film grain.", &p);

    pc_edit_params_default(&p);
    p.saturation = 16; p.vibrance = 24; p.contrast = 20; p.hsl_lum[5] = -18; p.hsl_sat[5] = 22;
    p.blacks = -8; p.sc_midtones = 14; p.sharpen_amount = 16;
    pc_insert_builtin(cat, "Velvia Vivid", "Film", "film vivid landscape slide color", "Rich slide-film saturation and punchy tonal separation.", &p);

    pc_edit_params_default(&p);
    p.matte_amount = 42; p.matte_fade = 46; p.matte_contrast = -10; p.matte_vividness = 42;
    p.temperature = 8; p.grain_amount = 20; p.grain_size = 28;
    pc_insert_builtin(cat, "Kodak Fade", "Film", "film matte faded analog retro", "Lifted matte blacks, soft faded highlights, and tactile grain.", &p);

    pc_edit_params_default(&p);
    p.lut_builtin_id = PC_LUT_GOLDEN_SUNSET; p.lut_amount = 42; p.matte_amount = 28; p.matte_fade = 38;
    p.toning_shadows_hue = 42; p.toning_shadows_sat = 16; p.grain_amount = 24; p.grain_roughness = 60; p.vignette_amount = -20;
    pc_insert_builtin(cat, "Vintage 35mm", "Film", "film vintage retro warm grain", "Nostalgic 35mm analog aesthetic with warm tint and tactile grain.", &p);

    /* 5. Monochrome */
    pc_edit_params_default(&p);
    p.bw_enabled = 1; p.contrast = 18; p.bw_lum[0] = 14; p.bw_lum[5] = -26; p.bw_lum[3] = 10; p.grain_amount = 14;
    pc_insert_builtin(cat, "Classic Silver B&W", "Monochrome", "bw black white classic silver gelatin", "Timeless silver gelatin monochrome with balanced tonal depth.", &p);

    pc_edit_params_default(&p);
    p.bw_enabled = 1; p.lut_builtin_id = PC_LUT_MATTE_NOIR; p.lut_amount = 54; p.contrast = 28; p.blacks = -16;
    p.structure_amount = 16; p.vignette_amount = -22;
    pc_insert_builtin(cat, "High-Contrast Noir", "Monochrome", "bw noir dramatic moody high-contrast", "Bold ink blacks and crisp highlights for street & editorial drama.", &p);

    pc_edit_params_default(&p);
    p.bw_enabled = 1; p.exposure = 0.20f; p.shadows = 28; p.highlights = -22; p.matte_amount = 24; p.matte_fade = 36;
    p.grain_amount = 12;
    pc_insert_builtin(cat, "Soft Fine Art B&W", "Monochrome", "bw soft airy fine-art portrait", "Luminous low-contrast monochrome with subtle matte softness.", &p);

    pc_edit_params_default(&p);
    p.bw_enabled = 1; p.structure_amount = 34; p.structure_boost = 28; p.details_medium = 20; p.details_large = 16;
    p.contrast = 22; p.sc_midtones = 22; p.bw_lum[5] = -36;
    pc_insert_builtin(cat, "Dramatic Architecture B&W", "Monochrome", "bw architecture structure crisp sky", "Sculpted geometric textures with dark dramatic skies.", &p);

    /* 6. Portrait */
    pc_edit_params_default(&p);
    p.glow_type = PC_GLOW_SOFT_FOCUS; p.glow_amount = 18; p.glow_softness = 60; p.shadows = 22; p.highlights = -18;
    p.temperature = 6; p.vignette_amount = -12; p.vignette_inner_light = 16;
    pc_insert_builtin(cat, "Soft Glow Portrait", "Portrait", "portrait soft glow skin bright airy", "Flattering soft bloom with luminous center and warm skin.", &p);

    pc_edit_params_default(&p);
    p.golden_hour = 32; p.relight_near = 16; p.relight_warmth_near = 18;
    p.hsl_sat[1] = 8; p.hsl_lum[1] = 8;
    pc_insert_builtin(cat, "Golden Hour Skin", "Portrait", "portrait golden warm sunset skin", "Radiant sunset warmth sculpted gently onto foreground subjects.", &p);

    pc_edit_params_default(&p);
    p.contrast = 16; p.sc_midtones = 16; p.details_small = 10; p.sharpen_amount = 18; p.sharpen_masking = 45;
    p.saturation = -6; p.ch_brilliance = 14; p.vignette_amount = -16; p.vignette_inner_light = 10;
    pc_insert_builtin(cat, "Editorial Crisp", "Portrait", "portrait editorial studio crisp fashion", "Magazine-style clarity, controlled color, and subtle vignette.", &p);

    pc_exec_sql(cat->db, "PRAGMA user_version = 4;");
}

/* ============================================================================
 * Open / Close Catalog
 * ============================================================================ */

pc_status_t pc_catalog_open(const char *db_path, const char *thumb_dir, pc_catalog_t **out_cat) {
    if (!db_path || !thumb_dir || !out_cat) return PC_ERR_INVALID_ARG;
    *out_cat = NULL;

    char db_parent[1024], dummy[256];
    pc_split_path(db_path, db_parent, sizeof(db_parent), dummy, sizeof(dummy));
    pc_mkdir_p(db_parent);
    pc_mkdir_p(thumb_dir);

    pc_catalog_t *cat = (pc_catalog_t *)calloc(1, sizeof(pc_catalog_t));
    if (!cat) return PC_ERR_MEMORY;
    pc_copy_str(cat->thumb_dir, sizeof(cat->thumb_dir), thumb_dir);

    if (sqlite3_open(db_path, &cat->db) != SQLITE_OK) {
        if (cat->db) sqlite3_close(cat->db);
        free(cat);
        return PC_ERR_DB;
    }

    sqlite3_busy_timeout(cat->db, 3000);
    if (pc_init_schema(cat->db) != PC_OK) {
        sqlite3_close(cat->db);
        free(cat);
        return PC_ERR_DB;
    }
    pc_ensure_geo_columns(cat->db);
    pc_ensure_ai_columns(cat->db);
    pc_ensure_virtual_copy_columns(cat->db);
    pc_seed_builtin_presets(cat);
    *out_cat = cat;
    return PC_OK;
}

void pc_catalog_close(pc_catalog_t *cat) {
    if (!cat) return;
    if (cat->db) sqlite3_close(cat->db);
    free(cat);
}

void pc_free_records(void *ptr) {
    free(ptr);
}

/* ============================================================================
 * Import Photos & Folders
 * ============================================================================ */

static void pc_make_thumb_path_in(const char *thumb_dir, const char *src_path, char *out, size_t cap) {
    uint64_t hash = pc_fnv1a64(src_path);
    snprintf(out, cap, "%s/%016llx.jpg", thumb_dir, (unsigned long long)hash);
}

pc_status_t pc_prepare_import(const char *path,
                              const char *thumb_dir,
                              pc_exif_t *out_exif,
                              char *out_thumb_path,
                              size_t thumb_path_cap) {
    if (!path || !thumb_dir || !out_exif || !out_thumb_path || thumb_path_cap == 0) {
        return PC_ERR_INVALID_ARG;
    }
    if (!pc_is_supported_extension(path)) return PC_ERR_UNSUPPORTED;

    pc_make_thumb_path_in(thumb_dir, path, out_thumb_path, thumb_path_cap);
    /* Regenerate when the source file changed after the thumbnail was made */
    int64_t tsz = 0, tmt = 0, smt = 0;
    int need_thumb = (pc_file_stat(out_thumb_path, &tsz, &tmt) != 0 || tsz == 0 ||
                      (pc_file_stat(path, NULL, &smt) == 0 && smt > tmt));

    pc_image_t *thumb = NULL;
    pc_status_t st = PC_OK;
    if (pc_is_raw_extension(path)) {
        st = pc_raw_probe_and_thumb(path, 480, need_thumb, out_exif, need_thumb ? &thumb : NULL);
        if (st != PC_OK) return st;
    } else {
        st = pc_image_probe_exif(path, out_exif);
        if (st != PC_OK) return st;
        if (need_thumb) {
            pc_image_load_thumbnail(path, 480, &thumb);
        }
    }

    if (thumb) {
        pc_encode_jpeg_file(thumb, out_thumb_path, 86);
        if (out_exif->width <= 0 || out_exif->height <= 0) {
            out_exif->width = thumb->width;
            out_exif->height = thumb->height;
        }
        pc_image_free(thumb);
    }
    return PC_OK;
}

pc_status_t pc_catalog_upsert_prepared(pc_catalog_t *cat,
                                       const char *path,
                                       const pc_exif_t *ex,
                                       const char *thumb_path,
                                       int64_t *out_photo_id) {
    if (!cat || !path || !ex) return PC_ERR_INVALID_ARG;

    char folder[1024], filename[256];
    pc_split_path(path, folder, sizeof(folder), filename, sizeof(filename));

    const char *sql =
        "INSERT INTO photos (path, folder_path, filename, format_name, is_raw, width, height, file_size, mtime,"
        " camera_make, camera_model, lens_model, iso, exposure_time, aperture, focal_length, date_taken,"
        " thumb_path, added_at, has_gps, gps_lat, gps_lon, geo_source, geo_confidence, copy_name)"
        " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '')"
        " ON CONFLICT(path, copy_name) DO UPDATE SET"
        " width=excluded.width, height=excluded.height, file_size=excluded.file_size, mtime=excluded.mtime,"
        " format_name=excluded.format_name, camera_make=excluded.camera_make, camera_model=excluded.camera_model,"
        " lens_model=excluded.lens_model, iso=excluded.iso, exposure_time=excluded.exposure_time,"
        " aperture=excluded.aperture, focal_length=excluded.focal_length, date_taken=excluded.date_taken,"
        " thumb_path=excluded.thumb_path,"
        " has_gps=CASE WHEN excluded.has_gps=1 THEN 1 ELSE photos.has_gps END,"
        " gps_lat=CASE WHEN excluded.has_gps=1 THEN excluded.gps_lat ELSE photos.gps_lat END,"
        " gps_lon=CASE WHEN excluded.has_gps=1 THEN excluded.gps_lon ELSE photos.gps_lon END,"
        " geo_source=CASE WHEN excluded.has_gps=1 AND photos.geo_source=0 THEN 1 ELSE photos.geo_source END,"
        " geo_confidence=CASE WHEN excluded.has_gps=1 AND photos.geo_source=0 THEN 1.0 ELSE photos.geo_confidence END;";

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, folder, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, filename, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, ex->format_name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 5, ex->is_raw);
    sqlite3_bind_int(stmt, 6, ex->width);
    sqlite3_bind_int(stmt, 7, ex->height);
    sqlite3_bind_int64(stmt, 8, ex->file_size);
    sqlite3_bind_int64(stmt, 9, ex->mtime);
    sqlite3_bind_text(stmt, 10, ex->camera_make, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 11, ex->camera_model, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 12, ex->lens_model, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 13, ex->iso);
    sqlite3_bind_double(stmt, 14, ex->exposure_time);
    sqlite3_bind_double(stmt, 15, ex->aperture);
    sqlite3_bind_double(stmt, 16, ex->focal_length);
    sqlite3_bind_text(stmt, 17, ex->date_taken, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 18, thumb_path ? thumb_path : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 19, (int64_t)time(NULL));
    sqlite3_bind_int(stmt, 20, ex->has_gps ? 1 : 0);
    sqlite3_bind_double(stmt, 21, ex->has_gps ? ex->gps_lat : 0.0);
    sqlite3_bind_double(stmt, 22, ex->has_gps ? ex->gps_lon : 0.0);
    sqlite3_bind_int(stmt, 23, ex->has_gps ? 1 : 0);
    sqlite3_bind_double(stmt, 24, ex->has_gps ? 1.0 : 0.0);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) return PC_ERR_DB;

    if (out_photo_id) {
        sqlite3_stmt *qs = NULL;
        if (sqlite3_prepare_v2(cat->db, "SELECT id FROM photos WHERE path=? AND copy_name='';", -1, &qs, NULL) == SQLITE_OK) {
            sqlite3_bind_text(qs, 1, path, -1, SQLITE_TRANSIENT);
            if (sqlite3_step(qs) == SQLITE_ROW) {
                *out_photo_id = sqlite3_column_int64(qs, 0);
            }
            sqlite3_finalize(qs);
        }
    }
    return PC_OK;
}

pc_status_t pc_catalog_import_path(pc_catalog_t *cat, const char *path, int64_t *out_photo_id) {
    if (!cat || !path) return PC_ERR_INVALID_ARG;
    pc_exif_t ex;
    char thumb_path[1024];
    pc_status_t st = pc_prepare_import(path, cat->thumb_dir, &ex, thumb_path, sizeof(thumb_path));
    if (st != PC_OK) return st;
    return pc_catalog_upsert_prepared(cat, path, &ex, thumb_path, out_photo_id);
}

typedef struct {
    char **paths;
    int count;
    int cap;
} pc_path_list_t;

static void pc_collect_files(const char *dir_path, int recursive, pc_path_list_t *list) {
    DIR *d = opendir(dir_path);
    if (!d) return;

    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char full[1024];
        size_t dlen = strlen(dir_path);
        if (dlen > 0 && dir_path[dlen - 1] == '/') {
            snprintf(full, sizeof(full), "%s%s", dir_path, ent->d_name);
        } else {
            snprintf(full, sizeof(full), "%s/%s", dir_path, ent->d_name);
        }

        struct stat st;
        if (stat(full, &st) != 0) continue;
        if (S_ISDIR(st.st_mode)) {
            if (recursive) pc_collect_files(full, recursive, list);
        } else if (S_ISREG(st.st_mode) && pc_is_supported_extension(full)) {
            if (list->count >= list->cap) {
                int ncap = list->cap == 0 ? 64 : list->cap * 2;
                char **np = (char **)realloc(list->paths, (size_t)ncap * sizeof(char *));
                if (!np) break;
                list->paths = np;
                list->cap = ncap;
            }
            list->paths[list->count++] = strdup(full);
        }
    }
    closedir(d);
}

pc_status_t pc_catalog_import_folder(pc_catalog_t *cat,
                                     const char *folder_path,
                                     int recursive,
                                     pc_progress_fn progress_cb,
                                     void *user_data,
                                     int *out_imported_count) {
    if (!cat || !folder_path) return PC_ERR_INVALID_ARG;
    pc_path_list_t list = {0};
    pc_collect_files(folder_path, recursive, &list);

    int imported = 0;
    for (int i = 0; i < list.count; i++) {
        if (progress_cb) progress_cb(i + 1, list.count, list.paths[i], user_data);
        if (pc_catalog_import_path(cat, list.paths[i], NULL) == PC_OK) {
            imported++;
        }
        free(list.paths[i]);
    }
    free(list.paths);

    if (out_imported_count) *out_imported_count = imported;
    return PC_OK;
}

/* ============================================================================
 * Photo Queries & Metadata Updates
 * ============================================================================ */

static void pc_read_photo_row(sqlite3_stmt *stmt, pc_photo_record_t *r) {
    memset(r, 0, sizeof(*r));
    r->id = sqlite3_column_int64(stmt, 0);
    pc_copy_str(r->path, sizeof(r->path), (const char *)sqlite3_column_text(stmt, 1));
    pc_copy_str(r->folder_path, sizeof(r->folder_path), (const char *)sqlite3_column_text(stmt, 2));
    pc_copy_str(r->filename, sizeof(r->filename), (const char *)sqlite3_column_text(stmt, 3));
    pc_copy_str(r->format_name, sizeof(r->format_name), (const char *)sqlite3_column_text(stmt, 4));
    r->is_raw = sqlite3_column_int(stmt, 5);
    r->width = sqlite3_column_int(stmt, 6);
    r->height = sqlite3_column_int(stmt, 7);
    r->file_size = sqlite3_column_int64(stmt, 8);
    r->mtime = sqlite3_column_int64(stmt, 9);
    pc_copy_str(r->camera_make, sizeof(r->camera_make), (const char *)sqlite3_column_text(stmt, 10));
    pc_copy_str(r->camera_model, sizeof(r->camera_model), (const char *)sqlite3_column_text(stmt, 11));
    pc_copy_str(r->lens_model, sizeof(r->lens_model), (const char *)sqlite3_column_text(stmt, 12));
    r->iso = sqlite3_column_int(stmt, 13);
    r->exposure_time = sqlite3_column_double(stmt, 14);
    r->aperture = sqlite3_column_double(stmt, 15);
    r->focal_length = sqlite3_column_double(stmt, 16);
    pc_copy_str(r->date_taken, sizeof(r->date_taken), (const char *)sqlite3_column_text(stmt, 17));
    r->rating = sqlite3_column_int(stmt, 18);
    r->flag = sqlite3_column_int(stmt, 19);
    r->is_favorite = sqlite3_column_int(stmt, 20);
    r->is_edited = sqlite3_column_int(stmt, 21);
    r->active_preset_id = sqlite3_column_int64(stmt, 22);
    r->preset_amount = (float)sqlite3_column_double(stmt, 23);
    pc_copy_str(r->thumb_path, sizeof(r->thumb_path), (const char *)sqlite3_column_text(stmt, 24));
    r->added_at = sqlite3_column_int64(stmt, 25);
    r->has_gps = sqlite3_column_int(stmt, 26);
    r->gps_lat = sqlite3_column_double(stmt, 27);
    r->gps_lon = sqlite3_column_double(stmt, 28);
    r->geo_source = sqlite3_column_int(stmt, 29);
    r->geo_confidence = (float)sqlite3_column_double(stmt, 30);
    pc_copy_str(r->location_country, sizeof(r->location_country), (const char *)sqlite3_column_text(stmt, 31));
    pc_copy_str(r->location_city, sizeof(r->location_city), (const char *)sqlite3_column_text(stmt, 32));
    pc_copy_str(r->location_label, sizeof(r->location_label), (const char *)sqlite3_column_text(stmt, 33));
    r->ai_analyzed = sqlite3_column_int(stmt, 34);
    pc_copy_str(r->ai_category, sizeof(r->ai_category), (const char *)sqlite3_column_text(stmt, 35));
    pc_copy_str(r->ai_tags, sizeof(r->ai_tags), (const char *)sqlite3_column_text(stmt, 36));
    pc_copy_str(r->ai_lighting, sizeof(r->ai_lighting), (const char *)sqlite3_column_text(stmt, 37));
    r->ai_face_count = sqlite3_column_int(stmt, 38);
    r->ai_eyes_closed = sqlite3_column_int(stmt, 39);
    r->ai_sharpness = (float)sqlite3_column_double(stmt, 40);
    r->ai_aesthetic = (float)sqlite3_column_double(stmt, 41);
    pc_copy_str(r->ai_quality_bucket, sizeof(r->ai_quality_bucket), (const char *)sqlite3_column_text(stmt, 42));
    r->ai_burst_group = sqlite3_column_int(stmt, 43);
    r->ai_is_burst_best = sqlite3_column_int(stmt, 44);
    r->parent_photo_id = sqlite3_column_int64(stmt, 45);
    pc_copy_str(r->copy_name, sizeof(r->copy_name), (const char *)sqlite3_column_text(stmt, 46));
}

#define PHOTO_SELECT_COLS \
    "p.id, p.path, p.folder_path, p.filename, p.format_name, p.is_raw, p.width, p.height, p.file_size, p.mtime," \
    " p.camera_make, p.camera_model, p.lens_model, p.iso, p.exposure_time, p.aperture, p.focal_length, p.date_taken," \
    " p.rating, p.flag, p.is_favorite, p.is_edited, p.active_preset_id, p.preset_amount, p.thumb_path, p.added_at," \
    " p.has_gps, p.gps_lat, p.gps_lon, p.geo_source, p.geo_confidence, p.location_country, p.location_city, p.location_label," \
    " p.ai_analyzed, p.ai_category, p.ai_tags, p.ai_lighting, p.ai_face_count, p.ai_eyes_closed," \
    " p.ai_sharpness, p.ai_aesthetic, p.ai_quality_bucket, p.ai_burst_group, p.ai_is_burst_best," \
    " p.parent_photo_id, p.copy_name"

pc_status_t pc_catalog_query_photos(pc_catalog_t *cat,
                                    const pc_photo_query_t *q,
                                    pc_photo_record_t **out_records,
                                    int *out_count) {
    if (!cat || !out_records || !out_count) return PC_ERR_INVALID_ARG;
    *out_records = NULL;
    *out_count = 0;

    pc_photo_query_t def;
    memset(&def, 0, sizeof(def));
    def.flag_filter = -2;
    if (!q) q = &def;

    char sql[3072];
    if (q->view == PC_VIEW_ALBUM) {
        snprintf(sql, sizeof(sql),
                 "SELECT " PHOTO_SELECT_COLS " FROM photos p"
                 " INNER JOIN album_photos ap ON ap.photo_id = p.id"
                 " WHERE ap.album_id = ?1");
    } else {
        snprintf(sql, sizeof(sql), "SELECT " PHOTO_SELECT_COLS " FROM photos p WHERE 1=1");
    }

    size_t len = strlen(sql);
    if (q->view == PC_VIEW_FAVORITES) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.is_favorite = 1");
    else if (q->view == PC_VIEW_RAW) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.is_raw = 1");
    else if (q->view == PC_VIEW_EDITED) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.is_edited = 1");
    else if (q->view == PC_VIEW_PICKS) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.flag = 1");
    else if (q->view == PC_VIEW_REJECTED) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.flag = -1");
    else if (q->view == PC_VIEW_FOLDER) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.folder_path = ?2");

    if (q->min_rating > 0) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.rating >= ?3");
    if (q->flag_filter >= -1 && q->flag_filter <= 1) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.flag = ?4");
    if (q->raw_only) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.is_raw = 1");
    if (q->edited_only) len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.is_edited = 1");
    if (q->search[0] != '\0') {
        len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                                " AND (p.filename LIKE ?5 OR p.camera_model LIKE ?5 OR p.lens_model LIKE ?5"
                                " OR p.format_name LIKE ?5 OR p.location_label LIKE ?5"
                                " OR p.ai_category LIKE ?5 OR p.ai_tags LIKE ?5"
                                " OR p.ai_lighting LIKE ?5 OR p.ai_quality_bucket LIKE ?5)");
    }
    if (q->location_filter[0] != '\0') {
        len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.location_label = ?6");
    }
    if (q->trip_start_date[0] != '\0' && q->trip_end_date[0] != '\0') {
        len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND substr(p.date_taken, 1, 10) BETWEEN ?7 AND ?8");
    }
    if (q->ai_category_filter[0] != '\0') {
        len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_category = ?9");
    }
    if (q->ai_lighting_filter[0] != '\0') {
        len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_lighting = ?10");
    }

    int dup_order = 0;
    if (q->ai_quality_filter[0] != '\0') {
        if (strcmp(q->ai_quality_filter, "Best") == 0) {
            len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_quality_bucket = 'Best'");
        } else if (strcmp(q->ai_quality_filter, "Blurry") == 0) {
            len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_quality_bucket = 'Blurry'");
        } else if (strcmp(q->ai_quality_filter, "Blinked") == 0) {
            len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_eyes_closed = 1");
        } else if (strcmp(q->ai_quality_filter, "Duplicates") == 0) {
            len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_burst_group > 0");
            dup_order = 1;
        } else if (strcmp(q->ai_quality_filter, "BestInBurst") == 0) {
            len += (size_t)snprintf(sql + len, sizeof(sql) - len, " AND p.ai_burst_group > 0 AND p.ai_is_burst_best = 1");
        }
    }

    if (q->view == PC_VIEW_RECENT) {
        /* The 40 newest imports, whatever order they are then shown in */
        len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                                " AND p.id IN (SELECT id FROM photos ORDER BY added_at DESC, id DESC LIMIT 40)");
    }

    if (dup_order) {
        len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                                " ORDER BY p.ai_burst_group ASC, p.ai_is_burst_best DESC, p.ai_aesthetic DESC, p.id DESC");
    } else {
        const char *dir = q->sort_desc ? "DESC" : "ASC";
        switch (q->sort_field) {
            case PC_SORT_DATE_TAKEN:
                len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                    " ORDER BY CASE WHEN p.date_taken='' THEN 1 ELSE 0 END ASC,"
                    " p.date_taken %s, p.filename COLLATE NOCASE %s, p.id %s",
                    dir, dir, dir);
                break;
            case PC_SORT_NAME:
                len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                    " ORDER BY p.filename COLLATE NOCASE %s, p.date_taken %s, p.id %s",
                    dir, dir, dir);
                break;
            case PC_SORT_RATING:
                len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                    " ORDER BY p.rating %s, CASE WHEN p.date_taken='' THEN 1 ELSE 0 END ASC,"
                    " p.date_taken DESC, p.filename COLLATE NOCASE ASC, p.id DESC",
                    dir);
                break;
            case PC_SORT_SIZE:
                len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                    " ORDER BY p.file_size %s, p.filename COLLATE NOCASE ASC, p.id %s",
                    dir, dir);
                break;
            default: /* PC_SORT_ADDED */
                len += (size_t)snprintf(sql + len, sizeof(sql) - len,
                    " ORDER BY p.added_at %s, CASE WHEN p.date_taken='' THEN 1 ELSE 0 END ASC,"
                    " p.date_taken %s, p.filename COLLATE NOCASE %s, p.id %s",
                    dir, dir, dir, dir);
                break;
        }
    }
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    if (q->view == PC_VIEW_ALBUM) sqlite3_bind_int64(stmt, 1, q->album_id);
    if (q->view == PC_VIEW_FOLDER) sqlite3_bind_text(stmt, 2, q->folder_path, -1, SQLITE_TRANSIENT);
    if (q->min_rating > 0) sqlite3_bind_int(stmt, 3, q->min_rating);
    if (q->flag_filter >= -1 && q->flag_filter <= 1) sqlite3_bind_int(stmt, 4, q->flag_filter);
    char like_pat[300];
    if (q->search[0] != '\0') {
        snprintf(like_pat, sizeof(like_pat), "%%%s%%", q->search);
        sqlite3_bind_text(stmt, 5, like_pat, -1, SQLITE_TRANSIENT);
    }
    if (q->location_filter[0] != '\0') {
        sqlite3_bind_text(stmt, 6, q->location_filter, -1, SQLITE_TRANSIENT);
    }
    if (q->trip_start_date[0] != '\0' && q->trip_end_date[0] != '\0') {
        sqlite3_bind_text(stmt, 7, q->trip_start_date, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(stmt, 8, q->trip_end_date, -1, SQLITE_TRANSIENT);
    }
    if (q->ai_category_filter[0] != '\0') {
        sqlite3_bind_text(stmt, 9, q->ai_category_filter, -1, SQLITE_TRANSIENT);
    }
    if (q->ai_lighting_filter[0] != '\0') {
        sqlite3_bind_text(stmt, 10, q->ai_lighting_filter, -1, SQLITE_TRANSIENT);
    }

    pc_photo_record_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 32 : cap * 2;
            pc_photo_record_t *na = (pc_photo_record_t *)realloc(arr, (size_t)ncap * sizeof(pc_photo_record_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na;
            cap = ncap;
        }
        pc_read_photo_row(stmt, &arr[count++]);
    }
    sqlite3_finalize(stmt);

    *out_records = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_get_photo(pc_catalog_t *cat, int64_t photo_id, pc_photo_record_t *out_record) {
    if (!cat || !out_record) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    const char *sql = "SELECT " PHOTO_SELECT_COLS " FROM photos p WHERE p.id = ?;";
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, photo_id);
    pc_status_t st = PC_ERR_IO;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        pc_read_photo_row(stmt, out_record);
        st = PC_OK;
    }
    sqlite3_finalize(stmt);
    return st;
}

static pc_status_t pc_update_photo_int(pc_catalog_t *cat, const char *sql, int64_t id, int val) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int(stmt, 1, val);
    sqlite3_bind_int64(stmt, 2, id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_remove_photo(pc_catalog_t *cat, int64_t photo_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "DELETE FROM photos WHERE id=?;", -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_set_rating(pc_catalog_t *cat, int64_t photo_id, int rating) {
    return pc_update_photo_int(cat, "UPDATE photos SET rating=? WHERE id=?;", photo_id, pc_clampi(rating, 0, 5));
}

pc_status_t pc_catalog_set_flag(pc_catalog_t *cat, int64_t photo_id, int flag) {
    return pc_update_photo_int(cat, "UPDATE photos SET flag=? WHERE id=?;", photo_id, pc_clampi(flag, -1, 1));
}

pc_status_t pc_catalog_set_favorite(pc_catalog_t *cat, int64_t photo_id, int is_favorite) {
    return pc_update_photo_int(cat, "UPDATE photos SET is_favorite=? WHERE id=?;", photo_id, is_favorite ? 1 : 0);
}

pc_status_t pc_catalog_save_edits(pc_catalog_t *cat,
                                  int64_t photo_id,
                                  const pc_edit_params_t *params,
                                  int64_t active_preset_id,
                                  float preset_amount) {
    if (!cat || !params) return PC_ERR_INVALID_ARG;
    char *json = NULL;
    pc_status_t st = pc_edit_params_to_json(params, &json);
    if (st != PC_OK) return st;

    int edited = pc_edit_params_is_identity(params) ? 0 : 1;
    const char *sql =
        "UPDATE photos SET edits_json=?, is_edited=?, active_preset_id=?, preset_amount=? WHERE id=?;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pc_free_string(json);
        return PC_ERR_DB;
    }
    sqlite3_bind_text(stmt, 1, json, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 2, edited);
    sqlite3_bind_int64(stmt, 3, active_preset_id);
    sqlite3_bind_double(stmt, 4, (double)pc_clampf(preset_amount, 0.0f, 1.0f));
    sqlite3_bind_int64(stmt, 5, photo_id);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pc_free_string(json);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_load_edits(pc_catalog_t *cat,
                                  int64_t photo_id,
                                  pc_edit_params_t *out_params,
                                  int64_t *out_preset_id,
                                  float *out_preset_amount) {
    if (!cat || !out_params) return PC_ERR_INVALID_ARG;
    pc_edit_params_default(out_params);
    if (out_preset_id) *out_preset_id = 0;
    if (out_preset_amount) *out_preset_amount = 1.0f;

    const char *sql = "SELECT edits_json, active_preset_id, preset_amount FROM photos WHERE id=?;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, photo_id);

    pc_status_t st = PC_ERR_IO;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *json = (const char *)sqlite3_column_text(stmt, 0);
        if (json && json[0] != '\0') {
            pc_edit_params_from_json(json, out_params);
        }
        if (out_preset_id) *out_preset_id = sqlite3_column_int64(stmt, 1);
        if (out_preset_amount) *out_preset_amount = (float)sqlite3_column_double(stmt, 2);
        st = PC_OK;
    }
    sqlite3_finalize(stmt);
    return st;
}

/* ============================================================================
 * Folders, Albums & Sidebar Counts
 * ============================================================================ */

pc_status_t pc_catalog_list_folders(pc_catalog_t *cat, pc_folder_record_t **out_folders, int *out_count) {
    if (!cat || !out_folders || !out_count) return PC_ERR_INVALID_ARG;
    *out_folders = NULL;
    *out_count = 0;

    const char *sql = "SELECT folder_path, COUNT(*) FROM photos GROUP BY folder_path ORDER BY folder_path COLLATE NOCASE;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    pc_folder_record_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 16 : cap * 2;
            pc_folder_record_t *na = (pc_folder_record_t *)realloc(arr, (size_t)ncap * sizeof(pc_folder_record_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na; cap = ncap;
        }
        const char *fp = (const char *)sqlite3_column_text(stmt, 0);
        pc_copy_str(arr[count].path, sizeof(arr[count].path), fp);
        pc_basename_only(fp ? fp : "", arr[count].name, sizeof(arr[count].name));
        arr[count].photo_count = sqlite3_column_int(stmt, 1);
        count++;
    }
    sqlite3_finalize(stmt);
    *out_folders = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_list_albums(pc_catalog_t *cat, pc_album_record_t **out_albums, int *out_count) {
    if (!cat || !out_albums || !out_count) return PC_ERR_INVALID_ARG;
    *out_albums = NULL;
    *out_count = 0;

    const char *sql =
        "SELECT a.id, a.name, a.created_at, COUNT(ap.photo_id)"
        " FROM albums a LEFT JOIN album_photos ap ON ap.album_id = a.id"
        " GROUP BY a.id ORDER BY a.name COLLATE NOCASE;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    pc_album_record_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 16 : cap * 2;
            pc_album_record_t *na = (pc_album_record_t *)realloc(arr, (size_t)ncap * sizeof(pc_album_record_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na; cap = ncap;
        }
        arr[count].id = sqlite3_column_int64(stmt, 0);
        pc_copy_str(arr[count].name, sizeof(arr[count].name), (const char *)sqlite3_column_text(stmt, 1));
        arr[count].created_at = sqlite3_column_int64(stmt, 2);
        arr[count].photo_count = sqlite3_column_int(stmt, 3);
        count++;
    }
    sqlite3_finalize(stmt);
    *out_albums = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_create_album(pc_catalog_t *cat, const char *name, int64_t *out_album_id) {
    if (!cat || !name || name[0] == '\0') return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "INSERT INTO albums (name, created_at) VALUES (?, ?);", -1, &stmt, NULL) != SQLITE_OK) {
        return PC_ERR_DB;
    }
    sqlite3_bind_text(stmt, 1, name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 2, (int64_t)time(NULL));
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) return PC_ERR_DB;
    if (out_album_id) *out_album_id = sqlite3_last_insert_rowid(cat->db);
    return PC_OK;
}

pc_status_t pc_catalog_rename_album(pc_catalog_t *cat, int64_t album_id, const char *new_name) {
    if (!cat || !new_name || new_name[0] == '\0') return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "UPDATE albums SET name=? WHERE id=?;", -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_text(stmt, 1, new_name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 2, album_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_delete_album(pc_catalog_t *cat, int64_t album_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "DELETE FROM albums WHERE id=?;", -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, album_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_add_photo_to_album(pc_catalog_t *cat, int64_t album_id, int64_t photo_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "INSERT OR IGNORE INTO album_photos (album_id, photo_id) VALUES (?, ?);", -1, &stmt, NULL) != SQLITE_OK) {
        return PC_ERR_DB;
    }
    sqlite3_bind_int64(stmt, 1, album_id);
    sqlite3_bind_int64(stmt, 2, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_remove_photo_from_album(pc_catalog_t *cat, int64_t album_id, int64_t photo_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "DELETE FROM album_photos WHERE album_id=? AND photo_id=?;", -1, &stmt, NULL) != SQLITE_OK) {
        return PC_ERR_DB;
    }
    sqlite3_bind_int64(stmt, 1, album_id);
    sqlite3_bind_int64(stmt, 2, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

static int pc_query_scalar_int(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    int val = 0;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) val = sqlite3_column_int(stmt, 0);
        sqlite3_finalize(stmt);
    }
    return val;
}

pc_status_t pc_catalog_get_counts(pc_catalog_t *cat,
                                  int *out_all,
                                  int *out_recent,
                                  int *out_favorites,
                                  int *out_raw,
                                  int *out_edited,
                                  int *out_picks,
                                  int *out_rejected) {
    if (!cat) return PC_ERR_INVALID_ARG;
    int total = pc_query_scalar_int(cat->db, "SELECT COUNT(*) FROM photos;");
    if (out_all) *out_all = total;
    if (out_recent) *out_recent = total < 40 ? total : 40;
    if (out_favorites) *out_favorites = pc_query_scalar_int(cat->db, "SELECT COUNT(*) FROM photos WHERE is_favorite=1;");
    if (out_raw) *out_raw = pc_query_scalar_int(cat->db, "SELECT COUNT(*) FROM photos WHERE is_raw=1;");
    if (out_edited) *out_edited = pc_query_scalar_int(cat->db, "SELECT COUNT(*) FROM photos WHERE is_edited=1;");
    if (out_picks) *out_picks = pc_query_scalar_int(cat->db, "SELECT COUNT(*) FROM photos WHERE flag=1;");
    if (out_rejected) *out_rejected = pc_query_scalar_int(cat->db, "SELECT COUNT(*) FROM photos WHERE flag=-1;");
    return PC_OK;
}

/* ============================================================================
 * Presets CRUD & .pcpreset File Import/Export
 * ============================================================================ */

pc_status_t pc_catalog_list_presets(pc_catalog_t *cat, pc_preset_record_t **out_presets, int *out_count) {
    if (!cat || !out_presets || !out_count) return PC_ERR_INVALID_ARG;
    *out_presets = NULL;
    *out_count = 0;

    const char *sql =
        "SELECT id, name, category, tags, description, is_builtin, is_favorite, edits_json, created_at"
        " FROM presets ORDER BY is_builtin DESC, category COLLATE NOCASE, name COLLATE NOCASE;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    pc_preset_record_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 32 : cap * 2;
            pc_preset_record_t *na = (pc_preset_record_t *)realloc(arr, (size_t)ncap * sizeof(pc_preset_record_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na; cap = ncap;
        }
        pc_preset_record_t *pr = &arr[count++];
        memset(pr, 0, sizeof(*pr));
        pr->id = sqlite3_column_int64(stmt, 0);
        pc_copy_str(pr->name, sizeof(pr->name), (const char *)sqlite3_column_text(stmt, 1));
        pc_copy_str(pr->category, sizeof(pr->category), (const char *)sqlite3_column_text(stmt, 2));
        pc_copy_str(pr->tags, sizeof(pr->tags), (const char *)sqlite3_column_text(stmt, 3));
        pc_copy_str(pr->description, sizeof(pr->description), (const char *)sqlite3_column_text(stmt, 4));
        pr->is_builtin = sqlite3_column_int(stmt, 5);
        pr->is_favorite = sqlite3_column_int(stmt, 6);
        const char *ej = (const char *)sqlite3_column_text(stmt, 7);
        pc_edit_params_default(&pr->params);
        if (ej && ej[0] != '\0') pc_edit_params_from_json(ej, &pr->params);
        pr->created_at = sqlite3_column_int64(stmt, 8);
    }
    sqlite3_finalize(stmt);
    *out_presets = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_save_preset(pc_catalog_t *cat,
                                   const char *name,
                                   const char *category,
                                   const char *tags,
                                   const char *description,
                                   const pc_edit_params_t *params,
                                   int64_t *out_preset_id) {
    if (!cat || !name || !params) return PC_ERR_INVALID_ARG;
    char *json = NULL;
    pc_status_t st = pc_edit_params_to_json(params, &json);
    if (st != PC_OK) return st;

    const char *sql =
        "INSERT INTO presets (name, category, tags, description, is_builtin, is_favorite, edits_json, created_at)"
        " VALUES (?, ?, ?, ?, 0, 0, ?, ?);";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pc_free_string(json);
        return PC_ERR_DB;
    }
    sqlite3_bind_text(stmt, 1, name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, (category && category[0]) ? category : "Custom", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, tags ? tags : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, description ? description : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, json, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 6, (int64_t)time(NULL));
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pc_free_string(json);
    if (rc != SQLITE_DONE) return PC_ERR_DB;
    if (out_preset_id) *out_preset_id = sqlite3_last_insert_rowid(cat->db);
    return PC_OK;
}

pc_status_t pc_catalog_update_preset(pc_catalog_t *cat,
                                     int64_t preset_id,
                                     const char *name,
                                     const char *category,
                                     const char *tags,
                                     const char *description,
                                     const pc_edit_params_t *params) {
    if (!cat || !name || !params) return PC_ERR_INVALID_ARG;
    char *json = NULL;
    pc_status_t st = pc_edit_params_to_json(params, &json);
    if (st != PC_OK) return st;

    const char *sql =
        "UPDATE presets SET name=?, category=?, tags=?, description=?, edits_json=? WHERE id=? AND is_builtin=0;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pc_free_string(json);
        return PC_ERR_DB;
    }
    sqlite3_bind_text(stmt, 1, name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, (category && category[0]) ? category : "Custom", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, tags ? tags : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, description ? description : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, json, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 6, preset_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pc_free_string(json);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_delete_preset(pc_catalog_t *cat, int64_t preset_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "DELETE FROM presets WHERE id=? AND is_builtin=0;", -1, &stmt, NULL) != SQLITE_OK) {
        return PC_ERR_DB;
    }
    sqlite3_bind_int64(stmt, 1, preset_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_set_preset_favorite(pc_catalog_t *cat, int64_t preset_id, int is_favorite) {
    return pc_update_photo_int(cat, "UPDATE presets SET is_favorite=? WHERE id=?;", preset_id, is_favorite ? 1 : 0);
}

/* ============================================================================
 * Snapshots / Virtual Looks CRUD
 * ============================================================================ */

pc_status_t pc_catalog_list_snapshots(pc_catalog_t *cat, int64_t photo_id,
                                      pc_snapshot_record_t **out_snaps, int *out_count) {
    if (!cat || !out_snaps || !out_count) return PC_ERR_INVALID_ARG;
    *out_snaps = NULL;
    *out_count = 0;

    const char *sql =
        "SELECT id, photo_id, name, edits_json, created_at"
        " FROM snapshots WHERE photo_id=? ORDER BY created_at DESC, id DESC;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, photo_id);

    pc_snapshot_record_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 16 : cap * 2;
            pc_snapshot_record_t *na = (pc_snapshot_record_t *)realloc(arr, (size_t)ncap * sizeof(pc_snapshot_record_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na; cap = ncap;
        }
        pc_snapshot_record_t *sn = &arr[count++];
        memset(sn, 0, sizeof(*sn));
        sn->id = sqlite3_column_int64(stmt, 0);
        sn->photo_id = sqlite3_column_int64(stmt, 1);
        pc_copy_str(sn->name, sizeof(sn->name), (const char *)sqlite3_column_text(stmt, 2));
        const char *ej = (const char *)sqlite3_column_text(stmt, 3);
        pc_edit_params_default(&sn->params);
        if (ej && ej[0] != '\0') pc_edit_params_from_json(ej, &sn->params);
        sn->created_at = sqlite3_column_int64(stmt, 4);
    }
    sqlite3_finalize(stmt);
    *out_snaps = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_create_snapshot(pc_catalog_t *cat, int64_t photo_id,
                                       const char *name, const pc_edit_params_t *params,
                                       int64_t *out_id) {
    if (!cat || !name || !params) return PC_ERR_INVALID_ARG;
    char *json = NULL;
    pc_status_t st = pc_edit_params_to_json(params, &json);
    if (st != PC_OK) return st;

    const char *sql =
        "INSERT INTO snapshots (photo_id, name, edits_json, created_at) VALUES (?, ?, ?, ?);";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pc_free_string(json);
        return PC_ERR_DB;
    }
    sqlite3_bind_int64(stmt, 1, photo_id);
    sqlite3_bind_text(stmt, 2, name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 4, (int64_t)time(NULL));
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pc_free_string(json);
    if (rc != SQLITE_DONE) return PC_ERR_DB;
    if (out_id) *out_id = sqlite3_last_insert_rowid(cat->db);
    return PC_OK;
}

pc_status_t pc_catalog_delete_snapshot(pc_catalog_t *cat, int64_t snapshot_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "DELETE FROM snapshots WHERE id=?;", -1, &stmt, NULL) != SQLITE_OK) {
        return PC_ERR_DB;
    }
    sqlite3_bind_int64(stmt, 1, snapshot_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

/* ============================================================================
 * Locations, Trips & Reverse-Geocode Cache
 * ============================================================================ */

static void pc_geo_cell_key(double lat, double lon, char out[32]) {
    int clat = (int)llround(lat * 20.0); /* 0.05 deg ~ 5.5 km grid */
    int clon = (int)llround(lon * 20.0);
    snprintf(out, 32, "%d_%d", clat, clon);
}

pc_status_t pc_catalog_set_photo_location(pc_catalog_t *cat, int64_t photo_id,
                                          double lat, double lon, int geo_source, float confidence,
                                          const char *country, const char *city, const char *label) {
    if (!cat) return PC_ERR_INVALID_ARG;
    const char *sql =
        "UPDATE photos SET has_gps=1, gps_lat=?, gps_lon=?, geo_source=?, geo_confidence=?,"
        " location_country=?, location_city=?, location_label=? WHERE id=?;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_double(stmt, 1, lat);
    sqlite3_bind_double(stmt, 2, lon);
    sqlite3_bind_int(stmt, 3, geo_source);
    sqlite3_bind_double(stmt, 4, (double)pc_clampf(confidence, 0.0f, 1.0f));
    sqlite3_bind_text(stmt, 5, country ? country : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 6, city ? city : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 7, label ? label : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 8, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_clear_photo_location(pc_catalog_t *cat, int64_t photo_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    const char *sql =
        "UPDATE photos SET has_gps=0, gps_lat=0, gps_lon=0, geo_source=0, geo_confidence=0,"
        " location_country='', location_city='', location_label='' WHERE id=?;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_list_locations(pc_catalog_t *cat, pc_location_group_t **out_locs, int *out_count) {
    if (!cat || !out_locs || !out_count) return PC_ERR_INVALID_ARG;
    *out_locs = NULL;
    *out_count = 0;

    const char *sql =
        "SELECT location_label, location_country, location_city, AVG(gps_lat), AVG(gps_lon),"
        " COUNT(*), SUM(CASE WHEN geo_source=2 THEN 1 ELSE 0 END)"
        " FROM photos WHERE location_label != ''"
        " GROUP BY location_label ORDER BY COUNT(*) DESC, location_label COLLATE NOCASE;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    pc_location_group_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 16 : cap * 2;
            pc_location_group_t *na = (pc_location_group_t *)realloc(arr, (size_t)ncap * sizeof(pc_location_group_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na; cap = ncap;
        }
        pc_location_group_t *g = &arr[count++];
        memset(g, 0, sizeof(*g));
        pc_copy_str(g->label, sizeof(g->label), (const char *)sqlite3_column_text(stmt, 0));
        pc_copy_str(g->country, sizeof(g->country), (const char *)sqlite3_column_text(stmt, 1));
        pc_copy_str(g->city, sizeof(g->city), (const char *)sqlite3_column_text(stmt, 2));
        g->lat = sqlite3_column_double(stmt, 3);
        g->lon = sqlite3_column_double(stmt, 4);
        g->count = sqlite3_column_int(stmt, 5);
        g->ai_count = sqlite3_column_int(stmt, 6);
    }
    sqlite3_finalize(stmt);
    *out_locs = arr;
    *out_count = count;
    return PC_OK;
}

static int64_t pc_parse_date_days(const char *ymd) {
    if (!ymd || strlen(ymd) < 10) return -1;
    int y = 0, m = 0, d = 0;
    if (sscanf(ymd, "%4d-%2d-%2d", &y, &m, &d) != 3) return -1;
    struct tm tmb;
    memset(&tmb, 0, sizeof(tmb));
    tmb.tm_year = y - 1900;
    tmb.tm_mon = m - 1;
    tmb.tm_mday = d;
    time_t t = mktime(&tmb);
    if (t == (time_t)-1) return -1;
    return (int64_t)(t / 86400);
}

pc_status_t pc_catalog_list_trips(pc_catalog_t *cat, pc_trip_group_t **out_trips, int *out_count) {
    if (!cat || !out_trips || !out_count) return PC_ERR_INVALID_ARG;
    *out_trips = NULL;
    *out_count = 0;

    const char *sql =
        "SELECT location_label, substr(date_taken, 1, 10) AS d, gps_lat, gps_lon"
        " FROM photos WHERE location_label != '' AND length(date_taken) >= 10"
        " ORDER BY location_label COLLATE NOCASE, d ASC;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    pc_trip_group_t *arr = NULL;
    int count = 0, cap = 0;
    int64_t prev_days = -100;

    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *loc = (const char *)sqlite3_column_text(stmt, 0);
        const char *day = (const char *)sqlite3_column_text(stmt, 1);
        double lat = sqlite3_column_double(stmt, 2);
        double lon = sqlite3_column_double(stmt, 3);
        if (!loc || !day) continue;
        int64_t cur_days = pc_parse_date_days(day);
        if (cur_days < 0) continue;

        int merge = (count > 0 && strcmp(arr[count - 1].location_label, loc) == 0 && (cur_days - prev_days) <= 3);
        if (merge) {
            pc_trip_group_t *t = &arr[count - 1];
            double n = (double)t->count;
            t->lat = (t->lat * n + lat) / (n + 1.0);
            t->lon = (t->lon * n + lon) / (n + 1.0);
            pc_copy_str(t->end_date, sizeof(t->end_date), day);
            t->count++;
        } else {
            if (count >= cap) {
                int ncap = cap == 0 ? 16 : cap * 2;
                pc_trip_group_t *na = (pc_trip_group_t *)realloc(arr, (size_t)ncap * sizeof(pc_trip_group_t));
                if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
                arr = na; cap = ncap;
            }
            pc_trip_group_t *t = &arr[count++];
            memset(t, 0, sizeof(*t));
            pc_copy_str(t->location_label, sizeof(t->location_label), loc);
            pc_copy_str(t->start_date, sizeof(t->start_date), day);
            pc_copy_str(t->end_date, sizeof(t->end_date), day);
            t->lat = lat;
            t->lon = lon;
            t->count = 1;
        }
        prev_days = cur_days;
    }
    sqlite3_finalize(stmt);

    for (int i = 0; i < count; i++) {
        pc_trip_group_t *t = &arr[i];
        if (strcmp(t->start_date, t->end_date) == 0) {
            snprintf(t->title, sizeof(t->title), "%s · %s", t->location_label, t->start_date);
        } else {
            snprintf(t->title, sizeof(t->title), "%s · %s–%s", t->location_label, t->start_date + 5, t->end_date + 5);
        }
    }

    *out_trips = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_geo_cache_get(pc_catalog_t *cat, double lat, double lon,
                                     char *out_country, size_t ccap,
                                     char *out_city, size_t cicap,
                                     char *out_label, size_t lcap) {
    if (!cat) return PC_ERR_INVALID_ARG;
    char key[32];
    pc_geo_cell_key(lat, lon, key);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "SELECT country, city, label FROM geo_cache WHERE cell_key=?;", -1, &stmt, NULL) != SQLITE_OK) {
        return PC_ERR_DB;
    }
    sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT);
    pc_status_t st = PC_ERR_IO;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        if (out_country && ccap > 0) pc_copy_str(out_country, ccap, (const char *)sqlite3_column_text(stmt, 0));
        if (out_city && cicap > 0) pc_copy_str(out_city, cicap, (const char *)sqlite3_column_text(stmt, 1));
        if (out_label && lcap > 0) pc_copy_str(out_label, lcap, (const char *)sqlite3_column_text(stmt, 2));
        st = PC_OK;
    }
    sqlite3_finalize(stmt);
    return st;
}

/* ============================================================================
 * Few-Shot CLIP Geolocation Prototypes
 * ============================================================================ */

pc_status_t pc_catalog_geo_proto_add(pc_catalog_t *cat, const float embed768[768],
                                     double lat, double lon,
                                     const char *country, const char *city, const char *label) {
    if (!cat || !embed768 || !label || !label[0]) return PC_ERR_INVALID_ARG;
    const char *sql =
        "INSERT INTO geo_prototypes (embed, lat, lon, country, city, label, created_at)"
        " VALUES (?, ?, ?, ?, ?, ?, ?);";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_blob(stmt, 1, embed768, 768 * (int)sizeof(float), SQLITE_TRANSIENT);
    sqlite3_bind_double(stmt, 2, lat);
    sqlite3_bind_double(stmt, 3, lon);
    sqlite3_bind_text(stmt, 4, country ? country : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, city ? city : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 6, label, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 7, (int64_t)time(NULL));
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_geo_proto_match(pc_catalog_t *cat, const float embed768[768],
                                       float min_cosine, pc_geo_proto_match_t *out_match) {
    if (!cat || !embed768 || !out_match) return PC_ERR_INVALID_ARG;
    memset(out_match, 0, sizeof(*out_match));

    double qn2 = 0.0;
    for (int i = 0; i < 768; i++) qn2 += (double)embed768[i] * (double)embed768[i];
    if (qn2 < 1e-12) return PC_OK;
    float qinv = (float)(1.0 / sqrt(qn2));

    const char *sql = "SELECT embed, lat, lon, country, city, label FROM geo_prototypes;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    float best_sim = -2.0f;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        int bytes = sqlite3_column_bytes(stmt, 0);
        const float *vec = (const float *)sqlite3_column_blob(stmt, 0);
        if (!vec || bytes != 768 * (int)sizeof(float)) continue;

        double dot = 0.0, vn2 = 0.0;
        for (int i = 0; i < 768; i++) {
            double q = (double)(embed768[i] * qinv);
            double v = (double)vec[i];
            dot += q * v;
            vn2 += v * v;
        }
        if (vn2 < 1e-12) continue;
        float sim = (float)(dot / sqrt(vn2));
        if (sim > best_sim) {
            best_sim = sim;
            out_match->similarity = sim;
            out_match->lat = sqlite3_column_double(stmt, 1);
            out_match->lon = sqlite3_column_double(stmt, 2);
            pc_copy_str(out_match->country, sizeof(out_match->country), (const char *)sqlite3_column_text(stmt, 3));
            pc_copy_str(out_match->city, sizeof(out_match->city), (const char *)sqlite3_column_text(stmt, 4));
            pc_copy_str(out_match->label, sizeof(out_match->label), (const char *)sqlite3_column_text(stmt, 5));
        }
    }
    sqlite3_finalize(stmt);

    if (best_sim >= min_cosine) {
        out_match->found = 1;
    } else {
        memset(out_match, 0, sizeof(*out_match));
    }
    return PC_OK;
}

int pc_catalog_geo_proto_count(pc_catalog_t *cat) {
    if (!cat) return 0;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, "SELECT COUNT(*) FROM geo_prototypes;", -1, &stmt, NULL) != SQLITE_OK) return 0;
    int cnt = 0;
    if (sqlite3_step(stmt) == SQLITE_ROW) cnt = sqlite3_column_int(stmt, 0);
    sqlite3_finalize(stmt);
    return cnt;
}

pc_status_t pc_catalog_geo_proto_clear(pc_catalog_t *cat) {
    if (!cat) return PC_ERR_INVALID_ARG;
    return pc_exec_sql(cat->db, "DELETE FROM geo_prototypes;");
}

pc_status_t pc_catalog_geo_cache_put(pc_catalog_t *cat, double lat, double lon,
                                     const char *country, const char *city, const char *label) {
    if (!cat || !label) return PC_ERR_INVALID_ARG;
    char key[32];
    pc_geo_cell_key(lat, lon, key);
    const char *sql =
        "INSERT INTO geo_cache (cell_key, lat, lon, country, city, label) VALUES (?, ?, ?, ?, ?, ?)"
        " ON CONFLICT(cell_key) DO UPDATE SET country=excluded.country, city=excluded.city, label=excluded.label;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT);
    sqlite3_bind_double(stmt, 2, lat);
    sqlite3_bind_double(stmt, 3, lon);
    sqlite3_bind_text(stmt, 4, country ? country : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, city ? city : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 6, label, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_preset_export_file(const pc_preset_record_t *preset, const char *dst_path) {
    if (!preset || !dst_path) return PC_ERR_INVALID_ARG;
    char *json = NULL;
    pc_status_t st = pc_preset_json_serialize(preset, &json);
    if (st != PC_OK) return st;

    FILE *fp = fopen(dst_path, "wb");
    if (!fp) {
        pc_free_string(json);
        return PC_ERR_IO;
    }
    size_t len = strlen(json);
    size_t wr = fwrite(json, 1, len, fp);
    fclose(fp);
    pc_free_string(json);
    return (wr == len) ? PC_OK : PC_ERR_IO;
}

pc_status_t pc_preset_import_file(const char *src_path, pc_preset_record_t *out_preset) {
    if (!src_path || !out_preset) return PC_ERR_INVALID_ARG;
    FILE *fp = fopen(src_path, "rb");
    if (!fp) return PC_ERR_IO;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz <= 0 || sz > 2 * 1024 * 1024) { fclose(fp); return PC_ERR_DECODE; }
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(fp); return PC_ERR_MEMORY; }
    size_t rd = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    buf[rd] = '\0';
    pc_status_t st = pc_preset_json_parse(buf, out_preset);
    free(buf);
    return st;
}

/* ============================================================================
 * AI Auto-Cataloging Metadata & Smart Queries
 * ============================================================================ */

pc_status_t pc_catalog_set_photo_ai(pc_catalog_t *cat, int64_t photo_id, const pc_photo_ai_t *ai) {
    if (!cat || !ai) return PC_ERR_INVALID_ARG;
    const char *sql =
        "UPDATE photos SET ai_analyzed=?, ai_category=?, ai_tags=?, ai_lighting=?,"
        " ai_face_count=?, ai_eyes_closed=?, ai_sharpness=?, ai_aesthetic=?,"
        " ai_quality_bucket=?, ai_burst_group=?, ai_is_burst_best=? WHERE id=?;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int(stmt, 1, ai->analyzed ? 1 : 0);
    sqlite3_bind_text(stmt, 2, ai->category, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, ai->tags, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, ai->lighting, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 5, ai->face_count);
    sqlite3_bind_int(stmt, 6, ai->eyes_closed ? 1 : 0);
    sqlite3_bind_double(stmt, 7, (double)pc_clampf(ai->sharpness, 0.0f, 1.0f));
    sqlite3_bind_double(stmt, 8, (double)pc_clampf(ai->aesthetic, 0.0f, 1.0f));
    sqlite3_bind_text(stmt, 9, ai->quality_bucket, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 10, ai->burst_group > 0 ? ai->burst_group : 0);
    sqlite3_bind_int(stmt, 11, ai->is_burst_best ? 1 : 0);
    sqlite3_bind_int64(stmt, 12, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_clear_photo_ai(pc_catalog_t *cat, int64_t photo_id) {
    if (!cat) return PC_ERR_INVALID_ARG;
    const char *sql =
        "UPDATE photos SET ai_analyzed=0, ai_category='', ai_tags='', ai_lighting='',"
        " ai_face_count=0, ai_eyes_closed=0, ai_sharpness=0, ai_aesthetic=0,"
        " ai_quality_bucket='', ai_burst_group=0, ai_is_burst_best=0 WHERE id=?;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    sqlite3_bind_int64(stmt, 1, photo_id);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    return (rc == SQLITE_DONE) ? PC_OK : PC_ERR_DB;
}

pc_status_t pc_catalog_list_ai_categories(pc_catalog_t *cat, pc_ai_group_t **out_groups, int *out_count) {
    if (!cat || !out_groups || !out_count) return PC_ERR_INVALID_ARG;
    *out_groups = NULL;
    *out_count = 0;

    const char *sql =
        "SELECT ai_category, COUNT(*) FROM photos"
        " WHERE ai_analyzed = 1 AND ai_category != ''"
        " GROUP BY ai_category ORDER BY COUNT(*) DESC, ai_category COLLATE NOCASE;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;

    pc_ai_group_t *arr = NULL;
    int count = 0, cap = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        if (count >= cap) {
            int ncap = cap == 0 ? 16 : cap * 2;
            pc_ai_group_t *na = (pc_ai_group_t *)realloc(arr, (size_t)ncap * sizeof(pc_ai_group_t));
            if (!na) { free(arr); sqlite3_finalize(stmt); return PC_ERR_MEMORY; }
            arr = na; cap = ncap;
        }
        pc_ai_group_t *g = &arr[count++];
        memset(g, 0, sizeof(*g));
        pc_copy_str(g->label, sizeof(g->label), (const char *)sqlite3_column_text(stmt, 0));
        g->photo_count = sqlite3_column_int(stmt, 1);
    }
    sqlite3_finalize(stmt);
    *out_groups = arr;
    *out_count = count;
    return PC_OK;
}

pc_status_t pc_catalog_get_ai_summary(pc_catalog_t *cat, pc_ai_summary_t *out_summary) {
    if (!cat || !out_summary) return PC_ERR_INVALID_ARG;
    memset(out_summary, 0, sizeof(*out_summary));

    const char *sql =
        "SELECT"
        " COALESCE(SUM(CASE WHEN ai_analyzed = 1 THEN 1 ELSE 0 END), 0),"
        " COALESCE(SUM(CASE WHEN ai_analyzed = 1 AND ai_quality_bucket = 'Best' THEN 1 ELSE 0 END), 0),"
        " COALESCE(SUM(CASE WHEN ai_analyzed = 1 AND ai_quality_bucket = 'Blurry' THEN 1 ELSE 0 END), 0),"
        " COALESCE(SUM(CASE WHEN ai_analyzed = 1 AND ai_eyes_closed = 1 THEN 1 ELSE 0 END), 0),"
        " COALESCE(SUM(CASE WHEN ai_analyzed = 1 AND ai_burst_group > 0 THEN 1 ELSE 0 END), 0),"
        " COALESCE(COUNT(DISTINCT CASE WHEN ai_analyzed = 1 AND ai_burst_group > 0 THEN ai_burst_group END), 0)"
        " FROM photos;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, sql, -1, &stmt, NULL) != SQLITE_OK) return PC_ERR_DB;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        out_summary->analyzed_count = sqlite3_column_int(stmt, 0);
        out_summary->best_count = sqlite3_column_int(stmt, 1);
        out_summary->blurry_count = sqlite3_column_int(stmt, 2);
        out_summary->blinked_count = sqlite3_column_int(stmt, 3);
        out_summary->duplicates_count = sqlite3_column_int(stmt, 4);
        out_summary->burst_groups_count = sqlite3_column_int(stmt, 5);
    }
    sqlite3_finalize(stmt);
    return PC_OK;
}

/* Consistent copy of the live database, WAL included. Written beside the target, then renamed. */
pc_status_t pc_catalog_backup(pc_catalog_t *cat, const char *dst_path) {
    if (!cat || !cat->db || !dst_path) return PC_ERR_INVALID_ARG;
    char tmp[1200];
    if (snprintf(tmp, sizeof(tmp), "%s.partial", dst_path) >= (int)sizeof(tmp)) return PC_ERR_INVALID_ARG;
    remove(tmp);
    sqlite3 *dst = NULL;
    int ok = sqlite3_open(tmp, &dst) == SQLITE_OK;
    if (ok) {
        sqlite3_backup *b = sqlite3_backup_init(dst, "main", cat->db, "main");
        ok = b != NULL && sqlite3_backup_step(b, -1) == SQLITE_DONE;
        if (b && sqlite3_backup_finish(b) != SQLITE_OK) ok = 0;
    }
    if (sqlite3_close(dst) != SQLITE_OK) ok = 0;
    if (ok && rename(tmp, dst_path) == 0) return PC_OK;
    remove(tmp);
    return PC_ERR_IO;
}

pc_status_t pc_catalog_create_virtual_copy(pc_catalog_t *cat, int64_t photo_id,
                                           const char *copy_name, int64_t *out_copy_id) {
    if (!cat || !cat->db || photo_id <= 0) return PC_ERR_INVALID_ARG;
    if (out_copy_id) *out_copy_id = 0;

    pc_photo_record_t src;
    memset(&src, 0, sizeof(src));
    pc_status_t st = pc_catalog_get_photo(cat, photo_id, &src);
    if (st != PC_OK) return st;

    int64_t root_id = src.parent_photo_id > 0 ? src.parent_photo_id : src.id;
    int existing_copies = 0;
    sqlite3_stmt *cs = NULL;
    if (sqlite3_prepare_v2(cat->db, "SELECT COUNT(*) FROM photos WHERE path=? AND copy_name!='';", -1, &cs, NULL) == SQLITE_OK) {
        sqlite3_bind_text(cs, 1, src.path, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(cs) == SQLITE_ROW) existing_copies = sqlite3_column_int(cs, 0);
        sqlite3_finalize(cs);
    }

    char name_buf[64];
    if (copy_name && copy_name[0] != '\0') {
        pc_copy_str(name_buf, sizeof(name_buf), copy_name);
    } else {
        snprintf(name_buf, sizeof(name_buf), "Copy %d", existing_copies + 1);
    }

    /* Copy edits_json and active preset state from source row */
    char *edits_copy = NULL;
    sqlite3_stmt *es = NULL;
    if (sqlite3_prepare_v2(cat->db, "SELECT edits_json FROM photos WHERE id=?;", -1, &es, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(es, 1, photo_id);
        if (sqlite3_step(es) == SQLITE_ROW) {
            const char *ej = (const char *)sqlite3_column_text(es, 0);
            if (ej) {
                size_t len = strlen(ej);
                edits_copy = (char *)malloc(len + 1);
                if (edits_copy) memcpy(edits_copy, ej, len + 1);
            }
        }
        sqlite3_finalize(es);
    }

    const char *ins =
        "INSERT INTO photos ("
        "  path, folder_path, filename, format_name, is_raw, width, height, file_size, mtime,"
        "  camera_make, camera_model, lens_model, iso, exposure_time, aperture, focal_length, date_taken,"
        "  rating, flag, is_favorite, is_edited, active_preset_id, preset_amount, edits_json, thumb_path, added_at,"
        "  has_gps, gps_lat, gps_lon, geo_source, geo_confidence, location_country, location_city, location_label,"
        "  ai_analyzed, ai_category, ai_tags, ai_lighting, ai_face_count, ai_eyes_closed,"
        "  ai_sharpness, ai_aesthetic, ai_quality_bucket, ai_burst_group, ai_is_burst_best,"
        "  parent_photo_id, copy_name"
        ") VALUES ("
        "  ?,?,?,?,?,?,?,?,?,"
        "  ?,?,?,?,?,?,?,?,"
        "  ?,?,?,?,?,?,?,?,?,"
        "  ?,?,?,?,?,?,?,?,"
        "  ?,?,?,?,?,?,"
        "  ?,?,?,?,?,"
        "  ?,?"
        ");";

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(cat->db, ins, -1, &stmt, NULL) != SQLITE_OK) {
        free(edits_copy);
        return PC_ERR_DB;
    }

    sqlite3_bind_text(stmt, 1, src.path, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, src.folder_path, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, src.filename, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, src.format_name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 5, src.is_raw);
    sqlite3_bind_int(stmt, 6, src.width);
    sqlite3_bind_int(stmt, 7, src.height);
    sqlite3_bind_int64(stmt, 8, src.file_size);
    sqlite3_bind_int64(stmt, 9, src.mtime);
    sqlite3_bind_text(stmt, 10, src.camera_make, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 11, src.camera_model, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 12, src.lens_model, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 13, src.iso);
    sqlite3_bind_double(stmt, 14, src.exposure_time);
    sqlite3_bind_double(stmt, 15, src.aperture);
    sqlite3_bind_double(stmt, 16, src.focal_length);
    sqlite3_bind_text(stmt, 17, src.date_taken, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 18, src.rating);
    sqlite3_bind_int(stmt, 19, src.flag);
    sqlite3_bind_int(stmt, 20, src.is_favorite);
    sqlite3_bind_int(stmt, 21, src.is_edited);
    sqlite3_bind_int64(stmt, 22, src.active_preset_id);
    sqlite3_bind_double(stmt, 23, (double)src.preset_amount);
    sqlite3_bind_text(stmt, 24, edits_copy ? edits_copy : "", -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 25, src.thumb_path, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 26, (int64_t)time(NULL));
    sqlite3_bind_int(stmt, 27, src.has_gps);
    sqlite3_bind_double(stmt, 28, src.gps_lat);
    sqlite3_bind_double(stmt, 29, src.gps_lon);
    sqlite3_bind_int(stmt, 30, src.geo_source);
    sqlite3_bind_double(stmt, 31, (double)src.geo_confidence);
    sqlite3_bind_text(stmt, 32, src.location_country, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 33, src.location_city, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 34, src.location_label, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 35, src.ai_analyzed);
    sqlite3_bind_text(stmt, 36, src.ai_category, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 37, src.ai_tags, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 38, src.ai_lighting, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 39, src.ai_face_count);
    sqlite3_bind_int(stmt, 40, src.ai_eyes_closed);
    sqlite3_bind_double(stmt, 41, (double)src.ai_sharpness);
    sqlite3_bind_double(stmt, 42, (double)src.ai_aesthetic);
    sqlite3_bind_text(stmt, 43, src.ai_quality_bucket, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 44, src.ai_burst_group);
    sqlite3_bind_int(stmt, 45, src.ai_is_burst_best);
    sqlite3_bind_int64(stmt, 46, root_id);
    sqlite3_bind_text(stmt, 47, name_buf, -1, SQLITE_TRANSIENT);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    free(edits_copy);
    if (rc != SQLITE_DONE) return PC_ERR_DB;
    if (out_copy_id) *out_copy_id = sqlite3_last_insert_rowid(cat->db);
    return PC_OK;
}
