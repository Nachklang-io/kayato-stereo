// macOS side of kayato_host.h: AudioToolbox and WebKit.
#import <objc/runtime.h>
#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdatomic.h>
#include "../kayato_host.h"

// ---- sound output: an audio queue whose buffers are filled in turn. The queue gives them back in the
// order they were handed over, so counting is enough.
#define MAX_BUFFERS 16
static AudioQueueRef g_queue;
static AudioQueueBufferRef g_buffers[MAX_BUFFERS];
static dispatch_semaphore_t g_free;
static uint32_t g_count, g_next, g_bytes, g_filled;
static bool g_running;
static _Atomic int g_ahead, g_least = MAX_BUFFERS, g_gaps; // blocks in hand, the fewest of late, and how often there was none

static void buffer_done(void *user, AudioQueueRef q, AudioQueueBufferRef b) {
    (void)user; (void)q; (void)b;
    int left = atomic_fetch_sub(&g_ahead, 1) - 1;
    if (left < atomic_load(&g_least)) atomic_store(&g_least, left);
    if (left == 0) atomic_fetch_add(&g_gaps, 1);
    dispatch_semaphore_signal(g_free);
}

int32_t kayato_out_open(uint32_t rate, uint32_t frames, uint32_t count) {
    if (g_queue) return 0;
    if (count < 2 || count > MAX_BUFFERS) return -1;
    AudioStreamBasicDescription f = {
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32,
    };
    g_free = dispatch_semaphore_create(0);
    OSStatus e = AudioQueueNewOutput(&f, buffer_done, NULL, NULL, NULL, 0, &g_queue);
    if (e) { g_queue = NULL; return e; }
    atomic_store(&g_ahead, 0);
    g_bytes = frames * 8; g_count = count; g_next = 0; g_filled = 0; g_running = false;
    for (uint32_t i = 0; i < count; i++) {
        e = AudioQueueAllocateBuffer(g_queue, g_bytes, &g_buffers[i]);
        if (e) { kayato_out_close(); return e; }
        dispatch_semaphore_signal(g_free);
    }
    return 0;
}

int32_t kayato_out_push(const float *pcm, size_t len) {
    if (!g_queue || len * 4 != g_bytes) return -1;
    if (dispatch_semaphore_wait(g_free, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) return 1;
    AudioQueueBufferRef b = g_buffers[g_next];
    g_next = (g_next + 1) % g_count;
    memcpy(b->mAudioData, pcm, g_bytes);
    b->mAudioDataByteSize = g_bytes;
    atomic_fetch_add(&g_ahead, 1);
    OSStatus e = AudioQueueEnqueueBuffer(g_queue, b, 0, NULL);
    if (e) return e;
    if (!g_running && ++g_filled == g_count) { // start with every buffer full
        g_running = true;
        return AudioQueueStart(g_queue, NULL);
    }
    return 0;
}

void kayato_out_close(void) {
    if (!g_queue) return;
    AudioQueueDispose(g_queue, true);
    g_queue = NULL;
}

// ---- running in time
void kayato_rank(uint32_t kind) {
    if (kind) { pthread_set_qos_class_self_np(kind == 1 ? QOS_CLASS_USER_INTERACTIVE : QOS_CLASS_USER_INITIATED, 0); return; }
    // a block of 256 frames every 5.3 ms, far less than 2 ms of work for it
    mach_timebase_info_data_t t;
    mach_timebase_info(&t);
    double ms = 1e6 * t.denom / t.numer;
    thread_time_constraint_policy_data_t p = { .period = (uint32_t)(5.333 * ms), .computation = (uint32_t)(2 * ms), .constraint = (uint32_t)(5 * ms), .preemptible = TRUE };
    if (thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p, THREAD_TIME_CONSTRAINT_POLICY_COUNT) != KERN_SUCCESS)
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
}
void kayato_awake(int32_t on) {
    static id<NSObject> held;
    if (on && !held) held = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical reason:@"The stack plays"];
    else if (!on && held) { [NSProcessInfo.processInfo endActivity:held]; held = nil; }
}
void kayato_stage_health(double *out); // kayato_stage.m
void kayato_health(double *out, size_t len) {
    if (len < 7) return;
    out[0] = atomic_exchange(&g_gaps, 0);
    out[1] = atomic_exchange(&g_least, MAX_BUFFERS);
    kayato_stage_health(out + 2);
}

