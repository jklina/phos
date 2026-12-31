// Cameras and memory cards, through macOS's own Image Capture. Everything here runs on the main thread, but
// for looking photos up in the library and adding them. A photo is only ever deleted from a camera by
// sl_camera_delete, and only one that sl_camera_take added to Apple Photos in this run and that is there.
#import <AppKit/AppKit.h>
#import <ImageCaptureCore/ImageCaptureCore.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "phos.h"
#import "library.h"
#import "shared.h"

// One photo on a camera: a file, and the RAW file of the same shot.
@interface SLShot : NSObject {
@public
    uint32_t key, w, h;
    ICCameraFile *file, *raw;
    NSString *path;       // only for the pretend camera
    NSString *name, *seen; // seen: what it is remembered by, its name and size
    NSDate *date;
    double slack;         // how far off date can be, in seconds
    BOOL known;           // it was imported before, or is in the library
    BOOL stays;           // it can't be deleted: a video belongs to it, or the camera protects it
    NSString *lid;        // the photo in the library that was made from it in this run
}
@end
@implementation SLShot
@end

@interface SLCamera : NSObject <ICCameraDeviceDelegate> {
@public
    uint32_t cid, state, videos;
    BOOL locked, gone, again;  // again: it will be read again in a moment
    ICCameraDevice *dev;
    NSString *name, *pid;
    NSArray<SLShot *> *shots;  // newest first
    uint64_t turn;             // counts readings; the result of an older one is dropped
}
@end

static NSMutableArray<SLCamera *> *g_cams;
static NSMutableDictionary<NSNumber *, SLShot *> *g_shots;
static NSMutableSet<NSString *> *g_before;  // SLShot.seen of what was imported in earlier runs
static uint32_t g_last_key = SL_SHOT_KEY, g_last_cam;
static BOOL g_told;

// Several changes at once are told once.
static void changed(void) {
    if (g_told) return;
    g_told = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
        g_told = NO;
        sl_push_event((sl_event){.kind = SL_EV_CAMERA});
    });
}

static void note_error(const char *what, NSError *e) {
    if (!e) return;
    printf("camera: %s %s %ld\n", what, e.domain.UTF8String, (long)e.code);
    fflush(stdout);
}

static SLCamera *camera(uint32_t cid) {
    for (SLCamera *c in g_cams) if (c->cid == cid) return c;
    return nil;
}

// ---- what is on it ----

static BOOL is_kind(ICCameraFile *f, UTType *want) {
    UTType *t = f.UTI ? [UTType typeWithIdentifier:f.UTI] : nil;
    if (!t || t.dynamic) t = [UTType typeWithFilenameExtension:f.name.pathExtension ?: @""];
    return [t conformsToType:want];
}

static SLShot *new_shot(ICCameraFile *f) {
    SLShot *s = [SLShot new];
    s->key = ++g_last_key;
    s->file = f;
    s->name = f.originalFilename ?: f.name ?: @"Untitled";
    s->seen = [NSString stringWithFormat:@"%@/%lld", s->name, (long long)f.fileSize];
    s->date = f.exifCreationDate ?: f.creationDate ?: f.modificationDate;
    // Without the date in the photo there is only the file's, from when the camera had written it.
    s->slack = f.exifCreationDate ? 2 : 20;
    s->w = (uint32_t)MAX(f.width, 0);
    s->h = (uint32_t)MAX(f.height, 0);
    return s;
}

