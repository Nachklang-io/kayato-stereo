// The scene in the window of the COVERS key: sleeves in a crate, on a shelf, in a ring or in a flow, in a room that is a
// picture. What stands where, and how it moves, is in kayato_scene.h; here every side of a sleeve is a layer that gets its
// place as a finished matrix, so Core Animation only puts flat pictures into perspective. Pictures are decoded beside the
// main thread, and nothing is drawn while nothing moves.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <os/lock.h>
#include <stdio.h>
#include "../kayato_host.h"
#include "../kayato_scene.h"

static NSString *text(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }

// The colours of the designs: wall in the light and beside it, the light's height, the floor in front, the light as it
// falls on the sleeves, writing on the crate, how strongly the floor mirrors, how dark shadows are.
typedef struct { const char *name; uint32_t wall[2]; double lit; uint32_t floor, tint; double tint_a; uint32_t mark; double mirror, shade; bool logo; } Look;
static const Look LOOKS[4] = {
    { "gold", { 0x47464a, 0x161618 }, 0.3, 0x0c0c0e, 0xffd6a0, 0.05, 0xddb866, 0.3, 0.75, true },
    { "shop", { 0x7a6150, 0x3a2b22 }, 0.25, 0x2a1e17, 0xffcd8c, 0.09, 0x4a2c14, 0.16, 0.6, false },
    { "walnut", { 0xf1ebe1, 0xcfc3b2 }, 0.2, 0xcdbfa9, 0xffd6a0, 0.12, 0xe9cfae, 0.14, 0.45, false },
    { "acrylic", { 0xffffff, 0xd5dae1 }, 0.35, 0xc3cad3, 0xe1eeff, 0.08, 0x5a6675, 0.24, 0.32, true },
};
static NSColor *colour(uint32_t c, double a) { return [NSColor colorWithSRGBRed:(c >> 16 & 255) / 255.0 green:(c >> 8 & 255) / 255.0 blue:(c & 255) / 255.0 alpha:a]; }
static id cg(NSColor *c) { return (__bridge id)c.CGColor; }

