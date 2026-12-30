// The photo list, albums, names and thumbnails. READ ONLY towards Photos, like safelight.m.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <Photos/Photos.h>
#include <mach/mach.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "safelight.h"

@interface SLItem : NSObject {
@public
    uint32_t key;
    PHAsset *asset;
    NSString *lid;          // localIdentifier
    NSString *path, *name;  // only for the developer stock library
    NSDate *date;
    uint32_t w, h;
    BOOL favorite;
}
@end
@implementation SLItem
@end

@interface SLAlbum : NSObject {
@public
    uint32_t aid;
    NSString *title;
    NSData *keys;
}
@end
@implementation SLAlbum
@end

@interface SLThumb : NSObject {
@public
    sl_thumb t;
    NSMutableData *px;
}
@end
@implementation SLThumb
@end

static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSArray<SLItem *> *g_items = nil;                     // newest snapshot, oldest first
static NSMutableDictionary<NSNumber *, SLItem *> *g_by_key;
static NSMutableDictionary<NSString *, NSNumber *> *g_key_of;    // localIdentifier -> key
static NSMutableDictionary<NSString *, NSNumber *> *g_album_id;  // localIdentifier -> id
static NSArray<SLAlbum *> *g_albums;
static NSMutableDictionary<NSNumber *, NSString *> *g_names;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_requests;
static NSMutableArray<SLThumb *> *g_thumbs;
static NSString *g_info[2];
static NSMutableArray<NSNumber *> *g_fresh;  // keys whose names were read this run
static dispatch_queue_t g_lib_q, g_pix_q;

#define LOCKED(...) do { os_unfair_lock_lock(&g_mu); __VA_ARGS__; os_unfair_lock_unlock(&g_mu); } while (0)

static void setup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_by_key = [NSMutableDictionary new];
        g_key_of = [NSMutableDictionary new];
        g_album_id = [NSMutableDictionary new];
        g_names = [NSMutableDictionary new];
        g_fresh = [NSMutableArray new];
        g_requests = [NSMutableDictionary new];
        g_thumbs = [NSMutableArray new];
        g_lib_q = dispatch_queue_create("safelight.library", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        g_pix_q = dispatch_queue_create("safelight.pixels", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0));
    });
}

// ---- snapshots ----

static PHFetchResult<PHAsset *> *g_all;
static PHFetchResult<PHAssetCollection *> *g_colls;
static NSArray<PHFetchResult<PHAsset *> *> *g_members;

static uint32_t id_for(NSMutableDictionary<NSString *, NSNumber *> *d, NSString *lid) {
    NSNumber *n;
    LOCKED(n = d[lid]; if (!n) { n = @(d.count + 1); d[lid] = n; });
    return n.unsignedIntValue;
}

static PHFetchOptions *images_by_date(void) {
    PHFetchOptions *fo = [PHFetchOptions new];
    fo.predicate = [NSPredicate predicateWithFormat:@"mediaType == %d", PHAssetMediaTypeImage];
    fo.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:YES]];
    return fo;
}

