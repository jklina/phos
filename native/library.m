// The photo list, albums, names and thumbnails. READ ONLY towards Photos but for
// sl_delete_photos, which macOS asks the user about every time.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <Photos/Photos.h>
#include <mach/mach.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "safelight.h"
#import "library.h"
#import "render.h"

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
@class SLAsk;
static NSMutableDictionary<NSNumber *, SLAsk *> *g_requests;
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
        it->shot = (a.mediaSubtypes & PHAssetMediaSubtypePhotoScreenshot) != 0;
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

static BOOL same(id a, id b) { return a == b || [a isEqual:b]; }

// Whether a change shows. Photos also reports ones that don't, such as whenever an original is opened.
// Takes *r along to the state after the change.
static BOOL shows(PHChange *c, PHFetchResult *__strong *r) {
    PHFetchResultChangeDetails *d = [c changeDetailsForFetchResult:*r];
    if (!d) return NO;
    if (!d.hasIncrementalChanges || d.insertedIndexes.count || d.removedIndexes.count || d.hasMoves) return YES;
    PHFetchResult *was = d.fetchResultBeforeChanges, *now = d.fetchResultAfterChanges;
    __block BOOL hit = NO;
    [d.changedIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        id x = was[i], y = now[i];
        if ([x isKindOfClass:PHAsset.class]) {
            PHAsset *a = x, *b = y;
            hit = a.favorite != b.favorite || a.pixelWidth != b.pixelWidth || a.pixelHeight != b.pixelHeight
                || !same(a.creationDate, b.creationDate) || !same(a.modificationDate, b.modificationDate);
        } else {
            hit = !same([x localizedTitle], [y localizedTitle]);
        }
        *stop = hit;
    }];
    *r = now;
    return hit;
}

@interface SLWatch : NSObject <PHPhotoLibraryChangeObserver>
@end
@implementation SLWatch
- (void)photoLibraryDidChange:(PHChange *)c {
    sl_access_check();  // without access the library reads as empty
    dispatch_async(g_lib_q, ^{
        static _Atomic bool waiting;
        BOOL hit = shows(c, &g_all) || shows(c, &g_colls);
        NSMutableArray *members = [g_members mutableCopy];
        for (NSUInteger i = 0; !hit && i < members.count; i++) {
            PHFetchResult *m = members[i];
            hit = shows(c, &m);
            members[i] = m;
        }
        g_members = members;
        if (!hit || atomic_exchange(&waiting, true)) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), g_lib_q, ^{
            atomic_store(&waiting, false);
            read_library();
        });
    });
}
@end

// Developer library: a file with "path <tab> yyyy-mm-dd <tab> favorite 0/1 <tab> name" lines (and <tab> 1 for a screenshot), repeated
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
        it->shot = f.count > 4 && f[4].boolValue;
        it->w = [p[(id)kCGImagePropertyPixelWidth] unsignedIntValue];
        it->h = [p[(id)kCGImagePropertyPixelHeight] unsignedIntValue];
        if ([p[(id)kCGImagePropertyOrientation] intValue] > 4) { uint32_t t = it->w; it->w = it->h; it->h = t; }
        [base addObject:it];
    }
    if (!base.count) return NO;
    [base sortUsingComparator:^(SLItem *a, SLItem *b) { return [a->date compare:b->date]; }];
    NSUInteger n = MAX((NSUInteger)[ud integerForKey:@"stock-count"], base.count);
    NSMutableArray<SLItem *> *items = [NSMutableArray arrayWithCapacity:n];
    NSMutableDictionary *by = [NSMutableDictionary dictionaryWithCapacity:n];
    for (NSUInteger i = 0; i < n; i++) {
        SLItem *b = base[i % base.count], *it = [SLItem new];
        it->path = b->path; it->date = b->date; it->favorite = b->favorite; it->name = b->name; it->shot = b->shot;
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
        out[i++] = (sl_asset){it->key, it->w, it->h, it->favorite, it->shot};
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

SLItem *sl_item(uint32_t key) {
    SLItem *it;
    LOCKED(it = g_by_key[@(key)]);
    return it;
}

NSString *sl_item_name(SLItem *it) {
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
        SLItem *it = atomic_load(&newest) == key ? sl_item(key) : nil;
        if (!it) return;
        NSString *n = sl_item_name(it);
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
    SLItem *it = sl_item(key);
    if (it) return copy_text(it->lid, out, cap);
    // Gone from Photos, or no longer allowed to be seen; what the user did to it is still saved.
    NSString *lid;
    LOCKED(lid = [g_key_of allKeysForObject:@(key)].firstObject);
    return lid ? copy_text(lid, out, cap) : 0;
}

uint64_t sl_photo_name(uint32_t key, uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        SLItem *it = sl_item(key);
        return it ? copy_text(sl_item_name(it), out, cap) : 0;
    }
}