// ---- pictures
static CGContextRef canvas(size_t w, size_t h) CF_RETURNS_RETAINED {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (c) CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    return c;
}
static id finished(CGContextRef c) { CGImageRef i = CGBitmapContextCreateImage(c); CGContextRelease(c); return CFBridgingRelease(i); }
// A run of colours along a line, over the whole canvas.
static void run(CGContextRef c, CGPoint from, CGPoint to, NSArray *colours, const CGFloat *at) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colours, at);
    CGContextDrawLinearGradient(c, g, from, to, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(g);
    CGColorSpaceRelease(space);
}
static NSColor *grey(double w, double a) { return [NSColor colorWithSRGBRed:w green:w blue:w alpha:a]; }
static void write_into(CGContextRef c, void (^draw)(void)) {
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    draw();
    [NSGraphicsContext restoreGraphicsState];
}
static NSMutableDictionary<NSString *, id> *g_made; // pictures drawn once
static id made(NSString *name, id (^make)(void)) {
    if (!g_made) g_made = [NSMutableDictionary dictionary];
    id i = g_made[name];
    if (!i) { i = make(); if (i) g_made[name] = i; }
    return i;
}
// What the light does to printed cardboard: it comes from the upper left, between the sleeves of a crate there is little of
// it, and the paper is not quite even. `kind`: 0 stands free, 1 in front in the crate, 2 behind.
enum { FREE, FIRST, BEHIND };
static id shade(int design, int kind) {
    return made([NSString stringWithFormat:@"shade %d %d", design, kind], ^id {
        const int W = 512;
        const Look *l = &LOOKS[design];
        CGContextRef c = canvas(W, W);
        if (!c) return nil;
        uint8_t *px = CGBitmapContextGetData(c);
        size_t row = CGBitmapContextGetBytesPerRow(c);
        uint32_t s = 5;
        for (int y = 0; y < W; y++) for (int x = 0; x < W; x++) {
            double k = 0;
            for (int i = 0; i < 2; i++) { s = s * 1664525u + 1013904223u; k += s / 4294967296.0; }
            k -= 1;
            uint8_t a = (uint8_t)(fabs(k) * (k > 0 ? 5 : 12)), *p = px + (size_t)y * row + x * 4;
            p[0] = p[1] = p[2] = k > 0 ? a : 0; p[3] = a;
        }
        if (kind == BEHIND) {
            run(c, CGPointMake(0, W), CGPointMake(0, 0), @[cg(grey(0, l->shade * 0.3)), cg(grey(0, l->shade))], (CGFloat[]){ 0, 0.2 });
            return finished(c);
        }
        CGContextSetFillColorWithColor(c, colour(l->tint, l->tint_a).CGColor);
        CGContextFillRect(c, CGRectMake(0, 0, W, W));
        // 112 degrees from above, clockwise
        double dx = 0.927 * W * 0.651, dy = -0.375 * W * 0.651;
        run(c, CGPointMake(W / 2 - dx, W / 2 - dy), CGPointMake(W / 2 + dx, W / 2 + dy), @[cg(grey(1, 0.13)), cg(grey(1, 0.025)), cg(grey(1, 0)), cg(grey(0, 0)), cg(grey(0, 0.16))], (CGFloat[]){ 0, 0.3, 0.55, 0.55, 1 });
        if (kind == FIRST) run(c, CGPointMake(0, W), CGPointMake(0, 0), @[cg(grey(0, 0)), cg(grey(0, l->shade * 0.55))], (CGFloat[]){ 0.62, 0.82 });
        else { // the edges
            CGContextSetStrokeColorWithColor(c, grey(1, 0.07).CGColor);
            CGContextStrokeRect(c, CGRectMake(0.5, 0.5, W - 1, W - 1));
            run(c, CGPointMake(0, 0), CGPointMake(W, 0), @[cg(grey(1, 0.2)), cg(grey(1, 0)), cg(grey(0, 0)), cg(grey(0, 0.2))], (CGFloat[]){ 0, 0.008, 0.99, 1 });
        }
        return finished(c);
    });
}
// The shadow around a square, `out` parts of its side wide; `dx`, `dy` move it.
static id halo(NSString *name, NSColor *ink, double out, double blur, double dx, double dy) {
    return made(name, ^id {
        const double W = 256, in = W / (1 + 2 * out);
        CGContextRef c = canvas((size_t)W, (size_t)W);
        if (!c) return nil;
        // the square itself is drawn beside the picture, only its shadow falls into it
        CGContextSetShadowWithColor(c, CGSizeMake(W * 2 + dx * in, -dy * in), blur * in, ink.CGColor);
        CGContextSetFillColorWithColor(c, NSColor.blackColor.CGColor);
        CGContextFillRect(c, CGRectMake(out * in - W * 2, out * in, in, in));
        return finished(c);
    });
}
static id ground(int design) {
    return made([NSString stringWithFormat:@"ground %d", design], ^id {
        double a = LOOKS[design].shade;
        CGContextRef c = canvas(256, 64);
        if (!c) return nil;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)@[cg(grey(0, a * 0.95)), cg(grey(0, a * 0.5)), cg(grey(0, 0))], (CGFloat[]){ 0, 0.45, 1 });
        CGContextScaleCTM(c, 1, 0.25);
        CGContextDrawRadialGradient(c, g, CGPointMake(128, 128), 0, CGPointMake(128, 128), 128, 0);
        CGGradientRelease(g);
        CGColorSpaceRelease(space);
        return finished(c);
    });
}
static id stripes(NSString *name, bool across, NSArray *colours, const CGFloat *at) { // a small picture of a run of colours
    return made(name, ^id {
        CGContextRef c = canvas(32, 32);
        if (!c) return nil;
        run(c, across ? CGPointMake(0, 0) : CGPointMake(0, 32), across ? CGPointMake(32, 0) : CGPointMake(0, 0), colours, at);
        return finished(c);
    });
}
static NSString *assets(void) {
    const char *dir = getenv("KAYATO_ASSETS");
    return dir ? @(dir) : NSBundle.mainBundle.resourcePath;
}
// A picture of the room; `side`, `up`: its edges there fade away, for the window reaches beyond it.
static id room_picture(NSString *file, bool side, bool up) {
    CGImageSourceRef from = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL);
    CGImageRef img = from ? CGImageSourceCreateImageAtIndex(from, 0, NULL) : NULL;
    if (from) CFRelease(from);
    if (!img) return nil;
    double w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CGContextRef c = canvas((size_t)w, (size_t)h);
    if (c) CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
    CGImageRelease(img);
    if (!c) return nil;
    CGContextSetBlendMode(c, kCGBlendModeDestinationIn);
    NSArray *in = @[cg(grey(0, 0)), cg(grey(0, 1)), cg(grey(0, 1)), cg(grey(0, 0))];
    if (side) run(c, CGPointMake(0, 0), CGPointMake(w, 0), in, (CGFloat[]){ 0, 0.09, 0.91, 1 });
    if (up) run(c, CGPointMake(0, 0), CGPointMake(0, h), in, (CGFloat[]){ 0, 0.06, 0.94, 1 });
    return finished(c);
}
// A file as a picture of at most `most` points; `square`: its middle part, for a sleeve.
static CGImageRef opened(NSData *file, int most, bool square) CF_RETURNS_RETAINED {
    CGImageSourceRef from = CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL);
    if (!from) return NULL;
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(from, 0, (__bridge CFDictionaryRef)@{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge id)kCGImageSourceShouldCacheImmediately: @YES, (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(most) });
    CFRelease(from);
    if (!img || !square) return img;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img), s = MIN(w, h);
    if (w == h || !s) return img;
    CGImageRef part = CGImageCreateWithImageInRect(img, CGRectMake((w - s) / 2, (h - s) / 2, s, s));
    if (!part) return img;
    CGImageRelease(img);
    return part;
}
// What lies on the floor before a sleeve: its picture upside down, blurred, and soon gone. It is turned by its matrix.
static id mirrored(CGImageRef img) {
    CGContextRef c = canvas(72, 72);
    if (!c) return nil;
    CGContextDrawImage(c, CGRectMake(0, 0, 72, 72), img);
    CGContextSetBlendMode(c, kCGBlendModeDestinationIn);
    run(c, CGPointMake(0, 0), CGPointMake(0, 72), @[cg(grey(0, 1)), cg(grey(0, 0))], (CGFloat[]){ 0, 0.6 });
    return finished(c);
}
// The colour of the spine is that of the cover's left edge, for the print goes around it.
static id spine_of(CGImageRef img) {
    uint8_t px[4] = { 0x4a, 0x46, 0x40, 255 };
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, 1, 1, 8, 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CGImageRef edge = CGImageCreateWithImageInRect(img, CGRectMake(0, 0, MAX(1, w * 0.12), h));
    if (c && edge) { CGContextSetInterpolationQuality(c, kCGInterpolationHigh); CGContextDrawImage(c, CGRectMake(0, 0, 1, 1), edge); }
    CGImageRelease(edge);
    CGContextRelease(c);
    return cg([NSColor colorWithSRGBRed:px[0] / 255.0 green:px[1] / 255.0 blue:px[2] / 255.0 alpha:1]);
}
// A sleeve without a picture: its name stands on it.
static id named(NSString *words) {
    const double W = 512;
    CGContextRef c = canvas((size_t)W, (size_t)W);
    if (!c) return nil;
    run(c, CGPointMake(W * 0.16, W * 1.09), CGPointMake(W * 0.84, W * -0.09), @[cg(colour(0x5a2a26, 1)), cg(colour(0x2b1716, 1))], (CGFloat[]){ 0, 1 });
    NSArray<NSString *> *l = [words componentsSeparatedByString:@"\n"];
    write_into(c, ^{
        NSMutableAttributedString *t = [[NSMutableAttributedString alloc] initWithString:l[0] attributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:38], NSForegroundColorAttributeName: colour(0xf4ece0, 1) }];
        if (l.count > 1) [t appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\n" stringByAppendingString:l[1]] attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:30], NSForegroundColorAttributeName: colour(0xf4ece0, 0.8) }]];
        [t drawWithRect:NSMakeRect(W * 0.12, W * 0.12, W * 0.76, W * 0.76) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine context:nil];
    });
    return finished(c);
}
// The back of a sleeve: name, artist, and the titles, a line each: place, tab, title, tab, length.
static id back_of(NSString *titles) {
    const double W = 1400, M = W * 0.07;
    CGContextRef c = canvas((size_t)W, (size_t)W);
    if (!c) return nil;
    run(c, CGPointMake(0, W), CGPointMake(W, 0), @[cg(colour(0xf3ead6, 1)), cg(colour(0xddd0b5, 1))], (CGFloat[]){ 0, 1 });
    NSArray<NSString *> *head = [titles componentsSeparatedByString:@"\n"];
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    for (NSString *r in head) { NSArray<NSString *> *p = [r componentsSeparatedByString:@"\t"]; if (p.count >= 3) [rows addObject:p]; }
    write_into(c, ^{
        NSColor *ink = colour(0x2c2721, 1), *dim = colour(0x2c2721, 0.6);
        NSMutableParagraphStyle *one = [NSMutableParagraphStyle new], *end = [NSMutableParagraphStyle new];
        one.lineBreakMode = NSLineBreakByTruncatingTail;
        end.alignment = NSTextAlignmentRight;
        double y = W - M - 62;
        [head[0] drawInRect:NSMakeRect(M, y, W - 2 * M, 66) withAttributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:50], NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: one }];
        y -= 58;
        if (head.count > 1) [head[1] drawInRect:NSMakeRect(M, y, W - 2 * M, 52) withAttributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:38], NSForegroundColorAttributeName: dim, NSParagraphStyleAttributeName: one }];
        y -= 30;
        // two columns when one would get too small to read
        NSUInteger n = rows.count, cols = n > 20 ? 2 : 1, each = (n + cols - 1) / cols;
        double wide = (W - 2 * M - (cols - 1) * 50) / cols, high = MIN(74, (y - M) / MAX(1, each)), size = MIN(40, high * 0.6);
        NSDictionary *t = @{ NSFontAttributeName: [NSFont systemFontOfSize:size], NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: one };
        NSDictionary *q = @{ NSFontAttributeName: [NSFont systemFontOfSize:size], NSForegroundColorAttributeName: dim, NSParagraphStyleAttributeName: one };
        NSDictionary *r = @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightRegular], NSForegroundColorAttributeName: dim, NSParagraphStyleAttributeName: end };
        for (NSUInteger i = 0; i < n; i++) {
            double x = M + (i / each) * (wide + 50), at = y - (i % each + 1) * high, up = (high - size * 1.3) / 2;
            [colour(0x3c2d19, 0.18) setFill];
            NSRectFillUsingOperation(NSMakeRect(x, at + high - 1, wide, 2), NSCompositingOperationSourceOver);
            [rows[i][0] drawInRect:NSMakeRect(x, at + up, size * 2.4, size * 1.3) withAttributes:q];
            [rows[i][1] drawInRect:NSMakeRect(x + size * 2.5, at + up, wide - size * 5.8, size * 1.3) withAttributes:t];
            [rows[i][2] drawInRect:NSMakeRect(x + wide - size * 3.2, at + up, size * 3.2, size * 1.3) withAttributes:r];
        }
    });
    return finished(c);
}
static id letter_card(int design, uint8_t letter) {
    return made([NSString stringWithFormat:@"card %d %c", design, letter], ^id {
        const double W = 512, H = W * CARD_HIGH;
        CGContextRef c = canvas((size_t)W, (size_t)H);
        if (!c) return nil;
        CGPathRef edge = CGPathCreateWithRoundedRect(CGRectMake(0, -10, W, H + 10), 7, 7, NULL);
        CGContextAddPath(c, edge);
        CGContextClip(c);
        CGPathRelease(edge);
        CGContextSetFillColorWithColor(c, colour(0xefe6cf, 1).CGColor);
        CGContextFillRect(c, CGRectMake(0, 0, W, H));
        CGContextSetFillColorWithColor(c, NSColor.whiteColor.CGColor);
        CGContextFillRect(c, CGRectMake(0, H - 2, W, 2));
        write_into(c, ^{ [[NSString stringWithFormat:@"%c", letter] drawAtPoint:NSMakePoint(W * 0.06, H - W * 0.074) withAttributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:W * 0.06], NSForegroundColorAttributeName: colour(0x3a332a, 1) }]; });
        run(c, CGPointMake(0, H), CGPointMake(0, 0), @[cg(grey(0, 0)), cg(grey(0, LOOKS[design].shade))], (CGFloat[]){ 0.06, 0.26 });
        return finished(c);
    });
}

