// The photo list, albums, names and thumbnails. READ ONLY towards Photos but for
// sl_delete_photos, which macOS asks the user about every time, and sl_add_file, only for photos
// the user drops on the window or imports from a camera.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Photos/Photos.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "phos.h"
#import "library.h"
#import "raw.h"
#import "shared.h"
#import "render.h"

@implementation SLItem
@end

@interface SLAlbum : NSObject {
@public
    uint32_t aid;
    BOOL shared;
    NSString *lid, *title;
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
static NSString *g_info[3];
static NSMutableArray<NSNumber *> *g_fresh;  // keys whose names were read this run
static dispatch_queue_t g_lib_q, g_pix_q;
static _Atomic double g_added;  // when the photo before the last one was added, or 0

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
        g_lib_q = sl_queue("phos.library", QOS_CLASS_USER_INITIATED);
        g_pix_q = dispatch_queue_create("phos.pixels", dispatch_queue_attr_make_with_qos_class(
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

static void put_at(SLItem *it, double lat, double lon) {
    if (!(fabs(lat) <= 90 && fabs(lon) <= 180)) return;
    it->lat = (int32_t)lround(lat * 1e5);
    it->lon = (int32_t)lround(lon * 1e5);
}

static SLItem *item_of(PHAsset *a) {
    SLItem *it = [SLItem new];
    it->lid = a.localIdentifier;
    it->key = id_for(g_key_of, it->lid);
    it->asset = a;
    it->date = a.creationDate;
    it->w = (uint32_t)a.pixelWidth;
    it->h = (uint32_t)a.pixelHeight;
    it->favorite = a.favorite;
    CLLocation *at = a.location;
    if (at) put_at(it, at.coordinate.latitude, at.coordinate.longitude);
    it->shot = (a.mediaSubtypes & PHAssetMediaSubtypePhotoScreenshot) != 0;
    return it;
}

static void sort_by_date(NSMutableArray<SLItem *> *items) {
    [items sortWithOptions:NSSortStable usingComparator:^(SLItem *a, SLItem *b) {
        return [a->date ?: NSDate.distantPast compare:b->date ?: NSDate.distantPast];
    }];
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
        SLItem *it = item_of(a);
        [items addObject:it];
        by[@(it->key)] = it;
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - t0 > 0.5 && now - told > 0.05) {  // the Reading screen is skipped under half a second
            told = now;
            sl_push_event((sl_event){.kind = SL_EV_READING, .status = (uint32_t)g_colls.count,
                                     .count = items.count, .total = g_all.count});
        }
    }];
    // Photos keeps the list itself; asking each photo takes a millisecond. Also those where the RAW file goes with a JPEG.
    PHAssetCollection *raws = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeSmartAlbum
                                                                       subtype:PHAssetCollectionSubtypeSmartAlbumRAW options:nil].firstObject;
    if (raws) for (PHAsset *a in [PHAsset fetchAssetsInAssetCollection:raws options:nil]) {
        NSNumber *k;
        LOCKED(k = g_key_of[a.localIdentifier]);
        SLItem *it = k ? by[k] : nil;
        if (it) it->raw = YES;
    }
    double photos_ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000;

    NSMutableArray<SLAlbum *> *albums = [NSMutableArray new];
    NSMutableArray *members = [NSMutableArray new];
    NSUInteger shared = 0;
    for (PHAssetCollection *c in g_colls) {
        PHFetchResult<PHAsset *> *in = [PHAsset fetchAssetsInAssetCollection:c options:images_by_date()];
        [members addObject:in];
        NSMutableData *keys = [NSMutableData dataWithCapacity:in.count * 4];
        SLAlbum *al = [SLAlbum new];
        al->shared = c.assetCollectionSubtype == PHAssetCollectionSubtypeAlbumCloudShared;
        for (PHAsset *a in in) {
            NSNumber *k;
            LOCKED(k = g_key_of[a.localIdentifier]);
            if (al->shared && !by[k ?: @0]) {  // the library itself leaves these out
                SLItem *it = item_of(a);
                it->shared = YES;
                k = @(it->key);
                by[k] = it;
                [items addObject:it];
                shared++;
            }
            if (k) { uint32_t v = k.unsignedIntValue; [keys appendBytes:&v length:4]; }
        }
        al->lid = c.localIdentifier;
        al->aid = id_for(g_album_id, al->lid);
        al->title = c.localizedTitle ?: @"Untitled";
        al->keys = keys;
        [albums addObject:al];
    }
    [albums sortUsingComparator:^(SLAlbum *a, SLAlbum *b) { return [a->title localizedStandardCompare:b->title]; }];
    if (shared) sort_by_date(items);
    g_members = members;
    LOCKED(g_items = items; g_by_key = by; g_albums = albums);
    printf("library: %lu photos in %.0f ms, %lu more in shared albums, %lu albums, %.0f ms in all\n", items.count - shared, photos_ms, shared, albums.count,
           (CFAbsoluteTimeGetCurrent() - t0) * 1000);
    fflush(stdout);
    sl_push_event((sl_event){.kind = SL_EV_LIBRARY, .count = items.count});
}

