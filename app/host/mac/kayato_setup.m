// macOS side of the settings part of kayato_host.h: Core Audio, the keychain and pictures.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <Security/Security.h>
#import <dlfcn.h>
#import <os/lock.h>
#import <stdatomic.h>
#include "../kayato_host.h"

uint64_t kayato_ask(NSURLRequest *q); // kayato_mac.m
uint64_t kayato_answer(NSInteger status, NSData *data);
NSString *kayato_agent(void);
static NSString *text(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }

int32_t kayato_german(void) { return [NSLocale.preferredLanguages.firstObject hasPrefix:@"de"] ? 1 : 0; }

int32_t kayato_picture(const uint8_t *path, size_t path_len, uint32_t max_w, uint32_t max_h, uint8_t *into, size_t into_len, int32_t *size, size_t size_len) {
    @autoreleasepool {
        NSImage *img = [[NSImage alloc] initWithContentsOfFile:text(path, path_len)];
        if (!img || size_len < 2) return 0;
        CGFloat w = 0, h = 0; // in pixels; a drawing without pixels has its size in points
        for (NSImageRep *r in img.representations) { w = MAX(w, r.pixelsWide); h = MAX(h, r.pixelsHigh); }
        bool drawing = w <= 0 || h <= 0 || [img.representations.firstObject isKindOfClass:NSPDFImageRep.class] || ![img.representations.firstObject isKindOfClass:NSBitmapImageRep.class];
        if (w <= 0 || h <= 0) { w = img.size.width; h = img.size.height; }
        if (w <= 0 || h <= 0) return 0;
        CGFloat k = MIN(max_w / w, max_h / h);
        if (!drawing) k = MIN(1, k); // a drawing may grow, a photo not
        size_t pw = MAX(1, (size_t)lround(w * k)), ph = MAX(1, (size_t)lround(h * k));
        if (pw * ph * 4 > into_len) return 0;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        memset(into, 0, pw * ph * 4);
        CGContextRef c = CGBitmapContextCreate(into, pw, ph, 8, pw * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        if (!c) return 0;
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
        NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
        [img drawInRect:NSMakeRect(0, 0, pw, ph) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        CGContextRelease(c);
        for (size_t i = 0; i < pw * ph; i++) { // the caller wants the colours without the cover in them
            uint8_t *p = into + i * 4;
            if (p[3] && p[3] < 255) for (int j = 0; j < 3; j++) p[j] = (uint8_t)MIN(255, p[j] * 255 / p[3]);
        }
        size[0] = (int32_t)pw; size[1] = (int32_t)ph;
        return 1;
    }
}

// ---- devices
static AudioObjectPropertyAddress at(AudioObjectPropertySelector s, AudioObjectPropertyScope scope) { return (AudioObjectPropertyAddress){ s, scope, kAudioObjectPropertyElementMain }; }
static NSString *name_of(AudioObjectID o, AudioObjectPropertySelector s) {
    AudioObjectPropertyAddress a = at(s, kAudioObjectPropertyScopeGlobal);
    CFStringRef v = NULL;
    UInt32 n = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &n, &v) == noErr && v ? CFBridgingRelease(v) : nil;
}
static UInt32 number_of(AudioObjectID o, AudioObjectPropertySelector s) {
    AudioObjectPropertyAddress a = at(s, kAudioObjectPropertyScopeGlobal);
    UInt32 v = 0, n = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &n, &v) == noErr ? v : 0;
}
static double rate_of(AudioObjectID o) {
    AudioObjectPropertyAddress a = at(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    Float64 v = 0;
    UInt32 n = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &n, &v) == noErr ? v : 0;
}
static NSData *list_of(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress a = at(s, scope);
    UInt32 n = 0;
    if (AudioObjectGetPropertyDataSize(o, &a, 0, NULL, &n) != noErr || !n) return nil;
    NSMutableData *d = [NSMutableData dataWithLength:n];
    if (AudioObjectGetPropertyData(o, &a, 0, NULL, &n, d.mutableBytes) != noErr) return nil;
    d.length = n;
    return d;
}
static uint32_t channels(AudioObjectID dev, bool in) {
    NSData *d = list_of(dev, kAudioDevicePropertyStreamConfiguration, in ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput);
    if (!d) return 0;
    const AudioBufferList *l = d.bytes;
    uint32_t n = 0;
    for (UInt32 i = 0; i < l->mNumberBuffers; i++) n += l->mBuffers[i].mNumberChannels;
    return n;
}
#define OURS @"KAYATO Blood"
int64_t kayato_devices(int32_t inputs, uint8_t *into, size_t len) {
    @autoreleasepool {
        NSData *d = list_of(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
        const AudioObjectID *ids = d.bytes;
        AudioObjectID now = number_of(kAudioObjectSystemObject, inputs ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice);
        NSMutableString *out = [NSMutableString string];
        for (NSUInteger i = 0; i < d.length / sizeof *ids; i++) {
            uint32_t ch = channels(ids[i], inputs);
            NSString *uid = name_of(ids[i], kAudioDevicePropertyDeviceUID), *name = name_of(ids[i], kAudioObjectPropertyName);
            // without the system's own hidden helpers
            if (!ch || !uid || !name || [uid hasPrefix:@"CADefaultDeviceAggregate"] || [name isEqualToString:OURS]) continue;
            NSString *clean = [[name componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "];
            [out appendFormat:@"%@\t%@\t%u\t%d\n", uid, clean, ch, ids[i] == now];
        }
        NSData *u = [out dataUsingEncoding:NSUTF8StringEncoding];
        if (u.length > len) return 0;
        memcpy(into, u.bytes, u.length);
        return (int64_t)u.length;
    }
}
static AudioObjectID device_named(NSString *uid) {
    NSData *d = list_of(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    const AudioObjectID *ids = d.bytes;
    for (NSUInteger i = 0; i < d.length / sizeof *ids; i++) if ([name_of(ids[i], kAudioDevicePropertyDeviceUID) isEqualToString:uid]) return ids[i];
    return kAudioObjectUnknown;
}
int32_t kayato_out_default(const uint8_t *uid, size_t uid_len) {
    @autoreleasepool {
        AudioObjectID dev = device_named(text(uid, uid_len));
        if (dev == kAudioObjectUnknown) return -1;
        AudioObjectPropertyAddress a = at(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
        return AudioObjectSetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, sizeof dev, &dev);
    }
}

// ---- second outputs
typedef struct { AudioQueueRef q; AudioQueueBufferRef b[16]; dispatch_semaphore_t free; uint32_t count, next, bytes, filled; bool runs; } Side;
static Side g_side[2];
static os_unfair_lock g_side_lock[2] = { OS_UNFAIR_LOCK_INIT, OS_UNFAIR_LOCK_INIT }; // the sound thread only tries it
static void side_done(void *user, AudioQueueRef q, AudioQueueBufferRef b) { (void)q; (void)b; dispatch_semaphore_signal(((Side *)user)->free); }
int32_t kayato_side_open(uint32_t slot, const uint8_t *uid, size_t uid_len, uint32_t rate, uint32_t frames, uint32_t count) {
    if (slot > 1 || g_side[slot].q || count > 16) return -1;
    @autoreleasepool {
        Side *s = &g_side[slot];
        os_unfair_lock_lock(&g_side_lock[slot]);
        AudioStreamBasicDescription f = {
            .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32,
        };
        s->free = dispatch_semaphore_create(0);
        OSStatus e = AudioQueueNewOutput(&f, side_done, s, NULL, NULL, 0, &s->q);
        if (e) { s->q = NULL; os_unfair_lock_unlock(&g_side_lock[slot]); return e; }
        CFStringRef dev = (__bridge CFStringRef)text(uid, uid_len);
        e = AudioQueueSetProperty(s->q, kAudioQueueProperty_CurrentDevice, &dev, sizeof dev);
        s->bytes = frames * 8; s->count = count; s->next = 0; s->filled = 0; s->runs = false;
        for (uint32_t i = 0; !e && i < count; i++) { e = AudioQueueAllocateBuffer(s->q, s->bytes, &s->b[i]); if (!e) dispatch_semaphore_signal(s->free); }
        os_unfair_lock_unlock(&g_side_lock[slot]);
        if (e) kayato_side_close(slot);
        return e;
    }
}
static void side_push(Side *s, const float *pcm, size_t len) {
    if (!s->q || len * 4 != s->bytes || dispatch_semaphore_wait(s->free, DISPATCH_TIME_NOW)) return;
    AudioQueueBufferRef b = s->b[s->next];
    s->next = (s->next + 1) % s->count;
    memcpy(b->mAudioData, pcm, s->bytes);
    b->mAudioDataByteSize = s->bytes;
    if (AudioQueueEnqueueBuffer(s->q, b, 0, NULL)) return;
    if (!s->runs && ++s->filled >= s->count / 2) { s->runs = true; AudioQueueStart(s->q, NULL); }
}
void kayato_side_push(uint32_t slot, const float *pcm, size_t len) {
    if (slot > 1 || !os_unfair_lock_trylock(&g_side_lock[slot])) return;
    side_push(&g_side[slot], pcm, len);
    os_unfair_lock_unlock(&g_side_lock[slot]);
}
void kayato_side_close(uint32_t slot) {
    if (slot > 1) return;
    os_unfair_lock_lock(&g_side_lock[slot]);
    AudioQueueRef q = g_side[slot].q;
    g_side[slot].q = NULL;
    os_unfair_lock_unlock(&g_side_lock[slot]);
    if (q) AudioQueueDispose(q, true);
}

// ---- sound that comes in. The audio thread writes into a ring, the app's sound thread reads.
#define RING 131072u // floats, a power of two: 1.4 seconds
typedef struct {
    float ring[RING];
    _Atomic uint64_t in, out;
    _Atomic int state;
    double rate;
    AudioDeviceIOProcID proc;
    AudioObjectID dev, tap;
} Feed;
static Feed g_feed[2] = { [0] = { .state = -1 }, [1] = { .state = -1 } };
static dispatch_queue_t feed_queue(void) { // starts and stops one after the other
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("kayato.feed", DISPATCH_QUEUE_SERIAL); });
    return q;
}
static void put(Feed *f, const float *l, const float *r, uint32_t step_l, uint32_t step_r, uint32_t frames) {
    uint64_t w = atomic_load_explicit(&f->in, memory_order_relaxed), done = atomic_load_explicit(&f->out, memory_order_acquire);
    for (uint32_t i = 0; i < frames && w + 2 - done <= RING; i++, w += 2) { f->ring[w % RING] = l[i * step_l]; f->ring[(w + 1) % RING] = r[i * step_r]; }
    atomic_store_explicit(&f->in, w, memory_order_release);
}
static const float *channel(const AudioBufferList *l, uint32_t c, uint32_t *step, uint32_t *frames) {
    for (UInt32 i = 0; i < l->mNumberBuffers; i++) {
        const AudioBuffer *b = &l->mBuffers[i];
        if (c < b->mNumberChannels && b->mData) { *step = b->mNumberChannels; *frames = b->mDataByteSize / 4 / b->mNumberChannels; return (const float *)b->mData + c; }
        c -= MIN(c, b->mNumberChannels);
    }
    return NULL;
}
static void take_two(Feed *f, const AudioBufferList *l, uint32_t a, uint32_t b) {
    uint32_t sa, sb, na, nb;
    const float *pa = channel(l, a, &sa, &na), *pb = channel(l, b, &sb, &nb);
    if (pa && pb) put(f, pa, pb, sa, sb, MIN(na, nb));
}
int32_t kayato_feed_state(uint32_t feed) { return feed > 1 ? -1 : atomic_load(&g_feed[feed].state); }
double kayato_feed_rate(uint32_t feed) { return feed > 1 ? 0 : g_feed[feed].rate; }
int64_t kayato_feed_read(uint32_t feed, float *pcm, size_t len) {
    if (feed > 1) return 0;
    Feed *f = &g_feed[feed];
    uint64_t r = atomic_load_explicit(&f->out, memory_order_relaxed), w = atomic_load_explicit(&f->in, memory_order_acquire);
    size_t n = (size_t)MIN((uint64_t)(len & ~(size_t)1), w - r);
    for (size_t i = 0; i < n; i++) pcm[i] = f->ring[(r + i) % RING];
    atomic_store_explicit(&f->out, r + n, memory_order_release);
    return (int64_t)n;
}
static void feed_end(Feed *f) {
    if (f->proc) { AudioDeviceStop(f->dev, f->proc); AudioDeviceDestroyIOProcID(f->dev, f->proc); }
    f->proc = NULL;
    if (f == &g_feed[0]) {
        if (f->dev) AudioHardwareDestroyAggregateDevice(f->dev);
        if (@available(macOS 14.2, *)) if (f->tap) AudioHardwareDestroyProcessTap(f->tap); // the other apps are heard again at once
    }
    f->dev = f->tap = 0;
}
void kayato_feed_stop(uint32_t feed) {
    if (feed > 1) return;
    Feed *f = &g_feed[feed];
    atomic_store(&f->state, -1);
    dispatch_sync(feed_queue(), ^{ if (atomic_load(&f->state) == -1) feed_end(f); });
}

// The processes that are never taken: this app, which would hear itself, and the web views, whose video sound stays untouched.
static NSArray<NSNumber *> *left_alone(void) {
    NSMutableArray *a = [NSMutableArray array];
    NSData *d = list_of(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal);
    const AudioObjectID *ids = d.bytes;
    for (NSUInteger i = 0; i < d.length / sizeof *ids; i++) {
        NSString *b = name_of(ids[i], kAudioProcessPropertyBundleID);
        if ((pid_t)number_of(ids[i], kAudioProcessPropertyPID) == getpid() || [b hasPrefix:@"com.apple.WebKit"]) [a addObject:@(ids[i])];
    }
    return a;
}
static int apps_begin(Feed *f) API_AVAILABLE(macos(14.2)) {
    NSArray *alone = left_alone();
    if (!alone.count) return 3; // our own sound is not known yet: it would be taken too
    CATapDescription *t = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:alone];
    t.UUID = NSUUID.UUID;
    t.muteBehavior = CATapMuted;
    t.privateTap = YES;
    t.name = OURS;
    AudioObjectID tap = 0;
    if (AudioHardwareCreateProcessTap(t, &tap) != noErr) return 3;
    f->tap = tap;
    NSString *uid = name_of(number_of(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice), kAudioDevicePropertyDeviceUID);
    if (!uid) return 3;
    NSDictionary *d = @{
        @kAudioAggregateDeviceNameKey: OURS, @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString, @kAudioAggregateDeviceMainSubDeviceKey: uid,
        @kAudioAggregateDeviceIsPrivateKey: @YES, @kAudioAggregateDeviceIsStackedKey: @NO, @kAudioAggregateDeviceTapAutoStartKey: @YES,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{ @kAudioSubDeviceUIDKey: uid }],
        @kAudioAggregateDeviceTapListKey: @[@{ @kAudioSubTapDriftCompensationKey: @YES, @kAudioSubTapUIDKey: t.UUID.UUIDString }],
    };
    AudioObjectID dev = 0;
    if (AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)d, &dev) != noErr) return 3;
    f->dev = dev;
    f->rate = rate_of(dev) ?: 48000;
    OSStatus e = AudioDeviceCreateIOProcIDWithBlock(&f->proc, dev, NULL, ^(const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *when, AudioBufferList *out, const AudioTimeStamp *then) {
        (void)now; (void)when; (void)out; (void)then;
        // the inputs of the output device come first (an audio interface has some), the tap's own two channels last
        uint32_t n = 0;
        for (UInt32 i = 0; i < in->mNumberBuffers; i++) n += in->mBuffers[i].mNumberChannels;
        if (n >= 2) take_two(f, in, n - 2, n - 1);
    });
    if (e != noErr || AudioDeviceStart(dev, f->proc) != noErr) return 3;
    return 0;
}
// The permission for other apps' sound is asked through the same call as in Apple's own tools; without it the tap would
// give silence and still mute every app. 0 allowed, 1 denied, else not asked yet.
typedef int (*Preflight)(CFStringRef, CFDictionaryRef);
typedef void (*Request)(CFStringRef, CFDictionaryRef, void (^)(BOOL));
int32_t kayato_apps_start(void) {
    Feed *f = &g_feed[0];
    if (atomic_load(&f->state) >= 0) return atomic_load(&f->state);
    if (@available(macOS 14.2, *)) {
        atomic_store(&f->state, 1);
        void (^begin)(void) = ^{ dispatch_async(feed_queue(), ^{
            if (atomic_load(&f->state) != 1) return; // stopped meanwhile
            atomic_store(&f->out, atomic_load(&f->in));
            int s = apps_begin(f);
            if (s) feed_end(f);
            atomic_store(&f->state, s);
        }); };
        void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW);
        Preflight ask = tcc ? (Preflight)dlsym(tcc, "TCCAccessPreflight") : NULL;
        Request request = tcc ? (Request)dlsym(tcc, "TCCAccessRequest") : NULL;
        int may = ask ? ask(CFSTR("kTCCServiceAudioCapture"), NULL) : 1;
        if (may == 0) begin();
        else if (may == 1 || !request) atomic_store(&f->state, 2);
        else request(CFSTR("kTCCServiceAudioCapture"), NULL, ^(BOOL yes) { if (yes) begin(); else atomic_store(&f->state, 2); });
        return atomic_load(&f->state);
    }
    return 3;
}
int32_t kayato_apps_spotify(void) {
    if (atomic_load(&g_feed[0].state) != 0) return 0;
    @autoreleasepool {
        NSData *d = list_of(kAudioObjectSystemObject, kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal);
        const AudioObjectID *ids = d.bytes;
        for (NSUInteger i = 0; i < d.length / sizeof *ids; i++)
            if ([name_of(ids[i], kAudioProcessPropertyBundleID) hasPrefix:@"com.spotify.client"]) return 1;
        return 0;
    }
}
void kayato_privacy_open(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]]; });
}