// ---- layers
static CALayer *plain(CALayer *in) {
    CALayer *l = [CALayer layer];
    l.minificationFilter = kCAFilterTrilinear;
    if (in) [in addSublayer:l];
    return l;
}
static void place(CALayer *l, Mat m) { // Core Animation multiplies rows; no depth, for the order is known
    CATransform3D t = CATransform3DIdentity;
    t.m11 = m.m[0][0]; t.m12 = m.m[1][0]; t.m14 = m.m[3][0];
    t.m21 = m.m[0][1]; t.m22 = m.m[1][1]; t.m24 = m.m[3][1];
    t.m41 = m.m[0][3]; t.m42 = m.m[1][3]; t.m44 = m.m[3][3];
    l.transform = t;
}
static void sized(CALayer *l, double w, double h, bool middle) {
    l.anchorPoint = CGPointMake(0.5, middle ? 0.5 : 0);
    l.bounds = CGRectMake(0, 0, w, h);
    for (CALayer *k in l.sublayers) k.frame = l.bounds;
}

@interface KayatoBody : NSObject
@property uint64_t key;
@property CALayer *box, *halo, *light, *dark; // the last two lie on the front
@property NSArray<CALayer *> *sides; // by ShelfSide
@property id small, fine, page; // pictures of the front: in the row, near, and what it was turned over to
@property bool asked, sharp, whole; // its picture is on the way; the near one too; the page is a picture that keeps its shape
@property double s; // the side its layers were made for
@property int look; // design and kind of the light, + 1
@property Mat last, was; // where it stands, and where it stood before the view changed
@property bool had;
@end
@implementation KayatoBody
- (void)dealloc { [_box removeFromSuperlayer]; }
@end