static BOOL same(id a, id b) { return a == b || [a isEqual:b]; }
static BOOL same_place(CLLocation *a, CLLocation *b) { return a == b || (a && b && [a distanceFromLocation:b] < 1); }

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
                || !same_place(a.location, b.location) || !same(a.creationDate, b.creationDate) || !same(a.modificationDate, b.modificationDate);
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
        // Photos coming in one after the other don't each have everything read again.
        BOOL coming = CFAbsoluteTimeGetCurrent() - atomic_load(&g_added) < 10;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, coming ? 3 * NSEC_PER_SEC : NSEC_PER_SEC / 2), g_lib_q, ^{
            atomic_store(&waiting, false);
            read_library();
        });
    });
}
@end

// A file with its size, or nil when it isn't a picture.
static SLItem *file_item(NSString *path) {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return nil;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    BOOL raw = sl_raw_is(src);
    CFRelease(src);
    SLItem *it = [SLItem new];
    it->path = path;
    it->raw = raw;
    it->w = [p[(id)kCGImagePropertyPixelWidth] unsignedIntValue];
    it->h = [p[(id)kCGImagePropertyPixelHeight] unsignedIntValue];
    if ([p[(id)kCGImagePropertyOrientation] intValue] > 4) { uint32_t t = it->w; it->w = it->h; it->h = t; }
    return it->w && it->h ? it : nil;
}

