// What the Mac app and the iOS app share: the queue of events, Photos access, and developer options.
#import <Photos/Photos.h>
#import <TargetConditionals.h>
#if TARGET_OS_IOS
#import <UIKit/UIKit.h>
#define BACK UIApplicationDidBecomeActiveNotification
#else
#import <AppKit/AppKit.h>
#define BACK NSApplicationDidBecomeActiveNotification
#endif
#include <fcntl.h>
#include <os/lock.h>
#include <unistd.h>
#include "phos.h"
#import "shared.h"

static int g_pipe[2] = {-1, -1};
static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSValue *> *g_events;

void sl_push_event(sl_event ev) {
    os_unfair_lock_lock(&g_mu);
    [g_events addObject:[NSValue valueWithBytes:&ev objCType:@encode(sl_event)]];
    os_unfair_lock_unlock(&g_mu);
    char b = 1;
    (void)!write(g_pipe[1], &b, 1);  // a full pipe already means a wake is pending
}

int sl_events_open(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_events = [NSMutableArray new];
        if (pipe(g_pipe) != 0) { g_pipe[0] = g_pipe[1] = -1; return; }
        for (int i = 0; i < 2; i++) {
            fcntl(g_pipe[i], F_SETFL, O_NONBLOCK);
            fcntl(g_pipe[i], F_SETFD, FD_CLOEXEC);
        }
    });
    return g_pipe[0];
}

uint32_t sl_next_event(sl_event *out) {
    char buf[64];
    while (read(g_pipe[0], buf, sizeof buf) > 0) {}
    uint32_t got = 0;
    os_unfair_lock_lock(&g_mu);
    if (g_events.count) {
        [g_events[0] getValue:out size:sizeof *out];
        [g_events removeObjectAtIndex:0];
        got = 1;
    }
    os_unfair_lock_unlock(&g_mu);
    return got;
}

static NSString *dev(NSString *key) { return [NSUserDefaults.standardUserDefaults stringForKey:key]; }

static uint32_t access_now(void) {
    return dev(@"stock") ? SL_AUTHORIZED : (uint32_t)[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
}

void sl_access_check(void) { sl_push_event((sl_event){.kind = SL_EV_ACCESS, .status = access_now()}); }

uint32_t sl_photos_status(void) {
    if (dev(@"stock")) return SL_AUTHORIZED;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Access changes in the system’s settings, so look again on coming back from there.
        [NSNotificationCenter.defaultCenter addObserverForName:BACK object:nil queue:nil
            usingBlock:^(NSNotification *n) { sl_access_check(); }];
    });
    uint32_t s = access_now();
    printf("photos access status %u\n", s);
    fflush(stdout);
    return s;
}

void sl_photos_request_access(void) {
    // There is no read-only level; see docs/blood-notes.md.
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s) {
        printf("photos access answered %ld\n", (long)s);
        fflush(stdout);
        sl_push_event((sl_event){.kind = SL_EV_ACCESS, .status = (uint32_t)s});
    }];
}

uint64_t sl_dev_text(uint32_t which, uint8_t *out, uint64_t cap) {
    if (!dev(@"stock")) return 0;  // never save a picture of the user's own photos
    const char *s = dev(@[@"snapshot", @"scene", @"data"][MIN(which, 2u)]).UTF8String;
    uint64_t n = s ? MIN(strlen(s), cap) : 0;
    if (n) memcpy(out, s, n);
    return n;
}

uint32_t sl_is_stock(void) { return dev(@"stock") != nil; }

void sl_log(const uint8_t *line, uint64_t len) {
    printf("%.*s\n", (int)len, line);
    fflush(stdout);
}