// Marks what is in the library, then tells that the camera is ready. A photo there has the same filename and
// was taken at the same time; as cameras don't know time zones, whole quarters of an hour don't count.
static void look_up(SLCamera *c) {
    uint64_t turn = ++c->turn;
    NSArray<SLShot *> *shots = c->shots;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSMutableDictionary<NSNumber *, NSMutableArray<SLItem *> *> *by = [NSMutableDictionary new];
            for (SLItem *it in sl_items()) {
                if (!it->date || it->shared) continue;
                NSNumber *k = @((int)floor(fmod(it->date.timeIntervalSince1970 + 9e11, 900)));
                if (!by[k]) by[k] = [NSMutableArray new];
                [by[k] addObject:it];
            }
            NSMutableSet<SLShot *> *there = [NSMutableSet new];
            for (SLShot *s in shots) {
                if (!s->date) continue;
                double t = s->date.timeIntervalSince1970;
                int at = (int)floor(fmod(t + 9e11, 900)), reach = (int)s->slack + 1;
                for (int d = -reach; d <= reach && ![there containsObject:s]; d++) {
                    for (SLItem *it in by[@(((at + d) % 900 + 900) % 900)]) {
                        if (fabs(it->date.timeIntervalSince1970 - t) > 14 * 3600 + s->slack) continue;
                        if ([sl_item_name(it) caseInsensitiveCompare:s->name] == NSOrderedSame) { [there addObject:s]; break; }
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (c->turn != turn || c->gone) return;
                for (SLShot *s in shots) s->known = s->lid || [g_before containsObject:s->seen] || [there containsObject:s];
                c->state = SL_CAMERA_READY;
                changed();
            });
        }
    });
}

static void take_shots(SLCamera *c, NSArray<SLShot *> *shots) {
    c->shots = [shots sortedArrayWithOptions:NSSortStable usingComparator:^(SLShot *a, SLShot *b) {
        NSComparisonResult r = [b->date ?: NSDate.distantPast compare:a->date ?: NSDate.distantPast];
        return r ?: [b->name localizedStandardCompare:a->name];
    }];
    for (SLShot *s in shots) g_shots[@(s->key)] = s;
    look_up(c);
}

static void read_camera(SLCamera *c) {
    // Files of one shot have the same name but for the ending, in the same folder.
    NSMutableDictionary<NSString *, NSMutableArray<ICCameraFile *> *> *sets = [NSMutableDictionary new];
    for (ICCameraItem *x in c->dev.mediaFiles) {
        if (![x isKindOfClass:ICCameraFile.class]) continue;
        NSString *k = [NSString stringWithFormat:@"%p/%@", x.parentFolder, x.name.stringByDeletingPathExtension.lowercaseString];
        if (!sets[k]) sets[k] = [NSMutableArray new];
        [sets[k] addObject:(ICCameraFile *)x];
    }
    NSMapTable<ICCameraFile *, SLShot *> *had = [NSMapTable mapTableWithKeyOptions:NSMapTableObjectPointerPersonality valueOptions:NSMapTableStrongMemory];
    for (SLShot *s in c->shots) [had setObject:s forKey:s->file];
    NSMutableArray<SLShot *> *shots = [NSMutableArray new];
    c->videos = 0;
    c->locked = c->dev.locked || ![c->dev.capabilities containsObject:ICCameraDeviceCanDeleteOneFile];
    for (NSArray<ICCameraFile *> *set in sets.allValues) {
        NSMutableArray<ICCameraFile *> *plain = [NSMutableArray new], *raws = [NSMutableArray new];
        NSUInteger others = 0;
        for (ICCameraFile *f in set) {
            if (is_kind(f, UTTypeRAWImage) || (f.raw && is_kind(f, UTTypeImage))) [raws addObject:f];
            else if (is_kind(f, UTTypeImage)) [plain addObject:f];
            else others++;
        }
        if (!plain.count && !raws.count) { c->videos += others; continue; }
        BOOL pair = plain.count == 1 && raws.count == 1;
        for (ICCameraFile *f in pair ? plain : [plain arrayByAddingObjectsFromArray:raws]) {
            SLShot *s = [had objectForKey:f] ?: new_shot(f);
            ICCameraFile *raw = pair ? raws[0] : nil;
            // Once imported it stays when something was wrong with it, or when its RAW file isn't the one that came along.
            s->stays = others || f.locked || raw.locked || (s->lid && (s->stays || raw != s->raw));
            s->raw = raw;
            [shots addObject:s];
        }
    }
    take_shots(c, shots);
}

