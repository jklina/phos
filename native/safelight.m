// Events and Photos access for Safelight. READ ONLY towards Photos: nothing here may change the
// library or open files inside its package.
#import <AppKit/AppKit.h>
#import <Photos/Photos.h>
#include <fcntl.h>
#include <os/lock.h>
#include <unistd.h>
#include "safelight.h"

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

int32_t sl_init(void) {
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

uint32_t sl_photos_status(void) {
    if (dev(@"stock")) return SL_AUTHORIZED;
    uint32_t s = (uint32_t)[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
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

void sl_photos_open_settings(void) {
    [NSWorkspace.sharedWorkspace openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"]];
}

// ---- dropped files ----

// Lies behind the whole window, only to notice dragged files. Above Blood's own view it would
// change how Blood draws.
@interface SLDropView : NSView { @public BOOL on; } @end
static NSMutableArray<NSString *> *g_files;

@implementation SLDropView
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSDictionary *)only { return @{NSPasteboardURLReadingFileURLsOnlyKey: @YES}; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)d {
    if (!on || ![d.draggingPasteboard canReadObjectForClasses:@[NSURL.class] options:self.only]) return NSDragOperationNone;
    sl_push_event((sl_event){.kind = SL_EV_DROP, .status = 1});
    return NSDragOperationCopy;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)d { return on ? NSDragOperationCopy : NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)d { sl_push_event((sl_event){.kind = SL_EV_DROP}); }
- (void)draggingEnded:(id<NSDraggingInfo>)d { sl_push_event((sl_event){.kind = SL_EV_DROP}); }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)d {
    NSArray<NSURL *> *urls = [d.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:self.only];
    if (!on || !urls.count) return NO;
    if (!g_files) g_files = [NSMutableArray new];
    for (NSURL *u in urls) if (u.path) [g_files addObject:u.path];
    sl_push_event((sl_event){.kind = SL_EV_FILES, .count = urls.count});
    return YES;
}
@end

extern void *blood_mac_nswindow(uint64_t host);

void sl_drops_allow(uint64_t host, uint32_t allow) {
    static __weak SLDropView *view;
    NSView *all = host ? ((__bridge NSWindow *)blood_mac_nswindow(host)).contentView : nil;
    if (!all) return;
    if (view.superview != all) {
        SLDropView *v = [[SLDropView alloc] initWithFrame:all.bounds];
        v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [v registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
        [all addSubview:v positioned:NSWindowBelow relativeTo:nil];
        view = v;
    }
    SLDropView *now = view;
    now->on = allow != 0;
}

// Drags arrive on the main thread, which also calls this.
uint32_t sl_file_next(uint8_t *out, uint64_t cap, uint64_t *len) {
    if (!g_files.count) return 0;
    const char *s = g_files[0].UTF8String;
    *len = MIN(strlen(s), cap);
    memcpy(out, s, *len);
    [g_files removeObjectAtIndex:0];
    return 1;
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
