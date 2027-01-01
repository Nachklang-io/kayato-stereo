// Measures how long the graphics card works on a picture of the turntable, without a window, and whether the pictures
// that keep the body from the last one (see paint in kayato_stage.m) look like those that are drawn anew. On a Mac:
//   KAYATO_STAGE=dir build/kayato     writes the files that this reads
//   clang -O2 -fobjc-arc -framework AppKit -framework Metal -framework QuartzCore -o stage_bench tools/stage_bench.m
//   ./stage_bench dir app/assets/turntable.metal [width height samples]
#include "../app/host/mac/kayato_stage.m"
NSWindow *kayato_main_window(void) { return nil; }

static NSData *file(NSString *dir, NSString *name) { return [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:name]]; }
static id<MTLTexture> target(NSUInteger w, NSUInteger h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeShared;
    return [g_card newTextureWithDescriptor:d];
}
static double one(id<MTLTexture> to, float *look, float turn, bool keep) {
    // as Motion.disc turns it: about the axis that stands on the record
    float *x = look + (11 + DISC * 4 + 1) * 4, *z = x + 8, cs = cosf(turn), sn = sinf(turn);
    for (int i = 0; i < 3; i++) { float a = x[i], b = z[i]; x[i] = a * cs + b * sn; z[i] = b * cs - a * sn; }
    look[18] += turn;
    @autoreleasepool {
        id<MTLCommandBuffer> c = [g_queue commandBuffer];
        paint(c, to, look, keep);
        [c commit];
        [c waitUntilCompleted];
        return (c.GPUEndTime - c.GPUStartTime) * 1000;
    }
}
static int by_size(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
static void round_of(const char *name, id<MTLTexture> to, const float *look, bool keep) {
    enum { N = 240 };
    float mine[LOOKS * 4];
    memcpy(mine, look, sizeof mine);
    double t[N];
    for (int i = 0; i < 20; i++) one(to, mine, 0.029f, keep);
    for (int i = 0; i < N; i++) t[i] = one(to, mine, 0.029f, keep);
    qsort(t, N, sizeof *t, by_size);
    printf("%-34s median %6.2f ms   19 of 20 below %6.2f ms   longest %6.2f ms\n", name, t[N / 2], t[N * 19 / 20], t[N - 1]);
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "stage_bench dir turntable.metal [width height samples]\n"); return 1; }
        NSString *dir = @(argv[1]);
        g_card = MTLCreateSystemDefaultDevice();
        if (argc > 5) g_samples = (NSUInteger)atoi(argv[5]);
        atomic_store(&g_coarse, g_samples > 4);
        NSData *program = [NSData dataWithContentsOfFile:@(argv[2])], *numbers = file(dir, @"look.f32");
        if (!g_card || !program || numbers.length < LOOKS * 16 || !prepare(program.bytes, program.length)) return 1;
        for (uint32_t i = 0; i < PARTS; i++) { NSData *m = file(dir, [NSString stringWithFormat:@"mesh%u.f32", i]); kayato_stage_mesh(i, m.bytes, m.length / 4); }
        NSArray *names = @[ @"badge", @"label", @"label", @"sticker", @"strip", @"ink", @"ink", @"back" ];
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) for (uint32_t i = 0; i < SLOTS; i++) {
            unsigned w, h;
            if ([f hasPrefix:[names[i] stringByAppendingString:@"-"]] && sscanf(f.UTF8String + [names[i] length] + 1, "%ux%u", &w, &h) == 2) { NSData *p = file(dir, f); kayato_stage_picture(i, p.bytes, p.length, w, h); }
        }
        float look[LOOKS * 4];
        memcpy(look, numbers.bytes, sizeof look);
        NSUInteger w = argc > 4 ? (NSUInteger)atoi(argv[3]) : (NSUInteger)look[16], h = argc > 4 ? (NSUInteger)atoi(argv[4]) : (NSUInteger)look[17];
        id<MTLTexture> a = target(w, h), b = target(w, h);
        printf("%s, %lu x %lu, %lu samples\n", g_card.name.UTF8String, w, h, g_samples);
        for (int i = 0; i < 2; i++) { round_of("all drawn anew", a, look, false); round_of("body kept", b, look, true); }
        // what the parts cost
        id<MTLBuffer> disc = g_mesh[DISC];
        g_mesh[DISC] = nil; round_of("all drawn anew, without the record", a, look, false); g_mesh[DISC] = disc;
        float open[LOOKS * 4];
        memcpy(open, look, sizeof open);
        for (int i = 0; i < 5; i++) open[(31 + i * 4) * 4 + 3] = open[(32 + i * 4) * 4 + 3] = 0;
        round_of("all drawn anew, without the cover", a, open, false);
        round_of("body kept, without the cover", a, open, true);

        // the same moment both ways
        float x[LOOKS * 4], y[LOOKS * 4];
        memcpy(x, look, sizeof x); memcpy(y, look, sizeof y);
        for (int i = 0; i < 30; i++) one(a, x, 0.029f, false);
        for (int i = 0; i < 30; i++) one(b, y, 0.029f, true);
        NSMutableData *p = [NSMutableData dataWithLength:w * h * 4], *q = [NSMutableData dataWithLength:w * h * 4];
        [a getBytes:p.mutableBytes bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
        [b getBytes:q.mutableBytes bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
        const uint8_t *m = p.bytes, *n = q.bytes;
        size_t off = 0, far = 0; int most = 0;
        for (size_t i = 0; i < w * h; i++) {
            int d = 0;
            for (int j = 0; j < 4; j++) d = MAX(d, abs(m[i * 4 + j] - n[i * 4 + j]));
            off += d > 2; far += d > 16; most = MAX(most, d);
        }
        printf("body kept against drawn anew: %zu of %lu pixels differ by more than 2 of 255, %zu by more than 16, at most %d\n", off, w * h, far, most);
        [p writeToFile:[dir stringByAppendingPathComponent:@"anew.bgra"] atomically:YES];
        [q writeToFile:[dir stringByAppendingPathComponent:@"kept.bgra"] atomically:YES];
    }
    return 0;
}