// Again, soon: a camera can tell of thousands of changes one by one.
static void read_again(SLCamera *c) {
    if (c->state != SL_CAMERA_READY || c->again) return;
    c->again = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 3 / 10), dispatch_get_main_queue(), ^{
        c->again = NO;
        if (c->state == SL_CAMERA_READY && !c->gone) read_camera(c);
    });
}

// ---- finding cameras ----

@interface SLBrowse : NSObject <ICDeviceBrowserDelegate>
@end

static void failed(SLShot *s, uint32_t why);
static SLShot *g_taking;      // what is being copied from a camera
static NSProgress *g_copying;
static uint64_t g_take;       // counts sl_camera_take; an answer to an older one is dropped

static void drop_camera(ICDevice *d) {
    for (SLCamera *c in [g_cams copy]) {
        if (c->dev != d) continue;
        c->gone = YES;
        if (g_taking && [c->shots containsObject:g_taking]) failed(g_taking, SL_ADD_GONE);
        for (SLShot *s in c->shots) [g_shots removeObjectForKey:@(s->key)];
        d.delegate = nil;
        [g_cams removeObject:c];
        changed();
    }
}

@implementation SLCamera
- (void)opened:(NSError *)e {
    note_error("opening", e);
    state = dev.accessRestrictedAppleDevice ? SL_CAMERA_SHUT : e ? SL_CAMERA_FAILED : state;
    changed();
}
- (void)device:(ICDevice *)d didOpenSessionWithError:(NSError *)e { [self opened:e]; }
- (void)device:(ICDevice *)d didCloseSessionWithError:(NSError *)e {}
- (void)didRemoveDevice:(ICDevice *)d { drop_camera(d); }
- (void)deviceDidChangeName:(ICDevice *)d { name = d.name ?: name; changed(); }
- (void)deviceDidBecomeReadyWithCompleteContentCatalog:(ICCameraDevice *)d { read_camera(self); }
- (void)cameraDevice:(ICCameraDevice *)d didAddItems:(NSArray<ICCameraItem *> *)items {
    // While it is still being read, only to show how far that is.
    if (state == SL_CAMERA_READY) read_again(self); else changed();
}
- (void)cameraDevice:(ICCameraDevice *)d didRemoveItems:(NSArray<ICCameraItem *> *)items { read_again(self); }
- (void)cameraDevice:(ICCameraDevice *)d didRenameItems:(NSArray<ICCameraItem *> *)items {}
- (void)cameraDeviceDidChangeCapability:(ICCameraDevice *)d { read_again(self); }
- (void)cameraDevice:(ICCameraDevice *)d didReceivePTPEvent:(NSData *)data {}
- (void)cameraDevice:(ICCameraDevice *)d didReceiveThumbnail:(CGImageRef)t forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)d didReceiveMetadata:(NSDictionary *)m forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDeviceDidRemoveAccessRestriction:(ICDevice *)d {
    state = SL_CAMERA_READING;
    if (!d.hasOpenSession) [d requestOpenSession];
    else if (dev.contentCatalogPercentCompleted >= 100) read_camera(self);  // it may not be told to be ready again
    changed();
}
- (void)cameraDeviceDidEnableAccessRestriction:(ICDevice *)d { state = SL_CAMERA_SHUT; changed(); }
@end

