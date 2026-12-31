/* Keeps local edits (brushes, masks, erase, healing, dodge & burn, light sources) on the same place of
 * the photo when its crop, rotation, flips, perspective or lens correction change.
 *
 * Edits are stored in coordinates of the frame as it is shown, 0..1 from its top left corner. A changed
 * geometry therefore needs them rewritten: old frame -> photo -> new frame. */

#include "pc_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct pc_geom {
    double pw, ph;             /* photo as loaded */
    double rw, rh;             /* after 90 degree turns */
    int steps, flip_h, flip_v;
    double cx, cy, cw, ch;
    double ca, sa;
    double dist_k, persp_v, persp_h, aspect_k;
    double a, b, c, d, fit;    /* lens profile */
} pc_geom_t;

/* Mirrors pc_apply_geometry_and_optics(). params == NULL: the whole photo as loaded */
static void pc_geom_init(pc_geom_t *g, const pc_edit_params_t *p, int w, int h) {
    memset(g, 0, sizeof(*g));
    g->pw = w; g->ph = h;
    g->rw = w; g->rh = h;
    g->cw = g->ch = 1.0;
    g->ca = 1.0;
    g->aspect_k = 1.0;
    g->d = 1.0;
    g->fit = 1.0;
    if (!p) return;

    if (p->enabled_tools & PC_TOOL_CROP) {
        g->steps = p->rotate_steps & 3;
        if (g->steps & 1) { g->rw = h; g->rh = w; }
        g->flip_h = p->flip_h != 0;
        g->flip_v = p->flip_v != 0;
        g->cx = pc_clampf(p->crop_x, 0.0f, 0.99f);
        g->cy = pc_clampf(p->crop_y, 0.0f, 0.99f);
        g->cw = pc_clampf(p->crop_w, 0.01f, 1.0f - (float)g->cx);
        g->ch = pc_clampf(p->crop_h, 0.01f, 1.0f - (float)g->cy);
        if (fabsf(p->straighten) >= 0.01f) {
            double rad = -(double)p->straighten * (3.14159265358979 / 180.0);
            g->ca = cos(rad);
            g->sa = sin(rad);
        }
    }
    if (p->enabled_tools & PC_TOOL_DEVELOP) {
        g->dist_k = p->optics_distortion / 100.0 * 0.28;
        g->persp_v = p->transform_vertical / 100.0 * 0.35;
        g->persp_h = p->transform_horizontal / 100.0 * 0.35;
        g->aspect_k = pow(2.0, p->transform_aspect / 100.0 * 0.55);
        if (p->optics_auto_profile) {
            g->a = p->optics_profile_a;
            g->b = p->optics_profile_b;
            g->c = p->optics_profile_c;
            g->d = 1.0 - (g->a + g->b + g->c);
            double edge = fmin(g->pw, g->ph) / hypot(g->pw, g->ph);
            for (int i = 0; i <= 32; i++) {
                double r = edge + (1.0 - edge) * i / 32.0;
                g->fit = fmax(g->fit, ((g->a * r + g->b) * r + g->c) * r + g->d);
            }
        }
    }
}

static int pc_geom_same(const pc_geom_t *a, const pc_geom_t *b) {
    #define SAME(f) (fabs(a->f - b->f) < 1e-7)
    return a->steps == b->steps && a->flip_h == b->flip_h && a->flip_v == b->flip_v &&
           SAME(cx) && SAME(cy) && SAME(cw) && SAME(ch) && SAME(ca) && SAME(sa) &&
           SAME(dist_k) && SAME(persp_v) && SAME(persp_h) && SAME(aspect_k) &&
           SAME(a) && SAME(b) && SAME(c);
    #undef SAME
}

