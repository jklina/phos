// Exporting: loads originals, shows what the files will look like, and writes them. READ ONLY towards Photos.
#import <ImageIO/ImageIO.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
#include "phos.h"
#import "codecs.h"
#import "marks.h"
#import "shared.h"
#import "library.h"
#import "render.h"

static _Atomic uint32_t g_run;  // the export now wanted; results of older ones are dropped
static _Atomic int32_t g_request = PHInvalidImageRequestID;
static pthread_mutex_t g_writing = PTHREAD_MUTEX_INITIALIZER;  // guards the six below, and each file
static NSString *g_path;
static NSDictionary *g_taken;   // the open photo's capture date, as image properties
static NSDictionary *g_place;   // and where it was taken, which only goes into a file when g_placed says so
static NSString *g_copyright;   // of sl_export_about
static BOOL g_placed;
static SLFinish *g_finish;      // of sl_export_finish
static id<NSObject> g_awake;    // keeps the Mac from sleeping or slowing the app; main thread only
static _Atomic uint32_t g_try;  // the preview now wanted

static BOOL live(uint32_t run) { return atomic_load(&g_run) == run; }

static void failed(uint32_t run, uint64_t why) {
    if (live(run)) sl_push_event((sl_event){.kind = SL_EV_EXPORT_FAILED, .status = run, .total = why});
}

// Only the capture date is kept. Everything else, location above all, stays out of the new file unless the user wants it in.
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

// Where Photos says it was taken, not what the file says: the user may have corrected or removed that in Photos.
static NSDictionary *place(SLItem *it) {
    if (!it->lat && !it->lon) return nil;
    return @{(id)kCGImagePropertyGPSLatitude: @(abs(it->lat) / 1e5), (id)kCGImagePropertyGPSLatitudeRef: it->lat < 0 ? @"S" : @"N",
             (id)kCGImagePropertyGPSLongitude: @(abs(it->lon) / 1e5), (id)kCGImagePropertyGPSLongitudeRef: it->lon < 0 ? @"W" : @"E"};
}

static void decode(uint32_t run, SLItem *it, NSData *file) {
    CGImageSourceRef src = file ? CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL) : NULL;
    uint32_t image = 0;
    sl_loaded got = {0};
    if (src && live(run)) {
        NSDictionary *date = taken(CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), NULL)), it->date);
        pthread_mutex_lock(&g_writing);
        if (live(run)) { g_taken = date; g_place = place(it); }
        pthread_mutex_unlock(&g_writing);
        image = sl_image_load(file, MAX_SIDE, NO, &got);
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

// What goes into a file besides the picture.
static NSDictionary *about_now(void) {
    pthread_mutex_lock(&g_writing);
    NSMutableDictionary *about = [NSMutableDictionary dictionaryWithDictionary:g_taken ?: @{}];
    if (g_copyright.length) about[(id)kCGImagePropertyTIFFDictionary] = @{(id)kCGImagePropertyTIFFCopyright: g_copyright};
    if (g_placed && g_place) about[(id)kCGImagePropertyGPSDictionary] = g_place;
    pthread_mutex_unlock(&g_writing);
    return about;
}

void sl_export_about(const uint8_t *copyright, uint64_t len, uint32_t with_place) {
    @autoreleasepool {
        NSString *text = sl_text_of(copyright, len);
        pthread_mutex_lock(&g_writing);
        g_copyright = text;
        g_placed = with_place == 1;
        pthread_mutex_unlock(&g_writing);
    }
}

void sl_export_finish(const sl_finish *how, const uint8_t *text, uint64_t len) {
    @autoreleasepool {
        SLFinish *f = how->w ? [SLFinish new] : nil;
        if (f) { f->how = *how; f->text = sl_text_of(text, len); }
        pthread_mutex_lock(&g_writing);
        g_finish = f;
        pthread_mutex_unlock(&g_writing);
    }
}

static SLFinish *finish_now(void) {
    pthread_mutex_lock(&g_writing);
    SLFinish *f = g_finish;
    pthread_mutex_unlock(&g_writing);
    return f;
}

static void ask(uint32_t run, SLItem *it) {
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.version = sl_item_version(it);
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
            @autoreleasepool { decode(run, it, data); }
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
static CGImageRef g_drawn, g_stops;
static NSData *g_drawn_as;  // its size, recipe and curve; both are gone when a run ends, and each has one photo
// The same with its frame and watermark, what those were, and where the watermark was to be found.
static CGImageRef g_shown, g_shown_stops;
static NSData *g_shown_as;
// The last file of each format, so that going back and forth is quick. Of a large one only its size.
static const uint64_t FILE_KEPT = 64 << 20;
static struct { NSString *name; NSData *file; uint64_t size; } g_made[SL_FORMATS];

static dispatch_queue_t trying(void) {
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{ q = sl_queue("phos.proof", QOS_CLASS_USER_INITIATED); });
    return q;
}

static void forget_shown(void) {
    CGImageRelease(g_shown);
    CGImageRelease(g_shown_stops);
    g_shown = g_shown_stops = NULL;
    g_shown_as = nil;
    for (int i = 0; i < SL_FORMATS; i++) { g_made[i].name = nil; g_made[i].file = nil; }
}

static void forget(void) {
    CGImageRelease(g_drawn);
    CGImageRelease(g_stops);
    g_drawn = g_stops = NULL;
    g_drawn_as = nil;
    forget_shown();
}

