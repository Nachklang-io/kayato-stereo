// Linux side of kayato_host.h, for development and tests: no sound card, no video window, WAV files only.
#define _POSIX_C_SOURCE 200809L
#include "../kayato_host.h"
#include "../kayato_scene.h"
#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static uint32_t g_rate;
static struct timespec g_due;

int32_t kayato_out_open(uint32_t rate, uint32_t frames, uint32_t count) {
    (void)frames; (void)count;
    g_rate = rate;
    clock_gettime(CLOCK_MONOTONIC, &g_due);
    return 0;
}
int32_t kayato_out_push(const float *pcm, size_t len) { // takes the time a sound card would
    (void)pcm;
    if (!g_rate) return -1;
    g_due.tv_nsec += (long)(len / 2 * 1000000000ull / g_rate);
    while (g_due.tv_nsec >= 1000000000L) { g_due.tv_nsec -= 1000000000L; g_due.tv_sec++; }
    clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &g_due, NULL);
    return 0;
}
void kayato_out_close(void) { g_rate = 0; }

typedef struct { FILE *f; uint16_t channels; uint32_t rate; uint32_t left; } Wav;

uint64_t kayato_file_open(const uint8_t *path, size_t path_len) {
    char p[4096];
    if (path_len >= sizeof p) return 0;
    memcpy(p, path, path_len); p[path_len] = 0;
    FILE *f = fopen(p, "rb");
    if (!f) return 0;
    uint8_t h[12], c[8], fmt[16] = {0};
    if (fread(h, 1, 12, f) == 12 && !memcmp(h, "RIFF", 4) && !memcmp(h + 8, "WAVE", 4)) {
        while (fread(c, 1, 8, f) == 8) {
            uint32_t n = c[4] | c[5] << 8 | c[6] << 16 | (uint32_t)c[7] << 24;
            if (!memcmp(c, "fmt ", 4) && n >= 16) { if (fread(fmt, 1, 16, f) != 16) break; fseek(f, (long)(n - 16 + (n & 1)), SEEK_CUR); }
            else if (!memcmp(c, "data", 4)) {
                Wav w = {f, (uint16_t)(fmt[2] | fmt[3] << 8), fmt[4] | fmt[5] << 8 | fmt[6] << 16 | (uint32_t)fmt[7] << 24, n};
                if (fmt[0] != 1 || fmt[14] != 16 || w.rate != 48000 || w.channels < 1 || w.channels > 2) break;
                Wav *out = malloc(sizeof *out);
                if (!out) break;
                *out = w;
                return (uint64_t)(uintptr_t)out;
            } else fseek(f, (long)(n + (n & 1)), SEEK_CUR);
        }
    }
    fclose(f);
    return 0;
}
int64_t kayato_file_read(uint64_t file, int16_t *pcm, size_t len) {
    Wav *w = (Wav *)(uintptr_t)file;
    size_t i = 0;
    while (i + 1 < len && w->left >= w->channels * 2u) {
        int16_t s[2];
        if (fread(s, 2, w->channels, w->f) != w->channels) break;
        w->left -= w->channels * 2u;
        pcm[i++] = s[0]; pcm[i++] = s[w->channels - 1];
    }
    return (int64_t)i;
}
void kayato_file_close(uint64_t file) { Wav *w = (Wav *)(uintptr_t)file; if (w) { fclose(w->f); free(w); } }

uint64_t kayato_radio_open(uint32_t kind, uint32_t rate, uint32_t channels, const uint8_t *config, size_t config_len) { (void)kind; (void)rate; (void)channels; (void)config; (void)config_len; return 1; }
int64_t kayato_radio_packet(uint64_t dec, const uint8_t *data, size_t len, uint32_t frames, float *pcm, size_t cap) { // a tone as long as the packet
    (void)dec; (void)data; (void)len;
    size_t n = 0;
    for (; n < frames && n * 2 + 1 < cap; n++) pcm[n * 2] = pcm[n * 2 + 1] = (n / 48 % 2) ? 0.05f : -0.05f;
    return (int64_t)n * 2;
}
void kayato_radio_close(uint64_t dec) { (void)dec; }

