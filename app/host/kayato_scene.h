// Where the sleeves of the COVERS window stand and how they move, in numbers only: nothing is drawn here. The Mac's
// layers take their places from it, and on Linux it runs without a picture, for the tests. The measures are those of
// KAYATO for Home Assistant (card/src/scene.ts). One is the side of an LP's sleeve; x goes right, y up, z to the eye.
#pragma once
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef enum { STAND, CAROUSEL, FLOW } ShelfView;
typedef enum { GOLD, SHOP, WALNUT, ACRYLIC } ShelfDesign;
// The stand of walnut is a shelf: one sleeve in front, of the others the spines.
typedef enum { CRATE, SHELF, RING, ROW } ShelfWay;
static inline ShelfWay shelf_way(ShelfView v, ShelfDesign d) { return v == STAND ? (d == WALNUT ? SHELF : CRATE) : v == CAROUSEL ? RING : ROW; }

// The eye: its distance, the degrees it looks down, the point in the middle of the picture, the sleeve's side as a part
// of the picture's height, the most of its width, and how many sleeves are seen before and behind the front one.
typedef struct { double far, down, to[3], size, wide; int seen[2]; } ShelfEye;
static const ShelfEye SHELF_EYES[4] = {
    { 4.4, 24, { 0, 0.47, -0.12 }, 0.6, 0.64, { 1, 13 } },
    { 3.6, 9, { 0, 0.46, 0 }, 0.56, 0.44, { 18, 18 } },
    { 2.7, 3, { 0, 0.36, 0 }, 0.6, 0.56, { 4, 4 } },
    { 2.7, 3, { 0, 0.36, 0 }, 0.62, 0.52, { 9, 9 } },
};
#define SHELF_THICK 0.016
#define SHELF_WALL 0.045
// The crate inside: half its width, front, back, height of the front and of the other walls.
#define CRATE_HALF 0.56
#define CRATE_FRONT 0.24
#define CRATE_BACK (-1.12)
#define CRATE_LOW 0.25
#define CRATE_HIGH 0.4
#define LEDGE_HIGH 0.06
// The pictures of the rooms: how high they are in sleeves, and how much wider than high.
static const double SHELF_ROOMS[3][2] = { { 1.72, 2.4 }, { 2.3, 1.9 }, { 1.95, 2.2 } };
static inline int shelf_room(ShelfWay w) { return w == CRATE ? 0 : w == SHELF ? 1 : 2; }
#define GAP_CRATE 0.074
#define GAP_SHELF 0.034
#define GAP_ROW 0.2
#define RING_STEP (3.14159265358979323846 / 6)
#define RING_RADIUS 1.95
#define CARD_HIGH 1.075

typedef struct { double x, y, z, turn, tilt, light, there; } ShelfSpot;
static inline double shelf_clamp(double x, double lo, double hi) { return x < lo ? lo : x > hi ? hi : x; }
static inline double shelf_smooth(double t) { return t * t * (3 - 2 * t); }
static inline double shelf_sign(double x) { return (x > 0) - (x < 0); }

