// Checks on a Mac how the app talks to Home Assistant: signing in, a command, an answer of several megabytes, a refused
// token, silence. Beside it runs tools/home_check.py. It needs the place of the access token in the keychain, and does
// nothing when one is stored there.
//   python3 tools/home_check.py 8199 &
//   clang -O2 -fobjc-arc -fmodules -I app/host -o home_check tools/home_check.m app/host/mac/kayato_mac.m ... (see mac.yml)
//   ./home_check http://127.0.0.1:8199/under/
#include "../app/host/mac/kayato_setup.m"

static bool store(const char *t) {
    SecItemDelete((__bridge CFDictionaryRef)token_place(0));
    NSMutableDictionary *q = token_place(0).mutableCopy;
    q[(__bridge id)kSecValueData] = [NSData dataWithBytes:t length:strlen(t)];
    return SecItemAdd((__bridge CFDictionaryRef)q, NULL) == errSecSuccess;
}
static NSData *say(const char *url, const char *what, uint32_t secs, int *status) {
    uint64_t r = kayato_home_say((const uint8_t *)url, strlen(url), (const uint8_t *)what, strlen(what), secs);
    NSMutableData *all = [NSMutableData data];
    *status = r ? kayato_fetch_status(r) : 0;
    if (!r) return all;
    uint8_t part[8192];
    for (int64_t n; (n = kayato_fetch_read(r, part, sizeof part)) > 0;) [all appendBytes:part length:(NSUInteger)n];
    kayato_fetch_close(r);
    return all;
}
static int bad;
static void check(const char *what, bool good) { printf("%s  %s\n", good ? "ok  " : "FAIL", what); if (!good) bad = 1; }
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2 || kayato_token_has(0)) { puts("no address, or a token is stored already"); return 2; }
        int status;
        say(argv[1], "{\"type\":\"kayato/sync\"}", 5, &status);
        check("without a token nobody is asked", status == 0);
        check("token stored", store("a-token-for-checks-only"));
        NSData *d = say(argv[1], "{\"type\":\"kayato/sync\",\"v\":1}", 10, &status);
        NSDictionary *x = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
        check("the result comes back whole", status == 200 && d.length > 3000000 && [x[@"result"][@"asked"] isEqual:(@{@"type": @"kayato/sync", @"v": @1, @"id": @1})]);
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
        say(argv[1], "{\"type\":\"silence\"}", 2, &status);
        check("silence ends after its time", status == 0 && CFAbsoluteTimeGetCurrent() - t < 4);
        say("http://127.0.0.1:1", "{\"type\":\"x\"}", 5, &status);
        check("nobody there", status == 0);
        store("another-token-that-is-wrong");
        say(argv[1], "{\"type\":\"x\"}", 5, &status);
        check("a wrong token is refused", status == 401);
        kayato_token_drop(0);
        check("token gone again", !kayato_token_has(0));
    }
    return bad;
}
