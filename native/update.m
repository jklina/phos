// Newer versions of Phos, from its releases on GitHub. Only for the copy scripts/package.sh makes: one built
// from source is signed by someone else, and has more in it. Which version, when and what to say is decided
// in src/update.blood.
#import <AppKit/AppKit.h>
#import <Security/Security.h>
#include <stdatomic.h>
#include <sys/stdio.h>
#include <unistd.h>
#include "phos.h"

static NSString *const RELEASES = @"https://github.com/jklina/phos/releases/";
enum { INFO_MAX = 65536 };

static NSString *g_info = @"";                  // main thread, as is all of the rest
static NSURLSessionDownloadTask *g_task;
static NSURL *g_stage;                          // a folder of ours next to the app, on the same disk
static BOOL g_swapped;
static _Atomic uint32_t g_run;                  // goes up when a download is given up

static void tell(uint32_t status, uint64_t count, uint64_t total) {
    sl_push_event((sl_event){.kind = SL_EV_UPDATE, .status = status, .count = count, .total = total});
}

static NSString *own(NSString *key) {
    id s = [NSBundle.mainBundle objectForInfoDictionaryKey:key];
    return [s isKindOfClass:NSString.class] ? s : @"";
}

// Developer runs with stock photos take releases from where -updates says, or have none.
static NSString *place(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    return [d stringForKey:@"stock"] ? [d stringForKey:@"updates"] : RELEASES;
}

// The team in this app's own signature; nil when it was signed without one.
static NSString *own_team(void) {
    static NSString *team;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SecStaticCodeRef code = NULL;
        CFDictionaryRef about = NULL;
        if (SecStaticCodeCreateWithPath((__bridge CFURLRef)NSBundle.mainBundle.bundleURL, kSecCSDefaultFlags, &code) == errSecSuccess &&
            SecCodeCopySigningInformation(code, kSecCSSigningInformation, &about) == errSecSuccess)
            team = [((__bridge NSDictionary *)about)[(__bridge id)kSecCodeInfoTeamIdentifier] copy];
        if (about) CFRelease(about);
        if (code) CFRelease(code);
    });
    return team;
}

uint32_t sl_update_can(void) {
    @autoreleasepool {
        if (!place() || !own(@"PhosModels").length || !own_team()) return SL_UP_NEVER;
        NSString *app = NSBundle.mainBundle.bundlePath;
        // macOS runs a downloaded app from a hidden read-only copy until it is moved.
        if ([app containsString:@"/AppTranslocation/"] || access(app.stringByDeletingLastPathComponent.fileSystemRepresentation, W_OK) != 0) return SL_UP_NOT_HERE;
        return SL_UP_CAN;
    }
}

uint64_t sl_update_text(uint32_t which, uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
        NSString *s = which == 0 ? own(@"CFBundleShortVersionString") : which == 1 ? own(@"PhosModels") : which == 2 ? g_info
            : [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion];
        NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
        if (d.length > cap) return 0;
        memcpy(out, d.bytes, d.length);
        return d.length;
    }
}

static NSURLSessionConfiguration *plain(void) {
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;  // no cookies, no cache
    c.HTTPAdditionalHeaders = @{@"User-Agent": @"Phos"};   // otherwise it says which macOS this is
    c.timeoutIntervalForRequest = 30;
    return c;
}

void sl_update_look(void) {
    NSURL *u = [NSURL URLWithString:[place() stringByAppendingString:@"latest/download/update.json"]];
    if (!u) { tell(SL_UP_NO_INFO, 0, 0); return; }
    NSURLSession *s = [NSURLSession sessionWithConfiguration:plain()];
    [[s dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        BOOL ok = [r isKindOfClass:NSHTTPURLResponse.class] && ((NSHTTPURLResponse *)r).statusCode == 200 && d.length && d.length <= INFO_MAX;
        NSString *text = ok ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (text) g_info = text;
            tell(text ? SL_UP_INFO : SL_UP_NO_INFO, 0, 0);
        });
    }] resume];
    [s finishTasksAndInvalidate];
}

static BOOL run(NSString *tool, NSArray<NSString *> *args) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:tool];
    t.arguments = args;
    if (![t launchAndReturnError:nil]) return NO;
    [t waitUntilExit];
    return t.terminationStatus == 0;
}

// Whole, unchanged, and signed by the same team as this app, whichever of its certificates that used.
static BOOL trusted(NSURL *app, NSString *team) {
    SecStaticCodeRef code = NULL;
    SecRequirementRef must = NULL;
    NSString *rule = [NSString stringWithFormat:@"identifier \"%@\" and anchor apple generic and certificate leaf[subject.OU] = \"%@\"", NSBundle.mainBundle.bundleIdentifier, team];
    BOOL ok = SecRequirementCreateWithString((__bridge CFStringRef)rule, kSecCSDefaultFlags, &must) == errSecSuccess &&
        SecStaticCodeCreateWithPath((__bridge CFURLRef)app, kSecCSDefaultFlags, &code) == errSecSuccess &&
        SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate, must) == errSecSuccess;
    if (code) CFRelease(code);
    if (must) CFRelease(must);
    return ok;
}

