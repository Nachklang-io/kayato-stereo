// The turntable on the whole screen: a window with a picture behind, the stage's Metal layer over it, and keys that come
// with a click and leave when nobody uses them. How the model turns is in src/tt/spin.blood; from here it gets the way of the hand.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <pthread.h>
#include "../kayato_host.h"

NSWindow *kayato_main_window(void); // kayato_mac.m
void kayato_stage_into(CAMetalLayer *l, NSWindow *w); // kayato_stage.m: where the pictures go, nil = back to the stack

enum { ASK_END = 1, ASK_WAY, ASK_TEMPO, ASK_LID, ASK_BACK, ASK_FILE, ASK_SOFT };
enum { NOW_WAY, NOW_TEMPO, NOW_LID, NOW_BACK, NOW_SOFT, NOW_OWN, NOWS };
enum { W_WAY = 0, W_TEMPO = 4, W_UNIT, W_OPEN, W_SHUT, W_BACK, W_SOFT, W_END, W_BACKS, W_OTHER = W_BACKS + 7, WORDS };
#define OWN 6 // the background that is a picture of one's own
#define SLOWEST 1.0
#define FASTEST 20.0
#define MOST_DOTS 6.5e6 // more would cost even pictures on a 5K screen; the system enlarges the rest

static pthread_mutex_t g_held = PTHREAD_MUTEX_INITIALIZER; // the hand is read by the thread that draws
static struct { double x, y, twist, zoom; bool holds, home; double w, h; } g_hand = { .zoom = 1 };
static struct { int32_t kind; double value; } g_asked[16];
static int g_asks;
static NSString *g_file;
static double g_now[NOWS];
static NSArray<NSString *> *g_words;

static void ask(int32_t kind, double value) {
    // of a slider that is drawn only the last place counts
    if (g_asks && g_asked[g_asks - 1].kind == ASK_TEMPO && kind == ASK_TEMPO) { g_asked[g_asks - 1].value = value; return; }
    if (g_asks < 16) { g_asked[g_asks].kind = kind; g_asked[g_asks++].value = value; }
}
static NSString *word(int i) { return (NSUInteger)i < g_words.count ? g_words[(NSUInteger)i] : @""; }

@interface KayatoShowWindow : NSWindow
@end
@implementation KayatoShowWindow
- (BOOL)canBecomeKeyWindow { return YES; }
@end
@interface KayatoShowMetal : NSView
@end
@implementation KayatoShowMetal
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
- (BOOL)wantsUpdateLayer { return YES; }
- (NSView *)hitTest:(NSPoint)p { (void)p; return nil; }
@end

// ---- the keys along the lower edge, and the list of backgrounds above them
typedef struct { NSRect at; int32_t kind; double value; int word; bool on, line; } Key;
@interface KayatoShowKeys : NSView
- (void)arrange;
- (void)stir;
- (void)show:(bool)on;
- (void)choose;
@property bool list, shown; // list: the backgrounds are shown
@end

static KayatoShowWindow *g_show;
static NSView *g_back;
static KayatoShowMetal *g_metal;
static KayatoShowKeys *g_keys;
static id<NSObject> g_awake;