// ---- audio files
uint64_t kayato_file_open(const uint8_t *path, size_t path_len) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, path, (CFIndex)path_len, false);
    if (!url) return 0;
    ExtAudioFileRef f = NULL;
    OSStatus e = ExtAudioFileOpenURL(url, &f);
    CFRelease(url);
    if (e || !f) return 0;
    AudioStreamBasicDescription to = {
        .mSampleRate = 48000, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 2, .mBitsPerChannel = 16,
    };
    if (ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat, sizeof to, &to)) { ExtAudioFileDispose(f); return 0; }
    // a mono file goes to both channels
    AudioStreamBasicDescription from; UInt32 n = sizeof from;
    if (!ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileDataFormat, &n, &from) && from.mChannelsPerFrame == 1) {
        AudioConverterRef c = NULL; n = sizeof c;
        SInt32 map[2] = {0, 0};
        if (!ExtAudioFileGetProperty(f, kExtAudioFileProperty_AudioConverter, &n, &c) && c) AudioConverterSetProperty(c, kAudioConverterChannelMap, sizeof map, map);
    }
    return (uint64_t)(uintptr_t)f;
}

int64_t kayato_file_read(uint64_t file, int16_t *pcm, size_t len) {
    UInt32 frames = (UInt32)(len / 2);
    AudioBufferList l = {.mNumberBuffers = 1, .mBuffers = {{.mNumberChannels = 2, .mDataByteSize = frames * 4, .mData = pcm}}};
    OSStatus e = ExtAudioFileRead((ExtAudioFileRef)(uintptr_t)file, &frames, &l);
    return e ? (e < 0 ? e : -e) : (int64_t)frames * 2;
}

void kayato_file_close(uint64_t file) { if (file) ExtAudioFileDispose((ExtAudioFileRef)(uintptr_t)file); }

// ---- radio packets
typedef struct {
    AudioConverterRef conv;
    const uint8_t *data;
    UInt32 len, channels;
    AudioStreamPacketDescription desc;
} Radio;

static OSStatus next_packet(AudioConverterRef c, UInt32 *count, AudioBufferList *l, AudioStreamPacketDescription **desc, void *user) {
    (void)c;
    Radio *r = user;
    if (!r->len) { *count = 0; return 'more'; } // nothing left now: keep the decoder's state for the next packet
    *count = 1;
    l->mNumberBuffers = 1;
    l->mBuffers[0] = (AudioBuffer){.mNumberChannels = r->channels, .mDataByteSize = r->len, .mData = (void *)r->data};
    r->desc = (AudioStreamPacketDescription){.mStartOffset = 0, .mVariableFramesInPacket = 0, .mDataByteSize = r->len};
    if (desc) *desc = &r->desc;
    r->len = 0;
    return 0;
}

uint64_t kayato_radio_open(uint32_t kind, uint32_t rate, uint32_t channels, const uint8_t *config, size_t config_len) {
    AudioStreamBasicDescription from = {.mSampleRate = rate, .mChannelsPerFrame = channels};
    if (kind == 1) { from.mFormatID = kAudioFormatMPEGLayer3; from.mFramesPerPacket = rate >= 32000 ? 1152 : 576; }
    else if (kind == 2) { from.mFormatID = kAudioFormatMPEG4AAC; from.mFramesPerPacket = 1024; }
    else { from.mFormatID = kAudioFormatMPEG4AAC_HE; from.mSampleRate = rate * 2; from.mFramesPerPacket = 2048; }
    AudioStreamBasicDescription to = {
        .mSampleRate = 48000, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32,
    };
    Radio *r = calloc(1, sizeof *r);
    if (!r) return 0;
    if (AudioConverterNew(&from, &to, &r->conv)) { free(r); return 0; }
    r->channels = channels;
    if (config_len) AudioConverterSetProperty(r->conv, kAudioConverterDecompressionMagicCookie, (UInt32)config_len, config);
    if (channels == 1) { SInt32 map[2] = {0, 0}; AudioConverterSetProperty(r->conv, kAudioConverterChannelMap, sizeof map, map); }
    return (uint64_t)(uintptr_t)r;
}

int64_t kayato_radio_packet(uint64_t dec, const uint8_t *data, size_t len, uint32_t frames, float *pcm, size_t cap) {
    (void)frames;
    Radio *r = (Radio *)(uintptr_t)dec;
    r->data = data; r->len = (UInt32)len;
    UInt32 n = (UInt32)(cap / 2);
    AudioBufferList l = {.mNumberBuffers = 1, .mBuffers = {{.mNumberChannels = 2, .mDataByteSize = n * 8, .mData = pcm}}};
    OSStatus e = AudioConverterFillComplexBuffer(r->conv, next_packet, r, &n, &l, NULL);
    r->data = NULL; r->len = 0;
    if (e && e != 'more') return e < 0 ? e : -e;
    return (int64_t)n * 2;
}