uint64_t sl_taken(uint32_t key, uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        SLItem *it = sl_item(key);
        if (!it || !it->date || cap < 17) return 0;
        time_t t = (time_t)floor(it->date.timeIntervalSince1970);
        struct tm m;
        return localtime_r(&t, &m) ? strftime((char *)out, cap, "%Y-%m-%d %H:%M", &m) : 0;
    }
}

double sl_when(uint32_t key) {
    @autoreleasepool {
        SLItem *it = sl_item(key);
        return it && it->date ? it->date.timeIntervalSince1970 : 0;
    }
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
    static BOOL busy, again;
    BOOL wait;
    LOCKED(wait = busy; if (busy) again = YES; busy = YES);
    if (wait) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray<SLItem *> *items;
        LOCKED(items = g_items);
        // About 1.2 ms each. Photos answers these one at a time, so threads don't help.
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent(), told = t0;
        NSUInteger n = 0;
        for (SLItem *it in items) {
            @autoreleasepool { (void)sl_item_name(it); }
            n++;
            if (CFAbsoluteTimeGetCurrent() - told > 0.25) {
                told = CFAbsoluteTimeGetCurrent();
                sl_push_event((sl_event){.kind = SL_EV_NAMES, .count = n});
            }
        }
        printf("names: %lu in %.1f s\n", n, CFAbsoluteTimeGetCurrent() - t0);
        fflush(stdout);
        // The library changed meanwhile: its new photos need their names too.
        BOOL more;
        LOCKED(more = again; busy = again = NO);
        if (more) { sl_names_load(); return; }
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

// One request for a thumbnail. A photo may be asked for again, larger, before the first one is done; only
// the latest, the one in g_requests, still counts.
@interface SLAsk : NSObject { @public uint32_t key; PHImageRequestID rid; } @end
@implementation SLAsk
@end

static void deliver(SLAsk *ask, CGImageRef img, size_t maxw, size_t maxh, BOOL rough) {
    uint32_t key = ask->key;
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
        live = g_requests[@(key)] == ask;
        first = g_thumbs.count == 0;
        if (live) [g_thumbs addObject:t];
        if (live && !rough) [g_requests removeObjectForKey:@(key)]);
    if (live && !rough) atomic_fetch_add(&g_done, 1);
    if (live && first) sl_push_event((sl_event){.kind = SL_EV_THUMBS});
}

// Photos kept only in iCloud often have no local picture above these long edges, in pixels. In a
// sample of 600 every one had 360. Asking for more gives a 64-pixel blur and then nothing.
static const double kSmaller[] = {480, 360};

static void ask_photos(SLAsk *ask, SLItem *it, uint32_t w, uint32_t h, int smaller) {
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
                deliver(ask, cg, w, h, rough);
            });
            return;
        }
        if (rough) return;
        // Nothing sharp here. Unless this answers a request cancelled earlier, settle for smaller.
        BOOL live;
        LOCKED(live = g_requests[@(key)] == ask);
        if (!live) return;
        double edge = MAX(it->w, it->h) * MIN((double)w / it->w, (double)h / it->h);
        for (int k = smaller; k < 2; k++) {
            if (edge <= kSmaller[k]) continue;
            atomic_fetch_add(&g_smaller, 1);
            double f = kSmaller[k] / MAX(it->w, it->h);
            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL wanted;
                LOCKED(wanted = g_requests[@(key)] == ask);
                if (wanted) ask_photos(ask, it, (uint32_t)ceil(it->w * f), (uint32_t)ceil(it->h * f), k + 1);
            });
            return;
        }
        atomic_fetch_add(&g_empty, 1);
    }];
    LOCKED(ask->rid = rid);
}

