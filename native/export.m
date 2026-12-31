// Exporting: loads originals, shows what the files will look like, and writes them. READ ONLY towards Photos.
#import <ImageIO/ImageIO.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
#include "phos.h"
#import "codecs.h"
#import "shared.h"
#import "library.h"
#import "render.h"

static _Atomic uint32_t g_run;  // the export now wanted; results of older ones are dropped
static _Atomic int32_t g_request = PHInvalidImageRequestID;
static pthread_mutex_t g_writing = PTHREAD_MUTEX_INITIALIZER;  // guards the two below, and each file
static NSString *g_path;
static NSDictionary *g_taken;   // the open photo's capture date, as image properties
static id<NSObject> g_awake;    // keeps the Mac from sleeping or slowing the app; main thread only
static _Atomic uint32_t g_try;  // the preview now wanted

static BOOL live(uint32_t run) { return atomic_load(&g_run) == run; }

static void failed(uint32_t run, uint64_t why) {
    if (live(run)) sl_push_event((sl_event){.kind = SL_EV_EXPORT_FAILED, .status = run, .total = why});
}

// Only the capture date is kept. Everything else, location above all, stays out of the new file.
static NSDictionary *taken(NSDictionary *from, NSDate *date) {
    NSDictionary *had = from[(id)kCGImagePropertyExifDictionary];
    NSMutableDictionary *exif = [NSMutableDictionary new];
    for (id k in @[(id)kCGImagePropertyExifDateTimeOriginal, (id)kCGImagePropertyExifOffsetTimeOriginal,
                   (id)kCGImagePropertyExifSubsecTimeOriginal]) if (had[k]) exif[k] = had[k];
    NSString *when = exif[(id)kCGImagePropertyExifDateTimeOriginal];
    if (!when && date) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"yyyy:MM:dd HH:mm:ss";
        when = [f stringFromDate:date];
        [exif removeAllObjects];
        exif[(id)kCGImagePropertyExifDateTimeOriginal] = when;
    }
    return when ? @{(id)kCGImagePropertyExifDictionary: exif} : @{};
}

static void decode(uint32_t run, SLItem *it, CGImageSourceRef src) {
    uint32_t image = 0;
    sl_loaded got = {0};
    if (src && live(run)) {
        NSDictionary *date = taken(CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), NULL)), it->date);
        pthread_mutex_lock(&g_writing);
        if (live(run)) g_taken = date;
        pthread_mutex_unlock(&g_writing);
        image = sl_image_load(src, MAX_SIDE, &got);
    }
    if (src) CFRelease(src);
    if (image && live(run)) sl_push_event((sl_event){.kind = SL_EV_EXPORT_READY, .status = run, .count = image,
        .total = got.w | (uint64_t)got.h << 16 | (uint64_t)got.smaller << 32});
    else if (image) sl_image_drop(image);
    else failed(run, SL_NO_PICTURE);
}

static NSDictionary *date_now(void) {
    pthread_mutex_lock(&g_writing);
    NSDictionary *date = g_taken;
    pthread_mutex_unlock(&g_writing);
    return date;
}

static void ask(uint32_t run, SLItem *it) {
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.version = PHImageRequestOptionsVersionCurrent;
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.networkAccessAllowed = YES;  // the user is exporting this photo, and it may be only in iCloud
    ro.progressHandler = ^(double p, NSError *e, BOOL *stop, NSDictionary *info) {
        if (!live(run)) { *stop = YES; return; }
        sl_push_event((sl_event){.kind = SL_EV_EXPORT_PROGRESS, .status = run, .count = (uint64_t)(p * 100)});
    };
    PHImageRequestID rid = [PHImageManager.defaultManager requestImageDataAndOrientationForAsset:it->asset options:ro
        resultHandler:^(NSData *data, NSString *uti, CGImagePropertyOrientation o, NSDictionary *info) {
        if (!data) { failed(run, SL_NO_ORIGINAL); return; }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool { decode(run, it, CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL)); }
        });
    }];
    if (live(run)) atomic_store(&g_request, rid);
}

static void give_up(void) {
    atomic_fetch_add(&g_run, 1);
    PHImageRequestID rid = atomic_exchange(&g_request, PHInvalidImageRequestID);
    if (rid != PHInvalidImageRequestID) [PHImageManager.defaultManager cancelImageRequest:rid];
}

// What was drawn last, and how large the files made from it are. Only touched on trying().
static CGImageRef g_drawn;
static NSData *g_drawn_as;  // its size, recipe and curve; both are gone when a run ends, and each has one photo
// The last file of each format, so that going back and forth is quick. Of a large one only its size.
static const uint64_t FILE_KEPT = 64 << 20;
static struct { NSString *name; NSData *file; uint64_t size; } g_made[SL_FORMATS];