void kayato_radio_close(uint64_t dec) {
    Radio *r = (Radio *)(uintptr_t)dec;
    if (!r) return;
    AudioConverterDispose(r->conv);
    free(r);
}

static NSString *text(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }

// ---- web requests. No cookies, no cache: every request stands alone.
@interface KayatoReply : NSObject
@property NSData *data;
@property NSInteger status;
@property NSUInteger at;
@end
@implementation KayatoReply
@end

// Sends a request and waits for its answer; not on the main thread. A redirect to another host is not followed:
// it would carry the token there.
@interface KayatoGuard : NSObject <NSURLSessionTaskDelegate>
@end
@implementation KayatoGuard
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t willPerformHTTPRedirection:(NSHTTPURLResponse *)a newRequest:(NSURLRequest *)q completionHandler:(void (^)(NSURLRequest *))go {
    (void)s; (void)a;
    NSString *from = t.originalRequest.URL.host, *to = q.URL.host;
    BOOL same = [to isEqualToString:from];
    // the Cover Art Archive keeps its pictures at the Internet Archive; those requests carry no token
    BOOL pictures = [from isEqualToString:@"coverartarchive.org"] && ![t.originalRequest valueForHTTPHeaderField:@"Authorization"] && ([to isEqualToString:@"archive.org"] || [to hasSuffix:@".archive.org"]);
    go((same || pictures) && [q.URL.scheme isEqualToString:t.originalRequest.URL.scheme] ? q : nil);
}
@end
NSString *kayato_agent(void) {
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0";
    return [NSString stringWithFormat:@"KAYATO-Blood/%@ ( https://github.com/Nachklang-io/kayato-stereo )", version];
}
uint64_t kayato_ask(NSURLRequest *q) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.timeoutIntervalForRequest = 10;
        c.URLCache = nil;
        c.HTTPShouldSetCookies = NO;
        session = [NSURLSession sessionWithConfiguration:c delegate:[KayatoGuard new] delegateQueue:nil];
    });
    KayatoReply *r = [KayatoReply new];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[session dataTaskWithRequest:q completionHandler:^(NSData *d, NSURLResponse *a, NSError *e) {
        if (!e && [a isKindOfClass:NSHTTPURLResponse.class]) { r.status = ((NSHTTPURLResponse *)a).statusCode; r.data = d ?: NSData.data; }
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER); // the request's own limit ends it
    return r.status ? (uint64_t)(uintptr_t)CFBridgingRetain(r) : 0;
}

uint64_t kayato_answer(NSInteger status, NSData *data) {
    KayatoReply *r = [KayatoReply new];
    r.status = status;
    r.data = data ?: NSData.data;
    return (uint64_t)(uintptr_t)CFBridgingRetain(r);
}

uint64_t kayato_fetch(const uint8_t *method, size_t method_len, const uint8_t *url, size_t url_len, const uint8_t *bearer, size_t bearer_len, const uint8_t *kind, size_t kind_len, const uint8_t *body, size_t body_len) {
    @autoreleasepool {
        NSURL *u = [NSURL URLWithString:text(url, url_len)];
        if (![u.scheme isEqualToString:@"https"]) return 0;
        NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:u];
        q.timeoutInterval = 10;
        q.HTTPMethod = text(method, method_len);
        if (bearer_len) [q setValue:[@"Bearer " stringByAppendingString:text(bearer, bearer_len)] forHTTPHeaderField:@"Authorization"];
        if (kind_len) [q setValue:text(kind, kind_len) forHTTPHeaderField:@"Content-Type"];
        if ([u.host isEqualToString:@"musicbrainz.org"] || [u.host isEqualToString:@"coverartarchive.org"] || [u.host isEqualToString:@"i.discogs.com"]) {
            // they ask programs to say what they are and where they come from
            [q setValue:kayato_agent() forHTTPHeaderField:@"User-Agent"];
            q.timeoutInterval = 25;
        }
        if (body_len || ![q.HTTPMethod isEqualToString:@"GET"]) q.HTTPBody = [NSData dataWithBytes:body length:body_len];
        return kayato_ask(q);
    }
}
int32_t kayato_fetch_status(uint64_t reply) { return (int32_t)((__bridge KayatoReply *)(void *)(uintptr_t)reply).status; }
int64_t kayato_fetch_read(uint64_t reply, uint8_t *into, size_t len) {
    KayatoReply *r = (__bridge KayatoReply *)(void *)(uintptr_t)reply;
    NSUInteger n = MIN((NSUInteger)len, r.data.length - r.at);
    [r.data getBytes:into range:NSMakeRange(r.at, n)];
    r.at += n;
    return (int64_t)n;
}
void kayato_fetch_close(uint64_t reply) { if (reply) CFBridgingRelease((void *)(uintptr_t)reply); }