static void request(uint32_t key, uint32_t w, uint32_t h) {
    setup();
    SLItem *it = sl_item(key);
    if (!it) return;
    SLAsk *ask = [SLAsk new], *old;
    ask->key = key;
    ask->rid = PHInvalidImageRequestID;
    LOCKED(
        old = g_requests[@(key)];
        g_requests[@(key)] = ask;
        for (NSUInteger i = g_thumbs.count; i-- > 0;) if (g_thumbs[i]->t.key == key) [g_thumbs removeObjectAtIndex:i]);
    if (old && old->rid != PHInvalidImageRequestID) [PHImageManager.defaultManager cancelImageRequest:old->rid];
    if (!it->path) { ask_photos(ask, it, w, h, 0); return; }
    dispatch_async(g_pix_q, ^{
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL);
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @(MAX(w, h)),
        }) : NULL;
        if (img) { deliver(ask, img, w, h, NO); CGImageRelease(img); }
        if (src) CFRelease(src);
    });
}

// Blood's run loop doesn't drain an autorelease pool every turn, so the calls that make objects do.
void sl_thumb_request(uint32_t key, uint32_t w, uint32_t h) { @autoreleasepool { request(key, w, h); } }

static void cancel(uint32_t key) {
    SLAsk *ask;
    LOCKED(
        ask = g_requests[@(key)];
        [g_requests removeObjectForKey:@(key)];
        for (NSUInteger i = g_thumbs.count; i-- > 0;) if (g_thumbs[i]->t.key == key) [g_thumbs removeObjectAtIndex:i]);
    if (!ask) return;
    atomic_fetch_add(&g_cancelled, 1);
    if (ask->rid != PHInvalidImageRequestID) [PHImageManager.defaultManager cancelImageRequest:ask->rid];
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

// ---- one photo for editing ----

static _Atomic uint64_t g_turn;  // counts sl_photo_open and _close; older results are dropped
static _Atomic int32_t g_full = PHInvalidImageRequestID;

static void hand_over(uint32_t key, uint64_t turn, uint32_t image, BOOL rough) {
    if (image && atomic_load(&g_turn) == turn)
        sl_push_event((sl_event){.kind = SL_EV_PHOTO, .status = key, .count = image, .total = rough});
    else if (image) sl_image_drop(image);
    else if (!rough && atomic_load(&g_turn) == turn) sl_push_event((sl_event){.kind = SL_EV_FAILED, .status = key});
}

static void decode(uint32_t key, uint64_t turn, uint32_t edge, CGImageSourceRef src) {
    @autoreleasepool {
        if (atomic_load(&g_turn) == turn) hand_over(key, turn, src ? sl_image_load(src, edge, NULL) : 0, NO);
        if (src) CFRelease(src);
    }
}

// The best picture on this Mac while the original downloads.
static void ask_rough(SLItem *it, uint64_t turn, int k) {
    if (k >= 2) return;
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.resizeMode = PHImageRequestOptionsResizeModeFast;
    ro.networkAccessAllowed = NO;
    double f = kSmaller[k] / MAX(1, MAX(it->w, it->h));
    [PHImageManager.defaultManager requestImageForAsset:it->asset targetSize:CGSizeMake(ceil(it->w * f), ceil(it->h * f))
        contentMode:PHImageContentModeAspectFit options:ro resultHandler:^(NSImage *img, NSDictionary *info) {
        if (atomic_load(&g_turn) != turn) return;
        if (!img) { ask_rough(it, turn, k + 1); return; }
        dispatch_async(g_pix_q, ^{ hand_over(it->key, turn, sl_image_adopt([img CGImageForProposedRect:NULL context:nil hints:nil]), YES); });
    }];
}

static void ask_full(SLItem *it, uint64_t turn, uint32_t edge, BOOL network) {
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.version = PHImageRequestOptionsVersionCurrent;
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.networkAccessAllowed = network;  // the user opened this photo, and it may be only in iCloud
    if (network) ro.progressHandler = ^(double p, NSError *e, BOOL *stop, NSDictionary *info) {
        if (atomic_load(&g_turn) != turn) { *stop = YES; return; }
        sl_push_event((sl_event){.kind = SL_EV_PROGRESS, .status = it->key, .count = (uint64_t)(p * 100)});
    };
    PHImageRequestID rid = [PHImageManager.defaultManager requestImageDataAndOrientationForAsset:it->asset options:ro
        resultHandler:^(NSData *data, NSString *uti, CGImagePropertyOrientation o, NSDictionary *info) {
        if (atomic_load(&g_turn) != turn) return;
        if (data) {
            dispatch_async(g_pix_q, ^{ decode(it->key, turn, edge, CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL)); });
        } else if (network) {
            sl_push_event((sl_event){.kind = SL_EV_FAILED, .status = it->key});
        } else {
            sl_push_event((sl_event){.kind = SL_EV_PROGRESS, .status = it->key});
            ask_rough(it, turn, 0);
            ask_full(it, turn, edge, YES);
        }
    }];
    if (atomic_load(&g_turn) == turn) atomic_store(&g_full, rid);
}