// Runs on g_lib_q, the only place that writes the snapshot and the id tables.
static void read_library(void) {
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    __block CFAbsoluteTime told = t0;
    g_all = [PHAsset fetchAssetsWithOptions:images_by_date()];
    g_colls = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum
                                                       subtype:PHAssetCollectionSubtypeAny options:nil];
    NSMutableArray<SLItem *> *items = [NSMutableArray arrayWithCapacity:g_all.count];
    NSMutableDictionary<NSNumber *, SLItem *> *by = [NSMutableDictionary dictionaryWithCapacity:g_all.count];
    [g_all enumerateObjectsUsingBlock:^(PHAsset *a, NSUInteger i, BOOL *stop) {
        SLItem *it = [SLItem new];
        it->lid = a.localIdentifier;
        it->key = id_for(g_key_of, it->lid);
        it->asset = a;
        it->date = a.creationDate;
        it->w = (uint32_t)a.pixelWidth;
        it->h = (uint32_t)a.pixelHeight;
        it->favorite = a.favorite;
        [items addObject:it];
        by[@(it->key)] = it;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - t0 > 0.5 && now - told > 0.05) {  // the Reading screen is skipped under half a second
            told = now;
            sl_push_event((sl_event){.kind = SL_EV_READING, .status = (uint32_t)g_colls.count,
                                     .count = items.count, .total = g_all.count});
        }
    }];
    double photos_ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000;

    NSMutableArray<SLAlbum *> *albums = [NSMutableArray new];
    NSMutableArray *members = [NSMutableArray new];
    for (PHAssetCollection *c in g_colls) {
        PHFetchResult<PHAsset *> *in = [PHAsset fetchAssetsInAssetCollection:c options:images_by_date()];
        [members addObject:in];
        NSMutableData *keys = [NSMutableData dataWithCapacity:in.count * 4];
        for (PHAsset *a in in) {
            NSNumber *k;
            LOCKED(k = g_key_of[a.localIdentifier]);
            if (k) { uint32_t v = k.unsignedIntValue; [keys appendBytes:&v length:4]; }
        }
        SLAlbum *al = [SLAlbum new];
        al->aid = id_for(g_album_id, c.localIdentifier);
        al->title = c.localizedTitle ?: @"Untitled";
        al->keys = keys;
        [albums addObject:al];
    }
    [albums sortUsingComparator:^(SLAlbum *a, SLAlbum *b) { return [a->title localizedStandardCompare:b->title]; }];
    g_members = members;
    LOCKED(g_items = items; g_by_key = by; g_albums = albums);
    printf("library: %lu photos in %.0f ms, %lu albums, %.0f ms in all\n", items.count, photos_ms, albums.count,
           (CFAbsoluteTimeGetCurrent() - t0) * 1000);
    fflush(stdout);
    sl_push_event((sl_event){.kind = SL_EV_LIBRARY, .count = items.count});
}

@interface SLWatch : NSObject <PHPhotoLibraryChangeObserver>
@end
@implementation SLWatch
- (void)photoLibraryDidChange:(PHChange *)c {
    dispatch_async(g_lib_q, ^{
        static _Atomic bool waiting;
        BOOL hit = [c changeDetailsForFetchResult:g_all] || [c changeDetailsForFetchResult:g_colls];
        for (PHFetchResult *m in g_members) { if (hit) break; hit = [c changeDetailsForFetchResult:m] != nil; }
        if (!hit || atomic_exchange(&waiting, true)) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), g_lib_q, ^{
            atomic_store(&waiting, false);
            read_library();
        });
    });
}
@end

// Developer library: a file with "path <tab> yyyy-mm-dd <tab> favorite 0/1 <tab> name" lines, repeated
// up to -stock-count photos. It never touches Photos.
static BOOL read_stock(void) {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSString *list = [ud stringForKey:@"stock"];
    if (!list) return NO;
    NSString *text = [NSString stringWithContentsOfFile:list encoding:NSUTF8StringEncoding error:nil];
    NSMutableArray<SLItem *> *base = [NSMutableArray new];
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyy-MM-dd";
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *f = [line componentsSeparatedByString:@"\t"];
        if (f.count < 4) continue;
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:f[0]], NULL);
        if (!src) continue;
        NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
        CFRelease(src);
        SLItem *it = [SLItem new];
        it->path = f[0];
        it->date = [df dateFromString:f[1]];
        it->favorite = f[2].boolValue;
        it->name = f[3];
        it->w = [p[(id)kCGImagePropertyPixelWidth] unsignedIntValue];
        it->h = [p[(id)kCGImagePropertyPixelHeight] unsignedIntValue];
        [base addObject:it];
    }
    if (!base.count) return NO;
    [base sortUsingComparator:^(SLItem *a, SLItem *b) { return [a->date compare:b->date]; }];
    NSUInteger n = MAX((NSUInteger)[ud integerForKey:@"stock-count"], base.count);
    NSMutableArray<SLItem *> *items = [NSMutableArray arrayWithCapacity:n];
    NSMutableDictionary *by = [NSMutableDictionary dictionaryWithCapacity:n];
    for (NSUInteger i = 0; i < n; i++) {
        SLItem *b = base[i % base.count], *it = [SLItem new];
        it->path = b->path; it->date = b->date; it->favorite = b->favorite; it->name = b->name;
        it->w = b->w; it->h = b->h;
        it->lid = [NSString stringWithFormat:@"stock/%lu", i];
        it->key = id_for(g_key_of, it->lid);
        [items addObject:it];
        by[@(it->key)] = it;
    }
    NSMutableArray<SLAlbum *> *albums = [NSMutableArray new];
    for (NSString *t in @[@"Around home", @"Cities", @"Coast", @"Mountains and trails"]) {
        SLAlbum *al = [SLAlbum new];
        al->aid = (uint32_t)albums.count + 1;
        al->title = t;
        NSMutableData *keys = [NSMutableData new];
        for (uint32_t k = al->aid; k <= base.count; k += 4) [keys appendBytes:&k length:4];
        al->keys = keys;
        [albums addObject:al];
    }
    LOCKED(g_items = items; g_by_key = by; g_albums = albums);
    sl_push_event((sl_event){.kind = SL_EV_LIBRARY, .count = n});
    return YES;
}