@interface KayatoShelf : NSView
@end

static KayatoShelf *g_view;
static Shelf g_shelf;
static CADisplayLink *g_link;
static double g_last, g_change; // the picture before; when the view changed
static CALayer *g_wall, *g_mid; // the wall behind everything; the layer whose 0, 0 is the middle of the picture
static CALayer *g_room, *g_front, *g_foot, *g_deep, *g_left, *g_right, *g_sign;
static NSMutableDictionary<NSNumber *, KayatoBody *> *g_there; // sleeves that are seen
static NSMutableDictionary<NSNumber *, CALayer *> *g_cards; // dividers, by the place they stand before
static NSCache<NSNumber *, NSArray *> *g_small; // picture, mirror, spine of sleeves that were seen lately
static NSOperationQueue *g_work;
static os_unfair_lock g_lock = OS_UNFAIR_LOCK_INIT; // over the next three
static NSMutableDictionary<NSNumber *, NSData *> *g_files;
static NSMutableDictionary<NSNumber *, NSString *> *g_names;
static NSSet<NSNumber *> *g_wanted; // keys of g_there, for those who decode
static NSString *g_word = @"";
static id g_logo, g_logo_grey;
static struct { bool on, whole; uint64_t key; id img; } g_next; // what the front sleeve shows once it is half turned
static uint64_t g_turned; // the sleeve that is turned over, or 0
static bool g_dirty; // something but a sleeve's place has changed

static void wake(void) { if (g_view && !g_view.hidden && g_link.paused) { g_last = 0; g_link.paused = NO; } }
static uint64_t front_key(void) { long i = shelf_front(&g_shelf); return i < 0 ? 0 : g_shelf.key[i]; }
static void fade(void) { // the room changes softly
    if (g_shelf.calm) return;
    CATransition *t = [CATransition animation];
    t.type = kCATransitionFade;
    t.duration = 0.35;
    for (CALayer *l in @[g_wall, g_room, g_front, g_foot]) [l addAnimation:t forKey:@"change"];
}
static NSString *name_of(uint64_t key) { os_unfair_lock_lock(&g_lock); NSString *n = g_names[@(key)]; os_unfair_lock_unlock(&g_lock); return n ?: @""; }

static void dress(KayatoBody *b) { // the front shows what it has
    CALayer *f = b.sides[FACE];
    id img = b.page ?: b.fine ?: b.small;
    if (f.contents != img) f.contents = img;
    f.contentsGravity = b.page && b.whole ? kCAGravityResizeAspect : kCAGravityResize;
}
static void wear(KayatoBody *b, NSArray *small) {
    b.small = small[0];
    b.sides[MIRROR].contents = small[1];
    for (NSNumber *f in @[@(REAR), @(TOP), @(SPINE)]) b.sides[f.unsignedIntegerValue].backgroundColor = (__bridge CGColorRef)small[2];
    dress(b);
}
// Decodes the picture of a sleeve beside the main thread: small for the row, or as it is for the one in front.
static void ask(KayatoBody *b, bool fine) {
    NSNumber *key = @(b.key);
    if (!fine) { NSArray *was = [g_small objectForKey:key]; if (was) { wear(b, was); b.asked = true; return; } }
    if (fine) b.sharp = true; else b.asked = true;
    [g_work addOperationWithBlock:^{ @autoreleasepool {
        os_unfair_lock_lock(&g_lock);
        bool wanted = [g_wanted containsObject:key];
        NSData *file = g_files[key];
        NSString *words = g_names[key];
        os_unfair_lock_unlock(&g_lock);
        CGImageRef img = wanted && file ? opened(file, fine ? 1200 : 512, true) : NULL;
        id pic = CFBridgingRelease(img);
        if (wanted && !pic && !fine && words) pic = named(words);
        NSArray *small = pic && !fine ? @[pic, mirrored((__bridge CGImageRef)pic) ?: pic, spine_of((__bridge CGImageRef)pic)] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            KayatoBody *now = g_there[key];
            if (small && file) [g_small setObject:small forKey:key];
            if (!now) return;
            if (!pic) { if (!wanted) { if (fine) now.sharp = false; else now.asked = false; wake(); } return; } // it was out of sight, and has come back
            [CATransaction begin];
            CATransaction.disableActions = YES;
            if (fine) { now.fine = pic; dress(now); } else wear(now, small);
            [CATransaction commit];
            wake();
        });
    } }];
}
static KayatoBody *body(uint64_t key) {
    KayatoBody *b = [KayatoBody new];
    b.key = key;
    b.box = plain(g_mid);
    b.halo = plain(nil);
    NSMutableArray *sides = [NSMutableArray array];
    for (int f = 0; f < SHELF_SIDES; f++) [sides addObject:plain(nil)];
    b.sides = sides;
    [b.box addSublayer:sides[GROUND]];
    [b.box addSublayer:sides[MIRROR]];
    [b.box addSublayer:b.halo];
    for (int f = OPEN; f >= FACE; f--) [b.box addSublayer:sides[(NSUInteger)f]];
    id cloth = cg(colour(0x3a3632, 1)), edge = cg(colour(0x4a4640, 1));
    b.sides[FACE].backgroundColor = (__bridge CGColorRef)cloth;
    for (NSNumber *f in @[@(REAR), @(TOP), @(SPINE)]) b.sides[f.unsignedIntegerValue].backgroundColor = (__bridge CGColorRef)edge;
    b.light = plain(sides[FACE]);
    b.dark = plain(sides[FACE]);
    b.dark.backgroundColor = NSColor.blackColor.CGColor;
    plain(sides[REAR]).contents = stripes(@"rear", true, @[cg(grey(0, 0.45)), cg(grey(0, 0.1))], (CGFloat[]){ 0, 1 });
    plain(sides[TOP]).contents = stripes(@"top", false, @[cg(grey(1, 0.22)), cg(grey(1, 0.06))], (CGFloat[]){ 0, 1 });
    plain(sides[SPINE]).contents = stripes(@"spine", true, @[cg(grey(0, 0.3)), cg(grey(1, 0.22)), cg(grey(0, 0.3))], (CGFloat[]){ 0, 0.45, 1 });
    b.sides[OPEN].contents = stripes(@"open", true, @[cg(colour(0xcfc6b4, 1)), cg(colour(0x6b6458, 1)), cg(colour(0xcfc6b4, 1))], (CGFloat[]){ 0, 0.5, 1 });
    return b;
}
static void fitted(KayatoBody *b, double s) {
    b.s = s;
    for (int f = 0; f < SHELF_SIDES; f++) { double w, h; shelf_size((ShelfSide)f, s, &w, &h); sized(b.sides[(NSUInteger)f], w, h, shelf_middle((ShelfSide)f)); }
}

