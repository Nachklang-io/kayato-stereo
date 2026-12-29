// The sleeves behind the stack: a clear window under the main one, in which each sleeve is a layer that stands on the
// floor and leans back against the wall. Core Animation does the perspective and all movement.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#include "../kayato_host.h"

NSWindow *kayato_main_window(void); // kayato_mac.m
static NSString *text(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }

static CGImageRef picture_of(const uint8_t *rgba, uint32_t w, uint32_t h) {
    NSData *d = [NSData dataWithBytes:rgba length:(size_t)w * h * 4];
    CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef img = CGImageCreate(w, h, 8, 32, (size_t)w * 4, space, (CGBitmapInfo)kCGImageAlphaLast, from, NULL, true, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(from);
    return img;
}

int32_t kayato_text(const uint8_t *t, size_t t_len, const uint8_t *font, size_t font_len, uint32_t w, uint32_t h, int32_t middle, uint8_t *into, size_t into_len) {
    if ((size_t)w * h > into_len || !w || !h) return 0;
    @autoreleasepool {
        CGDataProviderRef file = CGDataProviderCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:text(font, font_len)]);
        CGFontRef face = file ? CGFontCreateWithDataProvider(file) : NULL;
        CGDataProviderRelease(file);
        if (!face) return 0;
        CGFloat size = h * 0.78;
        CTLineRef line = NULL;
        CGFloat up = 0, down = 0, gap = 0, wide = 0;
        for (int i = 0; i < 2; i++) { // set once to measure, then as large as it fits
            CTFontRef f = CTFontCreateWithGraphicsFont(face, size, NULL, NULL);
            if (line) CFRelease(line);
            line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text(t, t_len) attributes:@{ (__bridge id)kCTFontAttributeName: (__bridge id)f, (__bridge id)kCTForegroundColorFromContextAttributeName: @YES }]);
            CFRelease(f);
            wide = CTLineGetTypographicBounds(line, &up, &down, &gap);
            if (wide <= w - 2) break;
            size *= (w - 2) / wide;
        }
        memset(into, 0, (size_t)w * h);
        CGContextRef c = CGBitmapContextCreate(into, w, h, 8, w, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
        if (c) {
            CGContextSetTextPosition(c, middle ? (w - wide) / 2 : 1, (h - up - down) / 2 + down);
            CTLineDraw(line, c);
            CGContextRelease(c);
        }
        CFRelease(line);
        CGFontRelease(face);
        return c != NULL;
    }
}

@interface KayatoSleeve : NSObject
// `pane` fills the window and holds this sleeve alone: it flattens it, so that sleeves lie over each other in their order
// and never cut through one another.
@property CALayer *pane, *layer, *shine;
@property NSString *title;
@property double wide, high;
@property uint64_t key;
@end
@implementation KayatoSleeve
@end

@interface KayatoWall : NSView
@property NSMutableArray<KayatoSleeve *> *row;
@property KayatoSleeve *over;
@end

static NSWindow *g_wall;
static KayatoWall *g_room;
static NSMutableDictionary<NSNumber *, KayatoSleeve *> *g_all;
static double g_point = 2.7;
// What the hand did, until Blood asks for it: see kayato_wall_asked.
static struct { int32_t kind; uint64_t key; } g_did[8];
static size_t g_did_n;
static void did(int32_t kind, uint64_t key) { if (g_did_n < 8) { g_did[g_did_n].kind = kind; g_did[g_did_n++].key = key; } }
// A single click that may still become a double click.
static struct { int32_t kind; uint64_t key; double until; } g_wait;
static uint64_t g_first; // the sleeve that the first of several clicks met
static CATextLayer *g_credit; // names the source of the sleeve in front
static NSString *g_full = @"Full screen", *g_next = @"Next picture", *g_version = @"Choose the version of the cover…";
static void menu_shut(void);
static void left(NSWindow *w); // the hand went to another window
static void menu_open(NSPoint at, uint64_t key, bool front);
static bool g_shown, g_left;
static const CGFloat RISE = 34; // millimetres a sleeve is pulled up under the mouse