static dispatch_queue_t trying(void) {
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{ q = sl_queue("phos.proof", QOS_CLASS_USER_INITIATED); });
    return q;
}

static void forget(void) {
    CGImageRelease(g_drawn);
    g_drawn = NULL;
    g_drawn_as = nil;
    for (int i = 0; i < SL_FORMATS; i++) { g_made[i].name = nil; g_made[i].file = nil; }
}

uint32_t sl_export_open(uint32_t key, uint32_t awake) {
    @autoreleasepool {
        give_up();
        dispatch_async(trying(), ^{ forget(); });
        uint32_t run = atomic_load(&g_run);
        if (awake && !g_awake) g_awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated reason:@"Exporting photos"];
        SLItem *it = sl_item(key);
        if (!it) failed(run, SL_NO_PHOTO);
        else if (!it->path) ask(run, it);
        else dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool { decode(run, it, CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL)); }
        });
        return run;
    }
}

static NSString *const ENDINGS[] = {@"jpg", @"png", @"webp", @"jxl"};

static NSData *file_of(CGImageRef picture, NSDictionary *taken, sl_format f, BOOL (^stopped)(void)) {
    NSDictionary *exif = taken[(id)kCGImagePropertyExifDictionary];
    if (f.kind == SL_WEBP) return sl_webp_of(picture, exif, f.quality, f.lossless, stopped);
    if (f.kind == SL_JXL) return sl_jxl_of(picture, exif, f.quality, f.lossless);
    BOOL png = f.kind == SL_PNG;
    NSMutableData *data = [NSMutableData new];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
        png ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, NULL);
    if (!to) return nil;
    NSMutableDictionary *props = [NSMutableDictionary dictionaryWithDictionary:taken];
    if (!png) props[(id)kCGImageDestinationLossyCompressionQuality] = @(f.quality);
    CGImageDestinationAddImage(to, picture, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(to);
    CFRelease(to);
    return ok ? data : nil;
}

// Creates a file under the first free name, never opening one that exists. Returns 0 or errno.
static int write_new(NSData *data, NSString *dir, NSString *stem, NSString *ext, NSString **path) {
    int fd = -1;
    for (int n = 1; fd < 0; n++) {
        NSString *name = n == 1 ? [NSString stringWithFormat:@"%@.%@", stem, ext] : [NSString stringWithFormat:@"%@ %d.%@", stem, n, ext];
        *path = [dir stringByAppendingPathComponent:name];
        fd = open((*path).fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
        if (fd < 0 && errno != EEXIST && errno != EINTR) return errno;
    }
    int wrong = 0;
    const uint8_t *p = data.bytes;
    for (size_t left = data.length; left && !wrong;) {
        ssize_t n = write(fd, p, MIN(left, (size_t)8 << 20));
        if (n > 0) { p += n; left -= n; } else if (n == 0 || errno != EINTR) wrong = n == 0 ? EIO : errno;
    }
    if (close(fd) != 0 && !wrong) wrong = errno;
    if (wrong) unlink((*path).fileSystemRepresentation);  // the file just made here, incomplete
    return wrong;
}

void sl_export_save(uint32_t run, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                    uint32_t w, uint32_t h, const uint8_t *dir, uint64_t dir_len, const uint8_t *stem, uint64_t stem_len,
                    const sl_format *format) {
    @autoreleasepool {
        sl_format f = *format;
        NSString *folder = sl_text_of(dir, dir_len);
        NSString *name = sl_text_of(stem, stem_len);
        sl_draw_whole(sl_hold(image, r), r, curve, curve_len, w, h, ^BOOL { return !live(run); }, ^(CGImageRef picture, BOOL flat) {
            if (!live(run)) return;
            NSData *data = picture ? file_of(picture, date_now(), f, ^BOOL { return !live(run); }) : nil;
            if (!data) { failed(run, SL_NO_PICTURE); return; }
            pthread_mutex_lock(&g_writing);
            BOOL go = live(run);
            NSString *path;
            int wrong = go ? write_new(data, folder, name, ENDINGS[f.kind], &path) : 0;
            if (go && !wrong) g_path = path;
            pthread_mutex_unlock(&g_writing);
            if (!go) return;
            if (!wrong) { if (live(run)) sl_push_event((sl_event){.kind = SL_EV_EXPORT_SAVED, .status = run, .total = flat}); return; }
            fprintf(stderr, "export: %s\n", strerror(wrong));
            failed(run, wrong == ENOSPC || wrong == EDQUOT ? SL_NO_SPACE : wrong == EACCES || wrong == EPERM || wrong == EROFS
                ? SL_NO_PERMISSION : wrong == ENOENT || wrong == ENOTDIR ? SL_NO_FOLDER : SL_NO_WRITE);
        });
        sl_image_drop(image);
    }
}

// ---- the preview ----

static void tell(uint32_t run, uint32_t turn, uint32_t what, uint32_t image, uint64_t n) {
    sl_push_event((sl_event){.kind = SL_EV_PROOF, .status = run, .count = image, .total = n | (uint64_t)what << 40 | (uint64_t)(turn & 0xffff) << 48});
}

// The chosen format first, as it's the one that is looked at, then how large the others would be, the quick ones first.
static void weigh(uint32_t run, uint32_t turn, sl_format f, BOOL (^stale)(void)) {
    static const uint32_t ORDER[SL_FORMATS] = {SL_JPEG, SL_JXL, SL_PNG, SL_WEBP};
    NSDictionary *date = date_now();
    for (uint32_t i = 0; i <= SL_FORMATS && !stale(); i++) @autoreleasepool {
        uint32_t kind = i ? ORDER[i - 1] : f.kind;
        if (i && kind == f.kind) continue;
        sl_format one = {kind, kind > SL_PNG && f.lossless, f.quality};
        NSString *name = [NSString stringWithFormat:@"%u %.2f", one.lossless, kind == SL_PNG || one.lossless ? 1 : f.quality];
        BOOL known = [g_made[kind].name isEqual:name];
        NSData *file = known ? g_made[kind].file : nil;
        if (!known || (!i && !file)) {
            file = file_of(g_drawn, date, one, stale);
            if (!file) { if (!stale()) tell(run, turn, kind, 0, 0); continue; }
            g_made[kind].name = name;
            g_made[kind].size = file.length;
            g_made[kind].file = file.length <= FILE_KEPT ? file : nil;
        }
        uint32_t image = 0;
        if (!i && !stale()) {
            // Opened again as any app would, so what shows is what the file has.
            CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL);
            image = src ? sl_image_load(src, MAX_SIDE, NULL) : 0;
            if (src) CFRelease(src);
        }
        tell(run, turn, kind, image, g_made[kind].size);
    }
    if (!stale()) tell(run, turn, SL_PROOF_DONE, 0, 0);
}