// The picture of a room is large: it is made beside the main thread, and until it has come the wall is seen.
static id room(int design, const char *part, bool side, bool up) {
    NSString *file = [NSString stringWithFormat:@"%@/%s-%s.webp", assets(), LOOKS[design].name, part], *name = [NSString stringWithFormat:@"%@ %d %d", file, side, up];
    static NSMutableSet<NSString *> *asked;
    id i = g_made[name];
    if (i || [asked containsObject:name]) return i;
    if (!asked) asked = [NSMutableSet set];
    [asked addObject:name];
    [g_work addOperationWithBlock:^{ @autoreleasepool {
        id img = room_picture(file, side, up);
        if (img) dispatch_async(dispatch_get_main_queue(), ^{ if (!g_made) g_made = [NSMutableDictionary dictionary]; g_made[name] = img; g_dirty = true; fade(); wake(); });
    } }];
    return nil;
}

// The room, and the crate's inside, its front board and what is written on it.
static void furnish(void) {
    int d = g_shelf.design;
    const Look *l = &LOOKS[d];
    ShelfWay at = shelf_at(&g_shelf);
    double w = g_shelf.w, h = g_shelf.h, s = g_shelf.s, tall = SHELF_ROOMS[shelf_room(at)][0] * s, wide = tall * SHELF_ROOMS[shelf_room(at)][1];
    CGRect all = CGRectMake(0, 0, w, h);
    g_wall.frame = all;
    g_wall.contents = made([NSString stringWithFormat:@"wall %d", d], ^id {
        CGContextRef c = canvas(256, 256);
        if (!c) return nil;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)@[cg(colour(l->wall[0], 1)), cg(colour(l->wall[1], 1))], (CGFloat[]){ 0, 1 });
        double k = 0.9 / 0.75, y = 256 * (1 - l->lit) * k;
        CGContextScaleCTM(c, 1, 1 / k);
        CGContextDrawRadialGradient(c, g, CGPointMake(256 * 0.46, y), 0, CGPointMake(256 * 0.46, y), 256 * 0.9, kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g);
        CGColorSpaceRelease(space);
        return finished(c);
    });
    g_mid.position = CGPointMake(w / 2, h / 2);
    CGRect pic = CGRectMake(-wide / 2, -tall / 2, wide, tall);
    g_room.frame = pic;
    g_room.contents = room(d, at == CRATE ? "crate" : at == SHELF ? "shelf" : "stage", w > wide, h > tall);
    // the picture of the room ends in the colour of what is below
    g_foot.frame = CGRectMake(-w / 2, -h / 2, w, h * 0.1);
    g_foot.contents = stripes([NSString stringWithFormat:@"foot %d", d], false, @[cg(colour(l->floor, 0)), cg(colour(l->floor, 1))], (CGFloat[]){ 0, 1 });
    bool crate = at == CRATE;
    for (CALayer *x in @[g_front, g_deep, g_left, g_right, g_sign]) x.hidden = !crate;
    if (!crate) return;
    g_front.frame = pic;
    g_front.contents = room(d, "front", false, false);
    Mat eye = shelf_eye(at, s);
    double a = CRATE_HALF, deep = CRATE_FRONT - CRATE_BACK, mid = (CRATE_FRONT + CRATE_BACK) / 2 - SHELF_WALL;
    sized(g_deep, 2 * a * s, deep * s, false);
    g_deep.backgroundColor = grey(0, l->shade).CGColor;
    place(g_deep, mat_mul(eye, mat_mul(mat_move(0, 0.012 * s, (CRATE_FRONT - SHELF_WALL) * s), mat_tilt(90))));
    for (int side = -1; side <= 1; side += 2) {
        CALayer *x = side < 0 ? g_left : g_right;
        sized(x, deep * s, CRATE_HIGH * s, false);
        x.contents = stripes([NSString stringWithFormat:@"side %d", d], false, @[cg(grey(0, l->shade * 0.35)), cg(grey(0, l->shade))], (CGFloat[]){ 0, 0.7 });
        place(x, mat_mul(eye, mat_mul(mat_move(side * (a - 0.002) * s, 0, mid * s), mat_turn(-side * 90))));
    }
    double low = CRATE_LOW * s;
    if (l->logo) { // a third of the board high
        id logo = d == ACRYLIC ? g_logo_grey : g_logo;
        double lh = low * 0.32, lw = logo ? lh * CGImageGetWidth((__bridge CGImageRef)logo) / MAX(1, CGImageGetHeight((__bridge CGImageRef)logo)) : lh;
        if (lw > 2 * a * s * 0.62) { lh *= 2 * a * s * 0.62 / lw; lw = 2 * a * s * 0.62; }
        sized(g_sign, lw, lh, false);
        g_sign.contents = logo;
        place(g_sign, mat_mul(eye, mat_move(0, (low - lh) / 2, (CRATE_FRONT + 0.003) * s)));
    } else {
        NSAttributedString *t = [[NSAttributedString alloc] initWithString:g_word.localizedUppercaseString attributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:60], NSKernAttributeName: @(60 * 0.14), NSForegroundColorAttributeName: colour(l->mark, 0.78) }];
        double tw = ceil(t.size.width) + 4, th = ceil(t.size.height), k = 0.054 * s / 60;
        g_sign.contents = made([NSString stringWithFormat:@"sign %d %@", d, g_word], ^id {
            CGContextRef c = canvas((size_t)tw, (size_t)th);
            if (!c) return nil;
            write_into(c, ^{ [t drawAtPoint:NSMakePoint(2, 0)]; });
            return finished(c);
        });
        sized(g_sign, tw * k, th * k, false);
        place(g_sign, mat_mul(eye, mat_move(0, 0.03 * s, (CRATE_FRONT + 0.003) * s)));
    }
}