// A number between -1 and 1 that belongs to the sleeve: how it stands is chance, but always the same.
static double chance(uint64_t key, int n) { key ^= key >> 31; key *= 0x9E3779B97F4A7C15ull + 2 * (uint64_t)n; key ^= key >> 29; return (double)(key % 2001) / 1000 - 1; }

@implementation KayatoWall
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (KayatoSleeve *)at:(NSEvent *)e {
    CGPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    for (KayatoSleeve *s in self.row) { // from the front to the wall
        CALayer *hit = [s.pane hitTest:p];
        if (hit && hit != s.pane) return s;
        // a raised sleeve keeps the hand that is still where its lower edge was
        if (s == self.over && (hit = [s.pane hitTest:CGPointMake(p.x, p.y + RISE * g_point)]) && hit != s.pane) return s;
    }
    return nil;
}
// Each sleeve stands a little further back and to the side of the one before it, turned by chance as in a real room.
- (void)arrange {
    CGFloat p = g_point, wide = self.bounds.size.width, floor = 16 * p;
    NSUInteger n = self.row.count;
    CGFloat first = n ? self.row[0].wide * p : 0;
    g_credit.frame = CGRectMake(g_left ? wide - 26 * p - 170 : 26 * p, floor - 20, 170, 15);
    CGFloat spare = MAX(0, wide - first - 60 * p);
    for (NSUInteger i = 0; i < n; i++) {
        KayatoSleeve *s = self.row[i];
        bool up = s == self.over;
        CGFloat w = s.wide * p, h = s.high * p;
        CGFloat step = n > 1 ? MIN(spare / (n - 1), 150 * p) : 0;
        CGFloat x = 26 * p + first / 2 + i * step + (i ? chance(s.key, 1) * 9 * p : 0);
        if (g_left) x = wide - x; // the row goes away from the stack
        CGFloat back = i * 15 * p;
        CATransform3D t = CATransform3DMakeTranslation(0, 0, -back);
        t = CATransform3DRotate(t, (i ? chance(s.key, 2) * 3 : -1.5) * M_PI / 180, 0, 1, 0);
        t = CATransform3DRotate(t, -9 * M_PI / 180, 1, 0, 0);
        t = CATransform3DRotate(t, (i ? chance(s.key, 4) * 1.1 : 0) * M_PI / 180, 0, 0, 1);
        if (up) t = CATransform3DTranslate(t, 0, RISE * p, 0); // pulled up in its own plane, between its neighbours
        s.pane.frame = self.layer.bounds;
        s.layer.bounds = CGRectMake(0, 0, w, h);
        s.layer.position = CGPointMake(x, floor + back * 0.16); // the floor rises towards the wall
        s.layer.zPosition = 0;
        s.layer.transform = t;
        s.shine.frame = s.layer.bounds;
        s.layer.shadowRadius = 9 * p;
        s.layer.shadowOffset = CGSizeMake(7 * p, -4 * p);
        CGPathRef edge = CGPathCreateWithRect(s.layer.bounds, NULL);
        s.layer.shadowPath = edge;
        CGPathRelease(edge);
    }
}
- (void)mouseMoved:(NSEvent *)e {
    KayatoSleeve *s = [self at:e];
    if (s == self.over) return;
    self.over = s;
    self.toolTip = s.title;
    [CATransaction begin];
    CATransaction.animationDuration = 0.28;
    CATransaction.animationTimingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.8 :0.2 :1];
    [self arrange];
    [CATransaction commit];
}
- (void)mouseExited:(NSEvent *)e { (void)e; self.over = nil; [self arrange]; }
// a second click calls the waiting first one off as soon as it is pressed
- (void)mouseDown:(NSEvent *)e { if (e.clickCount > 1) g_wait.kind = 0; menu_shut(); }
- (void)mouseUp:(NSEvent *)e {
    if (g_credit.string && CGRectContainsPoint(g_credit.frame, [self convertPoint:e.locationInWindow fromView:nil])) { did(7, 0); return; }
    KayatoSleeve *s = [self at:e];
    if (!s) return;
    bool front = s == self.row.firstObject;
    if (e.clickCount <= 1) {
        g_first = front ? s.key : 0;
        // the one in front waits whether a second click follows
        if (front) { g_wait.kind = 1; g_wait.key = s.key; g_wait.until = CACurrentMediaTime() + NSEvent.doubleClickInterval; } else { g_wait.kind = 0; did(1, s.key); }
    } else if (e.clickCount % 2 == 0 && front && g_first == s.key) { g_wait.kind = 0; did(2, s.key); }
}
- (void)rightMouseDown:(NSEvent *)e {
    KayatoSleeve *s = [self at:e];
    menu_shut();
    if (s) menu_open(NSEvent.mouseLocation, s.key, s == self.row.firstObject);
}
@end