// Developer library: a file with "path <tab> yyyy-mm-dd <tab> favorite 0/1 <tab> name" lines (and <tab> 1 for a screenshot, <tab> latitude, <tab> longitude), repeated
// up to -stock-count photos. Paths start from the file's own folder. It never touches Photos.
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
        NSString *path = f[0].absolutePath ? f[0] : [list.stringByDeletingLastPathComponent stringByAppendingPathComponent:f[0]];
        SLItem *it = file_item(path);
        if (!it) continue;
        it->date = [df dateFromString:f[1]];
        it->favorite = f[2].boolValue;
        it->name = f[3];
        it->shot = f.count > 4 && f[4].boolValue;
        if (f.count > 6) put_at(it, f[5].doubleValue, f[6].doubleValue);
        [base addObject:it];
    }
    if (!base.count) return NO;
    [base sortUsingComparator:^(SLItem *a, SLItem *b) { return [a->date compare:b->date]; }];
    NSUInteger n = MAX((NSUInteger)[ud integerForKey:@"stock-count"], base.count);
    NSMutableArray<SLItem *> *items = [NSMutableArray arrayWithCapacity:n];
    NSMutableDictionary *by = [NSMutableDictionary dictionaryWithCapacity:n];
    for (NSUInteger i = 0; i < n; i++) {
        SLItem *b = base[i % base.count], *it = [SLItem new];
        it->path = b->path; it->date = b->date; it->favorite = b->favorite; it->name = b->name; it->shot = b->shot; it->raw = b->raw;
        it->w = b->w; it->h = b->h; it->lat = b->lat; it->lon = b->lon;
        it->lid = [NSString stringWithFormat:@"stock/%lu", i];
        it->key = id_for(g_key_of, it->lid);
        [items addObject:it];
        by[@(it->key)] = it;
    }
    NSMutableArray<SLAlbum *> *albums = [NSMutableArray new];
    for (NSString *t in @[@"Around home", @"Cities", @"Coast", @"Mountains and trails"]) {
        SLAlbum *al = [SLAlbum new];
        al->aid = (uint32_t)albums.count + 1;
        al->lid = [@"stock/album/" stringByAppendingString:t];
        al->title = t;
        NSMutableData *keys = [NSMutableData new];
        for (uint32_t k = al->aid; k <= base.count; k += 4) [keys appendBytes:&k length:4];
        al->keys = keys;
        [albums addObject:al];
    }
    // Three more that are only in a shared album.
    SLAlbum *al = [SLAlbum new];
    al->aid = (uint32_t)albums.count + 1;
    al->lid = @"stock/album/Family";
    al->title = @"Family";
    al->shared = YES;
    NSMutableData *keys = [NSMutableData new];
    for (NSUInteger i = 0; i < MIN(3, base.count); i++) {
        SLItem *b = base[i], *it = [SLItem new];
        it->path = b->path; it->date = b->date; it->name = b->name; it->w = b->w; it->h = b->h;
        it->shared = YES;
        it->lid = [NSString stringWithFormat:@"stock/shared/%lu", i];
        it->key = id_for(g_key_of, it->lid);
        [items addObject:it];
        by[@(it->key)] = it;
        [keys appendBytes:&it->key length:4];
    }
    al->keys = keys;
    [albums addObject:al];
    sort_by_date(items);
    n = items.count;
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
        out[i++] = (sl_asset){it->key, it->w, it->h, it->favorite, it->shot, it->shared, it->raw, it->lat, it->lon};
    }
    return items.count;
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
    *out = (sl_album){a->aid, (uint32_t)(a->keys.length / 4), (uint32_t)sl_put_text(a->title, title, cap), a->shared};
    return 1;
}