@implementation SLBrowse
- (void)deviceBrowser:(ICDeviceBrowser *)b didAddDevice:(ICDevice *)d moreComing:(BOOL)more {
    if (![d isKindOfClass:ICCameraDevice.class]) return;
    for (SLCamera *c in g_cams) if (c->dev == d) return;
    SLCamera *c = [SLCamera new];
    c->cid = ++g_last_cam;
    c->dev = (ICCameraDevice *)d;
    c->name = d.name ?: @"Camera";
    c->pid = d.persistentIDString ?: d.UUIDString ?: c->name;
    c->shots = @[];
    [g_cams addObject:c];
    d.delegate = c;
    // The photos as they were taken, not a phone's JPEG copies of them.
    c->dev.mediaPresentation = ICMediaPresentationOriginalAssets;
    printf("camera: found, %s\n", d.transportType.UTF8String ?: "unknown connection");
    fflush(stdout);
    [d requestOpenSession];
    changed();
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didRemoveDevice:(ICDevice *)d moreGoing:(BOOL)more { drop_camera(d); }
@end

// ---- a pretend camera, for the developer library ----

// Has the stock photos: every third as it is in the library, the others with new names. Nothing it is asked
// to delete is touched on disk. -camera 1, or -camera locked.
static void pretend(NSString *how) {
    SLCamera *c = [SLCamera new];
    c->cid = ++g_last_cam;
    c->name = @"EOS R6";
    c->pid = @"pretend";
    c->shots = @[];
    c->locked = [how isEqualToString:@"locked"];
    c->videos = 2;
    NSMutableArray<SLShot *> *shots = [NSMutableArray new];
    NSMutableSet<NSString *> *paths = [NSMutableSet new];
    NSDate *start = [NSDate dateWithTimeIntervalSince1970:1798441200];  // 28 December 2026
    for (SLItem *it in sl_items()) {
        if (!it->path || it->shared || [paths containsObject:it->path]) continue;
        [paths addObject:it->path];
        NSUInteger n = shots.count;
        SLShot *s = [SLShot new];
        s->key = ++g_last_key;
        s->path = it->path;
        s->w = it->w; s->h = it->h;
        s->slack = 2;
        BOOL old = n % 3 == 0;
        s->name = old ? sl_item_name(it) : [NSString stringWithFormat:@"IMG_%04lu.JPG", 400 + n];
        // The camera's clock is in another time zone.
        s->date = old ? [it->date dateByAddingTimeInterval:3600] : [start dateByAddingTimeInterval:n * 5400.];
        s->seen = [NSString stringWithFormat:@"%@/%lu", s->name, n];
        s->stays = n == 4;
        [shots addObject:s];
    }
    [g_cams addObject:c];
    take_shots(c, shots);
}

// ---- for Blood ----

static NSURL *folder(void) { return [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:@"local.phos.camera" isDirectory:YES]; }

void sl_camera_start(void) {
    static ICDeviceBrowser *browser;
    static SLBrowse *browse;
    if (g_cams) {  // the library changed
        for (SLCamera *c in g_cams) if (c->state == SL_CAMERA_READY) look_up(c);
        return;
    }
    g_cams = [NSMutableArray new];
    g_shots = [NSMutableDictionary new];
    if (!g_before) g_before = [NSMutableSet new];
    if (sl_is_stock()) {
        NSString *how = [NSUserDefaults.standardUserDefaults stringForKey:@"camera"];
        if (how) pretend(how);
        return;
    }
    [NSFileManager.defaultManager removeItemAtURL:folder() error:nil];  // what a crash left
    browse = [SLBrowse new];
    browser = [ICDeviceBrowser new];
    browser.delegate = browse;
    browser.browsedDeviceTypeMask = ICDeviceTypeMaskCamera | (ICDeviceTypeMask)ICDeviceLocationTypeMaskLocal;
    [browser start];
}

void sl_camera_before(const uint8_t *seen, uint64_t len) {
    if (!g_before) g_before = [NSMutableSet new];
    NSString *s = sl_text_of(seen, len);
    if (s) [g_before addObject:s];
}

uint32_t sl_camera_get(uint32_t ix, sl_camera *out) {
    if (ix >= g_cams.count) return 0;
    SLCamera *c = g_cams[ix];
    *out = (sl_camera){c->cid, c->state, (uint32_t)c->dev.contentCatalogPercentCompleted, c->locked, (uint32_t)c->shots.count, c->videos, c->dev.ejectable};
    return 1;
}

uint64_t sl_camera_text(uint32_t cid, uint32_t which, uint8_t *out, uint64_t cap) {
    @autoreleasepool { SLCamera *c = camera(cid); return c ? sl_put_text(which ? c->pid : c->name, out, cap) : 0; }
}

uint64_t sl_shot_text(uint32_t key, uint32_t which, uint8_t *out, uint64_t cap) {
    @autoreleasepool { SLShot *s = g_shots[@(key)]; return s ? sl_put_text(which ? s->seen : s->name, out, cap) : 0; }
}

uint64_t sl_camera_shots(uint32_t cid, sl_shot *out, uint64_t cap) {
    @autoreleasepool {
        SLCamera *c = camera(cid);
        uint64_t n = 0;
        for (SLShot *s in c->shots) {
            if (n >= cap) break;
            NSInteger off = s->date ? [NSTimeZone.localTimeZone secondsFromGMTForDate:s->date] : 0;
            int32_t day = s->date ? (int32_t)floor((s->date.timeIntervalSince1970 + off) / 86400) : 0;
            out[n++] = (sl_shot){s->key, s->w, s->h, s->known, s->stays, day};
        }
        return n;
    }
}

void sl_shot_picture(uint32_t key, uint32_t edge, void (^with)(CGImageRef)) {
    SLShot *s = g_shots[@(key)];
    if (!s) return;  // just unplugged or deleted
    void (^use)(CGImageSourceRef) = ^(CGImageSourceRef src) {
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @(edge),
        }) : NULL;
        if (!img) return;
        double w = CGImageGetWidth(img), h = CGImageGetHeight(img);
        with(img);
        CGImageRelease(img);
        // Cameras often don't say how large a photo is, or that it was held upright.
        dispatch_async(dispatch_get_main_queue(), ^{
            if (s->w && s->h && fabs(w / h * s->h / s->w - 1) < .05) return;
            s->w = (uint32_t)w; s->h = (uint32_t)h;
            changed();
        });
    };
    if (s->path) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:s->path], NULL);
            use(src);
            if (src) CFRelease(src);
        });
        return;
    }
    [s->file requestThumbnailDataWithOptions:@{ICImageSourceThumbnailMaxPixelSize: @(edge)} completion:^(NSData *d, NSError *e) {
        if (!d) return;
        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
        use(src);
        if (src) CFRelease(src);
    }];
}