// Beside the stack, on the same floor: to its right, and to its left only where the right has no room; a little of it reaches behind the stack.
static void place(void) {
    NSWindow *main = kayato_main_window();
    if (!main || !g_wall) return;
    NSRect m = main.frame, room = (main.screen ?: NSScreen.mainScreen).visibleFrame;
    CGFloat p = g_point, half = 210 * p, mid = NSMidX(m), tuck = 12 * p;
    CGFloat right = NSMaxX(room) - mid - half, left = mid - half - NSMinX(room);
    g_left = right < 380 * p && left > right;
    CGFloat wide = MAX((g_left ? left : right) + tuck, 380 * p), high = 380 * p;
    NSRect r = NSMakeRect(g_left ? mid - half + tuck - wide : mid + half - tuck, NSMinY(m) - 8 * p, wide, high);
    if (NSEqualRects(r, g_wall.frame)) return;
    static bool was;
    bool size = !NSEqualSizes(r.size, g_wall.frame.size) || was != g_left;
    was = g_left;
    [g_wall setFrame:r display:YES];
    if (size) { [CATransaction begin]; CATransaction.disableActions = YES; [g_room arrange]; [CATransaction commit]; }
}
static void build(void) {
    NSWindow *main = kayato_main_window();
    if (g_wall || !main) return;
    g_wall = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 600, 600) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    g_wall.releasedWhenClosed = NO;
    g_wall.opaque = NO;
    g_wall.backgroundColor = NSColor.clearColor;
    g_wall.hasShadow = NO;
    g_wall.title = @"KAYATO covers";
    g_room = [[KayatoWall alloc] initWithFrame:NSMakeRect(0, 0, 600, 600)];
    g_room.row = [NSMutableArray array];
    g_room.wantsLayer = YES;
    g_wall.contentView = g_room;
    for (NSNotificationName n in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification, NSWindowDidChangeScreenNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:main queue:nil usingBlock:^(NSNotification *x) { (void)x; place(); }];
}
static void show(void) {
    bool on = g_shown && g_room.row.count;
    if (!g_wall || on == (g_wall.parentWindow != nil)) return;
    if (on) { place(); [kayato_main_window() addChildWindow:g_wall ordered:NSWindowBelow]; }
    else { [kayato_main_window() removeChildWindow:g_wall]; [g_wall orderOut:nil]; }
}
void kayato_wall_sleeve(uint64_t key, const uint8_t *title, size_t title_len, const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, double wide, double high) {
    if (len < (size_t)w * h * 4) return;
    @autoreleasepool {
        if (!g_all) g_all = [NSMutableDictionary dictionary];
        KayatoSleeve *s = g_all[@(key)];
        if (!s) {
            s = [KayatoSleeve new];
            s.key = key;
            s.pane = [CALayer layer];
            s.pane.frame = g_room ? g_room.layer.bounds : CGRectZero;
            CATransform3D eye = CATransform3DIdentity;
            eye.m34 = -1 / 2600.0;
            s.pane.sublayerTransform = eye;
            s.layer = [CALayer layer];
            [s.pane addSublayer:s.layer];
            s.layer.anchorPoint = CGPointMake(0.5, 0);
            s.layer.contentsGravity = kCAGravityResize;
            s.layer.minificationFilter = kCAFilterTrilinear;
            s.layer.allowsEdgeAntialiasing = YES;
            s.layer.shadowColor = NSColor.blackColor.CGColor;
            s.layer.shadowOpacity = 0.55f;
            // light from the upper left, as on the turntable
            CAGradientLayer *g = [CAGradientLayer layer];
            g.colors = @[(id)[NSColor colorWithWhite:1 alpha:0.13].CGColor, (id)[NSColor colorWithWhite:1 alpha:0].CGColor, (id)[NSColor colorWithWhite:0 alpha:0.22].CGColor];
            g.startPoint = CGPointMake(0.1, 1); g.endPoint = CGPointMake(0.85, 0);
            s.shine = g;
            [s.layer addSublayer:g];
            g_all[@(key)] = s;
        }
        s.title = text(title, title_len);
        s.wide = wide; s.high = high;
        CGImageRef img = picture_of(rgba, w, h);
        [CATransaction begin];
        CATransaction.disableActions = YES;
        s.layer.contents = CFBridgingRelease(img);
        [CATransaction commit];
    }
}
void kayato_wall_row(const uint64_t *keys, size_t len) {
    build();
    if (!g_room) return;
    @autoreleasepool {
        NSMutableArray<KayatoSleeve *> *row = [NSMutableArray array];
        for (size_t i = 0; i < len; i++) if (g_all[@(keys[i])]) [row addObject:g_all[@(keys[i])]];
        for (KayatoSleeve *s in g_room.row) if (![row containsObject:s]) { [s.pane removeFromSuperlayer]; [g_all removeObjectForKey:@(s.key)]; }
        g_room.row = row;
        // a new sleeve comes from beside the stack and pushes the others back
        for (KayatoSleeve *s in row) if (!s.pane.superlayer) {
            [CATransaction begin];
            CATransaction.disableActions = YES;
            s.layer.position = CGPointMake(g_left ? g_room.bounds.size.width + s.wide * g_point * 0.6 : -s.wide * g_point * 0.6, 16 * g_point);
            s.layer.opacity = 0;
            s.pane.frame = g_room.layer.bounds;
            [g_room.layer addSublayer:s.pane];
            [CATransaction commit];
            [CATransaction flush];
        }
        // the front one is drawn last; without its default fade, which would let every sleeve flicker
        [CATransaction begin];
        CATransaction.disableActions = YES;
        for (NSInteger i = (NSInteger)row.count - 1; i >= 0; i--) [g_room.layer insertSublayer:row[(NSUInteger)i].pane atIndex:(unsigned)(row.count - 1 - (NSUInteger)i)];
        [CATransaction commit];
        show();
        [CATransaction begin];
        CATransaction.animationDuration = 0.9;
        CATransaction.animationTimingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3 :0 :0.15 :1];
        for (KayatoSleeve *s in row) s.layer.opacity = 1;
        [g_room arrange];
        [CATransaction commit];
    }
}
void kayato_wall_scale(double point, int32_t shown) {
    if (point == g_point && (shown != 0) == g_shown) return;
    bool size = point != g_point;
    g_point = point; g_shown = shown != 0;
    if (!g_wall) return;
    show();
    place();
    if (size) { [CATransaction begin]; CATransaction.disableActions = YES; [g_room arrange]; [CATransaction commit]; }
}

