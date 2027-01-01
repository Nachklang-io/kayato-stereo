// The turntable on the graphics card. The same model and light as src/scene/view.blood, with more of the room in it:
// surfaces mirror each other, shadows grow softer with distance, the record warps a little as it turns.
// The first part is written so that a C++ compiler takes it too (tools/shade_check.cpp): F2, F3 and F4 make vectors.
#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#define F2 float2
#define F3 float3
#define F4 float4
typedef texture2d<float> Picture;
typedef depth2d<float> Depths;
constexpr sampler smooth_print(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
constexpr sampler smooth_depth(filter::linear, compare_func::less_equal, address::clamp_to_edge);
static inline float4 look_up(Picture t, float2 uv) { return t.sample(smooth_print, uv); }
static inline float behind(Depths t, float2 uv, float z) { return t.sample_compare(smooth_depth, uv, z, level(0)); }
static inline float depth_at(Depths t, float2 uv) { return t.sample(smooth_print, uv, level(0)); }
#define LOOK constant float4 *
#endif

// ---- what the app hands over, in rows of four numbers; see Look in src/tt/stage.blood
#define EYE 0       // place, distance of the picture plane
#define RIGHT 1     // direction, middle of the picture across
#define UP 2        // direction, front edge in the picture
#define AHEAD 3     // direction, pixels a millimetre
#define SIZE 4      // width, height, turn of the platter, seconds
#define SUN 5       // direction to the main light; the vinyl: 0 black, 1 coloured, 2 something behind it can be seen, 3 a picture
#define PAINT 6     // colour of the plinth, 1 when it is black
#define AIM 7       // radius and angle of the groove under the raised needle, its strength, number of titles
#define DISC 8      // first and last radius of the grooves, radius of the label, how much of the record shows
#define SIDE 9      // axes of the shadow map
#define OVER 10
#define PARTS 11    // five places of four rows: at, x, y, z
#define PANES 31    // five panes of the cover: corner and length, side and width, side and how much the near end draws in along it, direction and the same for the far end
#define CUTS 51     // radii at which the titles begin
#define MISC 59     // record on the platter, radius of the record, side B faces up, 1 = the grooves are averaged within a pixel
#define ROOM 60     // the room's axes as the model sees them: the turntable can be turned in the hand, the light stays
#define LID 63      // the place of what is fixed to the cover: at, x, y, z
#define BACK 67     // 1 when a picture stands behind it on the whole screen
#define ROWS 68

constant float WIDE = 420, DEEP = 340, HUB_X = 169, HUB_Z = 154, STRIP = 26.5, STRIP_Y = -1.2, ARM_X = 360, ARM_Z = 63, STICK_Z = 68, PLATE_X = 336, PLATE_Y = -3;
constant float PT = 1140.0 / 420.0, REC = 13.8;
constant float MAP_MM = 640; // side of the field the shadow map covers

enum { Plinth, Black, Satin, Gloss, Alu, Brushed, Chrome, Mat, Vinyl, Label, Sticker, Cream, Rubber, Strip, Gun, Gold, Bronze, White, Red, Green, Blue, VinylUnder, LabelUnder, Gap };

static inline float hash2(float x, float y) { float v = sin(x * 127.1 + y * 311.7) * 43758.5453; return v - floor(v); }
static inline float edge(float a, float b, float x) { float t = clamp((x - a) / (b - a), 0.0f, 1.0f); return t * t * (3 - 2 * t); }

// ---- the room: a dim wall, two soft lights, a bar. `soft` 0 is a mirror, 1 nearly dull.
static inline float3 room(float3 d, float soft) {
    float y = d.y;
    float wall = 0.030f + 0.045f * max(0.0f, y) + 0.05f * edge(-0.25f - soft, 0.1f + soft, y) * edge(0.5f + soft, 0.0f - soft * 0.5f, y);
    float e = 0.012f + soft * 0.42f;
    float big = edge(0.93f - e, 0.93f + e * 0.5f, dot(d, F3(-0.421f, 0.822f, 0.391f)));
    float slim = edge(0.965f - e * 0.8f, 0.965f + e * 0.4f, dot(d, F3(0.60f, 0.70f, -0.387f)));
    float bar = edge(0.045f + e, 0.02f, fabs(dot(d, F3(0, 0.707f, 0.707f)) - 0.20f)) * edge(-0.2f, 0.3f, y);
    float k = 1 / (1 + soft * 2.2f);
    // the big light is a window: thin bars divide it where a surface is smooth enough to show them
    float3 q = d - F3(-0.421f, 0.822f, 0.391f) * dot(d, F3(-0.421f, 0.822f, 0.391f));
    float cross_bar = 1 - 0.75f * edge(0.05f, 0.0f, soft) * max(edge(0.014f, 0.008f, fabs(q.x)), edge(0.014f, 0.008f, fabs(q.z)));
    return F3(1.0f, 0.985f, 0.95f) * (wall + big * 2.3f * k * cross_bar + bar * 0.35f * k) + F3(0.86f, 0.93f, 1.0f) * (slim * 1.3f * k);
}
// from the model into the room, and back
static inline float3 stood(LOOK u, float3 d) { return F3(dot(d, u[ROOM].xyz), dot(d, u[ROOM + 1].xyz), dot(d, u[ROOM + 2].xyz)); }
static inline float3 lain(LOOK u, float3 d) { return u[ROOM].xyz * d.x + u[ROOM + 1].xyz * d.y + u[ROOM + 2].xyz * d.z; }
// windows and dark walls behind the listener, which bare metal mirrors
static inline float windows(float3 d) {
    float s = d.x;
    return edge(0.5f, 0.2f, fabs(d.y)) * (edge(-0.72f, -0.66f, s) * edge(-0.46f, -0.52f, s) + 0.8f * edge(0.30f, 0.34f, s) * edge(0.52f, 0.47f, s) + 0.35f * edge(-0.16f, -0.10f, s) * edge(0.05f, 0.0f, s));
}

// The picture behind the turntable, as a mirror shows it that looks along `d` in the room: it stands in front of it too.
static inline float3 backdrop(LOOK u, Picture back, float3 d) {
    return u[BACK].x < 0.5f ? F3(0, 0, 0) : look_up(back, F2(0.5f + 0.48f * d.x, 0.5f - 0.48f * d.y)).xyz;
}

// ---- shadow: how much of the main light reaches a point. The farther the part that is in the way, the softer.
// places spread evenly over a round spot; each pixel turns them by its own angle
constant float2 SPOT8[8] = { {0.250000f, 0.000000f}, {-0.319290f, 0.292496f}, {0.048872f, -0.556877f}, {0.402445f, 0.524917f}, {-0.738535f, -0.130636f}, {0.699604f, -0.445032f}, {-0.234003f, 0.870484f}, {-0.446273f, -0.859268f} };
constant float2 SPOT20[20] = { {0.158114f, 0.000000f}, {-0.201937f, 0.184991f}, {0.030909f, -0.352200f}, {0.254528f, 0.331987f}, {-0.467091f, -0.082621f}, {0.442469f, -0.281463f}, {-0.147996f, 0.550543f}, {-0.282248f, -0.543449f}, {0.612363f, 0.223633f}, {-0.637061f, 0.262971f}, {0.307104f, -0.656268f}, {0.226945f, 0.723530f}, {-0.684011f, -0.396396f}, {0.802421f, -0.176412f}, {-0.489703f, 0.696557f}, {-0.113136f, -0.873041f}, {0.694529f, 0.585345f}, {-0.934615f, 0.038653f}, {0.681727f, -0.678416f}, {-0.045606f, 0.986367f} };
static inline float reach(LOOK u, Depths map, float3 p, float grain) {
    float3 q = p - F3(WIDE * 0.5f, 0, DEEP * 0.5f);
    float2 at = F2(dot(q, u[SIDE].xyz), dot(q, u[OVER].xyz)) / MAP_MM + 0.5f;
    float z = 0.5f - dot(q, u[SUN].xyz) / 1200.0f;
    if (at.x < 0.01f || at.y < 0.01f || at.x > 0.99f || at.y > 0.99f) return 1;
    float a = grain * 6.2831853f, near = 0, n = 0;
    float2 ax = F2(cos(a), sin(a)), ay = F2(-ax.y, ax.x);
    for (int i = 0; i < 8; i++) {
        float2 o = SPOT8[i];
        float d = depth_at(map, at + (ax * o.x + ay * o.y) * (9 / MAP_MM));
        if (d < z - 0.0012f) { near += d; n += 1; }
    }
    if (n < 0.5f) return 1;
    float wide = clamp((z - near / n) * 1200 * 0.075f, 0.7f, 9.0f) / MAP_MM, sum = 0;
    for (int i = 0; i < 20; i++) {
        float2 o = SPOT20[i];
        sum += behind(map, at + (ax * o.x + ay * o.y) * wide, z - 0.0009f);
    }
    return sum / 20;
}

// ---- the record's face
struct Face { float3 base; float3 extra; float soft; };
static inline float3 label_print(Picture art, float3 local, float radius, bool under) {
    float2 uv = F2(local.x, under ? -local.z : local.z) / (2 * radius) + 0.5f;
    return look_up(art, uv).xyz * 0.62f;
}
static inline float groove_gap(LOOK u, float r) { // bare rings: between the titles, at the edge, round the label
    float g = 1;
    if (r > u[DISC].x || r < u[DISC].y) g = 0.16f;
    int n = int(u[AIM].w);
    for (int i = 1; i < n; i++) { float at = u[CUTS + i / 4][i % 4]; g = min(g, 0.16f + 0.84f * edge(0.25f, 0.55f, fabs(r - at - 0.25f))); }
    return g;
}

// Vinyl of another colour, from its picture; the fourth value is how much it hides.
static inline float4 stain(LOOK u, Picture ink, float3 local, bool under) {
    float4 c = look_up(ink, F2(local.x, under ? -local.z : local.z) / (2 * u[MISC].y) + 0.5f);
    float bright = 0.42f - 0.10f * min(c.x, min(c.y, c.z)); // white vinyl swallows more than white paper
    return F4(c.xyz * bright, u[SUN].w > 1.5f && u[SUN].w < 2.5f ? c.w : 1.0f);
}

// What a mirror ray meets near by: the record, the platter's rim, the plinth; else the room.
// In w: 1 where nothing of the turntable is in the way of the room.
static inline float4 around(LOOK u, float3 o, float3 d, float soft, Picture art, Picture ink, Picture back, float more) {
    float3 far = room(stood(u, d), soft);
    if (more > 0) far += backdrop(u, back, stood(u, d)) * more;
    float best = 1e6f;
    float3 c = far;
    // the platter's upright rim
    float2 q = F2(o.x - HUB_X, o.z - HUB_Z), e = F2(d.x, d.z);
    float a = dot(e, e), b = dot(q, e), k = dot(q, q) - 152.0f * 152.0f, det = b * b - a * k;
    if (det > 0 && a > 1e-5f && k > 0) {
        float t = (-b - sqrt(det)) / a, y = o.y + d.y * t;
        if (t > 0.5f && y > 0 && y < 8.8f) {
            float2 n = (q + e * t) / 152.0f;
            float3 m = F3(n.x, 0, n.y), r = stood(u, d - m * (2 * dot(d, m)));
            best = t; c = room(r, 0.05f) * 0.7f + F3(1, 1, 1) * (0.06f + 0.5f * windows(r));
        }
    }
    if (d.y < -0.01f) {
        float t = (REC - o.y) / d.y;
        float2 h = q + e * t;
        float r = length(h);
        if (t > 0.5f && t < best && r < 152) {
            best = t;
            if (u[MISC].x > 0.5f && r < u[DISC].z) {
                float s = sin(u[SIZE].z), w = cos(u[SIZE].z);
                c = label_print(art, F3(h.x * w + h.y * s, 0, h.y * w - h.x * s), u[DISC].z, false) * 0.7f;
            } else if (u[MISC].x > 0.5f && r < u[MISC].y && u[SUN].w > 0.5f) {
                float s = sin(u[SIZE].z), w = cos(u[SIZE].z);
                float4 v = stain(u, ink, F3(h.x * w + h.y * s, 0, h.y * w - h.x * s), false);
                c = v.xyz * (0.75f * v.w);
            } else if (u[MISC].x > 0.5f && r < u[MISC].y) c = F3(1, 1, 1) * (0.010f + 0.03f * edge(0.96f, 1.0f, fabs(dot(h / r, normalize(F2(-0.42f, 0.39f))))));
            else c = F3(1, 1, 1) * (r > 146 ? 0.30f : 0.016f);
        }
        t = -o.y / d.y;
        float3 g = o + d * t;
        if (t > 0.5f && t < best && g.x > 0 && g.x < WIDE && g.z > 0 && g.z < DEEP) { best = t; c = u[PAINT].xyz * 0.9f + F3(1, 1, 1) * 0.012f; }
    }
    return F4(mix(c, far, clamp(soft * 1.6f, 0.0f, 1.0f)), best > 9e5f ? 1 : 0);
}

// Uneven light in the grooves: `n` patches round the record, in rings `wide` millimetres apart; 0 to 1, without seams.
static inline float passages(float turn, float r, float n, float wide) {
    float a = (turn / 6.2831853f + 1) * n, b = r / wide;
    float i = floor(a), j = floor(b), s = a - i, t = b - j;
    float i0 = i - n * floor(i / n), i1 = i + 1 - n * floor((i + 1) / n);
    s = s * s * (3 - 2 * s); t = t * t * (3 - 2 * t);
    float low = hash2(i0, j) * (1 - s) + hash2(i1, j) * s, high = hash2(i0, j + 1) * (1 - s) + hash2(i1, j + 1) * s;
    return low * (1 - t) + high * t;
}
// One set of groove lines `wide` millimetres apart, from -1 to 1; it fades before a pixel gets too coarse for it.
static inline float groove_line(float r, float wide, float px) { return sin(r / wide * 6.2831853f) * edge(0.48f, 0.30f, px / wide); }
// A soft, uneven tone from ring to ring; 0 to 1.
static inline float ring_tone(float x, float seed) {
    float i = floor(x), t = x - i;
    t = t * t * (3 - 2 * t);
    return hash2(i, seed) * (1 - t) + hash2(i + 1, seed) * t;
}
// The colour of a point as linear light. `see` runs from the eye to it; `local` and `turn` are the point and the
// axes in the frame of its own part.
static inline float3 colour(LOOK u, int skin, float3 p, float3 n, float3 see, float3 local, float light, Picture art, Picture under, Picture sticker, Picture strip, Picture ink, Picture ink_under, Picture back) {
    float3 base = F3(0.0085f, 0.0085f, 0.0085f), extra = F3(0, 0, 0);
    float metal = 0, soft = 0.3f, dark = 1;
    switch (skin) {
        case Plinth: base = u[PAINT].xyz * (1 + 0.25f * (hash2(floor(p.x * 5), floor(p.z * 5)) - 0.5f)); soft = 0.22f; break;
        case Black: base = F3(0.006f, 0.006f, 0.006f); soft = 0.55f; break;
        case Satin: base = F3(0.013f, 0.013f, 0.013f); break;
        case Gloss: base = F3(0.008f, 0.008f, 0.008f); soft = 0.1f; break;
        case Alu: base = F3(0.76f, 0.77f, 0.78f); metal = 1; soft = 0.13f; break;
        case Brushed: base = F3(0.60f, 0.61f, 0.62f); metal = 1; soft = 0.34f; break;
        case Chrome: base = F3(0.84f, 0.85f, 0.87f); metal = 1; soft = 0.02f; break;
        case Mat: base = F3(0.0095f, 0.0095f, 0.0095f); soft = 0.62f; break;
        case Vinyl: case VinylUnder: base = F3(0.0042f, 0.0042f, 0.0045f); soft = 0.03f; break;
        case Label: case LabelUnder: soft = 0.45f; break;
        case Sticker: base = F3(0.040f, 0.041f, 0.043f); soft = 0.4f; break;
        case Cream: base = F3(0.46f, 0.44f, 0.35f); soft = 0.35f; break;
        case Rubber: base = F3(0.011f, 0.011f, 0.011f) * (0.5f + hash2(floor(atan2(n.y, n.z) * 34), 3)); soft = 0.45f; break;
        case Strip: base = u[PAINT].xyz * 1.05f; soft = 0.34f; break;
        case Gun: base = F3(0.070f, 0.072f, 0.075f); metal = 0.7f; break;
        case Gold: base = F3(0.40f, 0.27f, 0.09f); metal = 0.3f; soft = 0.4f; break;
        case Bronze: base = F3(0.115f, 0.062f, 0.036f); metal = 0.2f; soft = 0.35f; break;
        case White: base = F3(0.36f, 0.36f, 0.36f); soft = 0.4f; break;
        case Red: base = F3(0.26f, 0.02f, 0.02f); soft = 0.4f; break;
        case Green: base = F3(0.03f, 0.15f, 0.04f); soft = 0.4f; break;
        case Blue: base = F3(0.02f, 0.05f, 0.20f); soft = 0.4f; break;
        case Gap: return F3(0.001f, 0.001f, 0.001f);
        default: break;
    }
    if (skin == Mat) {
        float3 d = F3(p.x - HUB_X, 0, p.z - HUB_Z);
        float r = length(d);
        const float ribs[8] = {140, 135.5f, 124, 111, 97, 80, 66, 54};
        for (int i = 0; i < 8; i++) { float w = r - ribs[i]; if (fabs(w) < 1.6f) n = normalize(n + d / r * (-w * 0.75f * (1 - fabs(w) / 1.6f))); }
        base *= 0.85f + 0.3f * hash2(floor(p.x * 4), floor(p.z * 4));
    }
    if (skin == Vinyl || skin == VinylUnder) {
        // the grooves are cut round the record's own axis, wherever the hand holds it
        float r = length(F2(local.x, local.z));
        float3 ex = u[PARTS + 3 * 4 + 1].xyz, ez = u[PARTS + 3 * 4 + 3].xyz;
        float3 out = (ex * local.x + ez * local.z) / max(r, 0.01f), round = normalize(cross(out, n));
        if (r < u[DISC].x + 3.6f && r > u[DISC].z) {
            float turn = atan2(local.z, local.x);
            // no record is quite flat: the light breathes along with the turn
            n = normalize(n + round * (0.018f * sin(turn * 2 + 1) + 0.008f * sin(turn * 3)) + out * (0.008f * sin(turn + 2)));
            // how much of the radius one pixel covers: what is finer than that is left out, or it would flicker as a false pattern
            float3 far = p - u[EYE].xyz;
            float across = dot(out, see), px = length(far) / (u[EYE].w * u[AHEAD].w * sqrt(max(0.04f, 1 - across * across)));
            // the lines of the grooves: even, and as fine as the picture can show them
            float fine = edge(0.46f, 0.30f, px / 0.72f);
            float lines = groove_line(r, 0.36f, px) + groove_line(r, 0.72f, px) + (1.5f - 1.2f * fine) * groove_line(r, 1.2f, px);
            // loud and quiet passages: soft rings, without steps between them
            float quiet = ring_tone(r * 0.21f, 5), song = ring_tone(r * 1.8f, 1) - 0.5f;
            float loud = 0.62f * (0.80f + 0.40f * quiet) * (1 + 0.22f * song) * (1 + 0.20f * lines);
            // what was cut changes along the groove too: long, faint streaks travel with the record, so that its turning
            // shows across the whole vinyl and not only on the label
            float cut = 0.78f + 0.44f * passages(turn, r, 9, 2.6f);
            // no hole is quite in the middle: the gaps between the songs sway once a turn
            float gap = groove_gap(u, r + 0.4f * sin(turn));
            float3 h1 = normalize(u[SUN].xyz - see), h2 = normalize(lain(u, F3(0.60f, 0.70f, -0.387f)) - see);
            float t1 = dot(h1, round) + 0.022f * song, t2 = dot(h2, round) - 0.018f * song;
            float fan1 = exp(-t1 * t1 * 150) * 0.17f + exp(-t1 * t1 * 18) * 0.012f, fan2 = exp(-t2 * t2 * 240) * 0.085f + exp(-t2 * t2 * 30) * 0.006f;
            // the flanks split the light a little: warm on one side of a fan, cool on the other
            float3 warm = F3(1 + 0.8f * t1, 0.98f, 0.95f - 0.8f * t1);
            extra = (warm * (fan1 * light) + F3(0.9f, 0.96f, 1.0f) * fan2 + F3(1, 1, 1) * (0.0030f + 0.0015f * light)) * (loud * gap * cut);
            if (u[SUN].w > 0.5f) {
                // in light vinyl the grooves are seen as fine shadows, and the light goes into it instead of off it
                float4 v = stain(u, skin == Vinyl ? ink : ink_under, local, skin == VinylUnder);
                float deep = max(v.x, max(v.y, v.z)) * v.w;
                base = v.xyz * v.w * (gap > 0.5f ? 0.62f + 0.26f * loud + 0.20f * cut : 1.12f);
                extra = extra * (1 - 0.35f * clamp(deep * 2.4f, 0.0f, 1.0f)) + v.xyz * (0.10f * v.w * light * edge(0.2f, 0.9f, dot(normalize(see + n * (2 * max(0.0f, -dot(n, see)))), lain(u, F3(-0.421f, 0.822f, 0.391f)))));
            }
            soft = gap > 0.5f ? 0.10f : 0.03f;
            // dust turns with the record
            float2 cell = F2(floor(r * 1.4f), floor(turn * r * 0.7f));
            float2 in = F2(r * 1.4f, turn * r * 0.7f) - cell - 0.5f;
            if (hash2(cell.x, cell.y) > 0.9965f && u[SUN].w < 0.5f) extra += F3(1, 1, 1) * (0.05f * light * edge(0.22f, 0.05f, length(in)));
        } else if (u[SUN].w > 0.5f) { float4 v = stain(u, skin == Vinyl ? ink : ink_under, local, skin == VinylUnder); base = v.xyz * v.w; }
    }
    if (skin == Label || skin == LabelUnder) {
        float r = length(F2(local.x, local.z)), size = u[DISC].z;
        base = label_print(skin == Label ? art : under, local, size, skin == LabelUnder);
        if (u[SUN].w > 2.5f) base = stain(u, skin == Label ? ink : ink_under, local, skin == LabelUnder).xyz;
        else base *= 0.93f + 0.14f * hash2(floor(local.x * 7), floor(local.z * 7)); // paper
        float press = fabs(r - size * 0.71f); // the ring the pressing leaves
        if (press < 0.5f) n = normalize(n + F3(local.x, 0, local.z) / max(r, 0.1f) * (0.35f * (r < size * 0.71f ? 1.0f : -1.0f)));
    }
    // one picture holds the sticker and, below it, the type plate on the back; 16 pixels a millimetre
    if (skin == Sticker && n.y > 0.9f) base = look_up(sticker, F2((p.x - ARM_X + 20.5f) / 70, (p.z - ARM_Z - STICK_Z + 12) / 46)).xyz * 0.8f;
    if (skin == Sticker && n.z < -0.9f) { base = look_up(sticker, F2((PLATE_X - p.x) / 70, (25 + PLATE_Y - p.y) / 46)).xyz * 0.62f; soft = 0.3f; }
    if (skin == Strip && n.y > 0.9f) {
        // the picture holds the strip and, below it, the keys beside the arm at ten pixels a millimetre
        float2 uv = p.z > DEEP - STRIP ? F2(p.x / WIDE, (p.z - DEEP + STRIP) * PT / 432) : F2((p.x - 382) / 228, (p.z - 92.6f) / 86.4f);
        float4 c = look_up(strip, uv);
        base = mix(base, u[PAINT].w > 0.5f ? F3(0.47f, 0.32f, 0.12f) : F3(0.007f, 0.007f, 0.007f), c.w);
    }
    if (skin == Brushed) n = normalize(n + F3(0, (hash2(floor(p.y * 9), 7) - 0.5f) * 0.12f, 0));
    if (skin == Alu || skin == Chrome) { // the platter is turned on a lathe
        float r = length(F2(p.x - HUB_X, p.z - HUB_Z));
        if (r > 140 && r < 153 && skin == Alu) n = normalize(n + F3(p.x - HUB_X, 0, p.z - HUB_Z) / r * (0.05f * (hash2(floor(r * 11), 2) - 0.5f)));
    }
    // corners get less of the room's light: beside the platter, under its rim, under the arm's base
    if (skin == Plinth || skin == Black) {
        float r = length(F2(p.x - HUB_X, p.z - HUB_Z)), a = length(F2(p.x - ARM_X, p.z - ARM_Z));
        dark = (1 - 0.65f * exp(-max(0.0f, r - 152) / 9)) * (1 - 0.45f * exp(-max(0.0f, a - 44) / 5));
    }
    float face = max(0.0f, -dot(n, see)), slant = 1 - face, rise = slant * slant * slant * slant * slant;
    float3 to = normalize(see + n * (2 * face)), in = stood(u, to);
    float3 mirror = (soft < 0.45f && skin != Vinyl && skin != VinylUnder ? around(u, p + n * 0.3f, to, soft, art, ink, back, metal * 0.35f).xyz : room(in, soft))
        + F3(1, 1, 1) * (metal * (windows(in) * 0.55f * (1 - soft) + 0.10f + 0.16f * max(0.0f, in.z) + 0.10f * max(0.0f, in.y)));
    float sky = (0.55f + 0.45f * stood(u, n).y) * dark, sun = max(0.0f, dot(n, u[SUN].xyz)) * light;
    float3 dull = base * ((1 - metal) * (sky * 0.42f + sun * 2.1f));
    float strong = (0.045f + 0.955f * rise * (1 - soft * 0.75f)) * (1 - metal);
    float3 shine = base * metal + F3(strong, strong, strong);
    float3 c = dull + mirror * shine * ((0.45f + 0.55f * light) * (0.4f + 0.6f * dark)) + extra;
    if (u[AIM].z > 0 && (skin == Vinyl || skin == Label)) { // a short light arc marks the groove the needle would land in
        float3 d = F3(p.x - HUB_X, 0, p.z - HUB_Z);
        float r = length(d), w = atan2(d.z, d.x) - u[AIM].y;
        w -= 6.2831853f * floor(w / 6.2831853f + 0.5f);
        c += F3(0.55f, 0.55f, 0.58f) * (u[AIM].z * edge(0.75f, 0.35f, fabs(r - u[AIM].x)) * edge(11, 7, fabs(w) * r));
    }
    return c;
}

// ---- a pane of the cover: what it adds to the picture and, in w, how much it takes away
static inline float4 pane(LOOK u, int i, float3 p, float3 see, Picture badge, Picture art, Picture ink, Picture back) {
    float3 f = p - u[PANES + i * 4].xyz, own = u[PANES + i * 4 + 3].xyz;
    float lon = u[PANES + i * 4].w, wid = u[PANES + i * 4 + 1].w, s = dot(f, u[PANES + i * 4 + 1].xyz), t = dot(f, u[PANES + i * 4 + 2].xyz);
    float3 n = dot(see, own) > 0 ? -own : own;
    float face = max(0.02f, -dot(see, n)), x = 1 - face, bounce = 0.04f + 0.96f * x * x * x * x * x;
    float3 to = normalize(see + n * (2 * face));
    float4 seen = around(u, p + n * 0.2f, to, 0.012f, art, ink, back, 0);
    float3 glare = seen.xyz * (bounce * 0.8f);
    // the picture behind the turntable lies on the acrylic as it looks itself, thin from the front and full at a flat angle
    float film = u[BACK].x * seen.w * (0.16f + 0.84f * x * x * x * x);
    // fine wiping marks catch the big light
    float wipe = 0.5f + 0.5f * sin(s * 0.11f + 3 * sin(t * 0.021f + s * 0.004f)) * sin(t * 0.07f + s * 0.013f);
    glare += F3(1, 0.985f, 0.95f) * (0.006f * wipe * edge(0.55f, 0.98f, dot(to, lain(u, F3(-0.421f, 0.822f, 0.391f)))));
    // smoked acrylic: it takes away light, more of it the flatter one looks through it
    float keep = 1 - 0.16f / max(0.35f, face) * 0.9f;
    float rim = min(min(s - t * u[PANES + i * 4 + 2].w, lon - s - t * u[PANES + i * 4 + 3].w), min(t, wid - t)), side = edge(1.9f, 0.3f, rim);
    // the sawn edges lead the light
    float3 col = F3(0.020f, 0.0185f, 0.017f) * ((1 - keep) * 2) + glare + F3(0.62f, 0.65f, 0.70f) * (side * 0.18f + edge(0.6f, 0.2f, rim) * 0.12f);
    float block = clamp(1 - keep + side * 0.25f, 0.0f, 1.0f);
    if (i == 0) { // the badge: gold on a black plate in a thin silver frame, near the hinges
        float bx = (s - lon * 0.5f) / 19, bz = (t - 34) / 5.4f;
        if (fabs(bx) < 1 && fabs(bz) < 1) {
            bool hem = fabs(bx) > 0.965f || fabs(bz) > 0.88f, front = dot(see, own) < 0;
            float2 uv = F2(bx * 0.58f + 0.5f, bz * 1.12f * 0.62f + 0.5f);
            float4 g = look_up(badge, uv);
            if (uv.x < 0 || uv.y < 0 || uv.x > 1 || uv.y > 1) g.w = 0;
            float3 plate = hem && front ? F3(0.42f, 0.42f, 0.42f) : front ? F3(0.004f, 0.004f, 0.004f) * (1 - g.w) + g.xyz * (g.w * 0.9f) : F3(0.004f, 0.004f, 0.004f);
            return F4(plate + glare, 1);
        }
    }
    float cover = 1 - (1 - block) * (1 - min(0.9f, glare.y * 1.5f));
    return F4(mix(col, backdrop(u, back, stood(u, to)) * 0.58f, film), 1 - (1 - cover) * (1 - film));
}

// Linear light to a screen value.
static inline float tone(float x) {
    float v = max(0.0f, x * 1.25f), c = min(v * (2.51f * v + 0.03f) / (v * (2.43f * v + 0.59f) + 0.14f), 1.0f);
    return c < 0.0031308f ? c * 12.92f : 1.055f * pow(c, 0.41666f) - 0.055f;
}

#ifdef __METAL_VERSION__
struct Corner { packed_float3 at; float skin; packed_float3 dir; float spare; };
struct Spot { float4 at [[position]]; float3 p; float3 n; float3 local; int skin [[flat]]; };
static float4 on_picture(LOOK u, float3 p) {
    float3 r = p - u[EYE].xyz;
    float d = dot(r, u[AHEAD].xyz), k = u[EYE].w * u[AHEAD].w, near = 300, far = 3000;
    return float4((u[RIGHT].w * d + dot(r, u[RIGHT].xyz) * k) / u[SIZE].x * 2 - d, d - (u[UP].w * d - dot(r, u[UP].xyz) * k) / u[SIZE].y * 2, (d - near) * far / (far - near), d);
}
static float3 placed(LOOK u, uint part, float3 v) { uint i = part < 5 ? PARTS + part * 4 : LID; return u[i].xyz + u[i + 1].xyz * v.x + u[i + 2].xyz * v.y + u[i + 3].xyz * v.z; }
vertex Spot corner_place(uint i [[vertex_id]], const device Corner *v [[buffer(0)]], LOOK u [[buffer(1)]], constant uint &part [[buffer(2)]]) {
    uint k = part < 5 ? PARTS + part * 4 : LID;
    float3 d = v[i].dir;
    Spot o;
    o.local = v[i].at;
    o.p = placed(u, part, o.local);
    o.n = u[k + 1].xyz * d.x + u[k + 2].xyz * d.y + u[k + 3].xyz * d.z;
    o.at = on_picture(u, o.p);
    o.skin = int(v[i].skin + 0.5);
    return o;
}
fragment float4 solid(Spot s [[stage_in]], LOOK u [[buffer(1)]], constant uint &part [[buffer(2)]], Depths map [[texture(0)]], Picture art [[texture(1)]], Picture under [[texture(2)]], Picture sticker [[texture(3)]], Picture strip [[texture(4)]], Picture ink [[texture(5)]], Picture ink_under [[texture(6)]], Picture back [[texture(7)]]) {
    float3 n = normalize(s.n), see = normalize(s.p - u[EYE].xyz);
    // clear vinyl: only what faces the eye, or its far side would count twice
    float hides = 1;
    if (part == 3 && u[SUN].w > 1.5 && u[SUN].w < 2.5) {
        if (dot(n, see) > 0.05) return float4(0);
        if (s.skin == Vinyl || s.skin == VinylUnder) hides = stain(u, s.skin == Vinyl ? ink : ink_under, s.local, s.skin == VinylUnder).w;
    }
    float light = reach(u, map, s.p + n * 0.7, hash2(s.at.x, s.at.y));
    float3 c = 0;
    if (part == 3 && u[MISC].w > 0.5) {
        // smoothed edges do not help inside a surface: on coarse pixels the grooves are the mean of four places
        float3 px = dfdx(s.p), py = dfdy(s.p), lx = dfdx(s.local), ly = dfdy(s.local);
        const float2 o[4] = { {-0.125, -0.375}, {0.375, -0.125}, {-0.375, 0.125}, {0.125, 0.375} };
        for (int i = 0; i < 4; i++) {
            float3 p = s.p + px * o[i].x + py * o[i].y;
            c += colour(u, s.skin, p, n, normalize(p - u[EYE].xyz), s.local + lx * o[i].x + ly * o[i].y, light, art, under, sticker, strip, ink, ink_under, back) / 4;
        }
    } else c = colour(u, s.skin, s.p, n, see, s.local, light, art, under, sticker, strip, ink, ink_under, back);
    return float4(c, hides) * (part == 3 ? u[DISC].w : 1);
}
// the shadow map: the model as the main light sees it
vertex float4 corner_shade(uint i [[vertex_id]], const device Corner *v [[buffer(0)]], LOOK u [[buffer(1)]], constant uint &part [[buffer(2)]]) {
    float3 q = placed(u, part, v[i].at) - float3(WIDE * 0.5, 0, DEEP * 0.5);
    return float4(dot(q, u[SIDE].xyz) / MAP_MM * 2, -dot(q, u[OVER].xyz) / MAP_MM * 2, 0.5 - dot(q, u[SUN].xyz) / 1200, 1);
}
struct Glass { float4 at [[position]]; float3 p; };
vertex Glass corner_pane(uint i [[vertex_id]], LOOK u [[buffer(1)]], constant uint &k [[buffer(2)]]) {
    float2 c = float2(i & 1, i >> 1);
    Glass o;
    float t = u[PANES + k * 4 + 1].w * c.y;
    o.p = u[PANES + k * 4].xyz + u[PANES + k * 4 + 1].xyz * mix(t * u[PANES + k * 4 + 2].w, u[PANES + k * 4].w - t * u[PANES + k * 4 + 3].w, c.x) + u[PANES + k * 4 + 2].xyz * t;
    o.at = on_picture(u, o.p);
    return o;
}
fragment float4 glass(Glass s [[stage_in]], LOOK u [[buffer(1)]], constant uint &k [[buffer(2)]], Picture badge [[texture(0)]], Picture art [[texture(1)]], Picture ink [[texture(2)]], Picture back [[texture(3)]]) {
    return pane(u, int(k), s.p, normalize(s.p - u[EYE].xyz), badge, art, ink, back);
}
// a picture that was kept, laid down again
fragment float4 again(float4 at [[position]], texture2d<float> kept [[texture(0)]]) { return kept.read(uint2(at.xy)); }
// the finished picture: light to screen values, colours multiplied by their cover as the window server wants them
vertex float4 corner_all(uint i [[vertex_id]]) { return float4(float2(i & 1, i >> 1) * 4 - 1, 0, 1); }
fragment float4 finish(float4 at [[position]], texture2d<float> lights [[texture(0)]]) {
    float4 c = lights.read(uint2(at.xy));
    if (c.w < 0.002) return float4(0);
    float3 v = c.xyz / c.w;
    // half a step of noise hides the bands in dark, smooth surfaces
    float grain = (hash2(at.x, at.y) - 0.5) / 255;
    return float4((float3(tone(v.x), tone(v.y), tone(v.z)) + grain) * c.w, c.w);
}
#endif