// ---- radio streams
@interface KayatoStream : NSObject <NSURLSessionDataDelegate>
@property NSURLSession *session;
@property NSURLSessionDataTask *task;
@property NSMutableData *data;
@property NSUInteger at;
@property int64_t info; // as in kayato_stream_info
@property BOOL held, ended;
@end
@implementation KayatoStream
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSURLResponse *)a completionHandler:(void (^)(NSURLSessionResponseDisposition))go {
    (void)s; (void)t;
    NSHTTPURLResponse *h = [a isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)a : nil;
    long long every = [h valueForHTTPHeaderField:@"icy-metaint"].longLongValue;
    @synchronized(self) { self.info = h && h.statusCode == 200 ? (every > 0 && every < 1000000 ? every : 0) : -2; }
    go(h && h.statusCode == 200 ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)d {
    (void)s;
    @synchronized(self) {
        [self.data appendData:d];
        if (self.data.length - self.at > 1 << 20 && !self.held) { self.held = YES; [t suspend]; }
    }
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    (void)s; (void)t; (void)e;
    @synchronized(self) { if (self.info == -1) self.info = -2; self.ended = YES; }
}
@end
uint64_t kayato_stream_open(const uint8_t *url, size_t url_len) {
    @autoreleasepool {
        KayatoStream *r = [KayatoStream new];
        r.data = [NSMutableData data];
        r.info = -1;
        NSURL *u = [NSURL URLWithString:text(url, url_len)];
        if (![u.scheme isEqualToString:@"https"] && ![u.scheme isEqualToString:@"http"]) { r.info = -2; r.ended = YES; return (uint64_t)(uintptr_t)CFBridgingRetain(r); }
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.timeoutIntervalForRequest = 15; // also when a station stops sending
        c.URLCache = nil;
        c.HTTPShouldSetCookies = NO;
        NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:u];
        [q setValue:@"1" forHTTPHeaderField:@"Icy-MetaData"];
        [q setValue:@"Mozilla/5.0 (KayatoStack local player)" forHTTPHeaderField:@"User-Agent"];
        r.session = [NSURLSession sessionWithConfiguration:c delegate:r delegateQueue:nil];
        r.task = [r.session dataTaskWithRequest:q];
        [r.task resume];
        return (uint64_t)(uintptr_t)CFBridgingRetain(r);
    }
}
static KayatoStream *stream(uint64_t s) { return (__bridge KayatoStream *)(void *)(uintptr_t)s; }
int64_t kayato_stream_info(uint64_t s) { KayatoStream *r = stream(s); @synchronized(r) { return r.info; } }
int64_t kayato_stream_read(uint64_t s, uint8_t *into, size_t len) {
    KayatoStream *r = stream(s);
    @synchronized(r) {
        NSUInteger n = MIN((NSUInteger)len, r.data.length - r.at);
        if (!n) return r.ended ? -1 : 0;
        [r.data getBytes:into range:NSMakeRange(r.at, n)];
        r.at += n;
        if (r.at > 1 << 16) { [r.data replaceBytesInRange:NSMakeRange(0, r.at) withBytes:NULL length:0]; r.at = 0; }
        if (r.held && r.data.length - r.at < 1 << 18) { r.held = NO; [r.task resume]; }
        return (int64_t)n;
    }
}
void kayato_stream_close(uint64_t s) {
    if (!s) return;
    KayatoStream *r = CFBridgingRelease((void *)(uintptr_t)s);
    [r.session invalidateAndCancel]; // the session lets go of its delegate then
}

void kayato_open_link(const uint8_t *url, size_t url_len) {
    NSURL *u = [NSURL URLWithString:text(url, url_len)];
    if (![u.scheme isEqualToString:@"https"] && ![u.scheme isEqualToString:@"http"]) return;
    dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:u]; });
}