uint32_t sl_export_file(const uint8_t *path, uint64_t len, int32_t lat, int32_t lon) {
    @autoreleasepool {
        give_up();
        uint32_t run = atomic_load(&g_run);
        SLItem *it = [SLItem new];
        it->path = sl_text_of(path, len);
        it->lat = lat;
        it->lon = lon;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ @autoreleasepool { decode(run, it, sl_item_file(it)); } });
        return run;
    }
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
            @autoreleasepool { decode(run, it, sl_item_file(it)); }
        });
        return run;
    }
}

static NSString *const ENDINGS[] = {@"jpg", @"png", @"webp", @"jxl", @"heic", @"tiff"};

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
        NSDictionary *about = about_now();
        SLFinish *finish = finish_now();
        sl_draw_whole(sl_hold(image, r), r, curve, curve_len, w, h, f.kind == SL_JPEG && f.hdr, ^BOOL { return !live(run); }, ^(CGImageRef picture, CGImageRef stops, BOOL flat) {
            if (!live(run)) return;
            CGImageRef whole = NULL, light = NULL;
            uint32_t wrong_mark = picture ? sl_finished(finish, picture, stops, YES, &whole, &light, NULL) : 0;
            NSData *data = whole && !wrong_mark ? sl_file_of(whole, light, about, f) : nil;
            CGImageRelease(whole);
            CGImageRelease(light);
            if (!data) { failed(run, wrong_mark ? SL_NO_MARK : SL_NO_PICTURE); return; }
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
    static const uint32_t ORDER[SL_FORMATS] = {SL_JPEG, SL_JXL, SL_PNG, SL_WEBP, SL_HEIF, SL_TIFF};
    NSDictionary *date = date_now();
    for (uint32_t i = 0; i <= SL_FORMATS && !stale(); i++) @autoreleasepool {
        uint32_t kind = i ? ORDER[i - 1] : f.kind;
        if (i && kind == f.kind) continue;
        sl_format one = {kind, (kind == SL_WEBP || kind == SL_JXL) && f.lossless, f.quality, kind == SL_JPEG && g_shown_stops && f.hdr};
        NSString *name = [NSString stringWithFormat:@"%u %u %.2f", one.hdr, one.lossless, kind == SL_PNG || kind == SL_TIFF || one.lossless ? 1 : f.quality];
        BOOL known = [g_made[kind].name isEqual:name];
        NSData *file = known ? g_made[kind].file : nil;
        if (!known || (!i && !file)) {
            file = sl_file_of(g_shown, g_shown_stops, date, one);
            if (!file) { if (!stale()) tell(run, turn, kind, 0, 0); continue; }
            g_made[kind].name = name;
            g_made[kind].size = file.length;
            g_made[kind].file = file.length <= FILE_KEPT ? file : nil;
        }
        uint32_t image = 0;
        if (!i && !stale()) {
            // Opened again as any app would, so what shows is what the file has.
            image = sl_image_load(file, MAX_SIDE, YES, NULL);
        }
        tell(run, turn, kind, image, g_made[kind].size);
    }
    if (!stale()) tell(run, turn, SL_PROOF_DONE, 0, 0);
}

// Puts the frame and watermark on what was drawn, unless that was done last, and goes on to the files.
static void show(uint32_t run, uint32_t turn, SLFinish *finish, sl_format f, BOOL (^stale)(void)) {
    NSMutableData *as = [NSMutableData dataWithBytes:finish ? &finish->how : &(sl_finish){0} length:sizeof(sl_finish)];
    if (finish) [as appendData:[finish->text dataUsingEncoding:NSUTF8StringEncoding]];
    if (finish && finish->how.mark == 2) [as appendData:sl_mark_stamp(finish->text)];
    if (![g_shown_as isEqual:as]) {
        forget_shown();
        uint32_t mark[2] = {0};
        uint32_t wrong = sl_finished(finish, g_drawn, g_stops, NO, &g_shown, &g_shown_stops, mark);
        if (!g_shown) { tell(run, turn, SL_PROOF_FAILED, 0, 0); return; }
        g_shown_as = as;
        tell(run, turn, wrong ? SL_PROOF_NO_MARK : SL_PROOF_MARK, 0, wrong ?: mark[0] | (uint64_t)mark[1] << 16);
        tell(run, turn, SL_PROOF_DRAWN, sl_image_adopt(g_shown), CGImageGetWidth(g_shown) | (uint64_t)CGImageGetHeight(g_shown) << 16);
    }
    weigh(run, turn, f, stale);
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
    SLFinish *finish = finish_now();
    BOOL (^stale)(void) = ^BOOL { return !live(run) || atomic_load(&g_try) != turn; };
    dispatch_async(trying(), ^{
        if (stale()) return;
        if ([g_drawn_as isEqual:as]) { show(run, turn, finish, f, stale); return; }
        // A size being typed changes with every key.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (g_drawn ? 200 : 0) * NSEC_PER_MSEC), trying(), ^{
            if (stale()) return;
            sl_draw_whole(held, &recipe, steps.bytes, curve_len, w, h, YES, stale, ^(CGImageRef picture, CGImageRef stops, BOOL flat) {
                if (stale()) return;
                if (!picture) { tell(run, turn, SL_PROOF_FAILED, 0, 0); return; }
                CGImageRetain(picture);
                CGImageRetain(stops);
                dispatch_async(trying(), ^{
                    if (stale()) { CGImageRelease(picture); CGImageRelease(stops); return; }
                    forget();
                    g_drawn = picture;
                    g_stops = stops;
                    g_drawn_as = as;
                    uint32_t colors[5];
                    sl_colors(picture, colors);
                    for (uint32_t i = 0; i < 5; i++) tell(run, turn, SL_PROOF_COLOR + i, 0, colors[i]);
                    show(run, turn, finish, f, stale);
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