// Where a sleeve stands that is `d` places behind the front one. `luck`, 0 to 1, is its own, for nothing stands quite
// straight; `rush` is the speed of leafing in sleeves a second, to which those behind give way a little.
static inline ShelfSpot shelf_place(ShelfWay at, double d, double luck, double rush) {
    double odd = luck * 2 - 1, away = fabs(d), t = shelf_clamp(d, -1, 1), near = fabs(t);
    if (at == RING) {
        double a = d * RING_STEP;
        return (ShelfSpot){ RING_RADIUS * sin(a), 0, RING_RADIUS * (cos(a) - 1), d * 30, 0, shelf_clamp(1.02 - away * 0.17, 0.3, 1), shelf_clamp(4.4 - away, 0, 1) };
    }
    if (at == ROW) {
        double e = shelf_smooth(near) * shelf_sign(d);
        return (ShelfSpot){ e * 0.74 + (d - t) * GAP_ROW, 0, -0.5 * fabs(e), -64 * e, 0, shelf_clamp(1 - near * 0.16 - fmax(0, away - 1) * 0.07, 0.3, 1), shelf_clamp(9 - away, 0, 1) };
    }
    if (at == SHELF) { // drawn out towards the eye, turned, and set on the ledge
        double e = shelf_smooth(near), down = shelf_smooth(shelf_clamp((near - 0.78) / 0.22, 0, 1)), arc = sin(3.14159265358979323846 * e);
        return (ShelfSpot){ shelf_sign(d) * (0.93 * e + fmax(0, away - 1) * GAP_SHELF), LEDGE_HIGH * (1 - down) + 0.05 * arc, 0.05 - 0.25 * e + 0.34 * arc + odd * 0.012 * e, 90 * e, 7 * (1 - e), 1 - 0.12 * e, 1 };
    }
    // the front one leans back a little; pulled over it falls by its own weight, slowly at first
    double over = shelf_clamp(-d, 0, 1), fall = over * over * (1.9 - 0.9 * over), back = shelf_clamp(d, 0, 1);
    return (ShelfSpot){ odd * 0.014, 0, d >= 0 ? -d * GAP_CRATE : -d * 0.12, odd * 0.9,
        9 + odd * 0.5 * back + shelf_clamp(rush * 0.35, -3, 3) * back * shelf_clamp(1.4 - d * 0.12, 0, 1) - fall * 70,
        d > 0 ? shelf_clamp(1 - d * 0.035, 0.45, 1) : 1 - fall * 0.3, shelf_clamp((1 - over) * 4, 0, 1) };
}
// The divider with a letter, just before the sleeve at `d`: it falls before that comes to the front.
static inline ShelfSpot shelf_divider(double d) { return shelf_place(CRATE, d < 0.5 ? (d - 0.5) * 2 : d - 0.5, 0.5, 0); }

// Follows a goal like a thing with weight: quickly, and at the end a little too far.
static inline void shelf_follow(double *at, double to, double *speed, double dt) {
    for (double left = dt; left > 1e-6; left -= 1.0 / 240) { // small steps: a late picture must not throw it about
        double h = fmin(left, 1.0 / 240);
        *speed += ((to - *at) * 150 - *speed * 21) * h;
        *at += *speed * h;
    }
}
static inline double shelf_luck(uint64_t key) { key ^= key >> 31; key *= 0x9E3779B97F4A7C15ull; key ^= key >> 29; return (double)(key % 10007) / 10006; }