void sl_library_open(void) {
    setup();
    dispatch_async(g_lib_q, ^{
        static SLWatch *watch;
        if (read_stock()) return;
        if (!watch) {
            watch = [SLWatch new];
            [PHPhotoLibrary.sharedPhotoLibrary registerChangeObserver:watch];
        }
        read_library();
    });
}

uint64_t sl_library_copy(sl_asset *out, uint64_t cap) {
    setup();
    NSArray<SLItem *> *items;
    LOCKED(items = g_items);
    uint64_t i = 0;
    for (SLItem *it in items) {
        if (i >= cap) break;
        out[i++] = (sl_asset){it->key, it->w, it->h, it->favorite};
    }
    return items.count;
}

static uint64_t copy_text(NSString *s, uint8_t *out, uint64_t cap) {
    if (!s) return 0;
    NSUInteger used = 0;  // stops at a whole character when it does not fit
    [s getBytes:out maxLength:cap usedLength:&used encoding:NSUTF8StringEncoding options:0
          range:NSMakeRange(0, s.length) remainingRange:NULL];
    return used;
}

uint32_t sl_album_count(void) {
    uint32_t n;
    LOCKED(n = (uint32_t)g_albums.count);
    return n;
}

static SLAlbum *album_at(uint32_t ix) {
    SLAlbum *a;
    LOCKED(a = ix < g_albums.count ? g_albums[ix] : nil);
    return a;
}

uint32_t sl_album_get(uint32_t ix, sl_album *out, uint8_t *title, uint64_t cap) {
    SLAlbum *a = album_at(ix);
    if (!a) return 0;
    *out = (sl_album){a->aid, (uint32_t)(a->keys.length / 4), (uint32_t)copy_text(a->title, title, cap)};
    return 1;
}

uint64_t sl_album_keys(uint32_t ix, uint32_t *out, uint64_t cap) {
    SLAlbum *a = album_at(ix);
    uint64_t n = a ? MIN(a->keys.length / 4, cap) : 0;
    if (n) memcpy(out, a->keys.bytes, n * 4);
    return n;
}

// ---- names and dates ----

static SLItem *item_for(uint32_t key) {
    SLItem *it;
    LOCKED(it = g_by_key[@(key)]);
    return it;
}

static NSString *name_of(SLItem *it) {
    NSString *n;
    LOCKED(n = g_names[@(it->key)]);
    if (n) return n;
    if (it->name) n = it->name;
    else for (PHAssetResource *r in [PHAssetResource assetResourcesForAsset:it->asset]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // its replacement needs macOS 27
        if (!n || r.type == PHAssetResourceTypePhoto) n = r.originalFilename;
#pragma clang diagnostic pop
        if (r.type == PHAssetResourceTypePhoto) break;
    }
    n = n ?: @"Untitled";
    LOCKED(if (!g_names[@(it->key)]) { g_names[@(it->key)] = n; [g_fresh addObject:@(it->key)]; });
    return n;
}

void sl_info_request(uint32_t key) {
    setup();
    // One at a time, skipping all but the newest, so quick selection changes end on the right photo.
    static dispatch_once_t once;
    static dispatch_queue_t q;
    static _Atomic uint32_t newest;
    dispatch_once(&once, ^{ q = dispatch_queue_create("safelight.info", DISPATCH_QUEUE_SERIAL); });
    atomic_store(&newest, key);
    dispatch_async(q, ^{
        SLItem *it = atomic_load(&newest) == key ? item_for(key) : nil;
        if (!it) return;
        NSString *n = name_of(it);
        NSString *d = it->date ? [NSDateFormatter localizedStringFromDate:it->date dateStyle:NSDateFormatterLongStyle
                                                                timeStyle:NSDateFormatterNoStyle] : @"Unknown";
        LOCKED(g_info[0] = n; g_info[1] = d);
        sl_push_event((sl_event){.kind = SL_EV_INFO, .status = key});
    });
}