@implementation KayatoShowKeys {
    Key _keys[24];
    int _n;
    NSRect _bar, _slide, _sheet;
    bool _sliding;
    NSInteger _stirs;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (NSDictionary *)style:(bool)dark {
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.alignment = NSTextAlignmentCenter;
    return @{ NSFontAttributeName: [NSFont systemFontOfSize:14 weight:NSFontWeightMedium], NSForegroundColorAttributeName: dark ? [NSColor colorWithWhite:0.1 alpha:1] : [NSColor colorWithWhite:0.94 alpha:1], NSParagraphStyleAttributeName: p };
}
- (CGFloat)wide:(int)w { return ceil([word(w) sizeWithAttributes:[self style:false]].width) + 26; }
- (void)add:(Key)k { if (_n < 24) _keys[_n++] = k; }
- (void)arrange {
    const CGFloat high = 34, gap = 6, foot = 26;
    int lid = g_now[NOW_LID] > 0.5 ? W_SHUT : W_OPEN;
    CGFloat all = 16;
    for (int i = 0; i < 4; i++) all += [self wide:W_WAY + i] + gap;
    CGFloat slide = 250, lid_w = MAX([self wide:W_OPEN], [self wide:W_SHUT]), back_w = [self wide:W_BACK], end_w = [self wide:W_END];
    all += 12 + slide + 12 + lid_w + gap + back_w + gap + end_w;
    bool two = all > self.bounds.size.width - 24; // a narrow screen: two rows
    CGFloat first = 16;
    for (int i = 0; i < 4; i++) first += [self wide:W_WAY + i] + gap;
    CGFloat bar_w = two ? MAX(first, all - first) + 10 : all;
    _bar = NSMakeRect(NSMidX(self.bounds) - bar_w / 2, foot, bar_w, two ? high * 2 + gap + 16 : high + 16);
    _n = 0;
    CGFloat x = NSMinX(_bar) + 8, y = NSMinY(_bar) + 8 + (two ? high + gap : 0);
    for (int i = 0; i < 4; i++) {
        CGFloat w = [self wide:W_WAY + i];
        [self add:(Key){ NSMakeRect(x, y, w, high), ASK_WAY, i, W_WAY + i, lround(g_now[NOW_WAY]) == i, false }];
        x += w + gap;
    }
    if (two) { x = NSMinX(_bar) + 8; y = NSMinY(_bar) + 8; } else x += 6;
    _slide = NSMakeRect(x, y, slide, high);
    x += slide + 12;
    [self add:(Key){ NSMakeRect(x, y, lid_w, high), ASK_LID, 0, lid, false, false }];
    x += lid_w + gap;
    NSRect back = NSMakeRect(x, y, back_w, high);
    [self add:(Key){ back, -1, 0, W_BACK, self.list, false }];
    x += back_w + gap;
    [self add:(Key){ NSMakeRect(x, y, end_w, high), ASK_END, 0, W_END, false, false }];
    _sheet = NSZeroRect;
    if (self.list) {
        int chosen = (int)lround(g_now[NOW_BACK]), lines = W_OTHER - W_BACKS + (g_now[NOW_OWN] > 0.5) + (chosen >= OWN - 1);
        CGFloat w = 0;
        for (int i = W_BACKS; i <= W_OTHER; i++) w = MAX(w, [self wide:i] + 22);
        w = MAX(w, [self wide:W_SOFT] + 22);
        CGFloat left = MIN(NSMaxX(self.bounds) - w - 28, MAX(12, NSMidX(back) - w / 2 - 8));
        _sheet = NSMakeRect(left, NSMaxY(_bar) + 8, w + 16, lines * 32 + 16);
        CGFloat at = NSMaxY(_sheet) - 8 - 30;
        for (int i = 0; i < W_OTHER - W_BACKS; i++, at -= 32) [self add:(Key){ NSMakeRect(left + 8, at, w, 30), i == OWN && g_now[NOW_OWN] < 0.5 ? -2 : ASK_BACK, i, W_BACKS + i, i == chosen, true }];
        if (g_now[NOW_OWN] > 0.5) { [self add:(Key){ NSMakeRect(left + 8, at, w, 30), -2, 0, W_OTHER, false, true }]; at -= 32; }
        if (chosen >= OWN - 1) [self add:(Key){ NSMakeRect(left + 8, at, w, 30), ASK_SOFT, 0, W_SOFT, g_now[NOW_SOFT] > 0.5, true }];
    }
    self.needsDisplay = YES;
}
static void plate(NSRect r, CGFloat round, NSColor *c) { [c setFill]; [[NSBezierPath bezierPathWithRoundedRect:r xRadius:round yRadius:round] fill]; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    plate(_bar, 14, [NSColor colorWithWhite:0.07 alpha:0.78]);
    if (self.list) plate(_sheet, 14, [NSColor colorWithWhite:0.07 alpha:0.88]);
    NSColor *gold = [NSColor colorWithSRGBRed:0.867 green:0.722 blue:0.4 alpha:1];
    for (int i = 0; i < _n; i++) {
        Key k = _keys[i];
        if (!k.line) plate(k.at, 8, k.on ? gold : [NSColor colorWithWhite:1 alpha:0.13]);
        NSString *t = k.line ? [NSString stringWithFormat:@"%@%@", k.on ? @"✓ " : @"", word(k.word)] : word(k.word);
        [t drawInRect:NSInsetRect(k.at, 4, (k.at.size.height - 18) / 2) withAttributes:[self style:k.on && !k.line]];
    }
    double tempo = MAX(SLOWEST, MIN(FASTEST, g_now[NOW_TEMPO])), part = (tempo - SLOWEST) / (FASTEST - SLOWEST);
    NSRect r = [self track];
    plate(r, 2, [NSColor colorWithWhite:1 alpha:0.28]);
    plate(NSMakeRect(r.origin.x, r.origin.y, r.size.width * part, r.size.height), 2, gold);
    plate(NSMakeRect(r.origin.x + r.size.width * part - 8, NSMidY(r) - 8, 16, 16), 8, [NSColor colorWithWhite:0.95 alpha:1]);
    NSMutableDictionary *s = [[self style:false] mutableCopy];
    s[NSFontAttributeName] = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    NSString *say = [NSString stringWithFormat:@"%@ %.0f %@", word(W_TEMPO), tempo, word(W_UNIT)];
    [say drawInRect:NSMakeRect(_slide.origin.x, NSMidY(_slide) + 1, _slide.size.width, 16) withAttributes:s];
}
- (NSRect)track { return NSMakeRect(_slide.origin.x + 10, _slide.origin.y + 7, _slide.size.width - 20, 4); }
- (NSView *)hitTest:(NSPoint)p {
    NSPoint q = [self convertPoint:p fromView:self.superview];
    return self.shown && (NSPointInRect(q, _bar) || NSPointInRect(q, _sheet)) ? self : nil;
}
- (void)slide:(NSPoint)p { NSRect r = [self track]; ask(ASK_TEMPO, round(SLOWEST + (FASTEST - SLOWEST) * MAX(0, MIN(1, (p.x - r.origin.x) / r.size.width)))); }
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    [self stir];
    _sliding = NSPointInRect(p, _slide);
    if (_sliding) { [self slide:p]; return; }
    for (int i = 0; i < _n; i++) if (NSPointInRect(p, _keys[i].at)) {
        Key k = _keys[i];
        if (k.kind == -1) { self.list = !self.list; [self arrange]; } else if (k.kind == -2) [self choose]; else ask(k.kind, k.value);
        return;
    }
}
- (void)mouseDragged:(NSEvent *)e { [self stir]; if (_sliding) [self slide:[self convertPoint:e.locationInWindow fromView:nil]]; }
- (void)mouseUp:(NSEvent *)e { (void)e; _sliding = false; }
// A picture of one's own.
- (void)choose {
    NSWindow *w = self.window;
    if (w.attachedSheet) return;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowedContentTypes = @[ UTTypeImage ];
    p.message = word(W_BACKS + OWN);
    [p beginSheetModalForWindow:w completionHandler:^(NSModalResponse got) {
        if (got == NSModalResponseOK && p.URL) { g_file = p.URL.path; ask(ASK_FILE, 0); }
        [self stir];
    }];
}
// The keys come with a click beside the model's drag, and leave by themselves when nobody uses them: then only the
// turntable is to be seen. stir: somebody uses them.
- (void)show:(bool)on {
    self.shown = on;
    if (!on && self.list) { self.list = false; [self arrange]; }
    self.animator.alphaValue = on ? 1 : 0;
    if (on) [self stir]; else if (self.window.isKeyWindow) [NSCursor setHiddenUntilMouseMoves:YES];
}
- (void)stir {
    if (!self.shown) return;
    NSInteger mine = ++_stirs;
    __weak KayatoShowKeys *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (self.list ? 12 : 5) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        KayatoShowKeys *v = me;
        if (!v || v->_stirs != mine || v != g_keys) return;
        if (v.window.attachedSheet || v->_sliding) [v stir]; else [v show:false];
    });
}
@end

