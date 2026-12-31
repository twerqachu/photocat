#include "pc_internal.h"

#include <errno.h>
#include <unistd.h>

pc_status_t pc_xmp_sidecar_path(const char *photo_path, char *out_path, size_t cap) {
    if (!photo_path || !out_path || cap < 8) return PC_ERR_INVALID_ARG;
    const char *slash = strrchr(photo_path, '/');
    const char *dot = strrchr(photo_path, '.');
    size_t stem_len = (dot && (!slash || dot > slash)) ? (size_t)(dot - photo_path) : strlen(photo_path);
    if (stem_len + 5 >= cap) return PC_ERR_INVALID_ARG;
    memcpy(out_path, photo_path, stem_len);
    memcpy(out_path + stem_len, ".xmp", 5);
    return PC_OK;
}

static void pc_xmp_format_gps(double val, char pos_hemi, char neg_hemi, char *out, size_t cap) {
    char hemi = val >= 0.0 ? pos_hemi : neg_hemi;
    double av = fabs(val);
    int deg = (int)floor(av);
    double mins = (av - (double)deg) * 60.0;
    snprintf(out, cap, "%d,%.6f%c", deg, mins, hemi);
}

static int pc_xmp_parse_gps(const char *s, double *out_val) {
    if (!s || !s[0] || !out_val) return 0;
    char tmp[64];
    pc_copy_str(tmp, sizeof(tmp), s);
    size_t len = strlen(tmp);
    while (len > 0 && (tmp[len - 1] == ' ' || tmp[len - 1] == '\t' ||
                       tmp[len - 1] == '\r' || tmp[len - 1] == '\n')) {
        tmp[--len] = '\0';
    }
    if (len < 3) return 0;
    /* Strip hemisphere suffix before strtod so trailing 'E' is not parsed as an exponent on glibc. */
    char hemi = tmp[len - 1];
    if (hemi != 'N' && hemi != 'n' && hemi != 'S' && hemi != 's' &&
        hemi != 'E' && hemi != 'e' && hemi != 'W' && hemi != 'w') {
        return 0;
    }
    tmp[--len] = '\0';
    char *comma = strchr(tmp, ',');
    if (!comma) return 0;
    *comma = '\0';
    char *end1 = NULL, *end2 = NULL;
    long deg = strtol(tmp, &end1, 10);
    double mins = strtod(comma + 1, &end2);
    if (end1 == tmp || *end1 != '\0' || end2 == comma + 1 || *end2 != '\0') {
        return 0;
    }
    double v = (double)deg + mins / 60.0;
    if (hemi == 'S' || hemi == 'W' || hemi == 's' || hemi == 'w') v = -v;
    *out_val = v;
    return 1;
}

/* ----------------------------------------------------------------------------
 * A small in-place XMP editor. Sidecars usually belong to other programs too (Lightroom, Capture One,
 * darktable), so saving changes only PhotoCat's own properties and keeps every other byte.
 * -------------------------------------------------------------------------- */

typedef struct pc_xmp_doc {
    char *s;
    size_t len, cap;
    int failed;
} pc_xmp_doc_t;

static void pc_xmp_splice(pc_xmp_doc_t *d, size_t at, size_t remove, const char *ins) {
    size_t add = strlen(ins);
    if (d->failed) return;
    if (d->len - remove + add + 1 > d->cap) {
        size_t cap = d->len - remove + add + 1024;
        char *grown = (char *)realloc(d->s, cap);
        if (!grown) { d->failed = 1; return; }
        d->s = grown;
        d->cap = cap;
    }
    memmove(d->s + at + add, d->s + at + remove, d->len - at - remove + 1);
    memcpy(d->s + at, ins, add);
    d->len = d->len - remove + add;
}

static int pc_xml_space(char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; }

/* Finds the value of a property written either as name="value" or as <name>value</name>.
 * Returns 1 for an attribute, 2 for an element. */