// ---- the little menu of the right mouse button. A system menu would hold the main loop, and with it the units.
@interface KayatoOver : NSWindow // takes keys without a title bar
@end
@implementation KayatoOver
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)resignKeyWindow { [super resignKeyWindow]; dispatch_async(dispatch_get_main_queue(), ^{ left(self); }); }
@end
@interface KayatoMenu : NSView
@property NSArray<NSString *> *lines;
@property uint64_t key;
@property NSInteger over;
@end
static KayatoOver *g_menu;
static const CGFloat ROW = 24;
@implementation KayatoMenu
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (NSInteger)line:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (!NSPointInRect(p, NSInsetRect(self.bounds, 0, 5))) return -1;
    NSInteger i = (NSInteger)((self.bounds.size.height - 5 - p.y) / ROW);
    return i >= 0 && i < (NSInteger)self.lines.count ? i : -1;
}
- (void)mouseMoved:(NSEvent *)e { self.over = [self line:e]; self.needsDisplay = YES; }
- (void)mouseDragged:(NSEvent *)e { [self mouseMoved:e]; }
- (void)mouseExited:(NSEvent *)e { (void)e; self.over = -1; self.needsDisplay = YES; }
- (void)mouseUp:(NSEvent *)e {
    NSInteger i = [self line:e];
    if (i < 0) return;
    did(i == 0 ? 3 : i == (NSInteger)self.lines.count - 1 ? 8 : 2, self.key);
    menu_shut();
}
- (void)keyDown:(NSEvent *)e { if (e.keyCode == 53) menu_shut(); }
- (void)drawRect:(NSRect)r {
    (void)r;
    [[NSColor colorWithWhite:0.13 alpha:0.97] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:7 yRadius:7] fill];
    for (NSUInteger i = 0; i < self.lines.count; i++) {
        NSRect line = NSMakeRect(5, self.bounds.size.height - 5 - ROW * (i + 1), self.bounds.size.width - 10, ROW);
        if ((NSInteger)i == self.over) { [[NSColor colorWithWhite:1 alpha:0.16] setFill]; [[NSBezierPath bezierPathWithRoundedRect:line xRadius:4 yRadius:4] fill]; }
        [self.lines[i] drawInRect:NSInsetRect(line, 9, 4) withAttributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:13], NSForegroundColorAttributeName: NSColor.whiteColor }];
    }
}
@end
static void menu_shut(void) { NSWindow *w = g_menu; g_menu = nil; [w orderOut:nil]; }
static void menu_open(NSPoint at, uint64_t key, bool front) {
    NSArray<NSString *> *lines = front ? @[g_full, g_next, g_version] : @[g_full, g_version];
    CGFloat wide = 0;
    for (NSString *l in lines) wide = MAX(wide, [l sizeWithAttributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:13] }].width);
    NSRect f = NSMakeRect(at.x, at.y - ROW * lines.count - 10, ceil(wide) + 34, ROW * lines.count + 10);
    for (NSScreen *s in NSScreen.screens) if (NSMouseInRect(at, s.frame, NO)) { // wholly on the screen
        f.origin.x = MIN(f.origin.x, NSMaxX(s.visibleFrame) - f.size.width);
        f.origin.y = MAX(f.origin.y, NSMinY(s.visibleFrame));
    }
    KayatoOver *w = [[KayatoOver alloc] initWithContentRect:f styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.opaque = NO;
    w.backgroundColor = NSColor.clearColor;
    w.hasShadow = YES;
    w.level = NSPopUpMenuWindowLevel;
    w.title = @"KAYATO menu";
    KayatoMenu *m = [[KayatoMenu alloc] initWithFrame:NSMakeRect(0, 0, f.size.width, f.size.height)];
    m.lines = lines; m.key = key; m.over = -1;
    w.contentView = m;
    g_menu = w;
    [NSApp activateIgnoringOtherApps:YES];
    [w makeKeyAndOrderFront:nil];
    [w makeFirstResponder:m];
}