// Unpacks into stage. The small download comes without the models, which are taken from this app; if they
// aren't exactly those the new version was signed with, it isn't trusted.
static BOOL unpack(NSURL *zip, NSURL *stage, NSString *version, NSString *team) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!run(@"/usr/bin/ditto", @[@"-x", @"-k", zip.path, stage.path])) return NO;
    [fm removeItemAtURL:zip error:nil];
    NSURL *app = [stage URLByAppendingPathComponent:@"Phos/Phos.app"], *to = [app URLByAppendingPathComponent:@"Contents/Resources"];
    for (NSURL *u in [fm contentsOfDirectoryAtURL:NSBundle.mainBundle.resourceURL includingPropertiesForKeys:nil options:0 error:nil]) {
        NSURL *here = [to URLByAppendingPathComponent:u.lastPathComponent];
        if ([u.pathExtension isEqualToString:@"mlmodelc"] && ![fm fileExistsAtPath:here.path] && ![fm copyItemAtURL:u toURL:here error:nil]) return NO;
    }
    NSDictionary *about = [NSDictionary dictionaryWithContentsOfURL:[app URLByAppendingPathComponent:@"Contents/Info.plist"] error:nil];
    return [about[@"CFBundleShortVersionString"] isEqual:version] && trusted(app, team);
}

@interface SLFetch : NSObject <NSURLSessionDownloadDelegate> { @public uint32_t run; NSURL *stage; NSString *version, *team; } @end
@implementation SLFetch
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)n totalBytesWritten:(int64_t)done totalBytesExpectedToWrite:(int64_t)all {
    if (run == g_run) tell(SL_UP_GETTING, (uint64_t)MAX(done, 0), (uint64_t)MAX(all, 0));
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)at {
    if (run != g_run) return;
    if (((NSHTTPURLResponse *)t.response).statusCode != 200) { tell(SL_UP_NOT_GOT, 0, 0); return; }
    NSURL *zip = [stage URLByAppendingPathComponent:@"new.zip"];
    BOOL kept = [NSFileManager.defaultManager moveItemAtURL:at toURL:zip error:nil];
    tell(SL_UP_CHECKING, 0, 0);
    BOOL ok = kept && unpack(zip, stage, version, team);
    if (run == g_run) tell(ok ? SL_UP_READY : SL_UP_BAD, 0, 0);
    else [NSFileManager.defaultManager removeItemAtURL:stage error:nil];
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    if (e && run == g_run) tell([e.domain isEqualToString:NSURLErrorDomain] && e.code != NSURLErrorCannotWriteToFile ? SL_UP_NOT_GOT : SL_UP_NO_SPACE, 0, 0);
}
@end

void sl_update_get(const uint8_t *version, uint64_t version_len, const uint8_t *file, uint64_t file_len, uint64_t bytes) {
    @autoreleasepool {
        sl_update_stop();
        NSString *v = [[NSString alloc] initWithBytes:version length:version_len encoding:NSUTF8StringEncoding];
        NSString *f = [[NSString alloc] initWithBytes:file length:file_len encoding:NSUTF8StringEncoding];
        NSURL *u = v && f ? [NSURL URLWithString:[place() stringByAppendingFormat:@"download/v%@/%@", v, f]] : nil;
        NSURL *home = NSBundle.mainBundle.bundleURL;
        if (!u || !own_team()) { tell(SL_UP_NOT_GOT, 0, 0); return; }
        // Room for the download and what is in it.
        NSNumber *room;
        [home getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
        if (room && room.unsignedLongLongValue < bytes * 3) { tell(SL_UP_NO_SPACE, 0, 0); return; }
        g_stage = [NSFileManager.defaultManager URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask appropriateForURL:home create:YES error:nil];
        if (!g_stage) { tell(SL_UP_NO_SPACE, 0, 0); return; }
        SLFetch *me = [SLFetch new];
        me->run = g_run;
        me->stage = g_stage;
        me->version = v;
        me->team = own_team();
        NSURLSession *s = [NSURLSession sessionWithConfiguration:plain() delegate:me delegateQueue:nil];
        g_task = [s downloadTaskWithURL:u];
        [g_task resume];
        [s finishTasksAndInvalidate];
    }
}

void sl_update_stop(void) {
    if (g_swapped) return;
    g_run++;
    [g_task cancel];
    g_task = nil;
    if (g_stage) [NSFileManager.defaultManager removeItemAtURL:g_stage error:nil];
    g_stage = nil;
}

uint32_t sl_update_swap(void) {
    @autoreleasepool {
        if (!g_stage || g_swapped) return 0;
        NSString *app = NSBundle.mainBundle.bundlePath, *new = [g_stage URLByAppendingPathComponent:@"Phos/Phos.app"].path;
        // Both change places in one step, so there is a whole app at any time.
        if (renamex_np(new.fileSystemRepresentation, app.fileSystemRepresentation, RENAME_SWAP) != 0) return 0;
        // Waits for this one to have saved and quit, removes it, and opens the new one.
        NSTask *t = [NSTask new];
        t.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
        NSArray *own_args = NSProcessInfo.processInfo.arguments;
        t.arguments = [@[@"-c", @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; rm -rf \"$2\"; app=$3; shift 3; [ $# = 0 ] && exec open -n \"$app\"; exec open -n \"$app\" --args \"$@\"",
            @"phos-update", @(getpid()).stringValue, g_stage.path, app]
            arrayByAddingObjectsFromArray:[own_args subarrayWithRange:NSMakeRange(1, own_args.count - 1)]];
        if (![t launchAndReturnError:nil]) {
            renamex_np(new.fileSystemRepresentation, app.fileSystemRepresentation, RENAME_SWAP);
            return 0;
        }
        g_swapped = YES;
        return 1;
    }
}