// ---- matrices: p' = M p for columns, m[row][column]
typedef struct { double m[4][4]; } Mat;
static inline Mat mat_mul(Mat a, Mat b) {
    Mat r;
    for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) { r.m[i][j] = 0; for (int k = 0; k < 4; k++) r.m[i][j] += a.m[i][k] * b.m[k][j]; }
    return r;
}
static inline Mat mat_move(double x, double y, double z) { return (Mat){ { { 1, 0, 0, x }, { 0, 1, 0, y }, { 0, 0, 1, z }, { 0, 0, 0, 1 } } }; }
static inline Mat mat_size(double k) { return (Mat){ { { k, 0, 0, 0 }, { 0, k, 0, 0 }, { 0, 0, k, 0 }, { 0, 0, 0, 1 } } }; }
static inline Mat mat_turn(double degrees) { double a = degrees * 3.14159265358979323846 / 180, c = cos(a), s = sin(a); return (Mat){ { { c, 0, s, 0 }, { 0, 1, 0, 0 }, { -s, 0, c, 0 }, { 0, 0, 0, 1 } } }; }
// Positive: the upper edge goes away from the eye.
static inline Mat mat_tilt(double degrees) { double a = degrees * 3.14159265358979323846 / 180, c = cos(a), s = sin(a); return (Mat){ { { 1, 0, 0, 0 }, { 0, c, s, 0 }, { 0, -s, c, 0 }, { 0, 0, 0, 1 } } }; }
// From the scene, in points, to the picture, whose middle is 0, 0.
static inline Mat shelf_eye(ShelfWay w, double s) {
    const ShelfEye *e = &SHELF_EYES[w];
    Mat p = mat_size(1);
    p.m[3][2] = -1 / (e->far * s);
    return mat_mul(p, mat_mul(mat_tilt(-e->down), mat_move(-e->to[0] * s, -e->to[1] * s, -e->to[2] * s)));
}
static inline Mat shelf_mat(Mat eye, ShelfSpot p, double s, double k) { return mat_mul(eye, mat_mul(mat_move(p.x * s, p.y * s, p.z * s), mat_mul(mat_turn(p.turn), mat_mul(mat_tilt(p.tilt), mat_size(k))))); }
// The sides of a sleeve, each a flat piece whose own middle or lower middle is 0, 0: see shelf_size.
typedef enum { FACE, REAR, TOP, SPINE, OPEN, MIRROR, GROUND, SHELF_SIDES } ShelfSide;
static inline void shelf_size(ShelfSide f, double s, double *w, double *h) {
    double t = SHELF_THICK * s;
    *w = f == SPINE || f == OPEN ? t : f == GROUND ? 1.08 * s : s;
    *h = f == TOP ? t : f == GROUND ? 0.1 * s : s;
}
static inline bool shelf_middle(ShelfSide f) { return f == TOP || f == GROUND; } // 0, 0 is its middle, else the middle of its lower edge
// `flip`: the sleeve is being turned over by so many degrees.
static inline Mat shelf_side(Mat body, ShelfSide f, double s, double flip) {
    double t = SHELF_THICK * s / 2;
    Mat m = mat_size(1), card = flip == 0 || f == MIRROR || f == GROUND ? body : mat_mul(body, mat_turn(flip));
    switch (f) {
        case FACE: m = mat_move(0, 0, t); break;
        case REAR: m = mat_mul(mat_turn(180), mat_move(0, 0, t)); break;
        case TOP: m = (Mat){ { { 1, 0, 0, 0 }, { 0, 0, 1, s }, { 0, -1, 0, 0 }, { 0, 0, 0, 1 } } }; break;
        case SPINE: m = (Mat){ { { 0, 0, -1, -s / 2 }, { 0, 1, 0, 0 }, { 1, 0, 0, 0 }, { 0, 0, 0, 1 } } }; break;
        case OPEN: m = (Mat){ { { 0, 0, 1, s / 2 }, { 0, 1, 0, 0 }, { -1, 0, 0, 0 }, { 0, 0, 0, 1 } } }; break;
        case MIRROR: m = (Mat){ { { 1, 0, 0, 0 }, { 0, -1, 0, 0 }, { 0, 0, 1, 0 }, { 0, 0, 0, 1 } } }; break;
        default: m = (Mat){ { { 1, 0, 0, 0 }, { 0, 0, 1, 0 }, { 0, -1, 0, 0 }, { 0, 0, 0, 1 } } }; break;
    }
    return mat_mul(card, m);
}
static inline bool shelf_shows(ShelfWay w, ShelfSide f) {
    switch (f) { case FACE: return true; case REAR: return w != CRATE; case TOP: return w != RING && w != ROW; case SPINE: case OPEN: return w != CRATE; case MIRROR: return w == RING || w == ROW; default: return w != CRATE; }
}
static inline bool mat_point(Mat m, double x, double y, double out[2]) {
    double w = m.m[3][0] * x + m.m[3][1] * y + m.m[3][3];
    if (w < 0.05) return false;
    out[0] = (m.m[0][0] * x + m.m[0][1] * y + m.m[0][3]) / w;
    out[1] = (m.m[1][0] * x + m.m[1][1] * y + m.m[1][3]) / w;
    return true;
}
// The four corners of a side in the picture; false when it is seen from behind or is beside the eye.
static inline bool shelf_corners(Mat m, ShelfSide f, double s, double q[4][2]) {
    double w, h;
    shelf_size(f, s, &w, &h);
    double lo = shelf_middle(f) ? -h / 2 : 0, hi = lo + h;
    if (!mat_point(m, -w / 2, lo, q[0]) || !mat_point(m, w / 2, lo, q[1]) || !mat_point(m, w / 2, hi, q[2]) || !mat_point(m, -w / 2, hi, q[3])) return false;
    double area = 0;
    for (int i = 0; i < 4; i++) { int j = (i + 1) % 4; area += q[i][0] * q[j][1] - q[j][0] * q[i][1]; }
    return f == MIRROR ? area < 0 : area > 2;
}
static inline bool shelf_inside(double q[4][2], double x, double y) {
    for (int i = 0; i < 4; i++) { int j = (i + 1) % 4; if ((q[j][0] - q[i][0]) * (y - q[i][1]) - (q[j][1] - q[i][1]) * (x - q[i][0]) < 0) return false; }
    return true;
}