// ---- the main window. The ui package opens it as a borderless floating panel with a solid backing; here it
// loses the backing and becomes an ordinary window that other windows may cover.
static __weak NSWindow *g_main;
static NSPoint g_foot, g_from, g_hand; // middle of the lower edge; the window's and the pointer's place when it was taken

NSWindow *kayato_main_window(void) { return g_main; }
static NSScreen *main_screen(void) { return g_main.screen ?: NSScreen.mainScreen ?: NSScreen.screens.firstObject; }
static CGFloat g_lower; // how far the window stands lower than its place while the turntable is open, so that all of it is on the screen
static void note_foot(void) { g_foot = NSMakePoint(NSMidX(g_main.frame), NSMinY(g_main.frame) + g_lower); }

void kayato_window_room(double *box, size_t box_len) {
    if (box_len < 4) return;
    NSRect r = main_screen().visibleFrame;
    box[0] = r.origin.x; box[1] = r.origin.y; box[2] = r.size.width; box[3] = r.size.height;
    if (box_len >= 5) box[4] = main_screen().backingScaleFactor;
}
int32_t kayato_window_dress(const uint8_t *title, size_t title_len) {
    if (g_main) return 1;
    NSString *t = [[NSString alloc] initWithBytes:title length:title_len encoding:NSUTF8StringEncoding];
    for (NSWindow *w in NSApp.windows) {
        if (![w.title isEqualToString:t] || (w.styleMask & NSWindowStyleMaskTitled)) continue;
        for (NSView *v in w.contentView.subviews) if (v.class == NSView.class) v.hidden = YES; // the solid backing
        w.opaque = NO;
        w.backgroundColor = NSColor.clearColor;
        w.hasShadow = NO;
        w.level = NSNormalWindowLevel;
        w.collectionBehavior = NSWindowCollectionBehaviorManaged | NSWindowCollectionBehaviorParticipatesInCycle | NSWindowCollectionBehaviorFullScreenNone;
        w.canHide = YES;
        // AppKit pushes a window that is as high as the screen back under the menu bar; this one goes where the hand
        // takes it.
        class_replaceMethod(object_getClass(w), @selector(constrainFrameRect:toScreen:), imp_implementationWithBlock(^NSRect(id me, NSRect r, NSScreen *s) { (void)me; (void)s; return r; }), method_getTypeEncoding(class_getInstanceMethod(NSWindow.class, @selector(constrainFrameRect:toScreen:))));
        g_main = w;
        NSRect room = main_screen().visibleFrame;
        g_foot = NSMakePoint(NSMidX(room), NSMinY(room));
        kayato_window_stand(0, 0);
        return 1;
    }
    return 0;
}
void kayato_window_stand(double need, double share) {
    if (!g_main) return;
    NSRect r = g_main.frame;
    g_lower = fmax(0, g_foot.y + need - NSMaxY(main_screen().visibleFrame)) * share;
    NSPoint to = NSMakePoint(round(g_foot.x - r.size.width / 2), round(g_foot.y - g_lower));
    if (!NSEqualPoints(to, r.origin)) [g_main setFrameOrigin:to];
}
void kayato_window_foot(double *place, size_t len) { if (len >= 2) { place[0] = g_foot.x; place[1] = g_foot.y; } }
void kayato_window_put(double x, double y, double high) {
    if (!g_main) return;
    bool there = false; // the screen it was on may be gone; as much as a hand must leave in reach is enough
    NSRect me = NSMakeRect(x - g_main.frame.size.width / 2, y, g_main.frame.size.width, fmax(high, 80));
    for (NSScreen *s in NSScreen.screens) { NSRect i = NSIntersectionRect(me, s.visibleFrame); there |= i.size.width >= 79 && i.size.height >= 39; }
    if (!there) { NSRect room = main_screen().visibleFrame; x = NSMidX(room); y = NSMinY(room); }
    g_foot = NSMakePoint(x, y);
    kayato_window_stand(0, 0);
}
// The window is always as large as the open turntable needs. What is clear of it must not keep clicks from other apps.
static double g_solid_wide = 1e6, g_solid_high = 1e6;
static bool on_solid(NSPoint p) {
    NSRect w = g_main.frame;
    return NSPointInRect(p, w) && p.y <= NSMinY(w) + g_solid_high && fabs(p.x - NSMidX(w)) <= g_solid_wide / 2;
}
static void let_through(void) {
    if (!g_main || NSEvent.pressedMouseButtons) return; // a pull goes on wherever it leads
    BOOL past = !on_solid(NSEvent.mouseLocation);
    if (g_main.ignoresMouseEvents != past) g_main.ignoresMouseEvents = past;
}
void kayato_window_solid(double wide, double high) {
    if (!g_main) return;
    g_solid_wide = wide; g_solid_high = high;
    static id others, own; // the pointer over other apps, and over this one: it is told at once, not at the next round
    if (!others) {
        const NSEventMask m = NSEventMaskMouseMoved | NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp;
        others = [NSEvent addGlobalMonitorForEventsMatchingMask:m handler:^(NSEvent *e) { (void)e; let_through(); }];
        own = [NSEvent addLocalMonitorForEventsMatchingMask:m handler:^NSEvent *(NSEvent *e) { let_through(); return e; }];
    }
    let_through();
}
void kayato_window_carry(int32_t start) {
    if (!g_main) return;
    NSPoint p = NSEvent.mouseLocation; // on the screen, so the window's own way does not disturb it
    if (start) { g_hand = p; g_from = g_main.frame.origin; return; }
    NSRect r = g_main.frame, all = NSZeroRect;
    r.origin = NSMakePoint(g_from.x + p.x - g_hand.x, g_from.y + p.y - g_hand.y);
    // a strip of it always stays in reach
    for (NSScreen *s in NSScreen.screens) all = NSUnionRect(all, s.visibleFrame);
    r.origin.x = fmin(fmax(r.origin.x, NSMinX(all) - r.size.width + 120), NSMaxX(all) - 120);
    r.origin.y = fmin(fmax(r.origin.y, NSMinY(all) - fmin(r.size.height, g_solid_high) + 80), NSMaxY(all) - 80);
    [g_main setFrameOrigin:r.origin];
    note_foot();
}
// How far the window goes beyond the free part of the screen that the pointer is on, else of its own screen.
int32_t kayato_window_seen(double *beyond, size_t len) {
    if (!g_main || len < 4) return 1;
    NSPoint p = NSEvent.mouseLocation;
    NSRect w = g_main.frame, room = main_screen().visibleFrame;
    bool on = on_solid(p);
    if (on) for (NSScreen *s in NSScreen.screens) if (NSPointInRect(p, s.frame)) room = s.visibleFrame;
    beyond[0] = fmax(0, NSMinX(room) - NSMinX(w)); beyond[1] = fmax(0, NSMaxY(w) - NSMaxY(room));
    beyond[2] = fmax(0, NSMaxX(w) - NSMaxX(room)); beyond[3] = fmax(0, NSMinY(room) - NSMinY(w));
    return on;
}
// Another window of the app, by its title: brought to the front, asked for its place, put there.
static NSWindow *window_called(const uint8_t *title, size_t len) {
    NSString *t = text(title, len);
    for (NSWindow *w in NSApp.windows) if ([w.title isEqualToString:t]) return w;
    return nil;
}
void kayato_window_raise(const uint8_t *title, size_t len) { [window_called(title, len) makeKeyAndOrderFront:nil]; }
int32_t kayato_window_where(const uint8_t *title, size_t title_len, double *box, size_t len) {
    NSWindow *w = window_called(title, title_len);
    if (!w || !w.visible || len < 4) return 0;
    NSRect r = [w contentRectForFrameRect:w.frame];
    box[0] = r.origin.x; box[1] = r.origin.y; box[2] = r.size.width; box[3] = r.size.height;
    return 1;
}
int32_t kayato_window_lay(const uint8_t *title, size_t title_len, const double *box, size_t len) {
    NSWindow *w = window_called(title, title_len);
    if (!w || len < 4) return 0;
    NSRect r = [w frameRectForContentRect:NSMakeRect(box[0], box[1], fmax(box[2], 260), fmax(box[3], 160))];
    for (NSScreen *s in NSScreen.screens) {
        NSRect i = NSIntersectionRect(r, s.visibleFrame);
        if (i.size.width >= 120 && i.size.height >= 80) { [w setFrame:r display:YES]; return 1; }
    }
    return 1; // that screen is gone: it stays where the system put it
}
void kayato_window_on_top(int32_t on) { g_main.level = on ? NSFloatingWindowLevel : NSNormalWindowLevel; }