uint64_t sl_info_text(uint32_t which, uint8_t *out, uint64_t cap) {
    NSString *s;
    LOCKED(s = which < 2 ? g_info[which] : nil);
    return copy_text(s, out, cap);
}

static NSString *string_of(const uint8_t *s, uint64_t len) {
    return [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
}

uint32_t sl_key_of(const uint8_t *id, uint64_t len) {
    @autoreleasepool {
        NSString *s = string_of(id, len);
        NSNumber *k;
        LOCKED(k = s ? g_key_of[s] : nil);
        return k.unsignedIntValue;
    }
}

uint64_t sl_id_of(uint32_t key, uint8_t *out, uint64_t cap) {
    SLItem *it = item_for(key);
    return it ? copy_text(it->lid, out, cap) : 0;
}

uint64_t sl_fold(const uint8_t *text, uint64_t len, uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        NSString *s = [string_of(text, len) stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                                                locale:NSLocale.currentLocale];
        return copy_text(s, out, cap);
    }
}

void sl_name_put(uint32_t key, const uint8_t *name, uint64_t len) {
    setup();
    NSString *s = string_of(name, len);
    if (s) LOCKED(g_names[@(key)] = s);
}

uint32_t sl_name_next(uint32_t *key, uint8_t *out, uint64_t cap, uint64_t *len) {
    NSNumber *k;
    NSString *s;
    LOCKED(k = g_fresh.lastObject; if (k) { [g_fresh removeLastObject]; s = g_names[k]; });
    if (!k) return 0;
    *key = k.unsignedIntValue;
    *len = copy_text(s, out, cap);
    return 1;
}

void sl_names_load(void) {
    setup();
    static _Atomic bool busy;
    if (atomic_exchange(&busy, true)) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray<SLItem *> *items;
        LOCKED(items = g_items);
        // About 1.2 ms each. Photos answers these one at a time, so threads don't help.
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent(), told = t0;
        NSUInteger n = 0;
        for (SLItem *it in items) {
            @autoreleasepool { (void)name_of(it); }
            n++;
            if (CFAbsoluteTimeGetCurrent() - told > 0.25) {
                told = CFAbsoluteTimeGetCurrent();
                sl_push_event((sl_event){.kind = SL_EV_NAMES, .count = n});
            }
        }
        printf("names: %lu in %.1f s\n", n, CFAbsoluteTimeGetCurrent() - t0);
        fflush(stdout);
        atomic_store(&busy, false);
        sl_push_event((sl_event){.kind = SL_EV_NAMES, .status = 1, .count = n});
    });
}

uint64_t sl_names_order(uint32_t *out, uint64_t cap) {
    NSArray<SLItem *> *items;
    NSDictionary<NSNumber *, NSString *> *names;
    LOCKED(items = g_items; names = [g_names copy]);
    NSArray<SLItem *> *s = [items sortedArrayWithOptions:NSSortStable | NSSortConcurrent
                                         usingComparator:^(SLItem *a, SLItem *b) {
        return [a->name ?: names[@(a->key)] ?: @"" localizedStandardCompare:b->name ?: names[@(b->key)] ?: @""];
    }];
    uint64_t n = 0;
    for (SLItem *it in s) { if (n >= cap) break; out[n++] = it->key; }
    return n;
}

// ---- thumbnails ----

static _Atomic uint32_t g_done, g_cancelled;
// For --bench-scroll: no picture, wrong shape, smaller than asked, fell back to a smaller size.
static _Atomic uint32_t g_empty, g_bent, g_small, g_smaller;