int32_t kayato_input_start(const uint8_t *uid, size_t uid_len, uint32_t left, uint32_t right) {
    Feed *f = &g_feed[1];
    if (atomic_load(&f->state) >= 0) return atomic_load(&f->state);
    NSString *u = text(uid, uid_len);
    atomic_store(&f->state, 1);
    void (^begin)(void) = ^{ dispatch_async(feed_queue(), ^{
        if (atomic_load(&f->state) != 1) return;
        atomic_store(&f->out, atomic_load(&f->in));
        AudioObjectID dev = device_named(u);
        uint32_t n = dev ? channels(dev, true) : 0;
        int s = !dev ? 5 : left < 1 || right < 1 || left > n || right > n ? 4 : 0;
        if (!s) {
            f->dev = dev;
            f->rate = rate_of(dev) ?: 48000;
            OSStatus e = AudioDeviceCreateIOProcIDWithBlock(&f->proc, dev, NULL, ^(const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *when, AudioBufferList *out, const AudioTimeStamp *then) {
                (void)now; (void)when; (void)out; (void)then;
                take_two(f, in, left - 1, right - 1);
            });
            if (e != noErr || AudioDeviceStart(dev, f->proc) != noErr) s = 3;
        }
        if (s) feed_end(f);
        atomic_store(&f->state, s);
    }); };
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
        case AVAuthorizationStatusAuthorized: begin(); break;
        case AVAuthorizationStatusNotDetermined: { // the block below holds `begin`, so its lifetime must end before the next label
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL yes) { if (yes) begin(); else atomic_store(&f->state, 2); }];
            break;
        }
        default: atomic_store(&f->state, 2);
    }
    return atomic_load(&f->state);
}

