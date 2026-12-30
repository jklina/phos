// Finds the faces in photos (Vision) and turns each into numbers that are alike for the same person
// (AuraFace). Who is who is worked out in src/people.blood. READ ONLY towards Photos.
#import <CoreML/CoreML.h>
#import <Vision/Vision.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include "safelight.h"
#import "library.h"
#import "shared.h"

#define EDGE 1024      // of the picture asked for
#define SIDE 112       // of the square the model takes
#define SMALLEST 32    // a face narrower than this many pixels says too little
#define MOST 40        // faces of one photo

@interface SLFaces : NSObject { @public uint32_t key, how; NSMutableData *data; } @end
@implementation SLFaces
@end

static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<SLFaces *> *g_done;
static NSObject *g_turn;      // held while the model works; it is so quick that one copy is enough
static MLModel *g_model;
static BOOL g_no_gpu;
static _Atomic int g_left;
#define LOCKED(...) do { os_unfair_lock_lock(&g_mu); __VA_ARGS__; os_unfair_lock_unlock(&g_mu); } while (0)

static void setup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ g_done = [NSMutableArray new]; g_turn = [NSObject new]; });
}

static CGPoint middle(VNFaceLandmarkRegion2D *r, CGSize s) {
    const CGPoint *p = [r pointsInImageOfSize:s];
    CGPoint m = {0, 0};
    for (NSUInteger i = 0; i < r.pointCount; i++) { m.x += p[i].x / r.pointCount; m.y += p[i].y / r.pointCount; }
    return m;
}

// The point of r farthest along d.
static CGPoint farthest(VNFaceLandmarkRegion2D *r, CGSize s, CGPoint d) {
    const CGPoint *p = [r pointsInImageOfSize:s];
    CGPoint best = p[0];
    for (NSUInteger i = 1; i < r.pointCount; i++) if (p[i].x * d.x + p[i].y * d.y > best.x * d.x + best.y * d.y) best = p[i];
    return best;
}