// ---- importing ----

static void answer(SLShot *s, uint32_t why, uint32_t key) {
    g_taking = nil;
    g_copying = nil;
    g_take++;
    sl_push_event((sl_event){.kind = SL_EV_TAKEN, .status = why, .count = s->key, .total = key});
}
static void failed(SLShot *s, uint32_t why) { answer(s, why, 0); }

// Copies f into dir, and answers whether all of it came. more: larger than the camera said.
static void copy(ICCameraFile *f, NSURL *dir, void (^then)(NSURL *url, BOOL more)) {
    uint64_t take = g_take;
    NSString *name = (f.originalFilename ?: f.name ?: @"photo").lastPathComponent;
    g_copying = [f requestDownloadWithOptions:@{ICDownloadsDirectoryURL: dir, ICSaveAsFilename: name, ICOverwrite: @YES} completion:^(NSString *got, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g_take != take) { [NSFileManager.defaultManager removeItemAtURL:dir error:nil]; return; }  // stopped
            note_error("copying", e);
            NSURL *url = got && !e ? [dir URLByAppendingPathComponent:got.lastPathComponent] : nil;
            NSNumber *size;
            if (![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] || size.longLongValue < f.fileSize || !size.longLongValue) url = nil;
            then(url, size.longLongValue != f.fileSize);
        });
    }];
}

// with: the RAW file that was copied to raw.
static void add(SLShot *s, NSURL *url, ICCameraFile *with, NSURL *raw, NSURL *dir, BOOL sure) {
    uint64_t take = g_take;
    // From here on it can't be stopped.
    g_taking = nil;
    g_copying = nil;
    sl_add_file(url, raw, s->date, ^(uint32_t key, NSString *lid, uint32_t why) {
        if (dir) [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g_take != take) return;
            if (key) {
                s->lid = lid;
                s->known = YES;
                if (!sure || s->raw != with) s->stays = YES;
                [g_before addObject:s->seen];
            }
            answer(s, why, key);
        });
    });
}