uint64_t sl_album_lid(uint32_t ix, uint8_t *out, uint64_t cap) {
    SLAlbum *a = album_at(ix);
    return a ? sl_put_text(a->lid, out, cap) : 0;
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

NSArray<SLItem *> *sl_items(void) {
    NSArray<SLItem *> *items;
    LOCKED(items = g_items);
    return items;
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

// What a photo's file says about itself, a line each: "iso 100". Only what is there.
static NSString *facts_of(NSData *file) {
    CGImageSourceRef src = file ? CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL) : NULL;
    if (!src) return @"";
    NSDictionary *all = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), NULL));
    CFRelease(src);
    NSDictionary *tiff = all[(id)kCGImagePropertyTIFFDictionary], *exif = all[(id)kCGImagePropertyExifDictionary], *gps = all[(id)kCGImagePropertyGPSDictionary];
    NSMutableString *out = [NSMutableString new];
    void (^add)(NSString *, id) = ^(NSString *name, id v) {
        if ([v isKindOfClass:NSArray.class]) v = [v firstObject];
        if ([v isKindOfClass:NSNumber.class]) v = isfinite([v doubleValue]) ? [NSString stringWithFormat:@"%.6f", [v doubleValue]] : nil;
        if (![v isKindOfClass:NSString.class]) return;
        v = [[v componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "];
        v = [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([v length] && [v length] < 1000) [out appendFormat:@"%@ %@\n", name, v];
    };
    add(@"make", tiff[(id)kCGImagePropertyTIFFMake]);
    add(@"model", tiff[(id)kCGImagePropertyTIFFModel]);
    add(@"lens", exif[(id)kCGImagePropertyExifLensModel]);
    add(@"iso", exif[(id)kCGImagePropertyExifISOSpeedRatings]);
    add(@"aperture", exif[(id)kCGImagePropertyExifFNumber]);
    add(@"seconds", exif[(id)kCGImagePropertyExifExposureTime]);
    add(@"focal", exif[(id)kCGImagePropertyExifFocalLength]);
    add(@"focal35", exif[(id)kCGImagePropertyExifFocalLenIn35mmFilm]);
    // The rest is for the tests, to see what an export has.
    add(@"taken", exif[(id)kCGImagePropertyExifDateTimeOriginal]);
    add(@"copyright", tiff[(id)kCGImagePropertyTIFFCopyright]);
    add(@"lat", gps[(id)kCGImagePropertyGPSLatitude]);
    add(@"south", gps[(id)kCGImagePropertyGPSLatitudeRef]);
    add(@"lon", gps[(id)kCGImagePropertyGPSLongitude]);
    add(@"west", gps[(id)kCGImagePropertyGPSLongitudeRef]);
    return out;
}

// The same for a photo of the library, from what is on this Mac: nothing is downloaded. "cloud" when it isn't here.
static NSString *item_facts(SLItem *it) {
    if (it->path) return facts_of(sl_item_file(it));
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.version = sl_item_version(it);
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.networkAccessAllowed = NO;
    ro.synchronous = YES;
    __block NSString *out = @"";
    [PHImageManager.defaultManager requestImageDataAndOrientationForAsset:it->asset options:ro
        resultHandler:^(NSData *data, NSString *uti, CGImagePropertyOrientation o, NSDictionary *info) {
        out = data ? facts_of(data) : [info[PHImageResultIsInCloudKey] boolValue] ? @"cloud\n" : @"";
    }];
    return out;
}

void sl_info_request(uint32_t key) {
    setup();
    // One at a time, skipping all but the newest, so quick selection changes end on the right photo.
    static dispatch_once_t once;
    static dispatch_queue_t q;
    static _Atomic uint32_t newest;
    dispatch_once(&once, ^{ q = dispatch_queue_create("phos.info", DISPATCH_QUEUE_SERIAL); });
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
    // Needs the photo's file, so only once the selection has stayed on it for a moment.
    static dispatch_queue_t slow;
    static dispatch_once_t too;
    dispatch_once(&too, ^{ slow = sl_queue("phos.facts", QOS_CLASS_UTILITY); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), slow, ^{ @autoreleasepool {
        SLItem *it = atomic_load(&newest) == key ? sl_item(key) : nil;
        if (!it) return;
        NSString *facts = item_facts(it);
        if (atomic_load(&newest) != key) return;
        LOCKED(g_info[2] = facts);
        sl_push_event((sl_event){.kind = SL_EV_INFO, .status = key, .count = 1});
    } });
}

uint64_t sl_file_facts(const uint8_t *path, uint64_t len, uint8_t *out, uint64_t cap) {
    @autoreleasepool { return sl_put_text(facts_of([NSData dataWithContentsOfFile:sl_text_of(path, len)]), out, cap); }
}

uint64_t sl_info_text(uint32_t which, uint8_t *out, uint64_t cap) {
    NSString *s;
    LOCKED(s = which < 3 ? g_info[which] : nil);
    return sl_put_text(s, out, cap);
}

uint32_t sl_key_of(const uint8_t *id, uint64_t len) {
    @autoreleasepool {
        NSString *s = sl_text_of(id, len);
        NSNumber *k;
        LOCKED(k = s ? g_key_of[s] : nil);
        return k.unsignedIntValue;
    }
}

uint64_t sl_id_of(uint32_t key, uint8_t *out, uint64_t cap) {
    SLItem *it = sl_item(key);
    if (it) return sl_put_text(it->lid, out, cap);
    // Gone from Photos, or no longer allowed to be seen; what the user did to it is still saved.
    NSString *lid;
    LOCKED(lid = [g_key_of allKeysForObject:@(key)].firstObject);
    return lid ? sl_put_text(lid, out, cap) : 0;
}

uint64_t sl_photo_name(uint32_t key, uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        SLItem *it = sl_item(key);
        return it ? sl_put_text(sl_item_name(it), out, cap) : 0;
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

int32_t sl_day(uint32_t key) {
    @autoreleasepool {
        SLItem *it = sl_item(key);
        if (!it || !it->date) return 0;
        time_t t = (time_t)floor(it->date.timeIntervalSince1970);
        struct tm m;
        if (!localtime_r(&t, &m)) return 0;
        // Midnight sharp is a date without a time, such as a scan has.
        BOOL late = m.tm_hour < 4 && (m.tm_hour || m.tm_min || m.tm_sec);
        return (int32_t)floor((t + m.tm_gmtoff) / 86400.0) - late;
    }
}

uint64_t sl_fold(const uint8_t *text, uint64_t len, uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        NSString *s = [sl_text_of(text, len) stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                                                locale:NSLocale.currentLocale];
        return sl_put_text(s, out, cap);
    }
}

void sl_name_put(uint32_t key, const uint8_t *name, uint64_t len) {
    setup();
    NSString *s = sl_text_of(name, len);
    if (s) LOCKED(g_names[@(key)] = s);
}

uint32_t sl_name_next(uint32_t *key, uint8_t *out, uint64_t cap, uint64_t *len) {
    NSNumber *k;
    NSString *s;
    LOCKED(k = g_fresh.lastObject; if (k) { [g_fresh removeLastObject]; s = g_names[k]; });
    if (!k) return 0;
    *key = k.unsignedIntValue;
    *len = sl_put_text(s, out, cap);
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

// One request for a thumbnail. A photo may be asked for again, larger, before the first one is done; only
// the latest, the one in g_requests, still counts.
@interface SLAsk : NSObject { @public uint32_t key; PHImageRequestID rid; CGRect cut; uint32_t side; } @end  // cut: the part wanted, 0-1, `side` pixels wide; empty for all
@implementation SLAsk
@end

static void deliver_all(SLAsk *ask, CGImageRef img, size_t maxw, size_t maxh, BOOL rough) {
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
    if (live && first) sl_push_event((sl_event){.kind = SL_EV_THUMBS});
}

static void deliver(SLAsk *ask, CGImageRef img, size_t maxw, size_t maxh, BOOL rough) {
    if (CGRectIsEmpty(ask->cut)) { deliver_all(ask, img, maxw, maxh, rough); return; }
    double w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CGImageRef part = CGImageCreateWithImageInRect(img, CGRectIntegral(CGRectMake(ask->cut.origin.x * w, ask->cut.origin.y * h, ask->cut.size.width * w, ask->cut.size.height * h)));
    if (part) deliver_all(ask, part, ask->side, ask->side, rough);
    CGImageRelease(part);
}

// Photos kept only in iCloud often have no local picture above these long edges, in pixels. In a
// sample of 600 every one had 360. Asking for more gives a 64-pixel blur and then nothing.
static const double kSmaller[] = {480, 360};

static void ask_photos(SLAsk *ask, SLItem *it, uint32_t w, uint32_t h, int smaller) {
    uint32_t key = ask->key;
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
                if (cg) deliver(ask, cg, w, h, rough);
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
            double f = kSmaller[k] / MAX(it->w, it->h);
            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL wanted;
                LOCKED(wanted = g_requests[@(key)] == ask);
                if (wanted) ask_photos(ask, it, (uint32_t)ceil(it->w * f), (uint32_t)ceil(it->h * f), k + 1);
            });
            return;
        }
    }];
    LOCKED(ask->rid = rid);
}

