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
    uint8_t small[SL_PRINT_N * SL_PRINT_N];
}
@end
@implementation SLSeen
@end

static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<SLSeen *> *g_seen;
static NSMutableDictionary<NSNumber *, SLSeen *> *g_texts;
static NSMutableArray<MLModel *> *g_image, *g_text;           // copies not in use
static _Atomic BOOL g_no_gpu;                                 // a model failed there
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
        g_image = [NSMutableArray new];
        g_text = [NSMutableArray new];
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
    MLModelConfiguration *how = [MLModelConfiguration new];
    if (atomic_load(&g_no_gpu)) how.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
    MLModel *m = [MLModel modelWithContentsOfURL:at configuration:how error:&e];
    if (!m) fprintf(stderr, "search model: %s\n", e.localizedDescription.UTF8String ?: "not found");
    return m;
}

// One prediction at a time for each copy of a model, so every worker gets its own.
static MLModel *borrow(NSMutableArray<MLModel *> *free, NSString *name) {
    MLModel *m;
    LOCKED(m = free.lastObject; if (m) [free removeLastObject]);
    return m ?: load(name);
}

// Fills out with the model's answer, at length 1. Core ML can throw, see
// native/depth.m; the second try leaves out the graphics chip.
static uint32_t run(NSMutableArray<MLModel *> *free, NSString *name, NSString *input, MLFeatureValue *value, float *out) {
    MLMultiArray *got = nil;
    for (int i = 0; i < 2 && !got; i++) {
        MLModel *m = borrow(free, name);
        if (!m) return SL_SEEN_NO_MODEL;
        NSError *e = nil;
        @try {
            MLDictionaryFeatureProvider *ask = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{input: value} error:&e];
            if (ask) got = [[m predictionFromFeatures:ask error:&e] featureValueForName:@"final_emb_1"].multiArrayValue;
            if (e) fprintf(stderr, "search: %s\n", e.localizedDescription.UTF8String);
        } @catch (NSException *why) { fprintf(stderr, "search: %s\n", why.reason.UTF8String); }
        if (got) LOCKED([free addObject:m]); else {
            // The idle copies were made for the graphics chip too.
            atomic_store(&g_no_gpu, YES);
            LOCKED([free removeAllObjects]);
        }
    }
    if (got.count != SL_SEEN_N) return SL_SEEN_NO_PICTURE;
    double sum = 0;
    for (int i = 0; i < SL_SEEN_N; i++) { out[i] = got[i].floatValue; sum += (double)out[i] * out[i]; }
    if (!isfinite(sum) || sum <= 0) return SL_SEEN_NO_PICTURE;
    for (int i = 0; i < SL_SEEN_N; i++) out[i] /= sqrt(sum);
    return SL_SEEN_OK;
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

static void shrink(CVPixelBufferRef in, uint8_t *out) {
    CVPixelBufferLockBaseAddress(in, kCVPixelBufferLock_ReadOnly);
    const uint8_t *px = CVPixelBufferGetBaseAddress(in);
    size_t row = CVPixelBufferGetBytesPerRow(in);
    for (int i = 0; i < SL_PRINT_N * SL_PRINT_N; i++) {
        int x0 = i % SL_PRINT_N * SIDE / SL_PRINT_N, x1 = (i % SL_PRINT_N + 1) * SIDE / SL_PRINT_N;
        int y0 = i / SL_PRINT_N * SIDE / SL_PRINT_N, y1 = (i / SL_PRINT_N + 1) * SIDE / SL_PRINT_N;
        float sum = 0;
        for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) {
            const uint8_t *p = px + y * row + x * 4;
            sum += .114f * p[0] + .587f * p[1] + .299f * p[2];
        }
        out[i] = (uint8_t)MIN(255, sum / ((x1 - x0) * (y1 - y0)) + .5f);
    }
    CVPixelBufferUnlockBaseAddress(in, kCVPixelBufferLock_ReadOnly);
}

static uint32_t look_at(uint32_t key, float *out, uint8_t *small) {
    SLItem *it = sl_item(key);
    if (!it) return SL_SEEN_NO_PICTURE;
    CGImageRef img = picture(it);
    if (!img) return SL_SEEN_NO_PICTURE;
    CVPixelBufferRef in = square(img);
    CGImageRelease(img);
    if (in) shrink(in, small);
    uint32_t how = in ? run(g_image, @"Search-image", @"image", [MLFeatureValue featureValueWithPixelBuffer:in], out) : SL_SEEN_NO_PICTURE;
    CVPixelBufferRelease(in);
    return how;
}

void sl_see(uint32_t key) {
    setup();
    atomic_fetch_add(&g_left, 1);
    @autoreleasepool {
        [g_work addOperationWithBlock:^{ @autoreleasepool {
            SLSeen *r = [SLSeen new];
            r->key = key;
            r->how = look_at(key, r->v, r->small);
            NSUInteger n;
            LOCKED([g_seen addObject:r]; n = g_seen.count);
            // Sixteen at a time, so that the window isn't drawn again for every photo.
            if (atomic_fetch_sub(&g_left, 1) == 1 || n % 16 == 0) sl_push_event((sl_event){.kind = SL_EV_SEEN});
        } }];
    }
}

uint32_t sl_seen_next(uint32_t *key, uint32_t *how, float *out, uint64_t cap, uint8_t *small, uint64_t small_cap) {
    setup();
    SLSeen *r;
    @autoreleasepool { LOCKED(r = g_seen.lastObject; if (r) [g_seen removeLastObject]); }
    if (!r) return 0;
    *key = r->key;
    *how = r->how;
    memcpy(small, r->small, MIN(small_cap, sizeof r->small));
    memcpy(out, r->v, MIN(cap, SL_SEEN_N) * sizeof(float));
    return 1;
}

void sl_text_want(const int32_t *tokens, uint64_t n, uint32_t ask) {
    setup();
    @autoreleasepool {
        NSData *in = [NSData dataWithBytes:tokens length:n * sizeof *tokens];
        dispatch_async(g_text_q, ^{ @autoreleasepool {
            SLSeen *r = [SLSeen new];
            MLMultiArray *a = [[MLMultiArray alloc] initWithShape:@[@1, @77] dataType:MLMultiArrayDataTypeInt32 error:NULL];
            const int32_t *t = in.bytes;
            for (NSInteger i = 0; i < 77; i++) a[i] = @(i < (NSInteger)n ? t[i] : 0);
            r->how = a ? run(g_text, @"Search-text", @"text", [MLFeatureValue featureValueWithMultiArray:a], r->v) : SL_SEEN_NO_MODEL;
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