void sl_export_try(uint32_t run, uint32_t turn, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                   uint32_t w, uint32_t h, const sl_format *format) {
    atomic_store(&g_try, turn);
    sl_format f = *format;
    sl_recipe recipe = *r;
    NSData *steps = [NSData dataWithBytes:curve length:curve_len * sizeof(float)];
    NSMutableData *as = [NSMutableData dataWithBytes:r length:sizeof *r];
    [as appendData:steps];
    [as appendBytes:(uint32_t[]){w, h} length:8];
    SLHeld *held = sl_hold(image, r);
    BOOL (^stale)(void) = ^BOOL { return !live(run) || atomic_load(&g_try) != turn; };
    dispatch_async(trying(), ^{
        if (stale()) return;
        if ([g_drawn_as isEqual:as]) { weigh(run, turn, f, stale); return; }
        // A size being typed changes with every key.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (g_drawn ? 200 : 0) * NSEC_PER_MSEC), trying(), ^{
            if (stale()) return;
            sl_draw_whole(held, &recipe, steps.bytes, curve_len, w, h, stale, ^(CGImageRef picture, BOOL flat) {
                if (stale()) return;
                if (!picture) { tell(run, turn, SL_PROOF_FAILED, 0, 0); return; }
                CGImageRetain(picture);
                dispatch_async(trying(), ^{
                    if (stale()) { CGImageRelease(picture); return; }
                    forget();
                    g_drawn = picture;
                    g_drawn_as = as;
                    tell(run, turn, SL_PROOF_DRAWN, sl_image_adopt(picture), w | (uint64_t)h << 16);
                    weigh(run, turn, f, stale);
                });
            });
        });
    });
}

uint64_t sl_export_path(uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        pthread_mutex_lock(&g_writing);
        const char *s = g_path.fileSystemRepresentation;
        uint64_t n = s ? strlen(s) : 0;
        if (n > cap) n = 0;
        if (n) memcpy(out, s, n);
        pthread_mutex_unlock(&g_writing);
        return n;
    }
}

void sl_export_stop(uint32_t wait) {
    @autoreleasepool {
        give_up();
        dispatch_async(trying(), ^{ forget(); });
        if (g_awake) [NSProcessInfo.processInfo endActivity:g_awake];
        g_awake = nil;
        if (wait) { pthread_mutex_lock(&g_writing); pthread_mutex_unlock(&g_writing); }
    }
}