// ---- secrets in the keychain: Home Assistant's token, and the YouTube key
static NSDictionary *token_place(uint32_t which) { return @{ (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService: which == 2 ? @"KAYATO Blood: Discogs" : which ? @"KAYATO Blood: YouTube" : @"KAYATO Blood: Home Assistant", (__bridge id)kSecAttrAccount: which ? @"key" : @"token" }; }
int32_t kayato_token_has(uint32_t which) { // looks without reading, so the keychain asks nothing
    if (getenv("KAYATO_TALL")) return 0; // runs for pictures know nothing of the user
    NSMutableDictionary *q = token_place(which).mutableCopy;
    q[(__bridge id)kSecReturnAttributes] = @YES;
    CFTypeRef r = NULL;
    OSStatus e = SecItemCopyMatching((__bridge CFDictionaryRef)q, &r);
    if (r) CFRelease(r);
    return e == errSecSuccess;
}
int32_t kayato_token_drop(uint32_t which) { return SecItemDelete((__bridge CFDictionaryRef)token_place(which)) == errSecSuccess; }
static NSString *token(uint32_t which) {
    NSMutableDictionary *q = token_place(which).mutableCopy;
    q[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef r = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &r) != errSecSuccess || !r) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(r) encoding:NSUTF8StringEncoding];
}
int32_t kayato_token_ask(uint32_t which, const uint8_t *title, size_t title_len, const uint8_t *what, size_t what_len, const uint8_t *ok, size_t ok_len, const uint8_t *no, size_t no_len) {
    if (!NSThread.isMainThread) return 0;
    @autoreleasepool {
        NSAlert *a = [NSAlert new];
        a.messageText = text(title, title_len);
        a.informativeText = text(what, what_len);
        [a addButtonWithTitle:text(ok, ok_len)];
        [a addButtonWithTitle:text(no, no_len)];
        NSSecureTextField *f = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)];
        a.accessoryView = f;
        a.window.initialFirstResponder = f;
        if ([a runModal] != NSAlertFirstButtonReturn) return 0;
        NSString *t = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSCharacterSet *odd = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"].invertedSet;
        if (t.length < 20 || t.length > 400 || [t rangeOfCharacterFromSet:odd].location != NSNotFound) return -1;
        SecItemDelete((__bridge CFDictionaryRef)token_place(which));
        NSMutableDictionary *q = token_place(which).mutableCopy;
        q[(__bridge id)kSecValueData] = [t dataUsingEncoding:NSUTF8StringEncoding];
        return SecItemAdd((__bridge CFDictionaryRef)q, NULL) == errSecSuccess ? 1 : -2;
    }
}
uint64_t kayato_home_fetch(const uint8_t *method, size_t method_len, const uint8_t *url, size_t url_len, const uint8_t *body, size_t body_len, uint32_t seconds) {
    @autoreleasepool {
        NSURL *u = [NSURL URLWithString:text(url, url_len)];
        NSString *t = token(0);
        if (!t || !([u.scheme isEqualToString:@"http"] || [u.scheme isEqualToString:@"https"]) || u.user || u.password) return 0;
        NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:u];
        q.HTTPMethod = text(method, method_len);
        q.timeoutInterval = seconds;
        [q setValue:[@"Bearer " stringByAppendingString:t] forHTTPHeaderField:@"Authorization"];
        [q setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        if (body_len) q.HTTPBody = [NSData dataWithBytes:body length:body_len];
        return kayato_ask(q);
    }
}
// Where Home Assistant's WebSocket is; nil when the address is no good.
static NSURL *socket_at(const uint8_t *url, size_t url_len) {
    NSURLComponents *u = [NSURLComponents componentsWithString:text(url, url_len)];
    if (!u.host.length || u.user || u.password) return nil;
    if ([u.scheme isEqualToString:@"https"]) u.scheme = @"wss"; else if ([u.scheme isEqualToString:@"http"]) u.scheme = @"ws"; else return nil;
    NSString *under = u.path ?: @"";
    while ([under hasSuffix:@"/"]) under = [under substringToIndex:under.length - 1];
    u.path = [under stringByAppendingString:@"/api/websocket"];
    u.query = nil; u.fragment = nil;
    return u.URL;
}
static NSURLSessionWebSocketTask *socket_to(NSURL *url, NSTimeInterval seconds, NSURLSession **session) {
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.HTTPShouldSetCookies = NO;
    c.timeoutIntervalForRequest = seconds;
    *session = [NSURLSession sessionWithConfiguration:c];
    NSURLSessionWebSocketTask *line = [*session webSocketTaskWithURL:url];
    line.maximumMessageSize = 16 << 20; // a library is longer than the usual megabyte
    return line;
}
// One conversation: Home Assistant asks for the token, takes the command, and gives its result.
@interface KayatoTalk : NSObject
@property NSURLSessionWebSocketTask *line;
@property NSString *key, *what;
@property NSInteger status;
@property NSData *said;
@property dispatch_semaphore_t done;
@end
@implementation KayatoTalk
- (void)say:(NSString *)s {
    [self.line sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:s] completionHandler:^(NSError *e) { if (e) dispatch_semaphore_signal(self.done); }];
}
- (void)listen {
    [self.line receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *m, NSError *e) {
        NSData *d = m.type == NSURLSessionWebSocketMessageTypeString ? [m.string dataUsingEncoding:NSUTF8StringEncoding] : m.data;
        NSDictionary *x = e || !d ? nil : [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
        if (![x isKindOfClass:NSDictionary.class]) { dispatch_semaphore_signal(self.done); return; }
        NSString *type = x[@"type"];
        if ([type isEqual:@"auth_required"]) {
            NSData *auth = [NSJSONSerialization dataWithJSONObject:@{@"type": @"auth", @"access_token": self.key} options:0 error:NULL];
            [self say:[[NSString alloc] initWithData:auth encoding:NSUTF8StringEncoding]];
        } else if ([type isEqual:@"auth_invalid"]) { self.status = 401; dispatch_semaphore_signal(self.done); return; }
        else if ([type isEqual:@"auth_ok"]) [self say:self.what];
        else if ([type isEqual:@"result"] && [x[@"id"] isEqual:@1]) { self.said = d; self.status = 200; dispatch_semaphore_signal(self.done); return; }
        [self listen];
    }];
}
@end
uint64_t kayato_home_say(const uint8_t *url, size_t url_len, const uint8_t *what, size_t what_len, uint32_t seconds) {
    @autoreleasepool {
        NSURL *u = socket_at(url, url_len);
        NSString *t = token(0);
        NSMutableDictionary *x = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:what length:what_len] options:NSJSONReadingMutableContainers error:NULL];
        if (!t || !u || ![x isKindOfClass:NSMutableDictionary.class]) return 0;
        x[@"id"] = @1;
        NSURLSession *session;
        KayatoTalk *k = [KayatoTalk new];
        k.key = t;
        k.what = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:x options:0 error:NULL] encoding:NSUTF8StringEncoding];
        k.done = dispatch_semaphore_create(0);
        k.line = socket_to(u, seconds, &session);
        [k.line resume];
        [k listen];
        bool late = dispatch_semaphore_wait(k.done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)seconds * NSEC_PER_SEC)) != 0;
        NSInteger status = late ? 0 : k.status;
        NSData *said = k.said;
        [k.line cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
        [session finishTasksAndInvalidate];
        return status ? kayato_answer(status, said) : 0;
    }
}