static void pc_geom_to_photo(const pc_geom_t *g, double u, double v, double *out_u, double *out_v) {
    double dx = (u - 0.5) * g->cw * g->rw;
    double dy = (v - 0.5) * g->ch * g->rh;
    double x = (g->cx + 0.5 * g->cw) * g->rw + dx * g->ca - dy * g->sa;
    double y = (g->cy + 0.5 * g->ch) * g->rh + dx * g->sa + dy * g->ca;

    double hw = 0.5 * g->rw, hh = 0.5 * g->rh;
    double ux = (x - hw) / hw / g->aspect_k;
    double uy = (y - hh) / hh;
    double sv = fmax(0.25, 1.0 + uy * g->persp_v);
    double sh = fmax(0.25, 1.0 + ux * g->persp_h);
    ux *= sv;
    uy *= sh;
    double s = 1.0 + g->dist_k * (ux * ux + uy * uy);
    x = hw + ux * s * hw;
    y = hh + uy * s * hh;

    if (g->flip_h) x = g->rw - x;
    if (g->flip_v) y = g->rh - y;
    double px = x, py = y;
    if (g->steps == 1) { px = y; py = g->ph - x; }
    else if (g->steps == 2) { px = g->pw - x; py = g->ph - y; }
    else if (g->steps == 3) { px = g->pw - y; py = x; }

    double half_diag = 0.5 * hypot(g->pw, g->ph);
    double nx = (px - 0.5 * g->pw) / half_diag, ny = (py - 0.5 * g->ph) / half_diag;
    double r = hypot(nx, ny);
    double poly = (((g->a * r + g->b) * r + g->c) * r + g->d) / g->fit;
    *out_u = 0.5 + nx * poly * half_diag / g->pw;
    *out_v = 0.5 + ny * poly * half_diag / g->ph;
}

/* Newton's method; without lens and perspective terms the first step is already exact */
static int pc_geom_solve(const pc_geom_t *g, double tu, double tv, double *out_u, double *out_v) {
    double u = *out_u, v = *out_v;
    for (int it = 0; it < 30; it++) {
        double fu, fv;
        pc_geom_to_photo(g, u, v, &fu, &fv);
        double eu = tu - fu, ev = tv - fv;
        if (fabs(eu) < 1e-9 && fabs(ev) < 1e-9) { *out_u = u; *out_v = v; return 1; }
        const double h = 1e-4;
        double au, av, bu, bv;
        pc_geom_to_photo(g, u + h, v, &au, &av);
        pc_geom_to_photo(g, u, v + h, &bu, &bv);
        double j00 = (au - fu) / h, j10 = (av - fv) / h;
        double j01 = (bu - fu) / h, j11 = (bv - fv) / h;
        double det = j00 * j11 - j01 * j10;
        if (!(fabs(det) > 1e-12)) return 0;
        u += (eu * j11 - ev * j01) / det;
        v += (ev * j00 - eu * j10) / det;
        if (!(fabs(u) < 1e4 && fabs(v) < 1e4)) return 0;
    }
    double fu, fv;
    pc_geom_to_photo(g, u, v, &fu, &fv);
    if (hypot(tu - fu, tv - fv) > 1e-5) return 0;
    *out_u = u; *out_v = v;
    return 1;
}

static void pc_geom_from_photo(const pc_geom_t *g, double pu, double pv, double *out_u, double *out_v) {
    /* Far outside the picture the lens formulas have no inverse: the plain crop and rotation will do there */
    pc_geom_t flat = *g;
    flat.dist_k = flat.persp_v = flat.persp_h = 0.0;
    flat.a = flat.b = flat.c = 0.0;
    flat.d = flat.fit = 1.0;
    double u = 0.5, v = 0.5;
    pc_geom_solve(&flat, pu, pv, &u, &v);
    *out_u = u; *out_v = v;
    if (pc_geom_solve(g, pu, pv, &u, &v)) { *out_u = u; *out_v = v; }
}

typedef struct pc_move {
    pc_geom_t from, to;
    double fw0, fh0, fw1, fh1; /* frame sizes in photo pixels */
} pc_move_t;

typedef struct pc_spot_move {
    double u, v;
    double j[2][2];            /* d(new)/d(old), 0..1 coordinates */
    double scale;              /* how much a pixel length grows in photo pixels */
} pc_spot_move_t;

static void pc_move_point(const pc_move_t *m, double u, double v, double *nu, double *nv) {
    double pu, pv;
    pc_geom_to_photo(&m->from, u, v, &pu, &pv);
    pc_geom_from_photo(&m->to, pu, pv, nu, nv);
}