// ---- the row, and the hand that leafs through it
// What a hand did, for Blood: put the front one on, turn it over, another view, the whole screen, another design.
enum { SHELF_PUT = 1, SHELF_LEAF, SHELF_VIEW, SHELF_FULL, SHELF_DESIGN };
enum { SHELF_SMALL = 1 }; // flags of a sleeve: a single or a CD, smaller than the others where they stand together
#define SHELF_DOUBLE 0.3
typedef struct {
    ShelfView view; ShelfDesign design;
    double w, h, s; // the picture and the side of a sleeve, in points
    size_t n; uint64_t *key; uint8_t *flag, *letter; // a letter begins before this sleeve, or 0
    double at, to, speed, lift, lift_to, lift_until;
    double flip; int flipping; double flip_t; bool swap; // turned over: degrees, 1 going and 2 coming, seconds; swap: now it shows its other side
    struct { bool on, far; double x, y, at, t, v; long hit; } grip;
    double tapped, tap_until; long tap_hit; // a click that may still become two
    double rolled, roll;
    bool calm; // the system asks for less movement
    int did[8]; int did_n;
} Shelf;

static inline ShelfWay shelf_at(const Shelf *c) { return shelf_way(c->view, c->design); }
static inline long shelf_front(const Shelf *c) { return c->n ? (long)shelf_clamp(round(c->to), 0, (double)c->n - 1) : -1; }
static inline void shelf_did(Shelf *c, int what) { if (c->did_n < 8) c->did[c->did_n++] = what; }
static inline int shelf_asked(Shelf *c) { if (!c->did_n) return 0; int k = c->did[0]; memmove(c->did, c->did + 1, (size_t)--c->did_n * sizeof c->did[0]); return k; }
static inline void shelf_fit(Shelf *c, double w, double h) { const ShelfEye *e = &SHELF_EYES[shelf_at(c)]; c->w = w; c->h = h; c->s = fmin(h * e->size, w * e->wide); }
static inline void shelf_look(Shelf *c, ShelfView v, ShelfDesign d) { c->view = v; c->design = d; shelf_fit(c, c->w, c->h); }
// A new row; the front one is at `front`. `stay`: it is the same sleeve as before.
static inline bool shelf_row(Shelf *c, const uint64_t *key, const uint8_t *flag, const uint8_t *letter, size_t n, size_t front, bool stay) {
    uint64_t *k = malloc((n + 1) * sizeof *k); uint8_t *f = malloc(n + 1), *l = malloc(n + 1);
    if (!k || !f || !l) { free(k); free(f); free(l); return false; }
    if (n) { memcpy(k, key, n * sizeof *k); memcpy(f, flag, n); memcpy(l, letter, n); }
    free(c->key); free(c->flag); free(c->letter);
    c->key = k; c->flag = f; c->letter = l; c->n = n;
    double i = n ? (double)(front < n ? front : n - 1) : 0;
    c->at = stay ? i + shelf_clamp(c->at - c->to, -1, 1) : i;
    c->to = i;
    if (!stay) { c->speed = 0; c->flipping = 0; c->flip = 0; c->lift = c->lift_to = 0; }
    c->grip.on = false; c->tap_until = 0; c->tapped = -1;
    return true;
}
static inline void shelf_go(Shelf *c, double i) {
    double to = shelf_clamp(i, 0, c->n ? (double)c->n - 1 : 0), seen = SHELF_EYES[shelf_at(c)].seen[1];
    // a long way is not run past every sleeve
    if (fabs(to - c->at) > seen + 1) c->at = to - shelf_sign(to - c->at) * (seen + 1);
    if (c->calm) { c->at = to; c->speed = 0; }
    if (round(to) != round(c->to)) { c->flipping = 0; c->flip = 0; }
    c->to = to;
}
// The front sleeve is drawn out for `secs` seconds: its record is put on.
static inline void shelf_lift(Shelf *c, double now, double secs) { c->lift_to = 1; c->lift_until = now + secs; }
static inline void shelf_flip(Shelf *c) { if (c->calm) { c->swap = true; return; } c->flipping = 1; c->flip_t = 0; }
// Moves on by `dt` seconds. True while something moves.
static inline bool shelf_step(Shelf *c, double now, double dt) {
    dt = shelf_clamp(dt, 0, 0.05);
    if (c->tap_until && now > c->tap_until) {
        c->tap_until = 0;
        if (c->tap_hit == shelf_front(c)) shelf_did(c, SHELF_LEAF); else if (c->tap_hit >= 0) shelf_go(c, (double)c->tap_hit);
    }
    bool held = c->grip.on && c->grip.far;
    if (!held) shelf_follow(&c->at, c->to, &c->speed, dt);
    if (!held && fabs(c->to - c->at) < 0.002 && fabs(c->speed) < 0.02) { c->at = c->to; c->speed = 0; }
    if (c->lift_to > 0 && now > c->lift_until) c->lift_to = 0;
    double way = c->lift_to - c->lift;
    c->lift = fabs(way) < 0.01 ? c->lift_to : c->lift + way * (1 - exp(-dt * 9));
    if (c->flipping) {
        c->flip_t += dt;
        double long_ = c->flipping == 1 ? 0.19 : 0.23, t = shelf_clamp(c->flip_t / long_, 0, 1);
        c->flip = c->flipping == 1 ? 90 * t * t : -90 * (1 - t) * (1 - t);
        if (t >= 1) { c->flip_t = 0; if (c->flipping == 1) { c->flipping = 2; c->flip = -90; c->swap = true; } else { c->flipping = 0; c->flip = 0; } }
    }
    return held || c->at != c->to || c->speed != 0 || c->lift != c->lift_to || c->lift_to > 0 || c->flipping || c->tap_until > 0;
}
// The first and the last sleeve that is seen; false when there is none.
static inline bool shelf_seen(const Shelf *c, long *from, long *until) {
    const ShelfEye *e = &SHELF_EYES[shelf_at(c)];
    *from = (long)fmax(0, ceil(c->at) - e->seen[0]);
    *until = (long)fmin((double)c->n - 1, floor(c->at) + e->seen[1]);
    return c->n > 0 && *from <= *until;
}
// Where sleeve `i` is now, how much smaller it is, and how far in front it is drawn.
static inline ShelfSpot shelf_spot(const Shelf *c, long i, double *k, int *over) {
    ShelfWay w = shelf_at(c);
    double d = (double)i - c->at;
    ShelfSpot p = shelf_place(w, d, shelf_luck(c->key[i]), c->speed);
    if (i == shelf_front(c) && c->lift > 0) {
        double u = c->lift;
        p.y += u * (w == CRATE ? 0.95 : 0.2); p.z += u * (w == CRATE ? 0.05 : 0.3); p.tilt *= 1 - u;
        p.there *= shelf_clamp((1 - u) * 4, 0, 1);
    }
    *k = (c->flag[i] & SHELF_SMALL) && (w == CRATE || w == SHELF) ? 0.571 : 1;
    *over = w == CRATE ? 700 - (int)round(d * 20) : 450 - (int)round(fabs(d) * 10) + (fabs(d) < 0.5 ? 40 : 0);
    return p;
}
// The sleeve under a point of the picture, whose middle is 0, 0 and in which y goes up; -1 = none.
static inline long shelf_hit(const Shelf *c, double x, double y) {
    long from, until, best = -1;
    int high = -1;
    if (!shelf_seen(c, &from, &until)) return -1;
    ShelfWay w = shelf_at(c);
    Mat eye = shelf_eye(w, c->s);
    for (long i = from; i <= until; i++) {
        double k, q[4][2]; int over;
        ShelfSpot p = shelf_spot(c, i, &k, &over);
        if (over <= high || p.there < 0.1) continue;
        Mat m = shelf_mat(eye, p, c->s, k);
        for (int f = FACE; f <= OPEN; f++) if (shelf_shows(w, (ShelfSide)f) && shelf_corners(shelf_side(m, (ShelfSide)f, c->s, 0), (ShelfSide)f, c->s, q) && shelf_inside(q, x, y)) { best = i; high = over; break; }
    }
    return best;
}
static inline void shelf_down(Shelf *c, double x, double y, double now) { if (c->n) { c->grip.on = true; c->grip.far = false; c->grip.x = x; c->grip.y = y; c->grip.at = c->at; c->grip.t = now; c->grip.v = 0; c->grip.hit = shelf_hit(c, x, y); } }
static inline void shelf_drag(Shelf *c, double x, double y, double now) {
    static const double PART[4] = { 0.28, 0.4, 0.62, 0.36 };
    if (!c->grip.on) return;
    double dx = x - c->grip.x, dy = y - c->grip.y, was = c->at;
    ShelfWay w = shelf_at(c);
    if (!c->grip.far && hypot(dx, dy) < 8) return;
    c->grip.far = true;
    // pulling a sleeve towards oneself brings the next one, and so does a stroke to the left
    double way = (w == CRATE && fabs(dy) > fabs(dx) ? -dy : -dx) / (c->s * PART[w]), dt = fmax(0.001, now - c->grip.t);
    c->at = shelf_clamp(c->grip.at + way, -0.3, (double)c->n - 0.7);
    c->grip.v = c->grip.v * 0.6 + (c->at - was) / dt * 0.4;
    c->grip.t = now;
    c->speed = c->grip.v;
    if (round(c->at) != round(c->to)) { c->flipping = 0; c->flip = 0; c->to = shelf_clamp(round(c->at), 0, (double)c->n - 1); }
}
static inline void shelf_up(Shelf *c, double now) {
    if (!c->grip.on) return;
    c->grip.on = false;
    if (c->grip.far) {
        double flick = now - c->grip.t < 0.08 ? c->grip.v * 0.5 : 0;
        c->speed = shelf_clamp(c->speed, -20, 20);
        shelf_go(c, round(c->at + shelf_clamp(flick, -8, 8)));
        return;
    }
    // the first click waits whether a second one comes
    if (now - c->tapped < SHELF_DOUBLE) {
        c->tap_until = 0; c->tapped = -1;
        // on a sleeve, wherever it stands, they put it on; beside the sleeves they change the view. The first one counts
        if (c->tap_hit < 0) { shelf_did(c, SHELF_VIEW); return; }
        shelf_go(c, (double)c->tap_hit);
        shelf_did(c, SHELF_PUT);
        return;
    }
    c->tapped = now; c->tap_until = now + SHELF_DOUBLE; c->tap_hit = c->grip.hit;
}
// The wheel of a mouse goes one sleeve a notch. Two fingers on a trackpad push the row itself along (`fine`), by points.
static inline void shelf_wheel(Shelf *c, double by, bool fine, double now) {
    if (by == 0 || !c->n) return;
    if (fine) {
        if (now - c->rolled > 0.25) c->roll = 0;
        c->rolled = now;
        c->roll += by / (c->s * 0.16);
        double whole = trunc(c->roll);
        if (whole != 0) { c->roll -= whole; shelf_go(c, round(c->to) + whole); }
        return;
    }
    if (now - c->rolled < 0.07) return;
    c->rolled = now;
    shelf_go(c, round(c->to) + shelf_sign(by));
}