static void deliver(uint32_t key, CGImageRef img, size_t maxw, size_t maxh, BOOL rough) {
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    if (!w || !h) return;
    double k = MIN(1.0, MIN((double)maxw / w, (double)maxh / h));
    w = MAX(1, (size_t)lround(w * k));
    h = MAX(1, (size_t)lround(h * k));
    SLThumb *t = [SLThumb new];
    t->px = [NSMutableData dataWithLength:w * h * 4];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(t->px.mutableBytes, w, h, 8, w * 4, srgb,
        (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    if (!cx) return;
    CGContextSetInterpolationQuality(cx, kCGInterpolationHigh);
    CGContextSetRGBFillColor(cx, 1, 1, 1, 1);  // transparent PNGs sit on white, as in Photos
    CGContextFillRect(cx, CGRectMake(0, 0, w, h));
    CGContextDrawImage(cx, CGRectMake(0, 0, w, h), img);
    CGContextRelease(cx);
    uint8_t *p = t->px.mutableBytes;
    for (size_t i = 3; i < w * h * 4; i += 4) p[i] = 255;
    t->t = (sl_thumb){key, (uint32_t)w, (uint32_t)h, rough};
    BOOL first, live;
    LOCKED(
        live = g_requests[@(key)] != nil;
        first = g_thumbs.count == 0;
        if (live) [g_thumbs addObject:t];
        if (live && !rough) [g_requests removeObjectForKey:@(key)]);
    if (live && !rough) atomic_fetch_add(&g_done, 1);
    if (live && first) sl_push_event((sl_event){.kind = SL_EV_THUMBS});
}

// Photos kept only in iCloud often have no local picture above these long edges, in pixels. In a
// sample of 600 every one had 360. Asking for more gives a 64-pixel blur and then nothing.
static const double kSmaller[] = {480, 360};

static void ask_photos(SLItem *it, uint32_t w, uint32_t h, int smaller) {
    uint32_t key = it->key;
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeOpportunistic;
    ro.resizeMode = PHImageRequestOptionsResizeModeFast;
    ro.networkAccessAllowed = NO;  // browsing never pulls anything from iCloud
    PHImageRequestID rid = [PHImageManager.defaultManager requestImageForAsset:it->asset targetSize:CGSizeMake(w, h)
        contentMode:PHImageContentModeAspectFit options:ro resultHandler:^(NSImage *img, NSDictionary *info) {
        BOOL rough = [info[PHImageResultIsDegradedKey] boolValue];
        if (img) {
            dispatch_async(g_pix_q, ^{
                CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil];
                if (!cg) return;
                if (!rough) {
                    double cw = CGImageGetWidth(cg), ch = CGImageGetHeight(cg);
                    if (fabs(cw / ch * it->h / it->w - 1) > 0.05) atomic_fetch_add(&g_bent, 1);
                    double full = MIN(1, MIN((double)w / it->w, (double)h / it->h));
                    if (cw < it->w * full * 0.7) atomic_fetch_add(&g_small, 1);
                }
                deliver(key, cg, w, h, rough);
            });
            return;
        }
        if (rough) return;
        // Nothing sharp here. Unless this answers a request cancelled earlier, settle for smaller.
        NSNumber *live;
        LOCKED(live = g_requests[@(key)]);
        if (!live || (live.intValue != PHInvalidImageRequestID && ![live isEqual:info[PHImageResultRequestIDKey]])) return;
        double edge = MAX(it->w, it->h) * MIN((double)w / it->w, (double)h / it->h);
        for (int k = smaller; k < 2; k++) {
            if (edge <= kSmaller[k]) continue;
            atomic_fetch_add(&g_smaller, 1);
            double f = kSmaller[k] / MAX(it->w, it->h);
            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL wanted;
                LOCKED(wanted = g_requests[@(key)] != nil; if (wanted) g_requests[@(key)] = @(PHInvalidImageRequestID));
                if (wanted) ask_photos(it, (uint32_t)ceil(it->w * f), (uint32_t)ceil(it->h * f), k + 1);
            });
            return;
        }
        atomic_fetch_add(&g_empty, 1);
    }];
    LOCKED(if (g_requests[@(key)]) g_requests[@(key)] = @(rid));
}

static void request(uint32_t key, uint32_t w, uint32_t h) {
    setup();
    SLItem *it = item_for(key);
    if (!it) return;
    LOCKED(g_requests[@(key)] = @(PHInvalidImageRequestID));
    if (!it->path) { ask_photos(it, w, h, 0); return; }
    dispatch_async(g_pix_q, ^{
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL);
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @(MAX(w, h)),
        }) : NULL;
        if (img) { deliver(key, img, w, h, NO); CGImageRelease(img); }
        if (src) CFRelease(src);
    });
}

// Blood's run loop doesn't drain an autorelease pool every turn, so the calls that make objects do.
void sl_thumb_request(uint32_t key, uint32_t w, uint32_t h) { @autoreleasepool { request(key, w, h); } }