void sl_photo_close(void) {
    atomic_fetch_add(&g_turn, 1);
    PHImageRequestID rid = atomic_exchange(&g_full, PHInvalidImageRequestID);
    if (rid != PHInvalidImageRequestID) @autoreleasepool { [PHImageManager.defaultManager cancelImageRequest:rid]; }
}

void sl_photo_open(uint32_t key, uint32_t long_edge) {
    setup();
    sl_photo_close();
    uint64_t turn = atomic_load(&g_turn);
    SLItem *it = sl_item(key);
    if (!it) { sl_push_event((sl_event){.kind = SL_EV_FAILED, .status = key}); return; }
    @autoreleasepool {
        if (!it->path) { ask_full(it, turn, long_edge, NO); return; }
        dispatch_async(g_pix_q, ^{
            decode(key, turn, long_edge, CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL));
        });
    }
}

// ---- one photo for an AI app ----

static void peeked(uint32_t key, uint32_t image, BOOL small) {
    sl_push_event((sl_event){.kind = SL_EV_PEEK, .status = key, .count = image, .total = small});
}

// Like ask_rough, at the asked size first.
static void ask_peek(SLItem *it, uint32_t edge, int k) {
    if (k >= 2) { peeked(it->key, 0, NO); return; }
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.resizeMode = PHImageRequestOptionsResizeModeExact;
    ro.networkAccessAllowed = NO;
    double f = MIN(1, (k < 0 ? edge : kSmaller[k]) / MAX(1, MAX(it->w, it->h)));
    [PHImageManager.defaultManager requestImageForAsset:it->asset targetSize:CGSizeMake(ceil(it->w * f), ceil(it->h * f))
        contentMode:PHImageContentModeAspectFit options:ro resultHandler:^(NSImage *img, NSDictionary *info) {
        if (!img) { ask_peek(it, edge, k + 1); return; }
        dispatch_async(g_pix_q, ^{ @autoreleasepool {
            peeked(it->key, sl_image_adopt([img CGImageForProposedRect:NULL context:nil hints:nil]), k >= 0 && edge > kSmaller[k]);
        } });
    }];
}

void sl_peek(uint32_t key, uint32_t long_edge) {
    setup();
    SLItem *it = sl_item(key);
    if (!it) { peeked(key, 0, NO); return; }
    @autoreleasepool {
        if (!it->path) { ask_peek(it, long_edge, -1); return; }
        dispatch_async(g_pix_q, ^{ @autoreleasepool {
            CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL);
            peeked(key, src ? sl_image_load(src, long_edge, NULL) : 0, NO);
            if (src) CFRelease(src);
        } });
    }
}

// ---- deleting, the only thing that changes the Photos library ----

void sl_delete_photos(const uint32_t *keys, uint64_t n) {
    @autoreleasepool {
        NSMutableArray<PHAsset *> *assets = [NSMutableArray new];
        for (uint64_t i = 0; i < n; i++) {
            SLItem *it = sl_item(keys[i]);
            if (!it || !it->asset || ![it->asset canPerformEditOperation:PHAssetEditOperationDelete]) {
                sl_push_event((sl_event){.kind = SL_EV_DELETED, .status = 2, .count = n});
                return;
            }
            [assets addObject:it->asset];
        }
        if (!n) return;
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
            [PHAssetChangeRequest deleteAssets:assets];
        } completionHandler:^(BOOL done, NSError *e) {
            BOOL no = [e.domain isEqualToString:PHPhotosErrorDomain] && e.code == PHPhotosErrorUserCancelled;
            sl_push_event((sl_event){.kind = SL_EV_DELETED, .status = done ? 0 : no ? 1 : 3, .count = n});
        }];
    }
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