static pc_spot_move_t pc_move_spot(const pc_move_t *m, double u, double v) {
    pc_spot_move_t s;
    const double h = 1e-3;
    double au, av, bu, bv, cu, cv, du, dv;
    pc_move_point(m, u, v, &s.u, &s.v);
    pc_move_point(m, u + h, v, &au, &av);
    pc_move_point(m, u - h, v, &bu, &bv);
    pc_move_point(m, u, v + h, &cu, &cv);
    pc_move_point(m, u, v - h, &du, &dv);
    s.j[0][0] = (au - bu) / (2 * h); s.j[1][0] = (av - bv) / (2 * h);
    s.j[0][1] = (cu - du) / (2 * h); s.j[1][1] = (cv - dv) / (2 * h);
    double det = fabs(s.j[0][0] * s.j[1][1] - s.j[0][1] * s.j[1][0]);
    s.scale = sqrt(det * m->fw1 * m->fh1 / (m->fw0 * m->fh0));
    return s;
}

/* Circle whose radius counts in shares of `unit0` (old frame) and `unit1` (new frame) */
static void pc_move_circle(const pc_move_t *m, float *x, float *y, float *radius, double unit0, double unit1) {
    pc_spot_move_t s = pc_move_spot(m, *x, *y);
    *x = (float)s.u;
    *y = (float)s.v;
    *radius = (float)(*radius * unit0 * s.scale / unit1);
}

/* Upright ellipse or box, kept upright: only approximate for angles in between */
static void pc_move_upright(const pc_move_t *m, float *x, float *y, float *rx, float *ry) {
    pc_spot_move_t s = pc_move_spot(m, *x, *y);
    double a = *rx, b = *ry;
    *x = (float)s.u;
    *y = (float)s.v;
    *rx = (float)hypot(s.j[0][0] * a, s.j[0][1] * b);
    *ry = (float)hypot(s.j[1][0] * a, s.j[1][1] * b);
}

static void pc_move_radial(const pc_move_t *m, pc_mask_layer_t *k) {
    pc_mask_radial_t e = pc_mask_radial_of(k);
    pc_spot_move_t s = pc_move_spot(m, e.cx, e.cy);
    double th = e.angle * (3.14159265358979 / 180.0);
    double a = e.rx * m->fw0, b = e.ry * m->fh0;
    /* Half axes in old frame pixels, carried over into new frame pixels */
    double ax[2][2] = { { cos(th) * a, -sin(th) * b }, { sin(th) * a, cos(th) * b } };
    double n[2][2];
    for (int c = 0; c < 2; c++) {
        double ou = ax[0][c] / m->fw0, ov = ax[1][c] / m->fh0;
        n[0][c] = (s.j[0][0] * ou + s.j[0][1] * ov) * m->fw1;
        n[1][c] = (s.j[1][0] * ou + s.j[1][1] * ov) * m->fh1;
    }
    double p = n[0][0] * n[0][0] + n[0][1] * n[0][1];
    double q = n[1][0] * n[1][0] + n[1][1] * n[1][1];
    double r = n[0][0] * n[1][0] + n[0][1] * n[1][1];
    double mid = 0.5 * (p + q), dev = hypot(0.5 * (p - q), r);
    double la = sqrt(mid + dev), lb = sqrt(fmax(0.0, mid - dev));
    double ang = dev > 1e-9 * mid ? 0.5 * atan2(2.0 * r, p - q) * (180.0 / 3.14159265358979) : 0.0;
    /* Name the axis closer to horizontal "rx" */
    if (ang > 45.0 || ang < -45.0) {
        double t = la; la = lb; lb = t;
        ang += ang > 0 ? -90.0 : 90.0;
    }
    k->x0 = (float)s.u;
    k->y0 = (float)s.v;
    if (fabsf(k->x0) < 1e-4f && fabsf(k->y0) < 1e-4f) k->x0 = 1e-4f; /* 0,0 means "not placed" */
    k->rx = fmaxf(0.0051f, (float)(la / m->fw1));
    k->ry = fmaxf(0.0051f, (float)(lb / m->fh1));
    k->angle = fabs(ang) < 1e-3 ? 0.0f : (float)ang;
}