static Mat blend(Mat a, Mat b, double t) {
    Mat r;
    for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) r.m[i][j] = a.m[i][j] / a.m[3][3] * (1 - t) + b.m[i][j] / b.m[3][3] * t;
    return r;
}
// Puts everything where it stands now. True while a change of view still glides.
static bool lay_out(void) {
    Shelf *c = &g_shelf;
    if (g_dirty) { g_dirty = false; furnish(); }
    ShelfWay at = shelf_at(c);
    int d = c->design;
    double s = c->s, now = CACurrentMediaTime(), glide = g_change ? shelf_clamp((now - g_change) / 0.5, 0, 1) : 1;
    double soft = shelf_smooth(glide);
    if (glide >= 1) g_change = 0;
    Mat eye = shelf_eye(at, s);
    long from = 0, until = -1, front = shelf_front(c);
    if (!shelf_seen(c, &from, &until)) { from = 0; until = -1; }
    NSMutableDictionary<NSNumber *, KayatoBody *> *here = [NSMutableDictionary dictionary];
    bool other = false;
    for (long i = from; i <= until; i++) {
        NSNumber *key = @(c->key[i]);
        double k; int over;
        ShelfSpot p = shelf_spot(c, i, &k, &over);
        if (p.there <= 0) continue;
        KayatoBody *b = g_there[key];
        if (!b) { b = body(c->key[i]); other = true; }
        here[key] = b;
        if (b.s != s) { if (b.had) b.was = mat_mul(b.was, mat_size(b.s / s)); fitted(b, s); }
        Mat m = shelf_mat(eye, p, s, k);
        if (glide < 1) { if (b.had) m = blend(b.was, m, soft); else p.there *= soft; }
        b.last = m;
        b.box.zPosition = over;
        b.box.opacity = (float)p.there;
        double flip = i == front ? c->flip : 0, q[4][2], away = fabs((double)i - c->at);
        for (int f = 0; f < SHELF_SIDES; f++) {
            CALayer *l = b.sides[(NSUInteger)f];
            Mat sm = shelf_side(m, (ShelfSide)f, s, flip);
            bool shows = shelf_shows(at, (ShelfSide)f) && (f == GROUND || shelf_corners(sm, (ShelfSide)f, s, q));
            if (l.hidden == shows) l.hidden = !shows;
            if (shows) place(l, sm);
            if (f != FACE) continue;
            bool rim = shows && (at == CRATE || (at == SHELF && away < 1));
            b.halo.hidden = !rim;
            if (rim) {
                double out = at == CRATE ? 0.05 : 0.18;
                b.halo.anchorPoint = CGPointMake(0.5, out / (1 + 2 * out));
                b.halo.bounds = CGRectMake(0, 0, s * (1 + 2 * out), s * (1 + 2 * out));
                b.halo.opacity = at == CRATE ? 1 : (float)(1 - away);
                place(b.halo, sm);
            }
        }
        int look = 1 + d * 3 + (at != CRATE ? FREE : i == front ? FIRST : BEHIND);
        if (b.look != look) { b.look = look; b.light.contents = shade(d, (look - 1) % 3); b.sides[GROUND].contents = ground(d);
            b.halo.contents = at == CRATE ? halo([NSString stringWithFormat:@"halo %d", d], grey(0, LOOKS[d].shade * 0.8), 0.05, 0.03, 0, 0) : halo(@"sun", colour(0x28190a, 0.42), 0.18, 0.09, 0.07, 0.05);
        }
        b.dark.opacity = (float)(1 - p.light);
        b.sides[MIRROR].opacity = (float)(LOOKS[d].mirror * p.light);
        if (!b.asked) { other = true; }
        if (i != front && b.page) { b.page = nil; dress(b); }
        if (i == front && !b.sharp && b.small && away < 0.02) ask(b, true);
        else if (i != front && b.fine) { b.fine = nil; b.sharp = false; dress(b); }
    }
    g_there = here; // those that are no longer in it take their layers with them
    if (other) {
        os_unfair_lock_lock(&g_lock);
        g_wanted = [NSSet setWithArray:here.allKeys];
        os_unfair_lock_unlock(&g_lock);
        // what is in front first
        for (KayatoBody *b in [here.allValues sortedArrayUsingComparator:^NSComparisonResult(KayatoBody *x, KayatoBody *y) { return x.box.zPosition > y.box.zPosition ? NSOrderedAscending : x.box.zPosition < y.box.zPosition ? NSOrderedDescending : NSOrderedSame; }]) if (!b.asked) ask(b, false);
    }
    // the dividers of the record shop
    NSMutableDictionary<NSNumber *, CALayer *> *cards = [NSMutableDictionary dictionary];
    if (at == CRATE && d == SHOP) for (long i = from; i <= until; i++) if (c->letter[i]) {
        CALayer *x = g_cards[@(i)];
        if (!x) { x = plain(g_mid); plain(x).backgroundColor = NSColor.blackColor.CGColor; }
        cards[@(i)] = x;
        id pic = letter_card(d, c->letter[i]);
        if (x.contents != pic) x.contents = pic;
        if (x.bounds.size.width != s) sized(x, s, s * CARD_HIGH, false);
        double q[4][2], away = (double)i - c->at;
        ShelfSpot p = shelf_divider(away);
        Mat m = shelf_mat(eye, p, s, 1);
        x.hidden = !shelf_corners(m, FACE, s, q);
        place(x, m);
        x.opacity = (float)(p.there * soft);
        x.sublayers.firstObject.opacity = (float)(1 - p.light);
        x.zPosition = 700 - round((away - 0.5) * 20);
    }
    for (NSNumber *i in g_cards) if (!cards[i]) [g_cards[i] removeFromSuperlayer];
    g_cards = cards;
    if (at == CRATE) { float full = (float)shelf_clamp(((double)c->n - c->at) / 9, 0, 1); g_deep.opacity = g_left.opacity = g_right.opacity = full; }
    return glide < 1;
}
static void change(void) { // the sleeves glide to where they stand in another view
    for (KayatoBody *b in g_there.allValues) { b.was = b.last; b.had = true; }
    g_change = g_shelf.calm ? 0 : CACurrentMediaTime();
    fade();
}

