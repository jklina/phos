// Depth from a single photo: Depth Anything V2 Small, run by Core ML on this Mac, then lined up
// with the photo's edges (a guided filter, He et al.). See docs/image-pipeline.md, "Depth light".
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#include <pthread.h>
#include <simd/simd.h>
#include <stdatomic.h>
#import "depth.h"

static _Atomic int g_state = 1;
static MLModel *g_model;                                    // guarded by g_one, like its use
static pthread_mutex_t g_one = PTHREAD_MUTEX_INITIALIZER;   // a model makes one prediction at a time

int sl_depth_model(void) { return atomic_load(&g_state); }

static MLModel *model(void) {
    if (g_model || atomic_load(&g_state) == 0) return g_model;
    NSURL *at = [NSBundle.mainBundle URLForResource:@"Depth" withExtension:@"mlmodelc"];
    if (!at) at = [NSURL fileURLWithPath:@"native/depth-model/Depth.mlmodelc"];  // tests run outside the app
    NSError *e = nil;
    g_model = [MLModel modelWithContentsOfURL:at configuration:[MLModelConfiguration new] error:&e];
    if (!g_model) fprintf(stderr, "depth model: %s\n", e.localizedDescription.UTF8String ?: "not found");
    return g_model;
}

// DEPTH_W by DEPTH_H numbers, larger is nearer.
static BOOL predict(const float *small, float *out) {
    CVPixelBufferRef in = NULL;
    CVPixelBufferCreate(NULL, DEPTH_W, DEPTH_H, kCVPixelFormatType_32BGRA,
        (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &in);
    if (!in) return NO;
    CVPixelBufferLockBaseAddress(in, 0);
    for (int y = 0; y < DEPTH_H; y++) {
        uint8_t *row = (uint8_t *)CVPixelBufferGetBaseAddress(in) + y * CVPixelBufferGetBytesPerRow(in);
        for (int x = 0; x < DEPTH_W; x++) {
            const float *p = small + (y * DEPTH_W + x) * 4;
            for (int c = 0; c < 3; c++) row[x * 4 + c] = (uint8_t)(simd_clamp(p[2 - c], 0.f, 1.f) * 255 + .5f);
            row[x * 4 + 3] = 255;
        }
    }
    CVPixelBufferUnlockBaseAddress(in, 0);
    NSError *e = nil;
    pthread_mutex_lock(&g_one);
    MLModel *m = model();
    id<MLFeatureProvider> got = nil;
    MLDictionaryFeatureProvider *ask = m ? [[MLDictionaryFeatureProvider alloc]
        initWithDictionary:@{@"image": [MLFeatureValue featureValueWithPixelBuffer:in]} error:&e] : nil;
    if (ask) got = [m predictionFromFeatures:ask error:&e];
    // Loaded only counts once it has run: that is when macOS prepares it for this Mac.
    atomic_store(&g_state, m ? 2 : 0);
    pthread_mutex_unlock(&g_one);
    CVPixelBufferRelease(in);
    if (e) fprintf(stderr, "depth: %s\n", e.localizedDescription.UTF8String);
    CVPixelBufferRef map = [got featureValueForName:@"depth"].imageBufferValue;
    if (!map || CVPixelBufferGetPixelFormatType(map) != kCVPixelFormatType_OneComponent16Half
        || CVPixelBufferGetWidth(map) != DEPTH_W || CVPixelBufferGetHeight(map) != DEPTH_H) return NO;
    CVPixelBufferLockBaseAddress(map, kCVPixelBufferLock_ReadOnly);
    for (int y = 0; y < DEPTH_H; y++) {
        const __fp16 *row = (const __fp16 *)((uint8_t *)CVPixelBufferGetBaseAddress(map) + y * CVPixelBufferGetBytesPerRow(map));
        for (int x = 0; x < DEPTH_W; x++) out[y * DEPTH_W + x] = isfinite((float)row[x]) ? row[x] : 0;
    }
    CVPixelBufferUnlockBaseAddress(map, kCVPixelBufferLock_ReadOnly);
    return YES;
}

static int up(const void *a, const void *b) {
    float x = *(const float *)a, y = *(const float *)b;
    return (x > y) - (x < y);
}

// Stretches the map to 0-1, leaving the outermost 1% out.
static BOOL stretch(float *d) {
    enum { STEP = 7, N = DEPTH_W * DEPTH_H / STEP };
    float *s = malloc(N * sizeof *s);
    if (!s) return NO;
    for (int i = 0; i < N; i++) s[i] = d[i * STEP];
    qsort(s, N, sizeof *s, up);
    float lo = s[N / 100], hi = s[N * 99 / 100];
    free(s);
    // The same distance everywhere, such as a photo of a page: all of it is in the middle.
    for (int i = 0; i < DEPTH_W * DEPTH_H; i++) d[i] = hi - lo < 1e-3f ? .5f : simd_clamp((d[i] - lo) / (hi - lo), 0.f, 1.f);
    return YES;
}

// The average over the square r around each spot, less at the borders. t is scratch space.
static void blur(simd_float4 *a, simd_float4 *t, int w, int h, int r) {
    for (int y = 0; y < h; y++) {
        const simd_float4 *from = a + (size_t)y * w;
        simd_float4 sum = 0;
        for (int x = 0; x < MIN(r, w); x++) sum += from[x];
        for (int x = 0; x < w; x++) {
            if (x + r < w) sum += from[x + r];
            if (x - r - 1 >= 0) sum -= from[x - r - 1];
            t[(size_t)y * w + x] = sum / (float)(MIN(x + r, w - 1) - MAX(x - r, 0) + 1);
        }
    }
    simd_float4 *sum = calloc(w, sizeof *sum);
    if (!sum) return;
    for (int y = 0; y < MIN(r, h); y++) for (int x = 0; x < w; x++) sum[x] += t[(size_t)y * w + x];
    for (int y = 0; y < h; y++) {
        if (y + r < h) for (int x = 0; x < w; x++) sum[x] += t[(size_t)(y + r) * w + x];
        if (y - r - 1 >= 0) for (int x = 0; x < w; x++) sum[x] -= t[(size_t)(y - r - 1) * w + x];
        float n = MIN(y + r, h - 1) - MAX(y - r, 0) + 1;
        for (int x = 0; x < w; x++) a[(size_t)y * w + x] = sum[x] / n;
    }
    free(sum);
}

static float sample(const float *d, float x, float y) {
    x = simd_clamp(x, 0.f, DEPTH_W - 1.f);
    y = simd_clamp(y, 0.f, DEPTH_H - 1.f);
    int i = MIN((int)x, DEPTH_W - 2), j = MIN((int)y, DEPTH_H - 2);
    const float *p = d + j * DEPTH_W + i;
    return simd_mix(simd_mix(p[0], p[1], x - i), simd_mix(p[DEPTH_W], p[DEPTH_W + 1], x - i), y - j);
}

BOOL sl_depth_fit(const float *small, const float *guide, uint32_t w, uint32_t h, __fp16 *out) {
    size_t n = (size_t)w * h;
    float *d = malloc(DEPTH_W * DEPTH_H * sizeof *d);
    // Averages of the color with the depth, their product, and the products of the colors.
    simd_float4 *m = malloc(n * 16), *cd = malloc(n * 16), *s1 = malloc(n * 16), *s2 = malloc(n * 16), *t = malloc(n * 16);
    BOOL ok = d && m && cd && s1 && s2 && t && predict(small, d) && stretch(d);
    if (ok) {
        for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
            size_t i = (size_t)y * w + x;
            const float *g = guide + i * 4;
            float p = sample(d, (x + .5f) / w * DEPTH_W - .5f, (y + .5f) / h * DEPTH_H - .5f);
            m[i] = (simd_float4){g[0], g[1], g[2], p};
            cd[i] = m[i] * p;
            s1[i] = (simd_float4){g[0] * g[0], g[0] * g[1], g[0] * g[2], g[1] * g[1]};
            s2[i] = (simd_float4){g[1] * g[2], g[2] * g[2], 0, 0};
        }
        int r = MAX(2, (int)MAX(w, h) / 100);
        blur(m, t, w, h, r); blur(cd, t, w, h, r); blur(s1, t, w, h, r); blur(s2, t, w, h, r);
        const float eps = 4e-4f;  // how much contrast counts as an edge
        for (size_t i = 0; i < n; i++) {
            simd_float3 c = m[i].xyz;
            float rr = s1[i].x - c.x * c.x + eps, rg = s1[i].y - c.x * c.y, rb = s1[i].z - c.x * c.z,
                  gg = s1[i].w - c.y * c.y + eps, gb = s2[i].x - c.y * c.z, bb = s2[i].y - c.z * c.z + eps;
            simd_float3x3 v = simd_matrix((simd_float3){rr, rg, rb}, (simd_float3){rg, gg, gb}, (simd_float3){rb, gb, bb});
            simd_float3 a = simd_mul(simd_inverse(v), cd[i].xyz - c * m[i].w);
            cd[i] = simd_make_float4(a, m[i].w - simd_dot(a, c));
        }
        blur(cd, t, w, h, r);
        for (size_t i = 0; i < n; i++) for (int c = 0; c < 4; c++) out[i * 4 + c] = cd[i][c];
    }
    free(d); free(m); free(cd); free(s1); free(s2); free(t);
    return ok;
}