static int pc_xmp_find(const char *xml, const char *name, size_t *val, size_t *val_len) {
    size_t nlen = strlen(name);
    for (const char *p = strstr(xml, name); p; p = strstr(p + nlen, name)) {
        if (p == xml) continue;
        const char *q = p + nlen;
        if (pc_xml_space(p[-1])) {
            while (pc_xml_space(*q)) q++;
            if (*q != '=') continue;
            q++;
            while (pc_xml_space(*q)) q++;
            if (*q != '"' && *q != '\'') continue;
            const char *end = strchr(q + 1, *q);
            if (!end) return 0;
            *val = (size_t)(q + 1 - xml);
            *val_len = (size_t)(end - q - 1);
            return 1;
        }
        if (p[-1] == '<' && *q == '>') {
            const char *end = strchr(q + 1, '<');
            if (!end || end[1] != '/') continue; /* structured value: not a plain number */
            *val = (size_t)(q + 1 - xml);
            *val_len = (size_t)(end - q - 1);
            return 2;
        }
    }
    return 0;
}

static int pc_xmp_extract_attr(const char *xml, const char *attr, char *out, size_t cap) {
    size_t at = 0, len = 0;
    if (!pc_xmp_find(xml, attr, &at, &len)) return 0;
    while (len > 0 && pc_xml_space(xml[at])) { at++; len--; }
    if (len >= cap) len = cap - 1;
    memcpy(out, xml + at, len);
    out[len] = '\0';
    return 1;
}

static int pc_xmp_number(const char *xml, const char *attr, float lo, float hi, float *out) {
    char buf[64], *end = NULL;
    if (!pc_xmp_extract_attr(xml, attr, buf, sizeof(buf))) return 0;
    float v = (float)strtod(buf, &end);
    if (end == buf || !isfinite(v)) return 0;
    *out = pc_clampf(v, lo, hi);
    return 1;
}

/* Position right after the tag name of the first rdf:Description, 0 when there is none */
static size_t pc_xmp_description(const char *xml) {
    static const char kTag[] = "<rdf:Description";
    const char *p = strstr(xml, kTag);
    if (!p) return 0;
    char next = p[sizeof(kTag) - 1];
    if (!pc_xml_space(next) && next != '>' && next != '/') return 0;
    return (size_t)(p - xml) + sizeof(kTag) - 1;
}

static void pc_xmp_set(pc_xmp_doc_t *d, const char *name, const char *value) {
    size_t at = 0, len = 0;
    if (d->failed) return;
    if (pc_xmp_find(d->s, name, &at, &len)) {
        pc_xmp_splice(d, at, len, value);
        return;
    }
    char attr[256];
    snprintf(attr, sizeof(attr), "\n    %s=\"%s\"", name, value);
    size_t pos = pc_xmp_description(d->s);
    if (!pos) { d->failed = 1; return; }
    pc_xmp_splice(d, pos, 0, attr);
}

static void pc_xmp_setf(pc_xmp_doc_t *d, const char *name, const char *fmt, double v) {
    char buf[64];
    snprintf(buf, sizeof(buf), fmt, v);
    pc_xmp_set(d, name, buf);
}

static void pc_xmp_remove_attr(pc_xmp_doc_t *d, const char *name) {
    size_t at = 0, len = 0;
    if (d->failed || pc_xmp_find(d->s, name, &at, &len) != 1) return;
    size_t start = at;
    while (start > 0 && strncmp(d->s + start, name, strlen(name)) != 0) start--;
    while (start > 0 && pc_xml_space(d->s[start - 1])) start--;
    pc_xmp_splice(d, start, at + len + 1 - start, "");
}

/* A missing file is not an error: *out stays NULL */
static pc_status_t pc_xmp_read_file(const char *path, char **out, size_t *out_len) {
    *out = NULL;
    *out_len = 0;
    FILE *fp = fopen(path, "rb");
    if (!fp) return errno == ENOENT ? PC_OK : PC_ERR_IO;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz < 0 || sz > 16 * 1024 * 1024) { fclose(fp); return PC_ERR_IO; }
    char *xml = (char *)malloc((size_t)sz + 1);
    if (!xml) { fclose(fp); return PC_ERR_MEMORY; }
    size_t got = fread(xml, 1, (size_t)sz, fp);
    int bad = ferror(fp) || got != (size_t)sz;
    fclose(fp);
    if (bad) { free(xml); return PC_ERR_IO; }
    xml[got] = '\0';
    *out = xml;
    *out_len = got;
    return PC_OK;
}