// With KAYATO_WATCH the pictures while something moves are counted, and every 300 of them told. KAYATO_LEAF leafs by itself.
static void watch(double dt, double worked, double beat) {
    static int on = -1, n, late;
    static double longest, work, most;
    if (on < 0) on = getenv("KAYATO_WATCH") != NULL;
    if (!on || dt <= 0) return;
    n++;
    if (dt > beat * 1.5) late++;
    longest = fmax(longest, dt); work += worked; most = fmax(most, worked);
    if (n < 300) return;
    fprintf(stderr, "sleeves: %d pictures at %.0f a second, %d late, longest %.1f ms; work %.2f ms, at most %.2f ms\n", n, 1 / beat, late, longest * 1e3, work / n * 1e3, most * 1e3);
    n = late = 0; longest = work = most = 0;
}
@implementation KayatoShelf
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityListRole; }
- (id)accessibilityValue { return [name_of(front_key()) stringByReplacingOccurrencesOfString:@"\n" withString:@", "]; }
- (void)beat:(CADisplayLink *)link {
    if (self.hidden || !self.window.visible) { link.paused = YES; return; }
    double t = link.targetTimestamp, dt = g_last ? t - g_last : link.duration, begun = CACurrentMediaTime();
    bool first = !g_last;
    g_last = t;
    g_shelf.calm = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    uint64_t was = front_key();
    bool moves = shelf_step(&g_shelf, CACurrentMediaTime(), dt);
    [CATransaction begin];
    CATransaction.disableActions = YES;
    if (g_shelf.swap) { // half turned, it is seen from its edge
        g_shelf.swap = false;
        KayatoBody *b = g_there[@(was)];
        if (g_next.on && b && g_next.key == was) { b.page = g_next.img; b.whole = g_next.whole; dress(b); }
        g_next.on = false; g_next.img = nil;
    }
    if (g_turned && g_turned != front_key()) g_turned = 0;
    if (lay_out()) moves = true;
    [CATransaction commit];
    if (!first) watch(dt, CACurrentMediaTime() - begun, link.duration);
    if (!moves && !g_dirty) link.paused = YES;
}
- (CGPoint)at:(NSEvent *)e { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; return CGPointMake(p.x - self.bounds.size.width / 2, p.y - self.bounds.size.height / 2); }
- (void)mouseDown:(NSEvent *)e { CGPoint p = [self at:e]; [self.window makeFirstResponder:self]; shelf_down(&g_shelf, p.x, p.y, CACurrentMediaTime()); }
- (void)mouseDragged:(NSEvent *)e { CGPoint p = [self at:e]; shelf_drag(&g_shelf, p.x, p.y, CACurrentMediaTime()); wake(); }
- (void)mouseUp:(NSEvent *)e { (void)e; shelf_up(&g_shelf, CACurrentMediaTime()); wake(); }
- (void)scrollWheel:(NSEvent *)e {
    double x = e.scrollingDeltaX, y = e.scrollingDeltaY;
    shelf_wheel(&g_shelf, -(fabs(x) > fabs(y) ? x : y), e.hasPreciseScrollingDeltas, CACurrentMediaTime());
    wake();
}
- (void)keyDown:(NSEvent *)e {
    double by = 0;
    switch (e.keyCode) {
        case 124: case 126: by = 1; break;
        case 123: case 125: by = -1; break;
        case 116: by = 10; break;
        case 121: by = -10; break;
        case 115: by = -1e6; break;
        case 119: by = 1e6; break;
        case 36: case 76: shelf_did(&g_shelf, SHELF_PUT); return;
        case 49: shelf_did(&g_shelf, SHELF_LEAF); return;
        default: {
            NSString *k = e.charactersIgnoringModifiers.lowercaseString;
            if (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) { [super keyDown:e]; return; }
            if ([k isEqualToString:@"v"]) shelf_did(&g_shelf, SHELF_VIEW);
            else if ([k isEqualToString:@"d"]) shelf_did(&g_shelf, SHELF_DESIGN);
            else if ([k isEqualToString:@"f"]) shelf_did(&g_shelf, SHELF_FULL);
            else [super keyDown:e];
            return;
        }
    }
    shelf_go(&g_shelf, round(g_shelf.to) + by);
    wake();
}
@end

