// The sleeves behind the stack: a clear window under the main one, in which each sleeve is a layer that stands on the
// floor and leans back against the wall. Core Animation does the perspective and all movement.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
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

// ---- one picture on the whole screen. It can be enlarged down to the small print; while all of it is seen, a stroke to
// the side turns to the next one.
@interface KayatoPage : NSView
@property CALayer *picture;
@property CATextLayer *words;
@property CALayer *panel; // what the (i) button tells
@property CATextLayer *button;
@property NSArray<NSString *> *told; // the lines of kayato_page_show
@property CGSize whole; // the dots of the picture as it was scanned; 0 = not known yet
@property bool lost; // the original does not come
@property uint64_t number;
@property CGSize size; // of the picture, in its own points
@property double zoom; // 1 = all of it is seen
@property CGPoint off; // how far its middle is moved
@end
static KayatoOver *g_page;
static int g_way; // to which side the picture is turned: the next one comes from there; 2 and -2 for another version, from below and above
static bool g_told; // the panel of the (i) button is open, and stays so for the next pictures
static void page_shut(void) { if (!g_page) return; NSWindow *w = g_page; g_page = nil; [w orderOut:nil]; did(6, 0); }
static void left(NSWindow *w) { if (w == g_menu) menu_shut(); else if (w == g_page) page_shut(); }
static void page_turn(int way) { g_way = way; did(way > 0 ? 4 : 5, 0); }
static void page_version(int way) { g_way = 2 * way; did(way > 0 ? 9 : 10, 0); }
@implementation KayatoPage {
    CGPoint _from, _was; // where the hand took the picture, and where that was then
    bool _far, _turned;
    double _slid, _rose;
    int _axis; // the stroke goes 1 sideways, 2 up or down
    NSInteger _clicks; // tells whether the click that waits is still the last one
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { (void)e; return YES; }
- (CGRect)room { return CGRectMake(0, 34, self.bounds.size.width, self.bounds.size.height - 44); }
- (double)fit { CGRect r = self.room; return MIN(r.size.width / MAX(1, self.size.width), r.size.height / MAX(1, self.size.height)); }
// The most: two points of the screen for one of the picture, and at least four times all of it.
- (double)most { return MIN(24, MAX(4, 2 / MAX(0.01, self.fit * self.window.backingScaleFactor))); }
- (CGRect)knob { return CGRectMake(self.bounds.size.width - 40, 6, 24, 24); }
// Writes what is known of the picture into the panel.
- (void)tell {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *(^line)(NSUInteger) = ^NSString *(NSUInteger i) { return i < self.told.count ? self.told[i] : @""; };
    bool own = !line(4).length; // what is seen is the original
    CGSize s = own || self.lost ? (own && self.whole.width > 0 ? self.whole : self.size) : self.whole;
    if (self.lost) [out addObject:line(5)];
    [out addObject:s.width > 0 ? [NSString stringWithFormat:@"%.0f × %.0f %@", s.width, s.height, line(3)] : line(4)];
    for (NSUInteger i = 1; i < 3; i++) if (line(i).length) [out addObject:line(i)];
    NSAttributedString *t = [[NSAttributedString alloc] initWithString:[out componentsJoinedByString:@"\n"]
        attributes:@{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightRegular], NSForegroundColorAttributeName: NSColor.whiteColor }];
    NSSize k = [t boundingRectWithSize:NSMakeSize(600, 400) options:NSStringDrawingUsesLineFragmentOrigin context:nil].size;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    CATextLayer *in = (CATextLayer *)self.panel.sublayers.firstObject;
    in.string = t;
    in.frame = CGRectMake(14, 10, ceil(k.width) + 4, ceil(k.height) + 2);
    self.panel.frame = CGRectMake(self.bounds.size.width - 16 - in.frame.size.width - 28, 40, in.frame.size.width + 28, in.frame.size.height + 20);
    self.panel.hidden = !g_told;
    self.button.backgroundColor = [NSColor colorWithWhite:1 alpha:g_told ? 0.34 : 0.14].CGColor;
    [CATransaction commit];
}
- (void)lay:(bool)softly {
    CGRect r = self.room;
    double k = self.fit, w = self.size.width * k, h = self.size.height * k;
    double sx = MAX(0, (w * self.zoom - r.size.width) / 2), sy = MAX(0, (h * self.zoom - r.size.height) / 2);
    if (self.zoom > 1) self.off = CGPointMake(MAX(-sx, MIN(sx, self.off.x)), MAX(-sy, MIN(sy, self.off.y)));
    [CATransaction begin];
    CATransaction.disableActions = !softly;
    if (softly) CATransaction.animationDuration = 0.22;
    self.picture.bounds = CGRectMake(0, 0, w * self.zoom, h * self.zoom);
    self.picture.position = CGPointMake(r.origin.x + r.size.width / 2 + self.off.x, r.origin.y + r.size.height / 2 + self.off.y);
    self.words.opacity = self.zoom > 1.01 ? 0 : 1;
    [CATransaction commit];
}
// Enlarges so that the point under the hand stays where it is.
- (void)zoom:(double)to at:(NSPoint)p softly:(bool)softly {
    CGRect r = self.room;
    double z = MAX(1, MIN(self.most, to)), k = z / self.zoom, x = p.x - r.origin.x - r.size.width / 2, y = p.y - r.origin.y - r.size.height / 2;
    self.off = z <= 1.01 ? CGPointMake(0, 0) : CGPointMake(x - (x - self.off.x) * k, y - (y - self.off.y) * k);
    self.zoom = z <= 1.01 ? 1 : z;
    [self lay:softly];
}
- (NSPoint)at:(NSEvent *)e { return [self convertPoint:e.locationInWindow fromView:nil]; }
- (void)mouseDown:(NSEvent *)e { _from = [self at:e]; _was = self.off; _far = false; _axis = 0; _clicks++; }
- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [self at:e];
    if (!_far && hypot(p.x - _from.x, p.y - _from.y) < 6) return;
    _far = true;
    double x = p.x - _from.x, y = p.y - _from.y;
    if (!_axis) _axis = fabs(y) > fabs(x) ? 2 : 1;
    self.off = self.zoom > 1 ? CGPointMake(_was.x + x, _was.y + y) : _axis == 2 ? CGPointMake(0, y) : CGPointMake(x, 0);
    [self lay:false];
}
// A click at the right edge turns to the next picture, at the left edge to the one before, between them it shuts the page
// unless a second one follows: that enlarges.
- (void)mouseUp:(NSEvent *)e {
    NSPoint at = [self at:e];
    if (_far) {
        if (self.zoom > 1) return;
        double x = self.off.x, y = self.off.y;
        self.off = CGPointMake(0, 0);
        if (fabs(x) > 70) page_turn(x < 0 ? 1 : -1);
        else if (fabs(y) > 70) page_version(y > 0 ? 1 : -1);
        [self lay:true];
        return;
    }
    if (CGRectContainsPoint(CGRectInset(self.knob, -8, -6), at) || (g_told && CGRectContainsPoint(self.panel.frame, at))) { g_told = !g_told; [self tell]; return; }
    if (e.clickCount == 2) { [self zoom:self.zoom > 1 ? 1 : MIN(self.most, MAX(2.5, 1 / MAX(0.01, self.fit * self.window.backingScaleFactor))) at:at softly:true]; return; }
    if (e.clickCount > 2 || self.zoom > 1) return;
    CGFloat x = at.x / self.bounds.size.width;
    if (at.y < 34) { did(7, 0); return; } // the line below the picture
    if (x > 0.8 || x < 0.2) { page_turn(x > 0.8 ? 1 : -1); return; }
    NSInteger mine = _clicks;
    __weak KayatoPage *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEvent.doubleClickInterval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        KayatoPage *v = me;
        if (v && v->_clicks == mine && g_page.contentView == v) page_shut();
    });
}
- (void)rightMouseDown:(NSEvent *)e { (void)e; page_shut(); }
- (void)magnifyWithEvent:(NSEvent *)e { [self zoom:self.zoom * (1 + e.magnification) at:[self at:e] softly:false]; }
// The wheel of a mouse enlarges. Two fingers move the enlarged picture, or turn the page; up and down they change the version.
- (void)scrollWheel:(NSEvent *)e {
    if (!e.hasPreciseScrollingDeltas) { if (e.scrollingDeltaY != 0) [self zoom:self.zoom * (e.scrollingDeltaY > 0 ? 1.25 : 0.8) at:[self at:e] softly:true]; return; }
    if (self.zoom > 1) { self.off = CGPointMake(self.off.x + e.scrollingDeltaX, self.off.y - e.scrollingDeltaY); [self lay:false]; return; }
    if (e.momentumPhase != NSEventPhaseNone) return; // the hand has let go
    if (e.phase == NSEventPhaseBegan || e.phase == NSEventPhaseMayBegin) { _slid = _rose = 0; _axis = 0; _turned = false; }
    _slid += e.scrollingDeltaX;
    _rose -= e.scrollingDeltaY;
    if (!_axis && hypot(_slid, _rose) > 6) _axis = fabs(_rose) > fabs(_slid) ? 2 : 1;
    bool over = e.phase == NSEventPhaseEnded || e.phase == NSEventPhaseCancelled;
    if (!_turned && _axis == 1 && fabs(_slid) > 90) { _turned = true; page_turn(_slid < 0 ? 1 : -1); }
    if (!_turned && _axis == 2 && fabs(_rose) > 90) { _turned = true; page_version(_rose > 0 ? 1 : -1); }
    self.off = over || _turned || !_axis ? CGPointMake(0, 0) : _axis == 2 ? CGPointMake(0, _rose) : CGPointMake(_slid, 0);
    [self lay:over || _turned];
}
- (void)keyDown:(NSEvent *)e {
    NSPoint mid = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
    NSString *k = e.charactersIgnoringModifiers;
    if (e.keyCode == 53) page_shut();
    else if ([k isEqualToString:@"+"] || [k isEqualToString:@"="]) [self zoom:self.zoom * 1.5 at:mid softly:true];
    else if ([k isEqualToString:@"-"]) [self zoom:self.zoom / 1.5 at:mid softly:true];
    else if ([k isEqualToString:@"0"]) [self zoom:1 at:mid softly:true];
    else if ([k.lowercaseString isEqualToString:@"i"]) { g_told = !g_told; [self tell]; }
    else if (e.keyCode == 124 || e.keyCode == 49) page_turn(1);
    else if (e.keyCode == 123) page_turn(-1);
    else if (e.keyCode == 125) page_version(1);
    else if (e.keyCode == 126) page_version(-1);
}
@end
void kayato_page_show(const uint8_t *rgba, size_t len, uint32_t w, uint32_t h, const uint8_t *words, size_t words_len, uint64_t number) {
    if (!w || !h || len < (size_t)w * h * 4) return;
    for (size_t i = 0; i < g_did_n; i++) if (g_did[i].kind == 6) return; // shut while the picture was on its way
    @autoreleasepool {
        if (!g_page) {
            NSScreen *on = (NSApp.keyWindow ?: kayato_main_window()).screen ?: NSScreen.mainScreen;
            g_page = [[KayatoOver alloc] initWithContentRect:on.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
            g_page.releasedWhenClosed = NO;
            g_page.backgroundColor = NSColor.blackColor;
            g_page.level = NSMainMenuWindowLevel + 1; // over the menu bar and the Dock
            g_page.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
            g_page.title = @"KAYATO picture";
            NSRect all = NSMakeRect(0, 0, on.frame.size.width, on.frame.size.height);
            KayatoPage *v = [[KayatoPage alloc] initWithFrame:all];
            v.wantsLayer = YES;
            v.layer.masksToBounds = YES;
            v.picture = [CALayer layer];
            v.picture.contentsGravity = kCAGravityResize;
            v.picture.minificationFilter = kCAFilterTrilinear;
            v.words = [CATextLayer layer];
            v.words.frame = NSMakeRect(60, 8, all.size.width - 120, 20);
            v.words.fontSize = 13;
            v.words.font = (__bridge CFTypeRef)[NSFont systemFontOfSize:13];
            v.words.alignmentMode = kCAAlignmentCenter;
            v.words.truncationMode = kCATruncationEnd;
            v.words.foregroundColor = [NSColor colorWithWhite:0.72 alpha:1].CGColor;
            v.words.contentsScale = on.backingScaleFactor;
            [v.layer addSublayer:v.picture];
            [v.layer addSublayer:v.words];
            v.button = [CATextLayer layer];
            v.button.frame = v.knob;
            v.button.cornerRadius = 12;
            v.button.string = [[NSAttributedString alloc] initWithString:@"i" attributes:@{ NSFontAttributeName: [NSFont fontWithName:@"Georgia-BoldItalic" size:16] ?: [NSFont boldSystemFontOfSize:16], NSForegroundColorAttributeName: NSColor.whiteColor }];
            v.button.alignmentMode = kCAAlignmentCenter;
            v.button.contentsScale = on.backingScaleFactor;
            [v.layer addSublayer:v.button];
            v.panel = [CALayer layer];
            v.panel.backgroundColor = [NSColor colorWithWhite:0.1 alpha:0.86].CGColor;
            v.panel.cornerRadius = 10;
            CATextLayer *in = [CATextLayer layer];
            in.contentsScale = on.backingScaleFactor;
            in.alignmentMode = kCAAlignmentRight;
            [v.panel addSublayer:in];
            [v.layer addSublayer:v.panel];
            g_page.contentView = v;
            g_way = 0;
            [NSApp activateIgnoringOtherApps:YES];
            [g_page makeKeyAndOrderFront:nil];
            [g_page makeFirstResponder:v];
        }
        KayatoPage *v = (KayatoPage *)g_page.contentView;
        CGImageRef img = picture_of(rgba, w, h);
        [CATransaction begin];
        CATransaction.disableActions = YES;
        v.picture.contents = CFBridgingRelease(img);
        v.told = [text(words, words_len) componentsSeparatedByString:@"\n"];
        v.words.string = v.told.firstObject;
        v.number = number;
        v.whole = CGSizeMake(0, 0);
        v.lost = false;
        v.size = CGSizeMake(w, h);
        v.zoom = 1;
        v.off = CGPointMake(0, 0);
        [v lay:false];
        [v tell];
        if (g_way && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            CATransition *t = [CATransition animation];
            t.type = kCATransitionPush;
            t.subtype = g_way == 2 ? kCATransitionFromBottom : g_way == -2 ? kCATransitionFromTop : g_way > 0 ? kCATransitionFromRight : kCATransitionFromLeft;
            t.duration = 0.28;
            t.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.8 :0.2 :1];
            [v.picture addAnimation:t forKey:@"turn"];
        }
        g_way = 0;
        [CATransaction commit];
    }
}
void kayato_page_tell(uint64_t number, const uint8_t *words, size_t len) {
    KayatoPage *v = (KayatoPage *)g_page.contentView;
    if (!v || v.number != number) return;
    v.told = [text(words, len) componentsSeparatedByString:@"\n"];
    [CATransaction begin];
    CATransaction.disableActions = YES;
    v.words.string = v.told.firstObject;
    [CATransaction commit];
    [v tell];
}
// The original does not come, or is no picture.
static void page_lost(uint64_t number) {
    dispatch_async(dispatch_get_main_queue(), ^{
        KayatoPage *v = (KayatoPage *)g_page.contentView;
        if (v && v.number == number) { v.lost = true; [v tell]; }
    });
}
void kayato_page_fine(uint64_t number, const uint8_t *file, size_t len) {
    if (!len) { page_lost(number); return; }
    @autoreleasepool {
        CGImageSourceRef from = CGImageSourceCreateWithData((__bridge CFDataRef)[NSData dataWithBytes:file length:len], NULL);
        if (!from) { page_lost(number); return; }
        // the size of the file, which may be larger than what is decoded of it
        NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(from, 0, NULL));
        CGSize whole = CGSizeMake([about[(__bridge id)kCGImagePropertyPixelWidth] doubleValue], [about[(__bridge id)kCGImagePropertyPixelHeight] doubleValue]);
        if ([about[(__bridge id)kCGImagePropertyOrientation] doubleValue] >= 5) whole = CGSizeMake(whole.height, whole.width); // it lies on its side
        // more than this is not seen, and a hundred megabytes are enough for one picture
        CGImageRef img = CGImageSourceCreateThumbnailAtIndex(from, 0, (__bridge CFDictionaryRef)@{
            (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge id)kCGImageSourceShouldCacheImmediately: @YES, (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @5000 });
        CFRelease(from);
        if (!img) { page_lost(number); return; }
        CGSize size = CGSizeMake(CGImageGetWidth(img), CGImageGetHeight(img));
        id pic = CFBridgingRelease(img);
        dispatch_async(dispatch_get_main_queue(), ^{
            KayatoPage *v = (KayatoPage *)g_page.contentView;
            if (!v || v.number != number) return;
            v.whole = whole.width > 0 ? whole : size;
            [v tell];
            if (size.width * size.height <= v.size.width * v.size.height) return;
            [CATransaction begin];
            CATransaction.disableActions = YES;
            v.picture.contents = pic;
            v.size = size; // the same place on the screen, for the size only counts through its shape
            [v lay:false];
            [CATransaction commit];
        });
    }
}
double kayato_page_zoom(void) { return g_page ? ((KayatoPage *)g_page.contentView).zoom : 0; }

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