/* Files written by PhotoCat 1.0 put the -100..100 slider into crs:Temperature, which is in kelvin */
static int pc_xmp_has_slider_temperature(const char *xml) {
    float t = 0;
    return strstr(xml, "http://photocat.app/xmp/1.0/") && !strstr(xml, "photocat:Temperature") &&
           pc_xmp_number(xml, "crs:Temperature", -1e6f, 1e6f, &t) && fabsf(t) <= 100.0f;
}

pc_status_t pc_xmp_write_sidecar(const char *photo_path, const pc_edit_params_t *params,
                                 int rating, int flag, int is_favorite,
                                 int has_gps, double gps_lat, double gps_lon) {
    if (!photo_path || !params) return PC_ERR_INVALID_ARG;
    char xmp_path[2048];
    pc_status_t st = pc_xmp_sidecar_path(photo_path, xmp_path, sizeof(xmp_path));
    if (st != PC_OK) return st;

    static const char kEmpty[] =
        "<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n"
        " <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n"
        "  <rdf:Description rdf:about=\"\"/>\n"
        " </rdf:RDF>\n"
        "</x:xmpmeta>\n"
        "<?xpacket end=\"w\"?>\n";
    pc_xmp_doc_t d = {0};
    st = pc_xmp_read_file(xmp_path, &d.s, &d.len);
    if (st == PC_OK && d.len == 0) {
        free(d.s);
        d.len = sizeof(kEmpty) - 1;
        d.s = (char *)malloc(d.len + 1);
        if (!d.s) return PC_ERR_MEMORY;
        memcpy(d.s, kEmpty, d.len + 1);
    } else if (st != PC_OK) {
        return st;
    } else if (strlen(d.s) != d.len || !pc_xmp_description(d.s)) {
        free(d.s); /* UTF-16 or not XMP at all: leave the file alone */
        return PC_ERR_UNSUPPORTED;
    }
    d.cap = d.len + 1;

    if (pc_xmp_has_slider_temperature(d.s)) {
        pc_xmp_remove_attr(&d, "crs:Temperature");
        pc_xmp_remove_attr(&d, "crs:Tint");
    }

    int has_crop = (params->enabled_tools & PC_TOOL_CROP) &&
                   (fabsf(params->crop_x) > 1e-4f || fabsf(params->crop_y) > 1e-4f ||
                    fabsf(params->crop_w - 1.0f) > 1e-4f || fabsf(params->crop_h - 1.0f) > 1e-4f);

    /* Inserted right after the tag name, so the last one written ends up first */
    if (has_gps) {
        char gps[64];
        pc_xmp_format_gps(gps_lon, 'E', 'W', gps, sizeof(gps));
        pc_xmp_set(&d, "exif:GPSLongitude", gps);
        pc_xmp_format_gps(gps_lat, 'N', 'S', gps, sizeof(gps));
        pc_xmp_set(&d, "exif:GPSLatitude", gps);
    }
    pc_xmp_setf(&d, "photocat:Favorite", "%.0f", is_favorite ? 1 : 0);
    pc_xmp_setf(&d, "photocat:Flag", "%.0f", flag);
    /* PhotoCat's white balance is relative to the camera's; kelvin values stay the other program's own */
    pc_xmp_setf(&d, "photocat:Tint", "%.1f", params->tint);
    pc_xmp_setf(&d, "photocat:Temperature", "%.1f", params->temperature);
    if (has_crop || strstr(d.s, "crs:HasCrop")) {
        pc_xmp_setf(&d, "crs:CropBottom", "%.5f", has_crop ? params->crop_y + params->crop_h : 1.0);
        pc_xmp_setf(&d, "crs:CropRight", "%.5f", has_crop ? params->crop_x + params->crop_w : 1.0);
        pc_xmp_setf(&d, "crs:CropTop", "%.5f", has_crop ? params->crop_y : 0.0);
        pc_xmp_setf(&d, "crs:CropLeft", "%.5f", has_crop ? params->crop_x : 0.0);
        pc_xmp_set(&d, "crs:HasCrop", has_crop ? "True" : "False");
    }
    pc_xmp_setf(&d, "crs:Vibrance", "%.0f", params->vibrance);
    pc_xmp_setf(&d, "crs:Saturation", "%.0f", params->saturation);
    pc_xmp_setf(&d, "crs:Blacks2012", "%.0f", params->blacks);
    pc_xmp_setf(&d, "crs:Whites2012", "%.0f", params->whites);
    pc_xmp_setf(&d, "crs:Shadows2012", "%.0f", params->shadows);
    pc_xmp_setf(&d, "crs:Highlights2012", "%.0f", params->highlights);
    pc_xmp_setf(&d, "crs:Contrast2012", "%.0f", params->contrast);
    pc_xmp_setf(&d, "crs:Exposure2012", "%.4f", params->exposure);
    pc_xmp_setf(&d, "xmp:Rating", "%.0f", pc_clampi(rating, 0, 5));

    static const char *kNamespaces[][2] = {
        { "xmlns:photocat", "http://photocat.app/xmp/1.0/" },
        { "xmlns:exif", "http://ns.adobe.com/exif/1.0/" },
        { "xmlns:crs", "http://ns.adobe.com/camera-raw-settings/1.0/" },
        { "xmlns:xmp", "http://ns.adobe.com/xap/1.0/" },
    };
    /* The properties sit on the first rdf:Description, so the prefixes must be declared on it or above it */
    for (size_t i = 0; i < sizeof(kNamespaces) / sizeof(kNamespaces[0]) && !d.failed; i++) {
        size_t at = 0, len = 0, pos = pc_xmp_description(d.s);
        const char *tag_end = strchr(d.s + pos, '>');
        if (!pc_xmp_find(d.s, kNamespaces[i][0], &at, &len) || !tag_end || at > (size_t)(tag_end - d.s)) {
            char attr[256];
            snprintf(attr, sizeof(attr), "\n    %s=\"%s\"", kNamespaces[i][0], kNamespaces[i][1]);
            pc_xmp_splice(&d, pos, 0, attr);
        }
    }
    if (d.failed) { free(d.s); return PC_ERR_MEMORY; }

    char tmp_path[2080];
    snprintf(tmp_path, sizeof(tmp_path), "%s.%d.part", xmp_path, (int)getpid());
    FILE *fp = fopen(tmp_path, "wb");
    int ok = fp != NULL;
    if (fp) {
        ok = fwrite(d.s, 1, d.len, fp) == d.len;
        ok = (fclose(fp) == 0) && ok;
    }
    free(d.s);
#ifdef _WIN32
    if (ok) unlink(xmp_path);
#endif
    if (!ok || rename(tmp_path, xmp_path) != 0) {
        unlink(tmp_path);
        return PC_ERR_IO;
    }
    return PC_OK;
}