static SLAsk *new_ask(uint32_t key, CGRect cut, uint32_t side) {
    SLAsk *ask = [SLAsk new], *old;
    ask->cut = cut;
    ask->side = side;
    ask->key = key;
    ask->rid = PHInvalidImageRequestID;
    LOCKED(
        old = g_requests[@(key)];
        g_requests[@(key)] = ask;
        for (NSUInteger i = g_thumbs.count; i-- > 0;) if (g_thumbs[i]->t.key == key) [g_thumbs removeObjectAtIndex:i]);
    if (old && old->rid != PHInvalidImageRequestID) [PHImageManager.defaultManager cancelImageRequest:old->rid];
    return ask;
}

static void request(uint32_t key, SLItem *it, uint32_t w, uint32_t h, CGRect cut, uint32_t side) {
    if (!it) return;
    SLAsk *ask = new_ask(key, cut, side);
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
void sl_thumb_request(uint32_t key, uint32_t w, uint32_t h) {
    setup();
    @autoreleasepool {
        if (key <= SL_SHOT_KEY || key >= SL_SHOT_END) { request(key, sl_item(key), w, h, CGRectZero, 0); return; }
        SLAsk *ask = new_ask(key, CGRectZero, 0);
        uint32_t edge = MAX(w, h);
        sl_shot_picture(key, edge, ^(CGImageRef img) { deliver(ask, img, edge, edge, NO); });
    }
}

void sl_face_thumb(uint32_t as, uint32_t key, float x, float y, float w, float h, uint32_t side) {
    setup();
    @autoreleasepool {
        SLItem *it = sl_item(key);
        if (!it || !it->w || !it->h || w <= 0 || h <= 0) return;
        // A square with some room around the face, moved to stay inside the photo.
        double edge = MIN(MIN(it->w, it->h), MAX(w * it->w, h * it->h) * 1.5);
        double left = MIN(MAX(0, (x + w / 2) * it->w - edge / 2), it->w - edge), top = MIN(MAX(0, (y + h / 2) * it->h - edge * .54), it->h - edge);
        double k = MIN(1, MIN(side / edge, 2048. / MAX(it->w, it->h)));
        request(as, it, (uint32_t)ceil(it->w * k), (uint32_t)ceil(it->h * k), CGRectMake(left / it->w, top / it->h, edge / it->w, edge / it->h), side);
    }
}

static void cancel(uint32_t key) {
    SLAsk *ask;
    LOCKED(
        ask = g_requests[@(key)];
        [g_requests removeObjectForKey:@(key)];
        for (NSUInteger i = g_thumbs.count; i-- > 0;) if (g_thumbs[i]->t.key == key) [g_thumbs removeObjectAtIndex:i]);
    if (!ask) return;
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

// ---- one picture, waited for ----

static CGImageRef picture_now(SLItem *it, double edge) CF_RETURNS_RETAINED {
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.synchronous = YES;
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.resizeMode = PHImageRequestOptionsResizeModeFast;
    ro.networkAccessAllowed = NO;
    double f = MIN(1, edge / MAX(1, MAX(it->w, it->h)));
    __block CGImageRef out = NULL;
    [PHImageManager.defaultManager requestImageForAsset:it->asset targetSize:CGSizeMake(ceil(it->w * f), ceil(it->h * f))
        contentMode:PHImageContentModeAspectFit options:ro resultHandler:^(NSImage *img, NSDictionary *info) {
        CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil];
        if (cg && !out) out = CGImageRetain(cg);
    }];
    return out;
}

CGImageRef sl_item_picture(SLItem *it, uint32_t edge) {
    if (it->path) {
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL);
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @(edge),
        }) : NULL;
        if (src) CFRelease(src);
        return img;
    }
    CGImageRef img = picture_now(it, edge);
    for (int k = 0; k < 2 && !img; k++) if (edge > kSmaller[k]) img = picture_now(it, kSmaller[k]);
    return img;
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