static int g_open;
static char g_id[11];
int32_t kayato_video_show(const uint8_t *id, size_t id_len, double from, int32_t play, const double *box, size_t box_len) {
    (void)from; (void)play; (void)box;
    if (id_len != 11 || box_len < 4) return -1;
    memcpy(g_id, id, 11); g_open = 1;
    return 0;
}
void kayato_video_do(int32_t kind, double x) { (void)x; if (kind == 5) g_open = 0; }
int32_t kayato_video_news(double *out, size_t out_len, uint8_t *name, size_t name_len) {
    if (out_len < 12) return 0;
    memset(out, 0, 12 * sizeof *out); out[0] = g_open; out[2] = -1; out[6] = 1;
    if (!g_open || name_len < 12) return 0;
    memcpy(name, g_id, 11); name[11] = '\n';
    return 12;
}

void kayato_window_room(double *box, size_t box_len) { if (box_len >= 4) { box[0] = box[1] = 0; box[2] = 1400; box[3] = 960; } if (box_len >= 5) box[4] = 1; }
int32_t kayato_window_dress(const uint8_t *title, size_t title_len) { (void)title; (void)title_len; return 1; }
void kayato_window_stand(double need, double share) { (void)need; (void)share; }
void kayato_window_solid(double wide, double high) { (void)wide; (void)high; }
void kayato_window_carry(int32_t start) { (void)start; }
int32_t kayato_window_seen(double *beyond, size_t len) { for (size_t i = 0; i < len; i++) beyond[i] = 0; return 1; }
void kayato_window_on_top(int32_t on) { (void)on; }