/* Keeps the picture of the gradient, so the two ends may slide along its bands */
static void pc_move_linear(const pc_move_t *m, pc_mask_layer_t *k) {
    double dx = k->x1 - k->x0, dy = k->y1 - k->y0;
    double len2 = dx * dx + dy * dy;
    if (len2 < 1e-6) { dx = 0.0; dy = 0.5; len2 = 0.25; }
    pc_spot_move_t s = pc_move_spot(m, k->x0 + 0.5 * dx, k->y0 + 0.5 * dy);
    double det = s.j[0][0] * s.j[1][1] - s.j[0][1] * s.j[1][0];
    if (fabs(det) < 1e-9) return;
    double gx = dx / len2, gy = dy / len2;
    double nx = (s.j[1][1] * gx - s.j[1][0] * gy) / det;
    double ny = (-s.j[0][1] * gx + s.j[0][0] * gy) / det;
    double n2 = nx * nx + ny * ny;
    if (n2 < 1e-9) return;
    nx /= n2; ny /= n2;
    k->x0 = (float)(s.u - 0.5 * nx); k->y0 = (float)(s.v - 0.5 * ny);
    k->x1 = (float)(s.u + 0.5 * nx); k->y1 = (float)(s.v + 0.5 * ny);
}

static void pc_move_face(const pc_move_t *m, pc_face_geom_t *f) {
    if (!f->valid) return;
    float cx = f->fx + 0.5f * f->fw, cy = f->fy + 0.5f * f->fh;
    float rx = 0.5f * f->fw, ry = 0.5f * f->fh;
    pc_move_upright(m, &cx, &cy, &rx, &ry);
    f->fx = cx - rx; f->fy = cy - ry;
    f->fw = 2.0f * rx; f->fh = 2.0f * ry;
    pc_move_upright(m, &f->lex, &f->ley, &f->lerx, &f->lery);
    pc_move_upright(m, &f->rex, &f->rey, &f->rerx, &f->rery);
    pc_move_upright(m, &f->mx, &f->my, &f->mrx, &f->mry);
    pc_move_upright(m, &f->nx, &f->ny, &f->nrx, &f->nry);
}

static int pc_move_init(pc_move_t *m, const pc_edit_params_t *from, const pc_edit_params_t *to, int w, int h) {
    if (w < 1 || h < 1) return 0;
    pc_geom_init(&m->from, from, w, h);
    pc_geom_init(&m->to, to, w, h);
    m->fw0 = m->from.cw * m->from.rw; m->fh0 = m->from.ch * m->from.rh;
    m->fw1 = m->to.cw * m->to.rw;     m->fh1 = m->to.ch * m->to.rh;
    return !pc_geom_same(&m->from, &m->to);
}

static void pc_move_edits(const pc_move_t *m, pc_edit_params_t *p) {
    double min0 = fmin(m->fw0, m->fh0), min1 = fmin(m->fw1, m->fh1);

    int n = pc_clampi(p->dodge_burn_count, 0, PC_MAX_DB_STROKES);
    for (int i = 0; i < n; i++) {
        pc_db_stroke_t *s = &p->dodge_burn_strokes[i];
        pc_move_circle(m, &s->x, &s->y, &s->radius, m->fh0, m->fh1); /* measured against the height */
    }
    n = pc_clampi(p->heal_spot_count, 0, PC_MAX_HEAL_SPOTS);
    for (int i = 0; i < n; i++) {
        pc_heal_spot_t *s = &p->heal_spots[i];
        pc_move_circle(m, &s->x, &s->y, &s->radius, min0, min1);
    }
    n = pc_clampi(p->erase_stroke_count, 0, PC_MAX_ERASE_STROKES);
    for (int i = 0; i < n; i++) {
        pc_erase_stroke_t *s = &p->erase_strokes[i];
        pc_move_circle(m, &s->x, &s->y, &s->radius, min0, min1);
    }
    n = pc_clampi(p->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < n; i++) {
        pc_mask_layer_t *k = &p->masks[i];
        if (k->type == PC_MASK_RADIAL) pc_move_radial(m, k);
        else if (k->type == PC_MASK_LINEAR) pc_move_linear(m, k);
        int sc = pc_clampi(k->stroke_count, 0, PC_MAX_MASK_STROKES);
        for (int j = 0; j < sc; j++) {
            pc_move_circle(m, &k->strokes[j].x, &k->strokes[j].y, &k->strokes[j].radius, min0, min1);
        }
    }
    pc_move_face(m, &p->portrait_face);

    double u, v;
    if (p->sun_amount > 0.01f) {
        pc_move_point(m, p->sun_center_x, p->sun_center_y, &u, &v);
        p->sun_center_x = (float)u; p->sun_center_y = (float)v;
    }
    if (p->lens_blur_amount > 0.01f) {
        pc_move_point(m, p->lens_blur_focus_x, p->lens_blur_focus_y, &u, &v);
        p->lens_blur_focus_x = (float)u; p->lens_blur_focus_y = (float)v;
    }
}