static void decode(uint32_t key, uint64_t turn, uint32_t edge, NSData *file) {
    @autoreleasepool {
        if (atomic_load(&g_turn) == turn) hand_over(key, turn, sl_image_load(file, edge, NO, NULL), NO);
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

static BOOL has_raw(SLItem *it) {
    // Of a photo edited in Photos, only the picture Photos made shows those edits.
    if (!it->asset || it->asset.hasAdjustments) return NO;
    for (PHAssetResource *r in [PHAssetResource assetResourcesForAsset:it->asset]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // its replacement needs macOS 26
        NSString *kind = r.uniformTypeIdentifier;
#pragma clang diagnostic pop
        if ((r.type != PHAssetResourceTypePhoto && r.type != PHAssetResourceTypeAlternatePhoto)
            || ![[UTType typeWithIdentifier:kind] conformsToType:UTTypeRAWImage]) continue;
        // A camera set to another shape, like 16:9, crops only the JPEG next to it. Crops and repairs wouldn't fit both.
        double a = MAX(r.pixelWidth, r.pixelHeight), b = MIN(r.pixelWidth, r.pixelHeight), c = MAX(it->w, it->h), d = MIN(it->w, it->h);
        return b < 1 || d < 1 || fabs(a / b - c / d) < .02 * c / d;
    }
    return NO;
}

PHImageRequestOptionsVersion sl_item_version(SLItem *it) { return has_raw(it) ? PHImageRequestOptionsVersionOriginal : PHImageRequestOptionsVersionCurrent; }

NSData *sl_item_file(SLItem *it) { return [NSData dataWithContentsOfFile:it->path options:NSDataReadingMappedIfSafe error:nil]; }

static void ask_full(SLItem *it, uint64_t turn, uint32_t edge, BOOL network) {
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.version = sl_item_version(it);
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
            dispatch_async(g_pix_q, ^{ decode(it->key, turn, edge, data); });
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
            decode(key, turn, long_edge, sl_item_file(it));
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
            // As PhotoKit would answer.
            peeked(key, sl_image_load(sl_item_file(it), long_edge, YES, NULL), NO);
        } });
    }
}