static void cancel(uint32_t key) {
    NSNumber *rid;
    LOCKED(
        rid = g_requests[@(key)];
        [g_requests removeObjectForKey:@(key)];
        for (NSUInteger i = g_thumbs.count; i-- > 0;) if (g_thumbs[i]->t.key == key) [g_thumbs removeObjectAtIndex:i]);
    if (!rid) return;
    atomic_fetch_add(&g_cancelled, 1);
    if (rid.intValue != PHInvalidImageRequestID) [PHImageManager.defaultManager cancelImageRequest:rid.intValue];
}

void sl_thumb_cancel(uint32_t key) { @autoreleasepool { cancel(key); } }

uint32_t sl_thumb_next(sl_thumb *out) {
    uint32_t got = 0;
    LOCKED(if (g_thumbs.count) { *out = g_thumbs[0]->t; got = 1; });
    return got;
}

uint64_t sl_thumb_take(uint8_t *out, uint64_t cap) {
    SLThumb *t;
    LOCKED(t = g_thumbs.firstObject; if (t) [g_thumbs removeObjectAtIndex:0]);
    if (!t) return 0;
    uint64_t n = MIN(t->px.length, cap);
    memcpy(out, t->px.bytes, n);
    return n;
}

// ---- --bench-scroll: numbers only ----

typedef void (*post_pass_fn)(void *, void *, void *, void *, uint32_t, uint32_t, float);
extern void blood_mac_set_post_pass(uint64_t host, post_pass_fn fn, void *ctx);
extern void *blood_mac_nswindow(uint64_t host);
static NSMutableArray<NSNumber *> *g_frames;
static double g_last_frame;

uint32_t sl_bench_scroll(void) {
    return [NSProcessInfo.processInfo.arguments containsObject:@"--bench-scroll"];
}

static void frame_hook(void *ctx, void *dev, void *cb, void *tex, uint32_t w, uint32_t h, float scale) {
    [(__bridge id<MTLCommandBuffer>)cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        double now = CACurrentMediaTime();
        LOCKED(if (g_last_frame > 0) [g_frames addObject:@((now - g_last_frame) * 1000)]; g_last_frame = now);
    }];
}

static double footprint_mb(void) {
    task_vm_info_data_t i;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) == KERN_SUCCESS
        ? i.phys_footprint / 1048576.0 : -1;
}

void sl_bench_frame(uint64_t host, uint32_t seen, uint32_t missing, double at) {
    static double start, told;
    static uint64_t turns, blank, tiles, still;
    static double was, moved;
    static bool hidden;
    double now = CACurrentMediaTime();
    if (start == 0) {
        start = told = now;
        g_frames = [NSMutableArray new];
        blood_mac_set_post_pass(host, frame_hook, NULL);
    }
    turns++;
    blank += missing;
    tiles += seen;
    if (at == was) still++;
    moved += fabs(at - was);
    was = at;
    if (now - told < 5) return;
    told = now;
    NSWindow *win = (__bridge NSWindow *)blood_mac_nswindow(host);
    hidden |= (win.occlusionState & NSWindowOcclusionStateVisible) == 0;
    NSArray<NSNumber *> *s;
    LOCKED(s = [g_frames sortedArrayUsingSelector:@selector(compare:)]; [g_frames removeAllObjects]);
    double (^at_)(double) = ^(double q) { return s.count ? s[(NSUInteger)(q * (s.count - 1))].doubleValue : 0; };
    printf("%4.0f s: %lu frames, gap p50=%.1f p95=%.1f p99=%.1f max=%.1f ms, %.0f MB, thumbs %u, cancelled %u, "
           "%llu turns (%llu still), %.0f pt a turn, at %.0f, blank %.1f of %.1f tiles, no picture %u, bent %u, small %u, fell back %u, queued %lu%s\n",
           now - start, s.count, at_(.5), at_(.95), at_(.99), at_(1), footprint_mb(), g_done, g_cancelled, turns, still,
           moved / turns, at, (double)blank / turns, (double)tiles / turns, g_empty, g_bent, g_small, g_smaller, g_thumbs.count, hidden ? " (INVALID: window was covered)" : "");
    fflush(stdout);
    turns = blank = tiles = still = 0;
    moved = 0;
    static dispatch_once_t names;
    if (now - start > 4) dispatch_once(&names, ^{ sl_names_load(); });
    if (now - start > 55) { printf("bench done\n"); fflush(stdout); [NSApp terminate:nil]; }
}