// ---- the hand on the model
@interface KayatoShow : NSView
@end
@implementation KayatoShow { NSPoint _last; bool _far; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *t in self.trackingAreas.copy) [self removeTrackingArea:t];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
// Points of the screen to pixels of the picture.
- (double)dots { return ((CAMetalLayer *)g_metal.layer).drawableSize.width / MAX(1, self.bounds.size.width); }
- (void)go:(double)x down:(double)y {
    double k = self.dots;
    pthread_mutex_lock(&g_held);
    g_hand.x += x * k; g_hand.y += y * k;
    pthread_mutex_unlock(&g_held);
}
static void holds(bool on) { pthread_mutex_lock(&g_held); g_hand.holds = on; pthread_mutex_unlock(&g_held); }
static void zoomed(double by) { pthread_mutex_lock(&g_held); g_hand.zoom *= MAX(0.2, by); pthread_mutex_unlock(&g_held); }
static void homeward(void) { pthread_mutex_lock(&g_held); g_hand.home = true; pthread_mutex_unlock(&g_held); }
- (void)mouseMoved:(NSEvent *)e { (void)e; [g_keys stir]; }
- (void)mouseDown:(NSEvent *)e {
    _last = e.locationInWindow; _far = false;
    holds(true);
}
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = e.locationInWindow;
    if (!_far && hypot(p.x - _last.x, p.y - _last.y) < 3) return; // a hand trembles in a click
    _far = true;
    [self go:p.x - _last.x down:_last.y - p.y];
    _last = p;
}
- (void)mouseUp:(NSEvent *)e {
    holds(false);
    if (_far) return;
    [g_keys show:!g_keys.shown]; // a click brings the keys, another one sends them away; the second of two undoes the first
    if (e.clickCount == 2) homeward();
}
- (void)scrollWheel:(NSEvent *)e {
    if (!e.hasPreciseScrollingDeltas) { if (e.scrollingDeltaY != 0) zoomed(e.scrollingDeltaY > 0 ? 1.1 : 1 / 1.1); return; }
    if (e.momentumPhase != NSEventPhaseNone) return; // the model has a swing of its own
    if (e.phase == NSEventPhaseBegan) holds(true);
    // it goes with the fingers, whichever way the system scrolls
    double k = e.directionInvertedFromDevice ? 1 : -1;
    [self go:e.scrollingDeltaX * k down:e.scrollingDeltaY * k];
    if (e.phase == NSEventPhaseEnded || e.phase == NSEventPhaseCancelled) holds(false);
}
- (void)magnifyWithEvent:(NSEvent *)e { zoomed(1 + e.magnification); }
- (void)rotateWithEvent:(NSEvent *)e {
    pthread_mutex_lock(&g_held);
    g_hand.twist += e.rotation * M_PI / 180;
    pthread_mutex_unlock(&g_held);
}
- (void)keyDown:(NSEvent *)e {
    NSString *k = e.charactersIgnoringModifiers.lowercaseString;
    unichar c = k.length ? [k characterAtIndex:0] : 0;
    [g_keys stir];
    if (e.keyCode == 53) { if (g_keys.list) { g_keys.list = false; [g_keys arrange]; } else ask(ASK_END, 0); }
    else if (c >= '1' && c <= '4') ask(ASK_WAY, c - '1');
    else if (c == ' ' || c == 'l') { if (!e.ARepeat) ask(ASK_LID, 0); }
    else if (c == 'b') { bool on = !(g_keys.shown && g_keys.list); g_keys.list = on; [g_keys arrange]; [g_keys show:true]; }
    else if (c == '+' || c == '=') ask(ASK_TEMPO, MIN(FASTEST, g_now[NOW_TEMPO] + 1));
    else if (c == '-') ask(ASK_TEMPO, MAX(SLOWEST, g_now[NOW_TEMPO] - 1));
    else if (c == '0') homeward();
    else if (e.keyCode == 123) [self go:-60 down:0];
    else if (e.keyCode == 124) [self go:60 down:0];
    else if (e.keyCode == 125) [self go:0 down:60];
    else if (e.keyCode == 126) [self go:0 down:-60];
}
@end