void sl_camera_take(uint32_t key) {
    @autoreleasepool {
        SLShot *s = g_shots[@(key)];
        if (!s) { sl_push_event((sl_event){.kind = SL_EV_TAKEN, .status = SL_ADD_GONE, .count = key}); return; }
        if (s->path) { add(s, [NSURL fileURLWithPath:s->path], nil, nil, nil, YES); return; }
        NSURL *dir = [folder() URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil]) { failed(s, SL_ADD_NO_SPACE); return; }
        g_taking = s;
        void (^no)(void) = ^{
            [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
            failed(s, SL_ADD_NOT_COPIED);
        };
        copy(s->file, dir, ^(NSURL *url, BOOL more) {
            if (!url) { no(); return; }
            ICCameraFile *with = s->raw;
            if (!with) { add(s, url, nil, nil, dir, !more); return; }
            copy(with, dir, ^(NSURL *raw, BOOL more_raw) {
                if (!raw) { no(); return; }
                add(s, url, with, raw, dir, !more && !more_raw);
            });
        });
    }
}

void sl_camera_stop(void) {
    SLShot *s = g_taking;
    if (!s) return;
    [g_copying cancel];
    failed(s, SL_ADD_STOPPED);
}

// ---- deleting from the camera ----

void sl_camera_delete(uint32_t cid, const uint32_t *keys, uint64_t n) {
    @autoreleasepool {
        SLCamera *c = camera(cid);
        NSSet<SLShot *> *here = [NSSet setWithArray:c->shots ?: @[]];
        NSMutableArray<SLShot *> *want = [NSMutableArray new];
        NSMutableArray<NSString *> *lids = [NSMutableArray new];
        for (uint64_t i = 0; i < n; i++) {
            SLShot *s = g_shots[@(keys[i])];
            if (!s || !s->lid || s->stays || ![here containsObject:s]) continue;
            [want addObject:s];
            [lids addObject:s->lid];
        }
        void (^over)(NSUInteger) = ^(NSUInteger done) { sl_push_event((sl_event){.kind = SL_EV_WIPED, .status = cid, .count = done, .total = n}); };
        if (!c || c->locked || !want.count) { over(0); return; }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            // Asked once more, now: only what macOS says is in the library.
            NSSet<NSString *> *there = sl_there(lids);
            dispatch_async(dispatch_get_main_queue(), ^{
                NSMutableArray<SLShot *> *sure = [NSMutableArray new];
                for (SLShot *s in want) if ([there containsObject:s->lid]) [sure addObject:s];
                if (c->gone || !sure.count) { over(0); return; }
                void (^took)(NSSet *) = ^(NSSet *files) {
                    NSMutableSet<SLShot *> *out = [NSMutableSet new];
                    for (SLShot *s in sure) {
                        if (files && (![files containsObject:s->file] || (s->raw && ![files containsObject:s->raw]))) continue;
                        [out addObject:s];
                        [g_shots removeObjectForKey:@(s->key)];
                    }
                    c->shots = [c->shots filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SLShot *s, id x) { return ![out containsObject:s]; }]];
                    printf("camera: deleted %lu of %lu\n", out.count, sure.count);
                    fflush(stdout);
                    changed();
                    over(out.count);
                };
                if (!c->dev) { took(nil); return; }
                NSMutableArray<ICCameraItem *> *files = [NSMutableArray new];
                for (SLShot *s in sure) { [files addObject:s->file]; if (s->raw) [files addObject:s->raw]; }
                [c->dev requestDeleteFiles:files deleteFailed:^(NSDictionary<ICDeleteError, ICCameraItem *> *x) {} completion:^(NSDictionary<ICDeleteResult, NSArray<ICCameraItem *> *> *r, NSError *e) {
                    note_error("deleting", e);
                    NSSet *gone = [NSSet setWithArray:r[ICDeleteSuccessful] ?: @[]];
                    dispatch_async(dispatch_get_main_queue(), ^{ took(gone); });
                }];
            });
        });
    }
}

void sl_camera_eject(uint32_t cid) {
    SLCamera *c = camera(cid);
    [c->dev requestEjectWithCompletion:^(NSError *e) {
        note_error("ejecting", e);
        sl_push_event((sl_event){.kind = SL_EV_EJECTED, .status = e != nil});
    }];
}
