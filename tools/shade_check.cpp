// Draws a view of the turntable with the program for the graphics card, but on the processor: for looking at it where
// there is no Mac. KAYATO_STAGE=dir makes the app write the files that this reads.
//   clang++ -O3 -march=native -ffast-math -pthread -o shade_check tools/shade_check.cpp && ./shade_check dir out.rgba
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <thread>
#include <vector>
typedef float float2 __attribute__((ext_vector_type(2)));
typedef float float3 __attribute__((ext_vector_type(3)));
typedef float float4 __attribute__((ext_vector_type(4)));
#define F2(...) ((float2){__VA_ARGS__})
#define F3(...) ((float3){__VA_ARGS__})
#define F4(...) four(__VA_ARGS__)
static inline float4 four(float a, float b, float c, float d) { return (float4){a, b, c, d}; }
static inline float4 four(float3 a, float d) { return (float4){a.x, a.y, a.z, d}; }
#define constant static const
static inline float min(float a, float b) { return a < b ? a : b; }
static inline float max(float a, float b) { return a > b ? a : b; }
static inline float clamp(float x, float a, float b) { return min(max(x, a), b); }
static inline float dot(float2 a, float2 b) { return a.x * b.x + a.y * b.y; }
static inline float dot(float3 a, float3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static inline float length(float2 a) { return sqrtf(dot(a, a)); }
static inline float length(float3 a) { return sqrtf(dot(a, a)); }
static inline float2 normalize(float2 a) { return a / length(a); }
static inline float3 normalize(float3 a) { return a / length(a); }
static inline float3 cross(float3 a, float3 b) { return a.yzx * b.zxy - a.zxy * b.yzx; }
static inline float3 mix(float3 a, float3 b, float t) { return a + (b - a) * t; }
struct Image { int w = 1, h = 1; std::vector<float4> px{F4(0.08f, 0.02f, 0.02f, 1)}; };
typedef const Image &Picture;
struct Map { int n; std::vector<float> z; };
typedef const Map &Depths;
static float4 look_up(Picture t, float2 uv) {
    float x = clamp(uv.x, 0, 1) * t.w - 0.5f, y = clamp(uv.y, 0, 1) * t.h - 0.5f;
    int x0 = (int)max(x, 0), y0 = (int)max(y, 0), x1 = std::min(x0 + 1, t.w - 1), y1 = std::min(y0 + 1, t.h - 1);
    float fx = clamp(x - x0, 0, 1), fy = clamp(y - y0, 0, 1);
    return (t.px[y0 * t.w + x0] * (1 - fx) + t.px[y0 * t.w + x1] * fx) * (1 - fy) + (t.px[y1 * t.w + x0] * (1 - fx) + t.px[y1 * t.w + x1] * fx) * fy;
}
static float depth_at(Depths t, float2 uv) { return t.z[std::clamp((int)(uv.y * t.n), 0, t.n - 1) * t.n + std::clamp((int)(uv.x * t.n), 0, t.n - 1)]; }
static float behind(Depths t, float2 uv, float z) { return z <= depth_at(t, uv) ? 1 : 0; }
#define LOOK const float4 *
#include "../app/assets/turntable.metal"

static std::vector<float> numbers(const std::string &p) { std::vector<float> v; if (FILE *f = fopen(p.c_str(), "rb")) { fseek(f, 0, SEEK_END); v.resize(ftell(f) / 4); rewind(f); if (fread(v.data(), 4, v.size(), f) != v.size()) v.clear(); fclose(f); } return v; }
static Image image(const std::string &dir, const std::string &name) {
    Image im;
    for (auto &e : std::filesystem::directory_iterator(dir)) {
        std::string f = e.path().filename();
        if (f.rfind(name + "-", 0) || sscanf(f.c_str() + name.size() + 1, "%dx%d", &im.w, &im.h) != 2) continue;
        std::vector<unsigned char> b(im.w * im.h * 4);
        FILE *h = fopen(e.path().c_str(), "rb"); if (fread(b.data(), 1, b.size(), h) != b.size()) b.clear(); fclose(h);
        im.px.resize(im.w * im.h);
        auto lin = [](float c) { return c <= 0.04045f ? c / 12.92f : powf((c + 0.055f) / 1.055f, 2.4f); };
        for (int i = 0; i < im.w * im.h; i++) im.px[i] = F4(lin(b[i * 4] / 255.f), lin(b[i * 4 + 1] / 255.f), lin(b[i * 4 + 2] / 255.f), b[i * 4 + 3] / 255.f);
    }
    return im;
}
struct P { float3 s; float q; }; // place on the picture, one over the distance
struct T { P c[3]; float3 l[3], n[3]; int skin, part; };
template <class F> static void fill(const P *c, int w, int y0, int y1, F f) {
    float turn = (c[1].s.x - c[0].s.x) * (c[2].s.y - c[0].s.y) - (c[1].s.y - c[0].s.y) * (c[2].s.x - c[0].s.x);
    if (fabsf(turn) < 1e-9f) return;
    int xa = std::max(0, (int)floorf(std::min({c[0].s.x, c[1].s.x, c[2].s.x}))), xb = std::min(w - 1, (int)ceilf(std::max({c[0].s.x, c[1].s.x, c[2].s.x})));
    int ya = std::max(y0, (int)floorf(std::min({c[0].s.y, c[1].s.y, c[2].s.y}))), yb = std::min(y1 - 1, (int)ceilf(std::max({c[0].s.y, c[1].s.y, c[2].s.y})));
    for (int y = ya; y <= yb; y++) for (int x = xa; x <= xb; x++) {
        float px = x + 0.5f - c[0].s.x, py = y + 0.5f - c[0].s.y;
        float b1 = (px * (c[2].s.y - c[0].s.y) - py * (c[2].s.x - c[0].s.x)) / turn, b2 = ((c[1].s.x - c[0].s.x) * py - (c[1].s.y - c[0].s.y) * px) / turn;
        if (b1 >= 0 && b2 >= 0 && b1 + b2 <= 1) f(x, y, 1 - b1 - b2, b1, b2);
    }
}
int main(int argc, char **argv) {
    if (argc < 3) return 1;
    std::string dir = argv[1];
    auto look = numbers(dir + "/look.f32");
    if (look.size() < ROWS * 4) return 1;
    std::vector<float4> u(ROWS); memcpy(u.data(), look.data(), ROWS * 16);
    int scale = 2, W = (int)u[SIZE].x, H = (int)u[SIZE].y; // twice as fine, then brought together
    u[RIGHT].w *= scale; u[UP].w *= scale; u[AHEAD].w *= scale; W *= scale; H *= scale; u[SIZE].x = W; u[SIZE].y = H;
    Image art = image(dir, "label"), sticker = image(dir, "sticker"), strip = image(dir, "strip"), badge = image(dir, "badge"), ink = image(dir, "ink"), back = image(dir, "back");
    std::vector<T> all; Map map{2048, std::vector<float>(2048 * 2048, 1)};
    for (int part = 0; part < 6; part++) {
        auto v = numbers(dir + "/mesh" + std::to_string(part) + ".f32");
        const float4 *k = &u[part < 5 ? PARTS + part * 4 : LID];
        auto turned = [&](float3 d) { return k[1].xyz * d.x + k[2].xyz * d.y + k[3].xyz * d.z; };
        for (size_t i = 0; i + 24 <= v.size(); i += 24) {
            T t; t.part = part; P sh[3];
            for (int j = 0; j < 3; j++) {
                float *q = &v[i + j * 8]; t.skin = (int)(q[3] + 0.5f);
                t.l[j] = F3(q[0], q[1], q[2]); t.n[j] = turned(F3(q[4], q[5], q[6]));
                float3 p = k[0].xyz + turned(t.l[j]), r = p - u[EYE].xyz; float d = dot(r, u[AHEAD].xyz), m = u[EYE].w * u[AHEAD].w / d;
                t.c[j] = {F3(u[RIGHT].w + dot(r, u[RIGHT].xyz) * m, u[UP].w - dot(r, u[UP].xyz) * m, 0), 1 / d};
                float3 g = p - F3(WIDE / 2, 0, DEEP / 2);
                sh[j] = {F3((dot(g, u[SIDE].xyz) / MAP_MM + 0.5f) * 2048, (dot(g, u[OVER].xyz) / MAP_MM + 0.5f) * 2048, 0.5f - dot(g, u[SUN].xyz) / 1200), 0};
            }
            if (!(part == 3 && u[SUN].w > 1.5f && u[SUN].w < 2.5f)) fill(sh, 2048, 0, 2048, [&](int x, int y, float a, float b, float c) { float z = a * sh[0].s.z + b * sh[1].s.z + c * sh[2].s.z; float &o = map.z[y * 2048 + x]; if (z < o) o = z; });
            all.push_back(t);
        }
    }
    std::vector<float4> out(W * H, F4(0, 0, 0, 0));
    std::atomic<int> next{0};
    auto work = [&] { for (int band; (band = next.fetch_add(32)) < H;) {
        int y1 = std::min(H, band + 32);
        std::vector<float> near(W * 32, 0); std::vector<int> who(W * 32, -1), below(W * 32, -1); std::vector<float> next_near(W * 32, 0);
        for (size_t i = 0; i < all.size(); i++) { const T &t = all[i]; fill(t.c, W, band, y1, [&](int x, int y, float a, float b, float c) { float q = a * t.c[0].q + b * t.c[1].q + c * t.c[2].q; int at = (y - band) * W + x; if (q > near[at]) { near[at] = q; who[at] = (int)i; } if (t.part != 3 && q > next_near[at]) { next_near[at] = q; below[at] = (int)i; } }); }
        for (int y = band; y < y1; y++) for (int x = 0; x < W; x++) {
            int at = (y - band) * W + x;
            float m = u[EYE].w * u[AHEAD].w;
            float3 ray = u[AHEAD].xyz * m + u[RIGHT].xyz * (x + 0.5f - u[RIGHT].w) + u[UP].xyz * (u[UP].w - y - 0.5f), see = normalize(ray);
            float4 c = F4(0, 0, 0, 0); float far = 1e9f;
            auto lit = [&](int i) {
                const T &t = all[i]; float b[3] = {0, 0, 0};
                fill(t.c, W, y, y + 1, [&](int X, int, float a, float e, float g) { if (X == x) { b[0] = a * t.c[0].q; b[1] = e * t.c[1].q; b[2] = g * t.c[2].q; } });
                float s = b[0] + b[1] + b[2]; for (float &e : b) e /= s;
                float3 l = t.l[0] * b[0] + t.l[1] * b[1] + t.l[2] * b[2], n = normalize(t.n[0] * b[0] + t.n[1] * b[1] + t.n[2] * b[2]);
                const float4 *k = &u[t.part < 5 ? PARTS + t.part * 4 : LID]; float3 p = k[0].xyz + k[1].xyz * l.x + k[2].xyz * l.y + k[3].xyz * l.z;
                float light = reach(u.data(), map, p + n * 0.7f, hash2(x, y));
                float hides = u[SUN].w > 1.5f && u[SUN].w < 2.5f && (t.skin == Vinyl || t.skin == VinylUnder) ? stain(u.data(), ink, l, t.skin == VinylUnder).w : 1;
                if (hides == 1 || far > 1e8f) far = length(p - u[EYE].xyz);
                return F4(colour(u.data(), t.skin, p, n, see, l, light, art, art, sticker, strip, ink, ink, back), hides);
            };
            if (who[at] >= 0) { c = lit(who[at]); if (c.w < 1 && below[at] >= 0) { float f = far; c = c + lit(below[at]) * (1 - c.w); far = f; } }
            float hit[5]; int o[5] = {0, 1, 2, 3, 4};
            for (int i = 0; i < 5; i++) { const float4 *q = &u[PANES + i * 4]; float d = dot(see, q[3].xyz); hit[i] = -1; if (fabsf(d) < 1e-6f) continue; float t = dot(q[0].xyz - u[EYE].xyz, q[3].xyz) / d; float3 f = u[EYE].xyz + see * t - q[0].xyz; float a = dot(f, q[1].xyz), b = dot(f, q[2].xyz); if (t < far && a >= b * q[2].w && a <= q[0].w - b * q[3].w && b >= 0 && b <= q[1].w) hit[i] = t; }
            std::sort(o, o + 5, [&](int a, int b) { return hit[a] > hit[b]; });
            for (int i : o) if (hit[i] > 0) { float4 g = pane(u.data(), i, u[EYE].xyz + see * hit[i], see, badge, art, ink, back); c = g + c * (1 - g.w); }
            out[y * W + x] = c;
        }
    } };
    std::vector<std::thread> crew; for (unsigned i = 0; i < std::thread::hardware_concurrency(); i++) crew.emplace_back(work);
    for (auto &t : crew) t.join();
    int w = W / scale, h = H / scale; std::vector<unsigned char> px(w * h * 4);
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
        float4 c = F4(0, 0, 0, 0); for (int j = 0; j < scale; j++) for (int i = 0; i < scale; i++) c += out[(y * scale + j) * W + x * scale + i] / (float)(scale * scale);
        if (c.w < 0.002f) continue;
        for (int i = 0; i < 3; i++) px[(y * w + x) * 4 + i] = (unsigned char)(tone(c[i] / c.w) * 255 + 0.5f);
        px[(y * w + x) * 4 + 3] = (unsigned char)(clamp(c.w, 0, 1) * 255 + 0.5f);
    }
    FILE *f = fopen(argv[2], "wb"); fwrite(px.data(), 1, px.size(), f); fclose(f);
    printf("%d x %d, %zu triangles\n", w, h, all.size());
}