// The face turned upright and laid over the places where the model expects the eyes, the tip of the nose
// and the corners of the mouth, as RGB from -1 to 1. Points go up from the bottom, as in Core Graphics.
static BOOL upright(CGImageRef img, VNFaceLandmarks2D *l, float *out) {
    static const double want[5][2] = {{38.2946, 51.6963}, {73.5318, 51.5014}, {56.0252, 71.7366}, {41.5493, 92.3655}, {70.7299, 92.2041}};
    if (!l.leftEye.pointCount || !l.rightEye.pointCount || !l.outerLips.pointCount || !l.noseCrest.pointCount) return NO;
    CGSize s = {CGImageGetWidth(img), CGImageGetHeight(img)};
    CGPoint a = middle(l.leftEye, s), b = middle(l.rightEye, s), m = middle(l.outerLips, s);
    CGPoint down = {m.x - (a.x + b.x) / 2, m.y - (a.y + b.y) / 2};
    CGPoint right = {-down.y, down.x}, left = {down.y, -down.x};  // as seen in the picture, whichever way the face is turned
    if ((b.x - a.x) * right.x + (b.y - a.y) * right.y < 0) { CGPoint t = a; a = b; b = t; }
    CGPoint p[5] = {a, b, farthest(l.noseCrest, s, down), farthest(l.outerLips, s, left), farthest(l.outerLips, s, right)};
    // The best fit by moving, turning and scaling only.
    double px = 0, py = 0, qx = 0, qy = 0, c = 0, d = 0, n = 0;
    for (int i = 0; i < 5; i++) { px += p[i].x / 5; py += p[i].y / 5; qx += want[i][0] / 5; qy += (SIDE - want[i][1]) / 5; }
    for (int i = 0; i < 5; i++) {
        double x = p[i].x - px, y = p[i].y - py, u = want[i][0] - qx, v = SIDE - want[i][1] - qy;
        c += x * u + y * v; d += x * v - y * u; n += x * x + y * y;
    }
    if (n < 1) return NO;
    c /= n; d /= n;
    uint8_t rgba[SIDE * SIDE * 4];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(rgba, SIDE, SIDE, 8, SIDE * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    if (!cx) return NO;
    CGContextSetRGBFillColor(cx, 0, 0, 0, 1);
    CGContextFillRect(cx, CGRectMake(0, 0, SIDE, SIDE));
    CGContextSetInterpolationQuality(cx, kCGInterpolationHigh);
    CGContextConcatCTM(cx, CGAffineTransformMake(c, d, -d, c, qx - c * px + d * py, qy - d * px - c * py));
    CGContextDrawImage(cx, CGRectMake(0, 0, s.width, s.height), img);
    CGContextRelease(cx);
    for (int k = 0; k < 3; k++) for (int i = 0; i < SIDE * SIDE; i++) out[k * SIDE * SIDE + i] = rgba[i * 4 + k] / 127.5f - 1;
    return YES;
}

// Fills out with SL_FACE_N numbers, 128 being zero. NO when there is no answer.
static BOOL number(MLMultiArray *in, uint8_t *out, BOOL *broken) {
    @synchronized (g_turn) {
        MLMultiArray *got = nil;
        for (int i = 0; i < 2 && !got; i++) {
            if (!g_model) g_model = sl_model(@"Face", @"face-model", g_no_gpu);
            if (!g_model) { *broken = YES; return NO; }
            got = [sl_ask(g_model, @{@"data": [MLFeatureValue featureValueWithMultiArray:in]}, "faces") featureValueForName:@"embedding"].multiArrayValue;
            if (!got) { g_no_gpu = YES; g_model = nil; }
        }
        if (got.count != SL_FACE_N) return NO;
        float v[SL_FACE_N], most = 0;
        for (int i = 0; i < SL_FACE_N; i++) { v[i] = got[i].floatValue; most = MAX(most, fabsf(v[i])); }
        if (!isfinite(most) || most <= 0) return NO;
        for (int i = 0; i < SL_FACE_N; i++) out[i] = (uint8_t)lroundf(v[i] * 127 / most + 128);
        return YES;
    }
}

static void put16(uint8_t *at, double part) {
    uint32_t v = (uint32_t)lround(MIN(1, MAX(0, part)) * 65535);
    at[0] = v & 255; at[1] = v >> 8;
}

static uint32_t look_for(uint32_t key, NSMutableData *data) {
    SLItem *it = sl_item(key);
    CGImageRef img = it ? sl_item_picture(it, EDGE) : NULL;
    if (!img) return SL_SEEN_NO_PICTURE;
    double wide = CGImageGetWidth(img);
    VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:img options:@{}];
    VNDetectFaceLandmarksRequest *find = [VNDetectFaceLandmarksRequest new];
    VNDetectFaceCaptureQualityRequest *rate = [VNDetectFaceCaptureQualityRequest new];
    NSError *e = nil;
    BOOL ok = [h performRequests:@[find] error:&e];
    NSArray<VNFaceObservation *> *faces = [find.results sortedArrayUsingComparator:^(VNFaceObservation *a, VNFaceObservation *b) {
        return [@(b.boundingBox.size.width) compare:@(a.boundingBox.size.width)];
    }];
    if (faces.count) {
        rate.inputFaceObservations = faces;
        if (![h performRequests:@[rate] error:NULL]) rate = nil;
    }
    uint32_t how = ok ? SL_SEEN_OK : SL_SEEN_NO_PICTURE;
    MLMultiArray *in = faces.count ? [[MLMultiArray alloc] initWithShape:@[@1, @3, @SIDE, @SIDE] dataType:MLMultiArrayDataTypeFloat32 error:NULL] : nil;
    for (NSUInteger i = 0; in && i < faces.count && data.length < MOST * SL_FACE_SIZE; i++) {
        VNFaceObservation *f = faces[i];
        CGRect b = f.boundingBox;
        uint8_t one[SL_FACE_SIZE];
        BOOL broken = NO;
        if (b.size.width * wide < SMALLEST || f.confidence < .5 || !upright(img, f.landmarks, in.dataPointer)) continue;
        if (!number(in, one + 10, &broken)) { if (broken) { how = SL_SEEN_NO_MODEL; break; } continue; }
        put16(one, b.origin.x);
        put16(one + 2, 1 - b.origin.y - b.size.height);
        put16(one + 4, b.size.width);
        put16(one + 6, b.size.height);
        NSNumber *good = i < rate.results.count ? rate.results[i].faceCaptureQuality : nil;
        one[8] = sl_byte(good ? good.floatValue : .5f);
        one[9] = (uint8_t)MIN(255, b.size.width * wide / 2);
        [data appendBytes:one length:sizeof one];
    }
    CGImageRelease(img);
    return how;
}

void sl_face_look(uint32_t key) {
    setup();
    atomic_fetch_add(&g_left, 1);
    @autoreleasepool {
        [sl_seen_work() addOperationWithBlock:^{ @autoreleasepool {
            SLFaces *r = [SLFaces new];
            r->key = key;
            r->data = [NSMutableData new];
            r->how = look_for(key, r->data);
            NSUInteger n;
            LOCKED([g_done addObject:r]; n = g_done.count);
            BOOL last = atomic_fetch_sub(&g_left, 1) == 1;
            if (last) @synchronized (g_turn) { if (!atomic_load(&g_left)) g_model = nil; }  // 130 MB
            if (last || n % 16 == 0) sl_push_event((sl_event){.kind = SL_EV_FACES});
        } }];
    }
}

uint32_t sl_faces_next(uint32_t *key, uint32_t *how, uint8_t *out, uint64_t cap, uint64_t *len) {
    setup();
    SLFaces *r;
    @autoreleasepool { LOCKED(r = g_done.lastObject; if (r) [g_done removeLastObject]); }
    if (!r) return 0;
    *key = r->key;
    *how = r->how;
    *len = MIN(cap, r->data.length);
    memcpy(out, r->data.bytes, *len);
    return 1;
}