// A line that stays open. Messages come on another thread and wait here until they are taken.
@interface KayatoLine : NSObject
@property NSURLSessionWebSocketTask *line;
@property NSURLSession *session;
@property NSString *key;
@property NSMutableArray<NSData *> *heard;
@property int32_t state;
@end
@implementation KayatoLine
- (void)say:(NSString *)s {
    [self.line sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:s] completionHandler:^(NSError *e) { if (e) [self fell:3]; }];
}
- (void)fell:(int32_t)state { @synchronized (self) { if (self.state < 2) self.state = state; } }
- (void)listen {
    [self.line receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *m, NSError *e) {
        NSData *d = m.type == NSURLSessionWebSocketMessageTypeString ? [m.string dataUsingEncoding:NSUTF8StringEncoding] : m.data;
        if (e || !d) { [self fell:3]; return; }
        int32_t state;
        @synchronized (self) { state = self.state; }
        if (state == 1) {
            // every message tells all: when nobody takes them, the oldest can go
            @synchronized (self) { if (self.heard.count > 400) [self.heard removeObjectAtIndex:0]; [self.heard addObject:d]; }
        } else if (state == 0) {
            NSDictionary *x = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
            NSString *type = [x isKindOfClass:NSDictionary.class] ? x[@"type"] : nil;
            if ([type isEqual:@"auth_required"]) {
                NSData *auth = [NSJSONSerialization dataWithJSONObject:@{@"type": @"auth", @"access_token": self.key} options:0 error:NULL];
                [self say:[[NSString alloc] initWithData:auth encoding:NSUTF8StringEncoding]];
            } else if ([type isEqual:@"auth_invalid"]) { [self fell:2]; return; }
            else if ([type isEqual:@"auth_ok"]) { @synchronized (self) { if (self.state == 0) self.state = 1; } }
        } else return;
        [self listen];
    }];
}
@end
uint64_t kayato_line_open(const uint8_t *url, size_t url_len) {
    @autoreleasepool {
        NSURL *u = socket_at(url, url_len);
        NSString *t = token(0);
        if (!u || !t) return 0;
        KayatoLine *k = [KayatoLine new];
        NSURLSession *session;
        k.key = t;
        k.heard = [NSMutableArray array];
        // between two messages hours may pass; whether the line still lives is asked from above
        k.line = socket_to(u, 86400, &session);
        k.session = session;
        [k.line resume];
        [k listen];
        return (uint64_t)(uintptr_t)CFBridgingRetain(k);
    }
}
int32_t kayato_line_state(uint64_t line) { KayatoLine *k = (__bridge KayatoLine *)(void *)(uintptr_t)line; @synchronized (k) { return k.state; } }
void kayato_line_say(uint64_t line, const uint8_t *what, size_t what_len) { @autoreleasepool { [(__bridge KayatoLine *)(void *)(uintptr_t)line say:text(what, what_len)]; } }
uint64_t kayato_line_hear(uint64_t line) {
    @autoreleasepool {
        KayatoLine *k = (__bridge KayatoLine *)(void *)(uintptr_t)line;
        NSData *d = nil;
        @synchronized (k) { d = k.heard.firstObject; if (d) [k.heard removeObjectAtIndex:0]; }
        return d ? kayato_answer(200, d) : 0;
    }
}
void kayato_line_close(uint64_t line) {
    @autoreleasepool {
        KayatoLine *k = CFBridgingRelease((void *)(uintptr_t)line);
        [k fell:3];
        [k.line cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
        [k.session finishTasksAndInvalidate];
    }
}
uint64_t kayato_discogs_find(const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        NSString *t = token(2);
        NSURL *u = [NSURL URLWithString:[@"https://api.discogs.com/" stringByAppendingString:text(path, path_len)]];
        if (!t || ![u.host isEqualToString:@"api.discogs.com"]) return 0;
        NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:u];
        q.timeoutInterval = 15;
        [q setValue:[@"Discogs token=" stringByAppendingString:t] forHTTPHeaderField:@"Authorization"];
        [q setValue:kayato_agent() forHTTPHeaderField:@"User-Agent"];
        return kayato_ask(q);
    }
}
uint64_t kayato_tube_find(const uint8_t *query, size_t query_len) {
    @autoreleasepool {
        NSString *t = token(1);
        NSURL *u = [NSURL URLWithString:[@"https://www.googleapis.com/youtube/v3/search?part=snippet&type=video&videoEmbeddable=true&maxResults=20&q=" stringByAppendingString:text(query, query_len)]];
        if (!t || !u) return 0;
        NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:u];
        q.timeoutInterval = 10;
        [q setValue:t forHTTPHeaderField:@"X-Goog-Api-Key"]; // not in the address, which others may log
        return kayato_ask(q);
    }
}
