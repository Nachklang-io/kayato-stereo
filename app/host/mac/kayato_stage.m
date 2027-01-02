// The turntable on the graphics card: a Metal layer in the main window, under the ui package's own, which is clear where
// the turntable stands. assets/turntable.metal holds the program; src/tt/stage.blood says what is drawn.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <stdatomic.h>
#include "../kayato_host.h"

NSWindow *kayato_main_window(void); // kayato_mac.m
double kayato_clock(void) { return CACurrentMediaTime(); }

#define PARTS 6
#define SLOTS 8
#define LOOKS 68 // rows of four numbers
#define MAP 2048
#define DISC 3

@interface KayatoStageView : NSView
@end
@implementation KayatoStageView
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (NSView *)hitTest:(NSPoint)p { (void)p; return nil; } // the ui package gets every click
- (BOOL)wantsUpdateLayer { return YES; }
@end

static KayatoStageView *g_view;
static CAMetalLayer *g_layer, *g_other; // the second one while the turntable fills the screen (kayato_show.m)
static NSWindow *g_other_window;
static id<MTLDevice> g_card;
static id<MTLCommandQueue> g_queue;
static id<MTLRenderPipelineState> g_solid, g_clear, g_shade, g_glass, g_finish, g_again, g_mask;
static id<MTLDepthStencilState> g_deep, g_flat;
static id<MTLBuffer> g_mesh[PARTS];
static NSUInteger g_corners[PARTS];
static id<MTLTexture> g_picture[SLOTS], g_map, g_many, g_depth, g_light, g_kept;
static id<CAMetalDrawable> g_next;
static _Atomic uint64_t g_meshes; // counts the parts that were given
static _Atomic uint64_t g_changes;
static _Atomic uint32_t g_rate; // most pictures a second; 0 = as many as the screen shows
static _Atomic double g_beat = 1.0 / 60; // seconds between two refreshes of the screen
static _Atomic bool g_eased; // the card is busy: an even 60 looks smoother than an uneven 120
static _Atomic bool g_covered; // nobody can see the window
static _Atomic bool g_coarse; // a plain screen: the grooves are finer than its pixels
static NSUInteger g_samples = 4; // edges of the model are smoothed over so many samples a pixel
static _Atomic uint32_t g_shown, g_late, g_longest; // pictures on the screen, late ones, longest time between two in microseconds
static _Atomic uint32_t g_effort; // the longest that the graphics card worked on one picture, in microseconds
static NSLock *g_lock; // pictures come from the main thread while the other one draws

static id<MTLRenderPipelineState> way(id<MTLLibrary> l, NSString *corner, NSString *colour, bool blend, MTLPixelFormat to, NSUInteger samples, bool deep, NSError **e) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [l newFunctionWithName:corner];
    d.fragmentFunction = colour ? [l newFunctionWithName:colour] : nil;
    d.rasterSampleCount = samples;
    if (deep) d.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = to;
    if (!colour) c.writeMask = MTLColorWriteMaskNone;
    if (blend) {
        c.blendingEnabled = YES;
        c.sourceRGBBlendFactor = c.sourceAlphaBlendFactor = MTLBlendFactorOne;
        c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    return [g_card newRenderPipelineStateWithDescriptor:d error:e];
}
static id<MTLTexture> field(MTLPixelFormat f, NSUInteger w, NSUInteger h, NSUInteger samples, bool read) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | (read ? MTLTextureUsageShaderRead : 0);
    d.storageMode = !read && [g_card supportsFamily:MTLGPUFamilyApple1] ? MTLStorageModeMemoryless : MTLStorageModePrivate;
    if (samples > 1) { d.textureType = MTLTextureType2DMultisample; d.sampleCount = samples; }
    return [g_card newTextureWithDescriptor:d];
}

// Looks at the time between two pictures, once for each. When some come late for two seconds, the turntable goes down to
// 60 a second; after a while it tries again for a second, and waits longer each time that this was too early.
static void ease(double now, double gap) {
    static double from, until, wait = 20;
    static int all, late, bad;
    double beat = atomic_load(&g_beat);
    if (atomic_load(&g_eased)) {
        if (now < until) return;
        atomic_store(&g_eased, false);
        from = now; all = late = 0; bad = 1;
        return;
    }
    if (atomic_load(&g_rate) || beat > 1.0 / 90 || gap > 0.2) { from = now; all = late = bad = 0; return; }
    all++;
    if (gap > 1.5 * beat) late++;
    if (now - from < 1) return;
    bad = late * 12 > all ? bad + 1 : 0;
    if (bad >= 2) {
        wait = until > 0 && now - until < 30 ? MIN(wait * 2, 1800) : 20;
        until = now + wait;
        atomic_store(&g_eased, true);
        bad = 0;
    }
    from = now; all = late = 0;
}