static void build(NSRect box) {
    g_view = [[KayatoShelf alloc] initWithFrame:box];
    g_view.wantsLayer = YES;
    g_view.layer.masksToBounds = YES;
    g_there = [NSMutableDictionary dictionary];
    g_cards = [NSMutableDictionary dictionary];
    g_small = [NSCache new];
    g_small.countLimit = 150;
    g_work = [NSOperationQueue new];
    g_work.maxConcurrentOperationCount = 3;
    g_work.qualityOfService = NSQualityOfServiceUtility; // the sound and the turntable come first
    g_wall = plain(g_view.layer);
    g_mid = plain(g_view.layer);
    g_room = plain(g_mid); g_foot = plain(g_mid); g_deep = plain(g_mid); g_left = plain(g_mid); g_right = plain(g_mid); g_front = plain(g_mid); g_sign = plain(g_mid);
    CALayer *l[7] = { g_room, g_foot, g_deep, g_left, g_right, g_front, g_sign };
    double z[7] = { 1, 2, 3, 4, 4, 899, 900 };
    for (int i = 0; i < 7; i++) l[i].zPosition = z[i];
}
int32_t kayato_shelf_lay(const uint8_t *title, size_t title_len, const double *box, size_t box_len, uint32_t view, uint32_t design) {
    if (box_len < 4 || view > FLOW || design > ACRYLIC) return 0;
    @autoreleasepool {
        NSString *called = text(title, title_len);
        NSWindow *w = g_view.window;
        if (!w.visible || ![w.title isEqualToString:called]) { w = nil; for (NSWindow *x in NSApp.windows) if (x.visible && [x.title isEqualToString:called]) { w = x; break; } }
        NSView *root = w.contentView;
        if (!root) return 0;
        NSRect r = NSMakeRect(box[0], root.bounds.size.height - box[1] - box[3], box[2], box[3]);
        bool shown = box[2] > 0 && box[3] > 0;
        [CATransaction begin];
        CATransaction.disableActions = YES;
        if (!g_view) build(r);
        if (g_view.superview != root) {
            [g_view removeFromSuperview];
            [root addSubview:g_view positioned:NSWindowAbove relativeTo:nil];
            [g_link invalidate];
            g_link = [g_view displayLinkWithTarget:g_view selector:@selector(beat:)];
            [g_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            g_last = 0; g_dirty = true;
            [w makeFirstResponder:g_view];
        }
        if (g_view.hidden == shown) { g_view.hidden = !shown; wake(); }
        if (shown) {
            if (!NSEqualRects(g_view.frame, r) || g_shelf.w != r.size.width || g_shelf.h != r.size.height) { g_view.frame = r; shelf_fit(&g_shelf, r.size.width, r.size.height); g_dirty = true; }
            if (g_shelf.view != view || g_shelf.design != design) { if (g_shelf.n && g_there.count) change(); shelf_look(&g_shelf, (ShelfView)view, (ShelfDesign)design); g_dirty = true; }
            if (g_dirty) wake();
        }
        [CATransaction commit];
        return 1;
    }
}
void kayato_shelf_row(const uint64_t *keys, size_t len, const uint8_t *flags, size_t flags_len, const uint8_t *letters, size_t letters_len, uint32_t front, int32_t stay) {
    if (flags_len < len || letters_len < len) return;
    if (!stay) { g_turned = 0; for (KayatoBody *b in g_there.allValues) if (b.page) { b.page = nil; dress(b); } }
    shelf_row(&g_shelf, keys, flags, letters, len, front, stay != 0);
    wake();
}
void kayato_shelf_name(uint64_t key, const uint8_t *t, size_t len) {
    @autoreleasepool {
        NSString *n = text(t, len);
        os_unfair_lock_lock(&g_lock);
        if (!g_names) g_names = [NSMutableDictionary dictionary];
        g_names[@(key)] = n;
        os_unfair_lock_unlock(&g_lock);
        KayatoBody *b = g_there[@(key)];
        if (b && !b.small) { b.asked = false; wake(); }
    }
}
void kayato_shelf_photo(uint64_t key, const uint8_t *file, size_t len) {
    @autoreleasepool {
        NSData *d = len ? [NSData dataWithBytes:file length:len] : nil;
        os_unfair_lock_lock(&g_lock);
        if (!g_files) g_files = [NSMutableDictionary dictionary];
        g_files[@(key)] = d;
        if (!d) [g_names removeObjectForKey:@(key)];
        os_unfair_lock_unlock(&g_lock);
        dispatch_async(dispatch_get_main_queue(), ^{
            [g_small removeObjectForKey:@(key)];
            KayatoBody *b = g_there[@(key)];
            if (b && d) { b.asked = b.sharp = false; wake(); }
        });
    }
}
void kayato_shelf_page(uint64_t key, const uint8_t *file, size_t len, const uint8_t *titles, size_t titles_len) {
    @autoreleasepool {
        NSData *d = len ? [NSData dataWithBytes:file length:len] : nil;
        NSString *t = titles_len ? text(titles, titles_len) : nil;
        void (^turn)(id) = ^(id img) {
            if (key && key != front_key()) return; // leafed on while the picture was on its way
            if (!img && !g_turned) return;
            g_next.on = true; g_next.whole = d != nil; g_next.key = front_key(); g_next.img = img;
            g_turned = img ? front_key() : 0;
            shelf_flip(&g_shelf);
            wake();
        };
        if (!d && !t) { turn(nil); return; }
        if (!g_work) return;
        NSOperation *o = [NSBlockOperation blockOperationWithBlock:^{ @autoreleasepool {
            id img = d ? CFBridgingRelease(opened(d, 1600, false)) : back_of(t);
            if (img) dispatch_async(dispatch_get_main_queue(), ^{ turn(img); });
        } }];
        o.queuePriority = NSOperationQueuePriorityVeryHigh;
        [g_work addOperation:o];
    }
}
void kayato_shelf_go(uint32_t i) { shelf_go(&g_shelf, i); wake(); }
void kayato_shelf_lift(double secs) { shelf_lift(&g_shelf, CACurrentMediaTime(), secs); wake(); }
void kayato_shelf_sign(const uint8_t *t, size_t len) { g_word = text(t, len); g_dirty = true; wake(); }
void kayato_shelf_logo(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h) {
    if (!w || !h || len < (size_t)w * h * 4) return;
    @autoreleasepool {
        for (int dull = 0; dull < 2; dull++) { // on clear acrylic it is printed in dark grey
            CGContextRef c = canvas(w, h);
            if (!c) return;
            uint8_t *px = CGBitmapContextGetData(c);
            size_t row = CGBitmapContextGetBytesPerRow(c);
            for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
                const uint8_t *p = rgba + ((size_t)y * w + x) * 4;
                uint8_t *q = px + (size_t)y * row + x * 4;
                double a = p[3] / 255.0 * (dull ? 0.6 : 1), l = (p[0] * 0.21 + p[1] * 0.72 + p[2] * 0.07) * 0.35;
                for (int i = 0; i < 3; i++) q[i] = (uint8_t)((dull ? l : p[i]) * a);
                q[3] = (uint8_t)(255 * a);
            }
            if (dull) g_logo_grey = finished(c); else g_logo = finished(c);
        }
        g_dirty = true;
        wake();
    }
}
void kayato_shelf_state(double *out, size_t len) {
    if (len < 4) return;
    static int leaf = -1;
    if (leaf < 0) leaf = getenv("KAYATO_LEAF") != NULL;
    if (leaf && g_link.paused && g_shelf.n) { static int way = 1; long i = shelf_front(&g_shelf); if (i + 9 * way < 0 || i + 9 * way >= (long)g_shelf.n) way = -way; shelf_go(&g_shelf, (double)(i + 9 * way)); wake(); }
    out[0] = g_shelf.at; out[1] = g_shelf.to;
    out[2] = g_link && !g_link.paused;
    out[3] = g_turned != 0;
}
int32_t kayato_shelf_asked(void) { return shelf_asked(&g_shelf); }