// Web requests go to a server on this machine that plays the other side, when KAYATO_WEB names its port:
// https://host/path is asked there as /host/path. Without it there is no answer.
typedef struct { char *data; size_t len, at; int status; } Reply;
static Reply *ask(const char *method, const uint8_t *url, size_t url_len, const uint8_t *bearer, size_t bearer_len, const uint8_t *kind, size_t kind_len, const uint8_t *body, size_t body_len) {
    const char *port = getenv("KAYATO_WEB");
    if (!port || url_len < 8 || memcmp(url, "https://", 8)) return NULL;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in to = { .sin_family = AF_INET, .sin_port = htons((uint16_t)atoi(port)), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    if (fd < 0) return NULL;
    if (connect(fd, (struct sockaddr *)&to, sizeof to)) { close(fd); return NULL; }
    dprintf(fd, "%s /%.*s HTTP/1.0\r\nHost: localhost\r\nAuthorization: Bearer %.*s\r\nContent-Type: %.*s\r\nContent-Length: %zu\r\n\r\n%.*s",
        method, (int)(url_len - 8), url + 8, (int)bearer_len, bearer, (int)kind_len, kind, body_len, (int)body_len, body);
    Reply *r = calloc(1, sizeof *r);
    size_t have = 0, room = 65536;
    r->data = malloc(room + 1);
    for (ssize_t n; (n = read(fd, r->data + have, room - have)) > 0;) { have += (size_t)n; if (have == room) r->data = realloc(r->data, (room *= 2) + 1); }
    close(fd);
    r->data[have] = 0;
    char *end = strstr(r->data, "\r\n\r\n");
    if (!end || sscanf(r->data, "HTTP/%*s %d", &r->status) != 1) { free(r->data); free(r); return NULL; }
    r->at = (size_t)(end + 4 - r->data);
    r->len = have;
    return r;
}
uint64_t kayato_fetch(const uint8_t *method, size_t method_len, const uint8_t *url, size_t url_len, const uint8_t *bearer, size_t bearer_len, const uint8_t *kind, size_t kind_len, const uint8_t *body, size_t body_len) {
    char m[16];
    snprintf(m, sizeof m, "%.*s", (int)method_len, method);
    return (uint64_t)(uintptr_t)ask(m, url, url_len, bearer, bearer_len, kind, kind_len, body, body_len);
}
int32_t kayato_fetch_status(uint64_t reply) { return ((Reply *)(uintptr_t)reply)->status; }
int64_t kayato_fetch_read(uint64_t reply, uint8_t *into, size_t len) {
    Reply *r = (Reply *)(uintptr_t)reply;
    size_t n = r->len - r->at < len ? r->len - r->at : len;
    memcpy(into, r->data + r->at, n);
    r->at += n;
    return (int64_t)n;
}
void kayato_fetch_close(uint64_t reply) { Reply *r = (Reply *)(uintptr_t)reply; if (r) { free(r->data); free(r); } }
void kayato_open_link(const uint8_t *url, size_t url_len) { kayato_fetch_close((uint64_t)(uintptr_t)ask("GET", url, url_len, NULL, 0, NULL, 0, NULL, 0)); }

// No graphics card here: the app then draws the turntable itself.
int32_t kayato_stage_open(const uint8_t *program, size_t program_len) { (void)program; (void)program_len; return 0; }
void kayato_stage_mesh(uint32_t part, const float *corners, size_t len) { (void)part; (void)corners; (void)len; }
void kayato_stage_picture(uint32_t slot, const uint8_t *rgba, size_t len, uint32_t w, uint32_t h) { (void)slot; (void)rgba; (void)len; (void)w; (void)h; }
void kayato_stage_place(const double *box, size_t box_len, uint32_t rate) { (void)box; (void)box_len; (void)rate; }
uint64_t kayato_stage_changes(void) { return 0; }
int32_t kayato_stage_next(void) { return 0; }
double kayato_stage_beat(void) { return 1.0 / 60; }
void kayato_stage_draw(const float *look, size_t len) { (void)look; (void)len; }
int32_t kayato_show_open(void) { return 0; }
void kayato_show_close(void) {}
void kayato_show_hand(double *out, size_t len) { for (size_t i = 0; i < len; i++) out[i] = i == 3 ? 1 : 0; }
void kayato_show_tell(const double *now, size_t len, const uint8_t *words, size_t words_len) { (void)now; (void)len; (void)words; (void)words_len; }
int32_t kayato_show_back(const uint8_t *path, size_t len, int32_t soft) { (void)path; (void)len; (void)soft; return 0; }
int32_t kayato_show_cover(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, int32_t soft) { (void)rgba; (void)len; (void)w; (void)h; (void)soft; return 0; }
int32_t kayato_show_asked(double *value, size_t len) { (void)value; (void)len; return 0; }
int64_t kayato_show_file(uint8_t *into, size_t len) { (void)into; (void)len; return 0; }
double kayato_clock(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec + (double)t.tv_nsec * 1e-9; }

void kayato_rank(uint32_t kind) { (void)kind; }
void kayato_awake(int32_t on) { (void)on; }
void kayato_health(double *out, size_t len) { for (size_t i = 0; i < len; i++) out[i] = 0; }

// No letters, no other picture kinds and no window for the sleeves here.
int32_t kayato_text(const uint8_t *text, size_t text_len, const uint8_t *font, size_t font_len, uint32_t w, uint32_t h, int32_t middle, uint8_t *into, size_t into_len) { (void)text; (void)text_len; (void)font; (void)font_len; (void)w; (void)h; (void)middle; (void)into; (void)into_len; return 0; }
int32_t kayato_picture(const uint8_t *path, size_t path_len, uint32_t max_w, uint32_t max_h, uint8_t *into, size_t into_len, int32_t *size, size_t size_len) { (void)path; (void)path_len; (void)max_w; (void)max_h; (void)into; (void)into_len; (void)size; (void)size_len; return 0; }
void kayato_wall_sleeve(uint64_t key, const uint8_t *title, size_t title_len, const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, double wide, double high) { (void)key; (void)title; (void)title_len; (void)rgba; (void)len; (void)w; (void)h; (void)wide; (void)high; }
void kayato_wall_row(const uint64_t *keys, size_t len) { (void)keys; (void)len; }
void kayato_wall_scale(double point, int32_t shown) { (void)point; (void)shown; }
int32_t kayato_wall_asked(uint64_t *key, size_t len) { (void)key; (void)len; return 0; }
void kayato_wall_words(const uint8_t *text, size_t len) { (void)text; (void)len; }
void kayato_wall_credit(const uint8_t *text, size_t len) { (void)text; (void)len; }
void kayato_page_show(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, const uint8_t *words, size_t words_len, uint64_t number) { (void)rgba; (void)len; (void)w; (void)h; (void)words; (void)words_len; (void)number; }
void kayato_page_tell(uint64_t number, const uint8_t *words, size_t len) { (void)number; (void)words; (void)len; }
void kayato_page_fine(uint64_t number, const uint8_t *file, size_t len) { (void)number; (void)file; (void)len; }
double kayato_page_zoom(void) { return 0; }

// The scene of the sleeves runs without a picture. KAYATO_HAND names what a hand does there, once: a digit for each act of kayato_shelf_asked.
static Shelf g_shelf;
static double g_shelf_t;
static bool g_turned;
int32_t kayato_shelf_lay(const uint8_t *title, size_t title_len, const double *box, size_t box_len, uint32_t view, uint32_t design) {
    (void)title; (void)title_len;
    if (box_len < 4 || view > FLOW || design > ACRYLIC) return 0;
    if (box[2] > 0) { shelf_look(&g_shelf, (ShelfView)view, (ShelfDesign)design); shelf_fit(&g_shelf, box[2], box[3]); }
    return 1;
}
void kayato_shelf_row(const uint64_t *keys, size_t len, const uint8_t *flags, size_t flags_len, const uint8_t *letters, size_t letters_len, uint32_t front, int32_t stay) {
    if (flags_len < len || letters_len < len) return;
    shelf_row(&g_shelf, keys, flags, letters, len, front, stay != 0);
    if (!stay) g_turned = false;
}
void kayato_shelf_name(uint64_t key, const uint8_t *text, size_t len) { (void)key; (void)text; (void)len; }
void kayato_shelf_photo(uint64_t key, const uint8_t *file, size_t len) { (void)key; (void)file; (void)len; }
void kayato_shelf_page(uint64_t key, const uint8_t *file, size_t len, const uint8_t *titles, size_t titles_len) { (void)key; (void)file; (void)titles; g_turned = len || titles_len; shelf_flip(&g_shelf); }
void kayato_shelf_go(uint32_t i) { shelf_go(&g_shelf, i); }
void kayato_shelf_lift(double secs) { shelf_lift(&g_shelf, kayato_clock(), secs); }
void kayato_shelf_sign(const uint8_t *text, size_t len) { (void)text; (void)len; }
void kayato_shelf_logo(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h) { (void)rgba; (void)len; (void)w; (void)h; }
void kayato_shelf_state(double *out, size_t len) {
    double now = kayato_clock();
    bool moves = false;
    for (double dt = shelf_clamp(now - g_shelf_t, 0, 2); dt > 0; dt -= 0.016) moves = shelf_step(&g_shelf, now, fmin(dt, 0.016));
    g_shelf_t = now;
    if (len >= 4) { out[0] = g_shelf.at; out[1] = g_shelf.to; out[2] = moves; out[3] = g_turned; }
}
int32_t kayato_shelf_asked(void) {
    static const char *hand;
    if (!hand) hand = getenv("KAYATO_HAND") ? getenv("KAYATO_HAND") : "";
    if (*hand && g_shelf.n) return *hand++ - '0';
    return shelf_asked(&g_shelf);
}

// No other sound, no keychain and one language here.
void kayato_window_foot(double *place, size_t len) { if (len >= 2) place[0] = place[1] = 0; }
void kayato_window_put(double x, double y, double high) { (void)x; (void)y; (void)high; }
int32_t kayato_german(void) { return 0; }
int64_t kayato_devices(int32_t inputs, uint8_t *into, size_t len) { (void)inputs; (void)into; (void)len; return 0; }
int32_t kayato_out_default(const uint8_t *uid, size_t uid_len) { (void)uid; (void)uid_len; return -1; }
int32_t kayato_side_open(uint32_t slot, const uint8_t *uid, size_t uid_len, uint32_t rate, uint32_t frames, uint32_t count) { (void)slot; (void)uid; (void)uid_len; (void)rate; (void)frames; (void)count; return -1; }
void kayato_side_push(uint32_t slot, const float *pcm, size_t len) { (void)slot; (void)pcm; (void)len; }
void kayato_side_close(uint32_t slot) { (void)slot; }
int32_t kayato_apps_start(void) { return 3; }
int32_t kayato_apps_spotify(void) { return 0; }
int32_t kayato_input_start(const uint8_t *uid, size_t uid_len, uint32_t left, uint32_t right) { (void)uid; (void)uid_len; (void)left; (void)right; return 3; }
int32_t kayato_feed_state(uint32_t feed) { (void)feed; return -1; }
double kayato_feed_rate(uint32_t feed) { (void)feed; return 48000; }
int64_t kayato_feed_read(uint32_t feed, float *pcm, size_t len) { (void)feed; (void)pcm; (void)len; return 0; }
void kayato_feed_stop(uint32_t feed) { (void)feed; }
void kayato_privacy_open(void) {}
int32_t kayato_token_ask(uint32_t which, const uint8_t *title, size_t title_len, const uint8_t *what, size_t what_len, const uint8_t *ok, size_t ok_len, const uint8_t *no, size_t no_len) { (void)which; (void)title; (void)title_len; (void)what; (void)what_len; (void)ok; (void)ok_len; (void)no; (void)no_len; return 0; }
int32_t kayato_token_has(uint32_t which) { return (which == 2 && getenv("KAYATO_DISCOGS") != NULL) || (which == 0 && getenv("KAYATO_HOME") != NULL); }
int32_t kayato_token_drop(uint32_t which) { (void)which; return 0; }
uint64_t kayato_discogs_find(const uint8_t *path, size_t path_len) {
    char url[1200];
    int n = snprintf(url, sizeof url, "https://api.discogs.com/%.*s", (int)path_len, path);
    return n > 0 && n < (int)sizeof url ? (uint64_t)(uintptr_t)ask("GET", (const uint8_t *)url, (size_t)n, NULL, 0, NULL, 0, NULL, 0) : 0;
}
uint64_t kayato_tube_find(const uint8_t *query, size_t query_len) { (void)query; (void)query_len; return 0; }
void kayato_window_raise(const uint8_t *title, size_t len) { (void)title; (void)len; }
int32_t kayato_window_where(const uint8_t *title, size_t title_len, double *box, size_t len) { (void)title; (void)title_len; (void)box; (void)len; return 0; }
int32_t kayato_window_lay(const uint8_t *title, size_t title_len, const double *box, size_t len) { (void)title; (void)title_len; (void)box; (void)len; return 1; }
uint64_t kayato_home_fetch(const uint8_t *method, size_t method_len, const uint8_t *url, size_t url_len, const uint8_t *body, size_t body_len, uint32_t seconds) { (void)method; (void)method_len; (void)url; (void)url_len; (void)body; (void)body_len; (void)seconds; return 0; }
// A message to Home Assistant goes to the same server as /home/say.
uint64_t kayato_home_say(const uint8_t *url, size_t url_len, const uint8_t *what, size_t what_len, uint32_t seconds) {
    (void)url; (void)url_len; (void)seconds;
    const char *to = "https://home/say";
    return (uint64_t)(uintptr_t)ask("POST", (const uint8_t *)to, strlen(to), NULL, 0, NULL, 0, what, what_len);
}

// The line, in pieces over the same server.
static int line_ask(const char *what, const uint8_t *body, size_t len) {
    char to[64];
    snprintf(to, sizeof to, "https://line/%s", what);
    Reply *r = ask("POST", (const uint8_t *)to, strlen(to), NULL, 0, NULL, 0, body, len);
    int n = r && r->status == 200 ? atoi(r->data + r->at) : 3;
    if (r) { free(r->data); free(r); }
    return n;
}
uint64_t kayato_line_open(const uint8_t *url, size_t url_len) { (void)url; (void)url_len; return line_ask("open", (const uint8_t *)"", 0) == 3 ? 0 : 1; }
int32_t kayato_line_state(uint64_t line) { (void)line; return line_ask("state", (const uint8_t *)"", 0); }
void kayato_line_say(uint64_t line, const uint8_t *what, size_t what_len) { (void)line; line_ask("say", what, what_len); }
uint64_t kayato_line_hear(uint64_t line) {
    (void)line;
    const char *to = "https://line/hear";
    Reply *r = ask("POST", (const uint8_t *)to, strlen(to), NULL, 0, NULL, 0, (const uint8_t *)"", 0);
    if (r && r->status != 200) { free(r->data); free(r); r = NULL; }
    return (uint64_t)(uintptr_t)r;
}
void kayato_line_close(uint64_t line) { (void)line; line_ask("close", (const uint8_t *)"", 0); }

// A stream is asked like a page and then given out in pieces; its titles come every KAYATO_ICY bytes.
uint64_t kayato_stream_open(const uint8_t *url, size_t url_len) { return (uint64_t)(uintptr_t)ask("GET", url, url_len, NULL, 0, NULL, 0, NULL, 0); }
int64_t kayato_stream_info(uint64_t s) { Reply *r = (Reply *)(uintptr_t)s; return r && r->status == 200 ? atoi(getenv("KAYATO_ICY") ? getenv("KAYATO_ICY") : "0") : -2; }
int64_t kayato_stream_read(uint64_t s, uint8_t *into, size_t len) { if (!s) return -1; int64_t n = kayato_fetch_read(s, into, len); return n ? n : -1; }
void kayato_stream_close(uint64_t s) { kayato_fetch_close(s); }