// ---- deleting and adding, the only things that change the Photos library ----

// Takes stock photos out of the pretend library, without asking.
static void drop_stock(const uint32_t *keys, uint64_t n) {
    NSMutableSet<NSNumber *> *gone = [NSMutableSet new];
    for (uint64_t i = 0; i < n; i++) {
        SLItem *it = sl_item(keys[i]);
        if (!it || it->shared) {
            sl_push_event((sl_event){.kind = SL_EV_DELETED, .status = 2, .count = n});
            return;
        }
        [gone addObject:@(keys[i])];
    }
    dispatch_async(g_lib_q, ^{
        NSMutableArray<SLItem *> *items = [NSMutableArray new];
        for (SLItem *it in g_items) if (![gone containsObject:@(it->key)]) [items addObject:it];
        NSMutableDictionary *by = [g_by_key mutableCopy];
        [by removeObjectsForKeys:gone.allObjects];
        NSMutableArray<SLAlbum *> *albums = [NSMutableArray new];
        for (SLAlbum *a in g_albums) {
            SLAlbum *b = [SLAlbum new];
            b->aid = a->aid; b->shared = a->shared; b->lid = a->lid; b->title = a->title;
            NSMutableData *left = [NSMutableData new];
            const uint32_t *k = a->keys.bytes;
            for (NSUInteger i = 0; i < a->keys.length / 4; i++) if (![gone containsObject:@(k[i])]) [left appendBytes:&k[i] length:4];
            b->keys = left;
            [albums addObject:b];
        }
        LOCKED(g_items = items; g_by_key = by; g_albums = albums);
        sl_push_event((sl_event){.kind = SL_EV_LIBRARY, .count = items.count});
        sl_push_event((sl_event){.kind = SL_EV_DELETED, .status = 0, .count = n});
    });
}

