// Names for events, from what a few of their photos show. The model is Apple's and on this Mac; see title/Title.swift.
#import "library.h"
#import "phos.h"
#import "shared.h"
#import <AppKit/AppKit.h>
#import <dlfcn.h>

// About as large as the model looks at pictures.
enum { EDGE = 512 };

static NSString *g_title;

static void done(const char *text, uint32_t how) {
    @autoreleasepool {
        @synchronized (NSApp) { g_title = [NSString stringWithUTF8String:text] ?: @""; }
        sl_push_event((sl_event){.kind = SL_EV_TITLE, .status = how});
    }
}

void sl_title_want(const uint32_t *keys, uint64_t n) {
    static dispatch_queue_t q;
    static void (*ask)(CFArrayRef, void (*)(const char *, uint32_t));
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = sl_queue("phos.title", QOS_CLASS_UTILITY);
        NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Frameworks/libPhosTitle.dylib"];
        void *lib = dlopen(path.fileSystemRepresentation, RTLD_LAZY | RTLD_LOCAL);
        if (lib) *(void **)&ask = dlsym(lib, "phos_title");
    });
    @autoreleasepool {
        NSData *all = [NSData dataWithBytes:keys length:n * sizeof *keys];
        dispatch_async(q, ^{ @autoreleasepool {
            if (!ask) return done("", 0);
            NSMutableArray *pictures = [NSMutableArray new];
            const uint32_t *k = all.bytes;
            for (uint64_t i = 0; i < n; i++) {
                SLItem *it = sl_item(k[i]);
                CGImageRef img = it ? sl_item_picture(it, EDGE) : NULL;
                if (img) [pictures addObject:CFBridgingRelease(img)];
            }
            if (!pictures.count) return done("", 1);
            ask((__bridge CFArrayRef)pictures, done);
        } });
    }
}

uint64_t sl_title_take(uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        NSString *t;
        @synchronized (NSApp) { t = g_title; g_title = nil; }
        NSUInteger used = 0;
        [t getBytes:out maxLength:cap usedLength:&used encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, t.length) remainingRange:NULL];
        return used;
    }
}