int32_t kayato_show_open(void) {
    if (g_show) return 1;
    @autoreleasepool {
        NSScreen *on = (NSApp.keyWindow ?: kayato_main_window()).screen ?: NSScreen.mainScreen;
        if (!on) return 0;
        NSRect all = NSMakeRect(0, 0, on.frame.size.width, on.frame.size.height);
        g_show = [[KayatoShowWindow alloc] initWithContentRect:on.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        g_show.releasedWhenClosed = NO;
        g_show.backgroundColor = NSColor.blackColor;
        g_show.level = NSMainMenuWindowLevel + 1; // over the menu bar and the Dock
        g_show.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
        g_show.title = @"KAYATO PL-333";
        KayatoShow *v = [[KayatoShow alloc] initWithFrame:all];
        v.wantsLayer = YES;
        g_back = [[NSView alloc] initWithFrame:all];
        g_back.wantsLayer = YES;
        g_back.layer.contentsGravity = kCAGravityResizeAspectFill;
        g_back.layer.masksToBounds = YES;
        g_metal = [[KayatoShowMetal alloc] initWithFrame:all];
        g_metal.wantsLayer = YES;
        CAMetalLayer *l = (CAMetalLayer *)g_metal.layer;
        double dots = MIN(on.backingScaleFactor, sqrt(MOST_DOTS / MAX(1, all.size.width * all.size.height)));
        l.contentsScale = dots;
        g_keys = [[KayatoShowKeys alloc] initWithFrame:NSMakeRect(0, 0, all.size.width, MIN(480, all.size.height))];
        g_keys.wantsLayer = YES;
        [v addSubview:g_back];
        [v addSubview:g_metal];
        [v addSubview:g_keys];
        g_show.contentView = v;
        l.drawableSize = CGSizeMake(round(all.size.width * dots), round(all.size.height * dots));
        pthread_mutex_lock(&g_held);
        memset(&g_hand, 0, sizeof g_hand);
        g_hand.zoom = 1; g_hand.w = l.drawableSize.width; g_hand.h = l.drawableSize.height;
        pthread_mutex_unlock(&g_held);
        g_asks = 0;
        kayato_stage_into(l, g_show);
        g_awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityIdleDisplaySleepDisabled | NSActivityUserInitiated reason:@"turntable on the whole screen"];
        g_show.alphaValue = 0;
        [NSApp activateIgnoringOtherApps:YES];
        [g_show makeKeyAndOrderFront:nil];
        [g_show makeFirstResponder:v];
        g_show.animator.alphaValue = 1;
        // another app in front: the whole screen is given back
        static bool told;
        if (!told) { told = true; [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; if (g_show) ask(ASK_END, 0); }]; }
        [g_keys arrange];
        [g_keys show:true]; // once, so that one knows them
        return 1;
    }
}
void kayato_show_close(void) {
    if (!g_show) return;
    @autoreleasepool {
        NSWindow *w = g_show;
        if (w.attachedSheet) [w endSheet:w.attachedSheet];
        kayato_stage_into(nil, nil);
        g_show = nil; g_back = nil; g_metal = nil; g_keys = nil;
        g_asks = 0;
        if (g_awake) [NSProcessInfo.processInfo endActivity:g_awake];
        g_awake = nil;
        [NSCursor setHiddenUntilMouseMoves:NO];
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0.25; w.animator.alphaValue = 0; } completionHandler:^{ [w orderOut:nil]; }];
    }
}
void kayato_show_hand(double *out, size_t len) {
    if (len < 8) return;
    pthread_mutex_lock(&g_held);
    out[0] = g_hand.x; out[1] = g_hand.y; out[2] = g_hand.twist; out[3] = g_hand.zoom;
    out[4] = g_hand.holds; out[5] = g_hand.home; out[6] = g_hand.w; out[7] = g_hand.h;
    g_hand.x = g_hand.y = g_hand.twist = 0; g_hand.zoom = 1; g_hand.home = false;
    pthread_mutex_unlock(&g_held);
}
void kayato_show_tell(const double *now, size_t len, const uint8_t *words, size_t words_len) {
    if (len < NOWS) return;
    memcpy(g_now, now, sizeof g_now);
    g_words = [[[NSString alloc] initWithBytes:words length:words_len encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"];
    [g_keys arrange];
}

// ---- the picture behind it
// Three times the mean of the neighbours, along rows and columns, is nearly a bell curve.
static void blur(uint8_t *px, size_t w, size_t h, size_t r) {
    uint8_t *line = malloc(MAX(w, h) * 4);
    if (!line) return;
    for (int pass = 0; pass < 6; pass++) {
        bool across = pass % 2 == 0;
        size_t n = across ? w : h, rows = across ? h : w, step = across ? 4 : w * 4, next = across ? w * 4 : 4;
        for (size_t j = 0; j < rows; j++) {
            uint8_t *p = px + j * next;
            for (size_t i = 0; i < n; i++) memcpy(line + i * 4, p + i * step, 4);
            for (int c = 0; c < 3; c++) {
                size_t sum = line[c] * (r + 1);
                for (size_t i = 1; i <= r; i++) sum += line[MIN(i, n - 1) * 4 + (size_t)c];
                for (size_t i = 0; i < n; i++) {
                    p[i * step + (size_t)c] = (uint8_t)(sum / (2 * r + 1));
                    sum += line[MIN(i + r + 1, n - 1) * 4 + (size_t)c];
                    sum -= line[(i > r ? i - r : 0) * 4 + (size_t)c];
                }
            }
        }
    }
    free(line);
}
// Lays the picture behind the turntable and hands it to the stage, whose cover mirrors it.
static void lay(CGImageRef img, bool soft) {
    double iw = CGImageGetWidth(img), ih = CGImageGetHeight(img), k = MIN(1, (soft ? 480 : 1600) / MAX(iw, ih));
    size_t w = MAX(2, (size_t)lround(iw * k)), h = MAX(2, (size_t)lround(ih * k));
    uint8_t *px = calloc(w * h, 4);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = px ? CGBitmapContextCreate(px, w, h, 8, w * 4, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast) : NULL;
    CGColorSpaceRelease(space);
    if (c) {
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
        if (soft) blur(px, w, h, MAX(2, MAX(w, h) / 40));
        for (size_t i = 0; i < w * h; i++) px[i * 4 + 3] = 255;
        kayato_stage_picture(7, px, w * h * 4, (uint32_t)w, (uint32_t)h);
        CGImageRef seen = soft ? CGBitmapContextCreateImage(c) : CGImageRetain(img);
        // over black, so that the turntable stands out: plain, the four rooms, the cover, one's own
        static const float light[OWN + 1] = { 1, 0.95f, 0.8f, 0.8f, 0.84f, 0.72f, 0.85f };
        g_back.layer.opacity = light[MAX(0, MIN(OWN, (int)lround(g_now[NOW_BACK])))];
        CATransition *t = [CATransition animation];
        t.duration = 0.4;
        [g_back.layer addAnimation:t forKey:@"change"];
        g_back.layer.contents = CFBridgingRelease(seen);
        CGContextRelease(c);
    }
    free(px);
}
int32_t kayato_show_back(const uint8_t *path, size_t len, int32_t soft) {
    if (!g_back) return 0;
    @autoreleasepool {
        if (!len) { g_back.layer.contents = nil; return 1; }
        NSURL *u = [NSURL fileURLWithPath:[[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding] ?: @""];
        CGImageSourceRef from = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
        if (!from) return 0;
        CGImageRef img = CGImageSourceCreateThumbnailAtIndex(from, 0, (__bridge CFDictionaryRef)@{
            (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @3840 });
        CFRelease(from);
        if (!img) return 0;
        lay(img, soft != 0);
        CGImageRelease(img);
        return 1;
    }
}
int32_t kayato_show_cover(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, int32_t soft) {
    if (!g_back || !w || !h || len < (size_t)w * h * 4) return 0;
    @autoreleasepool {
        CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)[NSData dataWithBytes:rgba length:(size_t)w * h * 4]);
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGImageRef img = CGImageCreate(w, h, 8, 32, (size_t)w * 4, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, from, NULL, true, kCGRenderingIntentDefault);
        CGColorSpaceRelease(space);
        CGDataProviderRelease(from);
        if (!img) return 0;
        lay(img, soft != 0);
        CGImageRelease(img);
        return 1;
    }
}
int32_t kayato_show_asked(double *value, size_t len) {
    if (!g_asks || !len) return 0;
    int32_t kind = g_asked[0].kind;
    value[0] = g_asked[0].value;
    memmove(g_asked, g_asked + 1, (size_t)--g_asks * sizeof g_asked[0]);
    return kind;
}
int64_t kayato_show_file(uint8_t *into, size_t len) {
    NSData *d = [g_file dataUsingEncoding:NSUTF8StringEncoding];
    if (!d.length || d.length > len) return 0;
    memcpy(into, d.bytes, d.length);
    return (int64_t)d.length;
}