// ---- the video window with YouTube's own player (its IFrame interface). The page talks to the app through one
// message handler and the app steers it with the player's own functions. The sound stays in the player: it is neither
// taken nor changed. Links that would leave the player (the YouTube logo, "watch on YouTube") open in the browser.
@interface KayatoWeb : NSObject <NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@end
static NSWindow *g_window;
static WKWebView *g_web;
static KayatoWeb *g_delegate;
static double g_say[8]; // open, ready, state, second, when it was said, length, speed, error
static NSString *g_video, *g_name;
static NSMutableArray<NSString *> *g_todo; // orders for a player that is still being loaded
static NSString *const VIDEO_HOME = @"https://local.kayato.stereo.blood/"; // the app's name as the page's origin, as YouTube asks for

static NSString *const VIDEO_PAGE =
    @"<!DOCTYPE html><html><head><meta charset='utf-8'><meta name='referrer' content='strict-origin-when-cross-origin'>"
    @"<style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#p{position:absolute;inset:0;width:100%;height:100%;border:0}</style></head>"
    @"<body><div id='p'></div><script>"
    @"var P=null,R=false,E=0,F=FIRST;"
    @"function say(){var m={ready:R,err:E};try{if(R){var d=P.getVideoData()||{};m.state=P.getPlayerState();m.time=P.getCurrentTime()||0;m.dur=P.getDuration()||0;m.rate=P.getPlaybackRate()||1;m.id=d.video_id||'';m.title=d.title||''}}catch(e){}"
    @"window.webkit.messageHandlers.kayato.postMessage(m)}"
    @"function onYouTubeIframeAPIReady(){P=new YT.Player('p',{width:'100%',height:'100%',videoId:F.id,"
    @"playerVars:{playsinline:1,rel:0,autoplay:F.play,start:Math.floor(F.from),origin:location.origin,enablejsapi:1},"
    @"events:{onReady:function(){R=true;say()},onStateChange:say,onPlaybackRateChange:say,onError:function(e){E=e.data;say()}}})}"
    @"function show(id,from,play){E=0;var o={videoId:id,startSeconds:from};if(play)P.loadVideoById(o);else P.cueVideoById(o);say()}"
    @"setInterval(say,250);"
    @"</script><script src='https://www.youtube.com/iframe_api'></script></body></html>";