void sl_delete_photos(const uint32_t *keys, uint64_t n) {
    @autoreleasepool {
        if (sl_is_stock()) {
            drop_stock(keys, n);
            return;
        }
        NSMutableArray<PHAsset *> *assets = [NSMutableArray new];
        for (uint64_t i = 0; i < n; i++) {
            SLItem *it = sl_item(keys[i]);
            // What is in a shared album would go for everyone.
            if (!it || !it->asset || it->shared || ![it->asset canPerformEditOperation:PHAssetEditOperationDelete]) {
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

static NSURL *url_of(const uint8_t *path, uint64_t len) {
    NSString *s = sl_text_of(path, len);
    return s.length ? [NSURL fileURLWithPath:s] : nil;
}

uint32_t sl_file_kind(const uint8_t *path, uint64_t len) {
    @autoreleasepool {
        UTType *t;
        if (![url_of(path, len) getResourceValue:&t forKey:NSURLContentTypeKey error:nil] || !t) return 0;
        if ([t conformsToType:UTTypeImage]) return 1;
        if ([t conformsToType:UTTypeMovie]) return 2;
        return [t conformsToType:UTTypeDirectory] ? 3 : 0;
    }
}

// The new photo's key, or 0 and why.
static uint32_t add_photo(NSURL *url, NSURL *raw, NSDate *when, NSString **as, uint32_t *why) {
    *why = SL_ADD_NO_PHOTO;
    // Reading the size also turns down files that only have a photo's name.
    SLItem *it = url ? file_item(url.path) : nil;
    if (!it) return 0;
    *why = SL_ADD_DONE;
    if (sl_is_stock()) {
        static int n;
        it->date = when ?: NSDate.date;
        it->name = url.lastPathComponent;
        it->lid = [NSString stringWithFormat:@"stock/new/%d", n++];
        it->key = id_for(g_key_of, it->lid);
        dispatch_sync(g_lib_q, ^{
            NSMutableDictionary *by = [g_by_key mutableCopy];
            by[@(it->key)] = it;
            LOCKED(g_items = [g_items arrayByAddingObject:it]; g_by_key = by);
        });
        sl_push_event((sl_event){.kind = SL_EV_LIBRARY, .count = g_items.count});
        *as = it->lid;
        return it->key;
    }
    __block NSString *lid;
    NSError *e;
    // From the file itself, so Photos keeps its date, place and name. It is copied, never moved.
    BOOL done = [PHPhotoLibrary.sharedPhotoLibrary performChangesAndWait:^{
        PHAssetCreationRequest *r = [PHAssetCreationRequest creationRequestForAsset];
        [r addResourceWithType:PHAssetResourceTypePhoto fileURL:url options:nil];
        if (raw) [r addResourceWithType:PHAssetResourceTypeAlternatePhoto fileURL:raw options:nil];
        lid = r.placeholderForCreatedAsset.localIdentifier;
    } error:&e];
    if (done && lid) { *as = lid; return id_for(g_key_of, lid); }
    printf("adding a photo: %s %ld\n", e.domain.UTF8String ?: "no error", (long)e.code);
    fflush(stdout);
    BOOL ours = [e.domain isEqualToString:PHPhotosErrorDomain];
    *why = ours && e.code == PHPhotosErrorNotEnoughSpace ? SL_ADD_NO_SPACE
        : ours && e.code == PHPhotosErrorInvalidResource ? SL_ADD_NO_PHOTO
        : ours && (e.code == PHPhotosErrorAccessUserDenied || e.code == PHPhotosErrorAccessRestricted) ? SL_ADD_NO_ACCESS : SL_ADD_FAILED;
    return 0;
}

void sl_add_file(NSURL *url, NSURL *raw, NSDate *when, void (^done)(uint32_t, NSString *, uint32_t)) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = sl_queue("phos.add", QOS_CLASS_USER_INITIATED); });
    setup();
    dispatch_async(q, ^{
        @autoreleasepool {
            static double last;
            atomic_store(&g_added, last);
            last = CFAbsoluteTimeGetCurrent();
            NSString *lid;
            uint32_t why, key = add_photo(url, raw, when, &lid, &why);
            done(key, lid, why);
        }
    });
}

void sl_add_photo(const uint8_t *path, uint64_t len, uint64_t ix) {
    @autoreleasepool {
        sl_add_file(url_of(path, len), nil, nil, ^(uint32_t key, NSString *lid, uint32_t why) {
            sl_push_event((sl_event){.kind = SL_EV_ADDED, .status = why, .count = ix, .total = key});
        });
    }
}

NSSet<NSString *> *sl_there(NSArray<NSString *> *lids) {
    NSMutableSet<NSString *> *out = [NSMutableSet new];
    if (sl_is_stock()) { for (SLItem *it in sl_items()) if ([lids containsObject:it->lid]) [out addObject:it->lid]; }
    else for (PHAsset *a in [PHAsset fetchAssetsWithLocalIdentifiers:lids options:nil]) [out addObject:a.localIdentifier];
    return out;
}
