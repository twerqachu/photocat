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

static int pc_xmp_extract_attr(const char *xml, const char *attr, char *out, size_t cap) {
    char pat[96];
    snprintf(pat, sizeof(pat), "%s=\"", attr);
    const char *p = strstr(xml, pat);
    if (!p) return 0;
    p += strlen(pat);
    const char *end = strchr(p, '"');
    if (!end) return 0;
    size_t len = (size_t)(end - p);
    if (len >= cap) len = cap - 1;
    memcpy(out, p, len);
    out[len] = '\0';
    return 1;
}

pc_status_t pc_xmp_write_sidecar(const char *photo_path, const pc_edit_params_t *params,
                                 int rating, int flag, int is_favorite,
                                 int has_gps, double gps_lat, double gps_lon) {
    if (!photo_path || !params) return PC_ERR_INVALID_ARG;
    char xmp_path[2048];
    pc_status_t st = pc_xmp_sidecar_path(photo_path, xmp_path, sizeof(xmp_path));
    if (st != PC_OK) return st;

    char tmp_path[2080];
    snprintf(tmp_path, sizeof(tmp_path), "%s.%d.part", xmp_path, (int)getpid());
    FILE *fp = fopen(tmp_path, "wb");
    if (!fp) return PC_ERR_IO;

    int has_crop = (fabsf(params->crop_x) > 1e-4f || fabsf(params->crop_y) > 1e-4f ||
                    fabsf(params->crop_w - 1.0f) > 1e-4f || fabsf(params->crop_h - 1.0f) > 1e-4f) ? 1 : 0;
    float crop_left = params->crop_x;
    float crop_top = params->crop_y;
    float crop_right = params->crop_x + params->crop_w;
    float crop_bottom = params->crop_y + params->crop_h;

    fprintf(fp,
            "<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n"
            "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\">\n"
            " <rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n"
            "  <rdf:Description rdf:about=\"\"\n"
            "    xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"\n"
            "    xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\"\n"
            "    xmlns:exif=\"http://ns.adobe.com/exif/1.0/\"\n"
            "    xmlns:photocat=\"http://photocat.app/xmp/1.0/\"\n"
            "    xmp:Rating=\"%d\"\n"
            "    crs:Exposure2012=\"%.4f\"\n"
            "    crs:Contrast2012=\"%.0f\"\n"
            "    crs:Highlights2012=\"%.0f\"\n"
            "    crs:Shadows2012=\"%.0f\"\n"
            "    crs:Whites2012=\"%.0f\"\n"
            "    crs:Blacks2012=\"%.0f\"\n"
            "    crs:Temperature=\"%.0f\"\n"
            "    crs:Tint=\"%.0f\"\n"
            "    crs:Saturation=\"%.0f\"\n"
            "    crs:Vibrance=\"%.0f\"\n"
            "    crs:HasCrop=\"%s\"\n"
            "    crs:CropLeft=\"%.5f\"\n"
            "    crs:CropTop=\"%.5f\"\n"
            "    crs:CropRight=\"%.5f\"\n"
            "    crs:CropBottom=\"%.5f\"\n"
            "    photocat:Flag=\"%d\"\n"
            "    photocat:Favorite=\"%d\"",
            pc_clampi(rating, 0, 5),
            (double)params->exposure,
            (double)params->contrast,
            (double)params->highlights,
            (double)params->shadows,
            (double)params->whites,
            (double)params->blacks,
            (double)params->temperature,
            (double)params->tint,
            (double)params->saturation,
            (double)params->vibrance,
            has_crop ? "True" : "False",
            (double)crop_left, (double)crop_top, (double)crop_right, (double)crop_bottom,
            flag, is_favorite ? 1 : 0);

    if (has_gps) {
        char lat_s[64], lon_s[64];
        pc_xmp_format_gps(gps_lat, 'N', 'S', lat_s, sizeof(lat_s));
        pc_xmp_format_gps(gps_lon, 'E', 'W', lon_s, sizeof(lon_s));
        fprintf(fp,
                "\n    exif:GPSLatitude=\"%s\"\n"
                "    exif:GPSLongitude=\"%s\"",
                lat_s, lon_s);
    }

    fprintf(fp,
            "/>\n"
            " </rdf:RDF>\n"
            "</x:xmpmeta>\n"
            "<?xpacket end=\"w\"?>\n");
    fclose(fp);

    if (rename(tmp_path, xmp_path) != 0) {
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

    FILE *fp = fopen(xmp_path, "rb");
    if (!fp) return PC_ERR_IO;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz <= 0 || sz > 2 * 1024 * 1024) {
        fclose(fp);
        return PC_ERR_IO;
    }
    char *xml = (char *)malloc((size_t)sz + 1);
    if (!xml) { fclose(fp); return PC_ERR_MEMORY; }
    size_t got = fread(xml, 1, (size_t)sz, fp);
    fclose(fp);
    xml[got] = '\0';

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
    if (pc_xmp_extract_attr(xml, "crs:Exposure2012", buf, sizeof(buf))) {
        inout_params->exposure = (float)strtod(buf, NULL);
        inout_params->enabled_tools |= PC_TOOL_DEVELOP;
    }
    if (pc_xmp_extract_attr(xml, "crs:Contrast2012", buf, sizeof(buf))) inout_params->contrast = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Highlights2012", buf, sizeof(buf))) inout_params->highlights = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Shadows2012", buf, sizeof(buf))) inout_params->shadows = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Whites2012", buf, sizeof(buf))) inout_params->whites = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Blacks2012", buf, sizeof(buf))) inout_params->blacks = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Temperature", buf, sizeof(buf))) inout_params->temperature = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Tint", buf, sizeof(buf))) inout_params->tint = (float)strtod(buf, NULL);
    if (pc_xmp_extract_attr(xml, "crs:Saturation", buf, sizeof(buf))) {
        inout_params->saturation = (float)strtod(buf, NULL);
        inout_params->enabled_tools |= PC_TOOL_COLOR;
    }
    if (pc_xmp_extract_attr(xml, "crs:Vibrance", buf, sizeof(buf))) {
        inout_params->vibrance = (float)strtod(buf, NULL);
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