static void video_run(NSString *js) {
    if (!g_web) return;
    if (g_say[1] == 0) { [g_todo addObject:js]; return; }
    [g_web evaluateJavaScript:[NSString stringWithFormat:@"try{%@}catch(e){}", js] completionHandler:nil];
}

@implementation KayatoWeb
- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [g_web.configuration.userContentController removeScriptMessageHandlerForName:@"kayato"];
    [g_web stopLoading];
    [g_web loadHTMLString:@"" baseURL:nil]; // the sound ends with the window
    [g_web removeFromSuperview];
    g_web = nil; g_window = nil; g_todo = nil;
    memset(g_say, 0, sizeof g_say);
}
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m {
    (void)c;
    if (!m.frameInfo.isMainFrame || ![m.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *d = m.body;
    double (^num)(NSString *) = ^double(NSString *k) { id v = d[k]; return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0; };
    NSString *(^word)(NSString *) = ^NSString *(NSString *k) { id v = d[k]; return [v isKindOfClass:NSString.class] ? v : @""; };
    bool ready = num(@"ready") != 0, first = ready && g_say[1] == 0;
    g_say[1] = ready; g_say[2] = ready ? num(@"state") : -1; g_say[3] = num(@"time"); g_say[4] = CACurrentMediaTime();
    g_say[5] = num(@"dur"); g_say[6] = ready ? num(@"rate") : 1; g_say[7] = num(@"err");
    g_video = word(@"id"); g_name = word(@"title");
    if (g_name.length) g_window.title = [g_name stringByAppendingString:@" · PDL-50"];
    if (first) { NSArray *todo = g_todo; g_todo = [NSMutableArray new]; for (NSString *js in todo) video_run(js); }
}
- (WKWebView *)webView:(WKWebView *)v createWebViewWithConfiguration:(WKWebViewConfiguration *)c forNavigationAction:(WKNavigationAction *)a windowFeatures:(WKWindowFeatures *)f {
    (void)v; (void)c; (void)f;
    NSURL *u = a.request.URL;
    if ([u.scheme isEqualToString:@"https"]) [NSWorkspace.sharedWorkspace openURL:u];
    return nil;
}
- (void)webView:(WKWebView *)v decidePolicyForNavigationAction:(WKNavigationAction *)a decisionHandler:(void (^)(WKNavigationActionPolicy))done {
    (void)v;
    NSURL *u = a.request.URL;
    bool home = [u.absoluteString isEqualToString:VIDEO_HOME] || [u.scheme isEqualToString:@"about"];
    if (!a.targetFrame.isMainFrame || home) { done(WKNavigationActionPolicyAllow); return; }
    if ([u.scheme isEqualToString:@"https"]) [NSWorkspace.sharedWorkspace openURL:u];
    done(WKNavigationActionPolicyCancel);
}
@end

int32_t kayato_video_show(const uint8_t *raw, size_t raw_len, double from, int32_t play, const double *box, size_t box_len) {
    @autoreleasepool {
        NSString *id_ = text(raw, raw_len);
        NSCharacterSet *odd = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"].invertedSet;
        if (id_.length != 11 || [id_ rangeOfCharacterFromSet:odd].location != NSNotFound || box_len < 4) return -1;
        if (g_window) {
            g_say[7] = 0;
            video_run([NSString stringWithFormat:@"show('%@',%.2f,%d)", id_, from, play ? 1 : 0]);
            [g_window orderFront:nil];
            return 0;
        }
        bool placed = box[2] >= 100 && box[3] >= 60, there = false;
        NSRect r = placed ? NSMakeRect(box[0], box[1], box[2], box[3]) : NSMakeRect(0, 0, 720, 405);
        for (NSScreen *s in NSScreen.screens) there |= NSIntersectsRect(NSInsetRect(r, 40, 40), s.visibleFrame);
        g_window = [[NSWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
        g_window.releasedWhenClosed = NO;
        g_window.minSize = NSMakeSize(320, 200);
        g_window.title = @"PDL-50 · YouTube";
        if (!placed || !there) [g_window center];
        if (!g_delegate) g_delegate = [KayatoWeb new];
        g_window.delegate = g_delegate;
        g_todo = [NSMutableArray new];
        memset(g_say, 0, sizeof g_say); g_say[0] = 1; g_say[2] = -1; g_say[6] = 1; g_say[4] = CACurrentMediaTime();
        g_video = id_; g_name = @"";
        WKWebViewConfiguration *c = [WKWebViewConfiguration new];
        c.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
        if (@available(macOS 12.3, *)) c.preferences.elementFullscreenEnabled = YES;
        [c.userContentController addScriptMessageHandler:g_delegate name:@"kayato"];
        g_web = [[WKWebView alloc] initWithFrame:g_window.contentView.bounds configuration:c];
        g_web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        g_web.navigationDelegate = g_delegate;
        g_web.UIDelegate = g_delegate;
        [g_window.contentView addSubview:g_web];
        NSString *first = [NSString stringWithFormat:@"{id:'%@',from:%.2f,play:%d}", id_, from, play ? 1 : 0];
        [g_web loadHTMLString:[VIDEO_PAGE stringByReplacingOccurrencesOfString:@"FIRST" withString:first] baseURL:[NSURL URLWithString:VIDEO_HOME]];
        [g_window orderFront:nil];
        return 0;
    }
}
void kayato_video_do(int32_t kind, double x) {
    @autoreleasepool {
        switch (kind) {
            case 0: video_run(@"P.pauseVideo()"); break;
            case 1: video_run(@"P.playVideo()"); break;
            case 2: video_run([NSString stringWithFormat:@"P.seekTo(%.3f,true);say()", x]); break;
            case 3: video_run([NSString stringWithFormat:@"P.setPlaybackRate(%.2f)", x]); break;
            case 4: video_run([NSString stringWithFormat:@"P.setVolume(%d);if(%d&&P.isMuted())P.unMute()", (int)x, (int)x]); break;
            case 5: [g_window close]; break;
        }
    }
}
int32_t kayato_video_news(double *out, size_t out_len, uint8_t *name, size_t name_len) {
    if (out_len < 12) return 0;
    memcpy(out, g_say, sizeof g_say);
    out[4] = CACurrentMediaTime() - g_say[4];
    NSRect r = g_window ? [g_window contentRectForFrameRect:g_window.frame] : NSZeroRect;
    out[8] = r.origin.x; out[9] = r.origin.y; out[10] = r.size.width; out[11] = r.size.height;
    if (!g_window) return 0;
    @autoreleasepool {
        NSData *d = [[NSString stringWithFormat:@"%@\n%@", g_video ?: @"", g_name ?: @""] dataUsingEncoding:NSUTF8StringEncoding];
        if (d.length > name_len) return 0;
        memcpy(name, d.bytes, d.length);
        return (int32_t)d.length;
    }
}