static int pc_same_placement(const pc_edit_params_t *a, const pc_edit_params_t *b) {
    if (a->dodge_burn_count != b->dodge_burn_count || a->heal_spot_count != b->heal_spot_count ||
        a->erase_stroke_count != b->erase_stroke_count || a->mask_count != b->mask_count) return 0;
    if (memcmp(a->dodge_burn_strokes, b->dodge_burn_strokes,
               sizeof(a->dodge_burn_strokes[0]) * (size_t)pc_clampi(a->dodge_burn_count, 0, PC_MAX_DB_STROKES)) != 0 ||
        memcmp(a->heal_spots, b->heal_spots,
               sizeof(a->heal_spots[0]) * (size_t)pc_clampi(a->heal_spot_count, 0, PC_MAX_HEAL_SPOTS)) != 0 ||
        memcmp(a->erase_strokes, b->erase_strokes,
               sizeof(a->erase_strokes[0]) * (size_t)pc_clampi(a->erase_stroke_count, 0, PC_MAX_ERASE_STROKES)) != 0 ||
        memcmp(&a->portrait_face, &b->portrait_face, sizeof(a->portrait_face)) != 0) return 0;
    int n = pc_clampi(a->mask_count, 0, PC_MAX_MASKS);
    for (int i = 0; i < n; i++) {
        const pc_mask_layer_t *k = &a->masks[i], *l = &b->masks[i];
        if (k->type != l->type || k->stroke_count != l->stroke_count || k->x0 != l->x0 || k->y0 != l->y0 ||
            k->x1 != l->x1 || k->y1 != l->y1 || k->rx != l->rx || k->ry != l->ry || k->angle != l->angle ||
            memcmp(k->strokes, l->strokes,
                   sizeof(k->strokes[0]) * (size_t)pc_clampi(k->stroke_count, 0, PC_MAX_MASK_STROKES)) != 0) return 0;
    }
    return a->sun_center_x == b->sun_center_x && a->sun_center_y == b->sun_center_y &&
           a->lens_blur_focus_x == b->lens_blur_focus_x && a->lens_blur_focus_y == b->lens_blur_focus_y;
}

int pc_edit_params_follow_geometry(pc_edit_params_t *params, const pc_edit_params_t *before,
                                   int photo_w, int photo_h) {
    pc_move_t m;
    if (!params || !pc_move_init(&m, before, params, photo_w, photo_h)) return 0;
    if (before && !pc_same_placement(params, before)) return 0;
    pc_move_edits(&m, params);
    return 1;
}

void pc_edit_params_uncrop(pc_edit_params_t *params, int photo_w, int photo_h) {
    if (!params || (params->enabled_tools & PC_TOOL_CROP) == 0) return;
    pc_edit_params_t *cropped = (pc_edit_params_t *)malloc(sizeof(*cropped));
    if (cropped) *cropped = *params;
    params->enabled_tools &= ~(uint32_t)PC_TOOL_CROP;
    if (cropped) pc_edit_params_follow_geometry(params, cropped, photo_w, photo_h);
    free(cropped);
}

void pc_edit_params_place_point(const pc_edit_params_t *params, int photo_w, int photo_h, float *x, float *y) {
    pc_move_t m;
    if (!x || !y || !pc_move_init(&m, NULL, params, photo_w, photo_h)) return;
    double u, v;
    pc_move_point(&m, *x, *y, &u, &v);
    *x = (float)u;
    *y = (float)v;
}

void pc_edit_params_place_face(const pc_edit_params_t *params, int photo_w, int photo_h, pc_face_geom_t *face) {
    pc_move_t m;
    if (face && pc_move_init(&m, NULL, params, photo_w, photo_h)) pc_move_face(&m, face);
}
