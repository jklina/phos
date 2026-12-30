// Runs MobileCLIP, which turns photos and descriptions into numbers that are alike when they fit
// together. What the numbers are used for is in src/sight.blood. READ ONLY towards Photos.
#import <AppKit/AppKit.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "safelight.h"
#import "library.h"

#define EDGE 360       // of the picture asked for; Photos has this much even of photos that are in iCloud
#define SIDE 256       // of the square the model takes

@interface SLSeen : NSObject {
@public
    uint32_t key, how;
    float v[SL_SEEN_N];
}
@end
@implementation SLSeen
@end

static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<SLSeen *> *g_seen;
static NSMutableDictionary<NSNumber *, SLSeen *> *g_texts;
static NSOperationQueue *g_work;
static dispatch_queue_t g_text_q;
static _Atomic int g_left;
#define LOCKED(...) do { os_unfair_lock_lock(&g_mu); __VA_ARGS__; os_unfair_lock_unlock(&g_mu); } while (0)

// Loading pictures takes longer than the model does, so each worker adds almost its full share.
// The system already puts them behind anything the user is doing.
static NSInteger workers(NSInteger cores, NSProcessInfoThermalState heat, BOOL saving) {
    NSInteger n = MAX(2, MIN(8, cores / 3));
    if (saving || heat == NSProcessInfoThermalStateFair) n = MAX(1, n / 2);
    if (heat == NSProcessInfoThermalStateSerious) n = 1;
    return heat == NSProcessInfoThermalStateCritical ? 0 : n;
}

static void adjust(void) {
    static _Atomic NSInteger last = -1;
    NSProcessInfo *me = NSProcessInfo.processInfo;
    NSInteger n = workers(me.activeProcessorCount, me.thermalState, me.lowPowerModeEnabled);
    if (atomic_exchange(&last, n) == n) return;
    printf("search: %ld workers\n", n);
    if (n) g_work.maxConcurrentOperationCount = n;
    g_work.suspended = n == 0;
}

uint32_t sl_seen_workers(uint32_t cores, uint32_t heat, uint32_t saving) {
    return (uint32_t)workers(cores, (NSProcessInfoThermalState)heat, saving);
}

static void setup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_seen = [NSMutableArray new];
        g_texts = [NSMutableDictionary new];
        g_work = [NSOperationQueue new];
        g_work.qualityOfService = NSQualityOfServiceUtility;
        g_text_q = dispatch_queue_create("safelight.text", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        for (NSString *name in @[NSProcessInfoThermalStateDidChangeNotification, NSProcessInfoPowerStateDidChangeNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { adjust(); }];
        adjust();
    });
}

static MLModel *load(NSString *name) {
    NSURL *at = [NSBundle.mainBundle URLForResource:name withExtension:@"mlmodelc"];
    if (!at) at = [NSURL fileURLWithPath:[NSString stringWithFormat:@"native/search-model/%@.mlmodelc", name]];  // tests
    NSError *e = nil;
    MLModel *m = [MLModel modelWithContentsOfURL:at configuration:[MLModelConfiguration new] error:&e];
    if (!m) fprintf(stderr, "search model: %s\n", e.localizedDescription.UTF8String ?: "not found");
    return m;
}

static MLModel *image_model(void) {
    static MLModel *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = load(@"Search-image"); });
    return m;
}

static MLModel *text_model(void) {
    static MLModel *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = load(@"Search-text"); });
    return m;
}

// Fills out with the model's answer, at length 1. The kind of prediction used is the one that may
// run several times at once.
static BOOL run(MLModel *m, NSString *input, MLFeatureValue *value, float *out) {
    NSError *e = nil;
    MLDictionaryFeatureProvider *ask = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{input: value} error:&e];
    if (!ask) return NO;
    __block MLMultiArray *got = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [m predictionFromFeatures:ask completionHandler:^(id<MLFeatureProvider> r, NSError *why) {
        got = [r featureValueForName:@"final_emb_1"].multiArrayValue;
        if (why) fprintf(stderr, "search: %s\n", why.localizedDescription.UTF8String);
        dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (got.count != SL_SEEN_N) return NO;
    double sum = 0;
    for (int i = 0; i < SL_SEEN_N; i++) { out[i] = got[i].floatValue; sum += (double)out[i] * out[i]; }
    if (!isfinite(sum) || sum <= 0) return NO;
    for (int i = 0; i < SL_SEEN_N; i++) out[i] /= sqrt(sum);
    return YES;
}

static CGImageRef picture(SLItem *it) CF_RETURNS_RETAINED {
    if (it->path) {
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:it->path], NULL);
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @EDGE,
        }) : NULL;
        if (src) CFRelease(src);
        return img;
    }
    PHImageRequestOptions *ro = [PHImageRequestOptions new];
    ro.synchronous = YES;
    ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
    ro.resizeMode = PHImageRequestOptionsResizeModeFast;
    ro.networkAccessAllowed = NO;
    double f = MIN(1, (double)EDGE / MAX(1, MAX(it->w, it->h)));
    __block CGImageRef out = NULL;
    [PHImageManager.defaultManager requestImageForAsset:it->asset targetSize:CGSizeMake(ceil(it->w * f), ceil(it->h * f))
        contentMode:PHImageContentModeAspectFit options:ro resultHandler:^(NSImage *img, NSDictionary *info) {
        CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil];
        if (cg && !out) out = CGImageRetain(cg);
    }];
    return out;
}