// ---- one picture on the whole screen
@interface KayatoPage : NSView
@property CALayer *picture;
@property CATextLayer *words;
@end
static KayatoOver *g_page;
static void page_shut(void) { if (!g_page) return; NSWindow *w = g_page; g_page = nil; [w orderOut:nil]; did(6, 0); }
static void left(NSWindow *w) { if (w == g_menu) menu_shut(); else if (w == g_page) page_shut(); }
@implementation KayatoPage
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (void)mouseDown:(NSEvent *)e { (void)e; }
// a click at the right edge turns to the next picture, at the left edge to the one before, between them it shuts the page
- (void)mouseUp:(NSEvent *)e {
    NSPoint at = [self convertPoint:e.locationInWindow fromView:nil];
    CGFloat x = at.x / self.bounds.size.width;
    if (at.y < 34) { did(7, 0); return; } // the line below the picture
    if (x > 0.8) did(4, 0);
    else if (x < 0.2) did(5, 0);
    else if (e.clickCount <= 1) page_shut(); // not the second click on the menu's line
}
- (void)rightMouseDown:(NSEvent *)e { (void)e; page_shut(); }
- (void)keyDown:(NSEvent *)e {
    if (e.keyCode == 53) page_shut();
    else if (e.keyCode == 124 || e.keyCode == 125 || e.keyCode == 49) did(4, 0);
    else if (e.keyCode == 123 || e.keyCode == 126) did(5, 0);
}
@end
void kayato_page_show(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, const uint8_t *words, size_t words_len) {
    if (!w || !h || len < (size_t)w * h * 4) return;
    for (size_t i = 0; i < g_did_n; i++) if (g_did[i].kind == 6) return; // shut while the picture was on its way
    @autoreleasepool {
        if (!g_page) {
            NSScreen *on = kayato_main_window().screen ?: NSScreen.mainScreen;
            g_page = [[KayatoOver alloc] initWithContentRect:on.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            g_page.releasedWhenClosed = NO;
            g_page.backgroundColor = NSColor.blackColor;
            g_page.level = NSMainMenuWindowLevel + 1; // over the menu bar and the Dock
            g_page.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
            g_page.title = @"KAYATO picture";
            NSRect all = NSMakeRect(0, 0, on.frame.size.width, on.frame.size.height);
            KayatoPage *v = [[KayatoPage alloc] initWithFrame:all];
            v.wantsLayer = YES;
            v.picture = [CALayer layer];
            v.picture.frame = NSMakeRect(0, 34, all.size.width, all.size.height - 44);
            v.picture.contentsGravity = kCAGravityResizeAspect;
            v.picture.minificationFilter = kCAFilterTrilinear;
            v.words = [CATextLayer layer];
            v.words.frame = NSMakeRect(20, 8, all.size.width - 40, 20);
            v.words.fontSize = 13;
            v.words.font = (__bridge CFTypeRef)[NSFont systemFontOfSize:13];
            v.words.alignmentMode = kCAAlignmentCenter;
            v.words.truncationMode = kCATruncationEnd;
            v.words.foregroundColor = [NSColor colorWithWhite:0.72 alpha:1].CGColor;
            v.words.contentsScale = on.backingScaleFactor;
            [v.layer addSublayer:v.picture];
            [v.layer addSublayer:v.words];
            g_page.contentView = v;
            [NSApp activateIgnoringOtherApps:YES];
            [g_page makeKeyAndOrderFront:nil];
            [g_page makeFirstResponder:v];
        }
        KayatoPage *v = (KayatoPage *)g_page.contentView;
        CGImageRef img = picture_of(rgba, w, h);
        [CATransaction begin];
        CATransaction.disableActions = YES;
        v.picture.contents = CFBridgingRelease(img);
        v.words.string = text(words, words_len);
        [CATransaction commit];
    }
}

void kayato_wall_credit(const uint8_t *t, size_t len) {
    if (!g_room) return;
    if (!g_credit) {
        g_credit = [CATextLayer layer];
        g_credit.fontSize = 11;
        g_credit.font = (__bridge CFTypeRef)[NSFont systemFontOfSize:11];
        g_credit.foregroundColor = NSColor.whiteColor.CGColor;
        g_credit.backgroundColor = [NSColor colorWithWhite:0 alpha:0.55].CGColor;
        g_credit.cornerRadius = 3;
        g_credit.alignmentMode = kCAAlignmentCenter;
        g_credit.zPosition = 5000; // over the sleeves
        [g_room.layer addSublayer:g_credit];
    }
    [CATransaction begin];
    CATransaction.disableActions = YES;
    g_credit.contentsScale = g_wall.backingScaleFactor;
    g_credit.string = len ? text(t, len) : nil;
    g_credit.hidden = !len;
    [g_room arrange];
    [CATransaction commit];
}
void kayato_wall_words(const uint8_t *t, size_t len) {
    NSArray<NSString *> *l = [text(t, len) componentsSeparatedByString:@"\n"];
    if (l.count == 3) { g_full = l[0]; g_next = l[1]; g_version = l[2]; }
}
int32_t kayato_wall_asked(uint64_t *key, size_t len) {
    if (g_wait.kind && CACurrentMediaTime() > g_wait.until) {
        int32_t kind = g_wait.kind;
        g_wait.kind = 0;
        did(kind, g_wait.key);
    }
    if (!g_did_n || !len) return 0;
    int32_t kind = g_did[0].kind;
    key[0] = g_did[0].key;
    memmove(g_did, g_did + 1, --g_did_n * sizeof g_did[0]);
    return kind;
}