pc_status_t pc_xmp_read_sidecar(const char *photo_path, pc_edit_params_t *inout_params,
                                int *out_rating, int *out_flag, int *out_favorite,
                                int *out_has_gps, double *out_lat, double *out_lon) {
    if (!photo_path || !inout_params) return PC_ERR_INVALID_ARG;
    char xmp_path[2048];
    pc_status_t st = pc_xmp_sidecar_path(photo_path, xmp_path, sizeof(xmp_path));
    if (st != PC_OK) return st;

    char *xml = NULL;
    size_t xml_len = 0;
    st = pc_xmp_read_file(xmp_path, &xml, &xml_len);
    if (st != PC_OK) return st;
    if (!xml) return PC_ERR_IO;

    char buf[128];
    if (out_rating && pc_xmp_extract_attr(xml, "xmp:Rating", buf, sizeof(buf))) {
        *out_rating = pc_clampi((int)strtol(buf, NULL, 10), 0, 5);
    }
    if (out_flag && pc_xmp_extract_attr(xml, "photocat:Flag", buf, sizeof(buf))) {
        *out_flag = pc_clampi((int)strtol(buf, NULL, 10), -1, 1);
    }
    if (out_favorite && pc_xmp_extract_attr(xml, "photocat:Favorite", buf, sizeof(buf))) {
        *out_favorite = strtol(buf, NULL, 10) != 0 ? 1 : 0;
    }
    /* Other programs' ranges are wider in places: keep every value inside this app's sliders */
    int dev = pc_xmp_number(xml, "crs:Exposure2012", -5.0f, 5.0f, &inout_params->exposure);
    dev |= pc_xmp_number(xml, "crs:Contrast2012", -100.0f, 100.0f, &inout_params->contrast);
    dev |= pc_xmp_number(xml, "crs:Highlights2012", -100.0f, 100.0f, &inout_params->highlights);
    dev |= pc_xmp_number(xml, "crs:Shadows2012", -100.0f, 100.0f, &inout_params->shadows);
    dev |= pc_xmp_number(xml, "crs:Whites2012", -100.0f, 100.0f, &inout_params->whites);
    dev |= pc_xmp_number(xml, "crs:Blacks2012", -100.0f, 100.0f, &inout_params->blacks);
    /* White balance: only relative values fit the slider. Kelvin needs the camera's own balance, so it is skipped. */
    int old = pc_xmp_has_slider_temperature(xml);
    dev |= pc_xmp_number(xml, old ? "crs:Temperature" : "photocat:Temperature", -100.0f, 100.0f, &inout_params->temperature);
    dev |= pc_xmp_number(xml, old ? "crs:Tint" : "photocat:Tint", -100.0f, 100.0f, &inout_params->tint);
    if (dev) inout_params->enabled_tools |= PC_TOOL_DEVELOP;
    if (pc_xmp_number(xml, "crs:Saturation", -100.0f, 100.0f, &inout_params->saturation) |
        pc_xmp_number(xml, "crs:Vibrance", -100.0f, 100.0f, &inout_params->vibrance)) {
        inout_params->enabled_tools |= PC_TOOL_COLOR;
    }

    char has_crop_s[32];
    if (pc_xmp_extract_attr(xml, "crs:HasCrop", has_crop_s, sizeof(has_crop_s)) &&
        (strcmp(has_crop_s, "True") == 0 || strcmp(has_crop_s, "true") == 0)) {
        float cl = 0, ct = 0, cr = 1, cb = 1;
        if (pc_xmp_extract_attr(xml, "crs:CropLeft", buf, sizeof(buf))) cl = (float)strtod(buf, NULL);
        if (pc_xmp_extract_attr(xml, "crs:CropTop", buf, sizeof(buf))) ct = (float)strtod(buf, NULL);
        if (pc_xmp_extract_attr(xml, "crs:CropRight", buf, sizeof(buf))) cr = (float)strtod(buf, NULL);
        if (pc_xmp_extract_attr(xml, "crs:CropBottom", buf, sizeof(buf))) cb = (float)strtod(buf, NULL);
        if (cr > cl + 0.01f && cb > ct + 0.01f) {
            inout_params->crop_x = pc_clampf(cl, 0.0f, 0.99f);
            inout_params->crop_y = pc_clampf(ct, 0.0f, 0.99f);
            inout_params->crop_w = pc_clampf(cr - cl, 0.01f, 1.0f);
            inout_params->crop_h = pc_clampf(cb - ct, 0.01f, 1.0f);
            inout_params->enabled_tools |= PC_TOOL_CROP;
        }
    }

    if (out_has_gps && out_lat && out_lon) {
        char lat_s[64], lon_s[64];
        if (pc_xmp_extract_attr(xml, "exif:GPSLatitude", lat_s, sizeof(lat_s)) &&
            pc_xmp_extract_attr(xml, "exif:GPSLongitude", lon_s, sizeof(lon_s))) {
            double la = 0, lo = 0;
            if (pc_xmp_parse_gps(lat_s, &la) && pc_xmp_parse_gps(lon_s, &lo)) {
                *out_has_gps = 1;
                *out_lat = la;
                *out_lon = lo;
            }
        }
    }

    free(xml);
    return PC_OK;
}