// The picture squeezed into a square, so that nothing is cut off. MLFeatureValue can do this too, but
// sets up the graphics chip anew for each picture.
static CVPixelBufferRef square(CGImageRef img) CF_RETURNS_RETAINED {
    CVPixelBufferRef out = NULL;
    CVPixelBufferCreate(NULL, SIDE, SIDE, kCVPixelFormatType_32BGRA,
        (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &out);
    if (!out) return NULL;
    CVPixelBufferLockBaseAddress(out, 0);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(out), SIDE, SIDE, 8, CVPixelBufferGetBytesPerRow(out),
        srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(srgb);
    if (cx) {
        CGContextSetInterpolationQuality(cx, kCGInterpolationHigh);
        CGContextSetRGBFillColor(cx, 1, 1, 1, 1);
        CGContextFillRect(cx, CGRectMake(0, 0, SIDE, SIDE));
        CGContextDrawImage(cx, CGRectMake(0, 0, SIDE, SIDE), img);
        CGContextRelease(cx);
    }
    CVPixelBufferUnlockBaseAddress(out, 0);
    if (!cx) CVPixelBufferRelease(out);
    return cx ? out : NULL;
}

static uint32_t look_at(uint32_t key, float *out) {
    SLItem *it = sl_item(key);
    if (!it) return SL_SEEN_NO_PICTURE;
    MLModel *m = image_model();
    if (!m) return SL_SEEN_NO_MODEL;
    CGImageRef img = picture(it);
    if (!img) return SL_SEEN_NO_PICTURE;
    CVPixelBufferRef in = square(img);
    CGImageRelease(img);
    BOOL ok = in && run(m, @"image", [MLFeatureValue featureValueWithPixelBuffer:in], out);
    CVPixelBufferRelease(in);
    return ok ? SL_SEEN_OK : SL_SEEN_NO_PICTURE;
}

void sl_see(uint32_t key) {
    setup();
    atomic_fetch_add(&g_left, 1);
    @autoreleasepool {
        [g_work addOperationWithBlock:^{ @autoreleasepool {
            SLSeen *r = [SLSeen new];
            r->key = key;
            r->how = look_at(key, r->v);
            NSUInteger n;
            LOCKED([g_seen addObject:r]; n = g_seen.count);
            // Sixteen at a time, so that the window isn't drawn again for every photo.
            if (atomic_fetch_sub(&g_left, 1) == 1 || n % 16 == 0) sl_push_event((sl_event){.kind = SL_EV_SEEN});
        } }];
    }
}

uint32_t sl_seen_next(uint32_t *key, uint32_t *how, float *out, uint64_t cap) {
    setup();
    SLSeen *r;
    @autoreleasepool { LOCKED(r = g_seen.lastObject; if (r) [g_seen removeLastObject]); }
    if (!r) return 0;
    *key = r->key;
    *how = r->how;
    memcpy(out, r->v, MIN(cap, SL_SEEN_N) * sizeof(float));
    return 1;
}

void sl_text_want(const int32_t *tokens, uint64_t n, uint32_t ask) {
    setup();
    @autoreleasepool {
        NSData *in = [NSData dataWithBytes:tokens length:n * sizeof *tokens];
        dispatch_async(g_text_q, ^{ @autoreleasepool {
            SLSeen *r = [SLSeen new];
            MLModel *m = text_model();
            MLMultiArray *a = [[MLMultiArray alloc] initWithShape:@[@1, @77] dataType:MLMultiArrayDataTypeInt32 error:NULL];
            const int32_t *t = in.bytes;
            for (NSInteger i = 0; i < 77; i++) a[i] = @(i < (NSInteger)n ? t[i] : 0);
            r->how = m && a && run(m, @"text", [MLFeatureValue featureValueWithMultiArray:a], r->v) ? SL_SEEN_OK : SL_SEEN_NO_MODEL;
            LOCKED(g_texts[@(ask)] = r);
            sl_push_event((sl_event){.kind = SL_EV_TEXT, .status = ask});
        } });
    }
}

uint32_t sl_text_take(uint32_t ask, float *out, uint64_t cap) {
    setup();
    SLSeen *r;
    @autoreleasepool { LOCKED(r = g_texts[@(ask)]; [g_texts removeObjectForKey:@(ask)]); }
    if (!r || r->how != SL_SEEN_OK) return 0;
    memcpy(out, r->v, MIN(cap, SL_SEEN_N) * sizeof(float));
    return 1;
}