// Everything that does not need a window.
static bool prepare(const uint8_t *program, size_t program_len) {
    NSError *e = nil;
    id<MTLLibrary> l = [g_card newLibraryWithSource:[[NSString alloc] initWithBytes:program length:program_len encoding:NSUTF8StringEncoding] options:nil error:&e];
    if (l) {
        g_solid = way(l, @"corner_place", @"solid", false, MTLPixelFormatRGBA16Float, g_samples, true, &e);
        g_clear = way(l, @"corner_place", @"solid", true, MTLPixelFormatRGBA16Float, g_samples, true, &e);
        g_glass = way(l, @"corner_pane", @"glass", true, MTLPixelFormatRGBA16Float, g_samples, true, &e);
        g_mask = way(l, @"corner_place", nil, false, MTLPixelFormatRGBA16Float, g_samples, true, &e);
        g_again = way(l, @"corner_all", @"again", false, MTLPixelFormatRGBA16Float, g_samples, true, &e);
        g_shade = way(l, @"corner_shade", nil, false, MTLPixelFormatInvalid, 1, true, &e);
        g_finish = way(l, @"corner_all", @"finish", false, MTLPixelFormatBGRA8Unorm, 1, false, &e);
    }
    if (!g_solid || !g_clear || !g_glass || !g_mask || !g_again || !g_shade || !g_finish) { NSLog(@"turntable: %@", e.localizedDescription); return false; }
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = MTLCompareFunctionLess;
    d.depthWriteEnabled = YES;
    g_deep = [g_card newDepthStencilStateWithDescriptor:d];
    d.depthWriteEnabled = NO;
    g_flat = [g_card newDepthStencilStateWithDescriptor:d];
    g_queue = [g_card newCommandQueue];
    g_map = field(MTLPixelFormatDepth32Float, MAP, MAP, 1, true);
    g_lock = [NSLock new];
    const uint8_t grey[4] = { 70, 12, 12, 255 };
    for (uint32_t i = 0; i < SLOTS; i++) kayato_stage_picture(i, grey, 4, 1, 1);
    return true;
}
static void dress(CAMetalLayer *l) {
    l.device = g_card;
    l.pixelFormat = MTLPixelFormatBGRA8Unorm;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    l.colorspace = space;
    CGColorSpaceRelease(space);
    l.opaque = NO;
    l.framebufferOnly = YES;
    l.maximumDrawableCount = 3;
}
int32_t kayato_stage_open(const uint8_t *program, size_t program_len) {
    if (g_view) return 1;
    NSWindow *w = kayato_main_window();
    g_card = MTLCreateSystemDefaultDevice();
    if (!w || !g_card) return 0;
    // the coarser pixels of a plain screen need the finer edges
    if (w.backingScaleFactor < 2 && [g_card supportsTextureSampleCount:8]) g_samples = 8;
    @autoreleasepool {
        if (!prepare(program, program_len)) return 0;
        g_view = [[KayatoStageView alloc] initWithFrame:NSZeroRect];
        g_view.wantsLayer = YES;
        g_layer = (CAMetalLayer *)g_view.layer;
        dress(g_layer);
        g_layer.minificationFilter = kCAFilterTrilinear;
        // stays on its place over the lower edge while the window grows upwards
        g_view.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMaxYMargin;
        [w.contentView addSubview:g_view positioned:NSWindowBelow relativeTo:nil];
        return 1;
    }
}
// Where the next pictures go: the layer of the whole screen, or with nil the one in the stack again. Main thread.
void kayato_stage_into(CAMetalLayer *l, NSWindow *w) {
    if (!g_card) return;
    if (l) dress(l);
    [g_lock lock];
    g_other = l;
    [g_lock unlock];
    g_other_window = w;
    atomic_store(&g_covered, false);
    atomic_fetch_add(&g_changes, 1);
}
void kayato_stage_mesh(uint32_t part, const float *corners, size_t len) {
    if (part >= PARTS || !g_card) return;
    g_corners[part] = len / 8;
    atomic_fetch_add(&g_meshes, 1);
    // a buffer of its own each time: the card may still read the last one
    g_mesh[part] = len ? [g_card newBufferWithBytes:corners length:len * sizeof *corners options:MTLResourceStorageModeShared] : nil;
}
void kayato_stage_picture(uint32_t slot, const uint8_t *rgba, size_t len, uint32_t w, uint32_t h) {
    if (slot >= SLOTS || !g_card || len < (size_t)w * h * 4) return;
    @autoreleasepool {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB width:w height:h mipmapped:w > 1];
        id<MTLTexture> t = [g_card newTextureWithDescriptor:d];
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:rgba bytesPerRow:w * 4];
        if (w > 1) {
            id<MTLCommandBuffer> c = [g_queue commandBuffer];
            id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
            [b generateMipmapsForTexture:t];
            [b endEncoding];
            [c commit];
        }
        [g_lock lock];
        g_picture[slot] = t;
        [g_lock unlock];
        atomic_fetch_add(&g_changes, 1);
    }
}
void kayato_stage_place(const double *box, size_t box_len, uint32_t rate) {
    if (!g_view || box_len < 4) return;
    atomic_store(&g_rate, rate);
    double beat = g_view.window.screen.minimumRefreshInterval;
    if (beat > 0.002 && beat < 0.1) atomic_store(&g_beat, beat);
    atomic_store(&g_covered, !((g_other_window ?: g_view.window).occlusionState & NSWindowOcclusionStateVisible));
    NSRect all = g_view.superview.bounds, r = NSMakeRect(NSMidX(all) + box[0] - box[2] / 2, box[1], box[2], box[3]);
    CGFloat dots = MAX(1, g_view.window.backingScaleFactor);
    atomic_store(&g_coarse, dots < 2);
    CGSize size = CGSizeMake(MAX(1, round(r.size.width * dots)), MAX(1, round(r.size.height * dots)));
    // against what was asked for last: the view and the layer may keep it rounded, and setting the size anew throws
    // all pictures of the layer away
    static NSRect was;
    static CGSize was_size;
    if (NSEqualRects(r, was) && CGSizeEqualToSize(size, was_size)) return;
    bool other = !CGSizeEqualToSize(size, was_size);
    was = r; was_size = size;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    g_view.frame = r;
    if (g_layer.contentsScale != dots) g_layer.contentsScale = dots;
    if (other) g_layer.drawableSize = size;
    [CATransaction commit];
    atomic_fetch_add(&g_changes, 1);
}
uint64_t kayato_stage_changes(void) { return atomic_load(&g_changes); }
double kayato_stage_beat(void) { return atomic_load(&g_beat); }
int32_t kayato_stage_next(void) {
    if (atomic_load(&g_covered)) return 0;
    @autoreleasepool {
        [g_lock lock];
        CAMetalLayer *to = g_other ?: g_layer;
        [g_lock unlock];
        g_next = to.drawableSize.width > 8 ? [to nextDrawable] : nil;
        return g_next != nil;
    }
}
// True while the record turns and nothing else has moved so far that it shows; else `was` takes the new state. The arm
// creeps on all the time: a tenth of a millimetre at the needle is let go.
static bool same(float *was, const float *rows) {
    for (int i = 0; i < LOOKS * 4; i++) {
        int row = i / 4;
        if (i == 18 || i == 19 || row == 7) continue; // turn and time, the groove under the raised needle
        bool disc = row >= 11 + DISC * 4 + 1 && row <= 11 + DISC * 4 + 3, arm = row >= 11 && row < 31;
        // a round record looks the same however it is turned, as long as its axis stays
        if (disc && row != 11 + DISC * 4 + 2) continue;
        if (fabsf(rows[i] - was[i]) > (arm ? (row % 4 == 3 ? 0.05f : 0.0004f) : 0)) { memcpy(was, rows, LOOKS * 16); return false; }
    }
    return true;
}
static void part_of(id<MTLRenderCommandEncoder> r, uint32_t i, bool colours) {
    [r setVertexBuffer:g_mesh[i] offset:0 atIndex:0];
    [r setVertexBytes:&i length:4 atIndex:2];
    if (colours) [r setFragmentBytes:&i length:4 atIndex:2];
    [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:g_corners[i]];
}
static id<MTLRenderCommandEncoder> view_into(id<MTLCommandBuffer> c, id<MTLTexture> to, const float *rows, id<MTLTexture> __strong *art) {
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
    p.colorAttachments[0].texture = g_many;
    p.colorAttachments[0].resolveTexture = to;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    p.depthAttachment.texture = g_depth;
    p.depthAttachment.loadAction = MTLLoadActionClear;
    p.depthAttachment.storeAction = MTLStoreActionDontCare;
    p.depthAttachment.clearDepth = 1;
    id<MTLRenderCommandEncoder> r = [c renderCommandEncoderWithDescriptor:p];
    [r setDepthStencilState:g_deep];
    [r setVertexBytes:rows length:LOOKS * 16 atIndex:1];
    [r setFragmentBytes:rows length:LOOKS * 16 atIndex:1];
    [r setFragmentTexture:g_map atIndex:0];
    for (uint32_t i = 0; i < SLOTS - 1; i++) [r setFragmentTexture:art[i + 1] atIndex:i + 1];
    return r;
}
// Draws the turntable into `to`. While only the record turns, the shadows and the body with the platter are taken from
// the last picture (`keep`), which leaves the record, the arm and the cover to draw.
static void paint(id<MTLCommandBuffer> c, id<MTLTexture> to, const float *look, bool keep) {
    static float was[LOOKS * 4];
    static uint64_t was_changes, was_meshes;
    static bool kept;
    NSUInteger w = to.width, h = to.height;
    if (g_light.width != w || g_light.height != h) {
        g_many = field(MTLPixelFormatRGBA16Float, w, h, g_samples, false);
        g_depth = field(MTLPixelFormatDepth32Float, w, h, g_samples, false);
        g_light = field(MTLPixelFormatRGBA16Float, w, h, 1, true);
        g_kept = nil; kept = false;
    }
    float rows[LOOKS * 4];
    memcpy(rows, look, sizeof rows);
    // the app counts in pixels of its own; the layer may have others
    float k = (float)w / rows[16];
    rows[7] *= k; rows[11] *= k; rows[15] *= k; rows[16] = (float)w; rows[17] = (float)h;
    rows[59 * 4 + 3] = atomic_load(&g_coarse) ? 1 : 0;
    // counted before the pictures are read: one that comes in between is drawn again
    uint64_t changes = atomic_load(&g_changes), meshes = atomic_load(&g_meshes);
    bool still = same(was, rows) && changes == was_changes && meshes == was_meshes && keep;
    was_changes = changes; was_meshes = meshes;
    [g_lock lock];
    id<MTLTexture> art[SLOTS];
    for (int i = 0; i < SLOTS; i++) art[i] = g_picture[i];
    if (rows[59 * 4 + 2] > 0.5f) { id<MTLTexture> a = art[1]; art[1] = art[2]; art[2] = a; a = art[5]; art[5] = art[6]; art[6] = a; } // side B faces up
    [g_lock unlock];

    id<MTLRenderCommandEncoder> r;
    if (!still) {
        kept = false;
        MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
        p.depthAttachment.texture = g_map;
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = MTLStoreActionStore;
        p.depthAttachment.clearDepth = 1;
        r = [c renderCommandEncoderWithDescriptor:p];
        [r setRenderPipelineState:g_shade];
        [r setDepthStencilState:g_deep];
        [r setVertexBytes:rows length:sizeof rows atIndex:1];
        for (uint32_t i = 0; i < PARTS; i++) if (g_mesh[i] && !(i == DISC && (rows[35] < 0.5f || (rows[23] > 1.5f && rows[23] < 2.5f)))) part_of(r, i, false);
        [r endEncoding];
    } else if (!kept) { // it stood still once: from now on it pays
        if (!g_kept) g_kept = field(MTLPixelFormatRGBA16Float, w, h, 1, true);
        r = view_into(c, g_kept, rows, art);
        [r setRenderPipelineState:g_solid];
        for (uint32_t i = 0; i < 2; i++) if (g_mesh[i]) part_of(r, i, true);
        [r endEncoding];
        kept = true;
    }

    r = view_into(c, g_light, rows, art);
    if (kept) {
        [r setRenderPipelineState:g_again];
        [r setDepthStencilState:g_flat];
        [r setFragmentTexture:g_kept atIndex:0];
        [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [r setFragmentTexture:g_map atIndex:0];
        // where the body stands in front of something, it still hides it
        [r setRenderPipelineState:g_mask];
        [r setDepthStencilState:g_deep];
        for (uint32_t i = 0; i < 2; i++) if (g_mesh[i]) part_of(r, i, false);
    }
    // the record comes last: it may be half clear
    const uint32_t order[PARTS] = { 0, 1, 2, 4, 5, DISC };
    for (int n = kept ? 2 : 0; n < PARTS; n++) {
        uint32_t i = order[n];
        if (!g_mesh[i] || (i == DISC && rows[35] <= 0)) continue;
        [r setRenderPipelineState:i == DISC && (rows[35] < 1 || (rows[23] > 1.5f && rows[23] < 2.5f)) ? g_clear : g_solid];
        part_of(r, i, true);
    }
    // the cover's panes, the farthest from the eye first
    [r setRenderPipelineState:g_glass];
    [r setDepthStencilState:g_flat];
    [r setFragmentTexture:art[0] atIndex:0];
    [r setFragmentTexture:art[1] atIndex:1];
    [r setFragmentTexture:art[5] atIndex:2];
    [r setFragmentTexture:art[7] atIndex:3];
    uint32_t pane[5] = { 0, 1, 2, 3, 4 };
    float far[5];
    for (int i = 0; i < 5; i++) {
        const float *q = rows + (31 + i * 4) * 4;
        far[i] = 0;
        for (int j = 0; j < 3; j++) far[i] += (q[j] + q[4 + j] * q[3] / 2 + q[8 + j] * q[7] / 2 - rows[j]) * rows[12 + j];
    }
    for (int i = 1; i < 5; i++) for (int j = i; j > 0 && far[pane[j]] > far[pane[j - 1]]; j--) { uint32_t x = pane[j]; pane[j] = pane[j - 1]; pane[j - 1] = x; }
    for (int i = 0; i < 5; i++) {
        [r setVertexBytes:&pane[i] length:4 atIndex:2];
        [r setFragmentBytes:&pane[i] length:4 atIndex:2];
        [r drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    [r endEncoding];

    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
    p.colorAttachments[0].texture = to;
    p.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    r = [c renderCommandEncoderWithDescriptor:p];
    [r setRenderPipelineState:g_finish];
    [r setFragmentTexture:g_light atIndex:0];
    [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [r endEncoding];
}
void kayato_stage_draw(const float *look, size_t len) {
    if (!g_next || len < LOOKS * 4) return;
    @autoreleasepool {
        id<CAMetalDrawable> to = g_next;
        g_next = nil;
        id<MTLCommandBuffer> c = [g_queue commandBuffer];
        paint(c, to.texture, look, true);
        uint32_t rate = atomic_load(&g_eased) ? 60 : atomic_load(&g_rate);
        [to addPresentedHandler:^(id<MTLDrawable> d) { // one after the other, on a thread of the system
            static CFTimeInterval last;
            CFTimeInterval now = d.presentedTime, gap = now - last;
            if (now <= 0) return;
            last = now;
            atomic_fetch_add(&g_shown, 1);
            ease(now, gap);
            if (gap > 0.2) return; // nothing had moved, so there was nothing to draw
            uint32_t us = (uint32_t)(gap * 1e6);
            if (us > atomic_load(&g_longest)) atomic_store(&g_longest, us);
            if (gap > 1.5 * MAX(atomic_load(&g_beat), rate ? 1.0 / rate : 0)) atomic_fetch_add(&g_late, 1);
        }];
        // half a refresh less, or rounding would now and then make it one more
        if (rate) [c presentDrawable:to afterMinimumDuration:1.0 / rate - atomic_load(&g_beat) / 2]; else [c presentDrawable:to];
        [c addCompletedHandler:^(id<MTLCommandBuffer> b) { // one after the other
            uint32_t us = (uint32_t)(MAX(0, b.GPUEndTime - b.GPUStartTime) * 1e6);
            if (us > atomic_load(&g_effort)) atomic_store(&g_effort, us);
        }];
        [c commit];
    }
}
// pictures, longest time between two, late ones, longest work on one, 1 while it keeps to 60 a second
void kayato_stage_health(double *out) { out[3] = atomic_exchange(&g_effort, 0) / 1000.0; out[4] = atomic_load(&g_eased); out[0] = atomic_exchange(&g_shown, 0); out[1] = atomic_exchange(&g_longest, 0) / 1000.0; out[2] = atomic_exchange(&g_late, 0); }
