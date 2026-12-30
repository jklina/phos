// Depth of a photo: what the camera saved, or else a guess by Depth Anything V2 Small, run by Core
// ML on this Mac. Then lined up with the photo's edges (a guided filter, He et al.). See docs/image-pipeline.md, "Depth light".
#import <AVFoundation/AVFoundation.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#include <pthread.h>
#include <simd/simd.h>
#include <stdatomic.h>
#import "depth.h"
#import "shared.h"

static _Atomic int g_state = 1;
static MLModel *g_model;                                    // guarded by g_one, like its use
static pthread_mutex_t g_one = PTHREAD_MUTEX_INITIALIZER;   // a model makes one prediction at a time

int sl_depth_model(void) { return atomic_load(&g_state); }

static BOOL g_no_gpu;                                       // it failed there; guarded by g_one

static MLModel *model(void) {
    if (!g_model && atomic_load(&g_state) != 0) g_model = sl_model(@"Depth", @"depth-model", g_no_gpu);
    return g_model;
}

// DEPTH_W by DEPTH_H numbers, larger is nearer.
static BOOL predict(const float *small, float *out) {
    CVPixelBufferRef in = sl_buffer(DEPTH_W, DEPTH_H, kCVPixelFormatType_32BGRA);
    if (!in) return NO;
    CVPixelBufferLockBaseAddress(in, 0);
    sl_buffer_fill(in, small, DEPTH_W, DEPTH_H);
    CVPixelBufferUnlockBaseAddress(in, 0);
    pthread_mutex_lock(&g_one);
    MLModel *m = nil;
    id<MLFeatureProvider> got = nil;
    for (int i = 0; i < 2 && !got; i++) {
        m = model();
        if (!m) break;
        got = sl_ask(m, @{@"image": [MLFeatureValue featureValueWithPixelBuffer:in]}, "depth");
        if (!got) { g_model = nil; g_no_gpu = YES; }
    }
    // Loaded only counts once it has run: that is when macOS prepares it for this Mac.
    atomic_store(&g_state, m ? 2 : 0);
    pthread_mutex_unlock(&g_one);
    CVPixelBufferRelease(in);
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

float *sl_depth_given(CGImageSourceRef src, size_t ix, double aspect) {
    @autoreleasepool {
        AVDepthData *got = nil;
        for (id kind in @[(id)kCGImageAuxiliaryDataTypeDisparity, (id)kCGImageAuxiliaryDataTypeDepth]) {
            NSDictionary *info = got ? nil : CFBridgingRelease(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, ix, (__bridge CFStringRef)kind));
            if (info) got = [AVDepthData depthDataFromDictionaryRepresentation:info error:NULL];
        }
        if (!got) return NULL;
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, ix, NULL));
        int turn = [props[(id)kCGImagePropertyOrientation] intValue];
        if (turn > 1 && turn <= 8) got = [got depthDataByApplyingExifOrientation:turn];
        got = [got depthDataByConvertingToDepthDataType:kCVPixelFormatType_DisparityFloat32];
        CVPixelBufferRef map = got.depthDataMap;
        size_t w = map ? CVPixelBufferGetWidth(map) : 0, h = map ? CVPixelBufferGetHeight(map) : 0;
        // A photo cropped since would no longer fit its map.
        if (w < 32 || h < 32 || fabs((double)w / h / aspect - 1) > .03) return NULL;
        float *out = malloc(DEPTH_W * DEPTH_H * sizeof *out);
        if (!out) return NULL;
        CVPixelBufferLockBaseAddress(map, kCVPixelBufferLock_ReadOnly);
        const uint8_t *base = CVPixelBufferGetBaseAddress(map);
        size_t row = CVPixelBufferGetBytesPerRow(map), holes = 0;
        float lo = INFINITY, hi = -INFINITY;
        for (int y = 0; y < DEPTH_H; y++) {
            float last = NAN;
            for (int x = 0; x < DEPTH_W; x++) {
                float fx = simd_clamp((x + .5f) / DEPTH_W * w - .5f, 0.f, w - 1.f), fy = simd_clamp((y + .5f) / DEPTH_H * h - .5f, 0.f, h - 1.f);
                size_t i = MIN((size_t)fx, w - 2), j = MIN((size_t)fy, h - 2);
                float sum = 0, all = 0;
                for (int k = 0; k < 4; k++) {  // spots the camera couldn't measure don't count
                    float v = ((const float *)(base + (j + k / 2) * row))[i + k % 2];
                    float part = (k % 2 ? fx - i : 1 - fx + i) * (k / 2 ? fy - j : 1 - fy + j);
                    if (isfinite(v)) { sum += v * part; all += part; }
                }
                if (all > 1e-3f) { last = sum / all; lo = MIN(lo, last); hi = MAX(hi, last); } else holes++;
                out[y * DEPTH_W + x] = last;
            }
            for (int x = DEPTH_W - 2; x >= 0; x--) if (isnan(out[y * DEPTH_W + x])) out[y * DEPTH_W + x] = out[y * DEPTH_W + x + 1];
        }
        CVPixelBufferUnlockBaseAddress(map, kCVPixelBufferLock_ReadOnly);
        for (int i = DEPTH_W; i < DEPTH_W * DEPTH_H; i++) if (isnan(out[i])) out[i] = out[i - DEPTH_W];
        for (int i = DEPTH_W * (DEPTH_H - 1) - 1; i >= 0; i--) if (isnan(out[i])) out[i] = out[i + DEPTH_W];
        // Everything far off looks the same to the camera's sensors (disparity is 1 / meters). The model does better.
        if (holes > DEPTH_W * DEPTH_H / 5 || !(hi - lo > .05f)) { free(out); return NULL; }
        return out;
    }
}


// Stretches the map to 0-1, leaving the outermost 1% out. floor: what 0 was, as a part of what 1 was;
// near 0 when the farthest things are as good as endlessly far.
static BOOL stretch(float *d, float *floor) {
    enum { STEP = 7, N = DEPTH_W * DEPTH_H / STEP };
    float *s = malloc(N * sizeof *s);
    if (!s) return NO;
    for (int i = 0; i < N; i++) s[i] = d[i * STEP];
    qsort(s, N, sizeof *s, sl_by_size);
    float lo = s[N / 100], hi = s[N * 99 / 100];
    free(s);
    *floor = hi > 0 ? simd_clamp(lo / hi, 0.f, 1.f) : 0;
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

static float gentler(float a, float b) { return a * b <= 0 ? 0 : fabsf(a) < fabsf(b) ? a : b; }

void sl_light_find(const float *guide, const __fp16 *shape, uint32_t w, uint32_t h, float sun[6]) {
    enum { N = 64 };  // blocks along the long edge
    float k = (float)N / MAX(w, h);
    int cols = MAX(1, (int)ceilf(w * k)), rows = MAX(1, (int)ceilf(h * k));
    simd_float4 sum[N * N] = {0};  // linear light, and how many pixels
    float near[N * N] = {0}, score[N * N], best = 1e-6f;
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) {
        size_t i = (size_t)y * w + x;
        int c = MIN((int)(y * k), rows - 1) * N + MIN((int)(x * k), cols - 1);
        sum[c] += (simd_float4){powf(MAX(guide[i * 4], 0), 2.2f), powf(MAX(guide[i * 4 + 1], 0), 2.2f), powf(MAX(guide[i * 4 + 2], 0), 2.2f), 1};
        near[c] += shape[i * 4 + 2];
    }
    const simd_float3 eye = {.2126f, .7152f, .0722f};
    for (int c = 0; c < N * N; c++) if (sum[c].w > 0) { near[c] /= sum[c].w; sum[c] /= sum[c].w; }
    // Bright itself, and in bright surroundings: that tells the sun's side of a white sky.
    int at = 0;
    for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
        float tight = 0, tw = 0, wide = 0, ww = 0, warm = 0;
        for (int v = MAX(0, y - 12); v <= MIN(rows - 1, y + 12); v++) for (int u = MAX(0, x - 12); u <= MIN(cols - 1, x + 12); u++) {
            float r = (u - x) * (u - x) + (v - y) * (v - y), l = simd_dot(sum[v * N + u].xyz, eye), a = expf(-r / 3), b = expf(-r / 60);
            tight += l * a; tw += a; wide += l * b; ww += b;
            warm += b * (sum[v * N + u].x - sum[v * N + u].z);
        }
        int c = y * N + x;
        // Lights are mostly far off and high up; what they shine on isn't.
        score[c] = (.7f * tight / tw + .3f * wide / ww) * (1 - .5f * MIN(near[c] * 2, 1.f)) * (1 - .35f * y / rows);
        score[c] *= 1 + .6f * simd_clamp(warm / wide, 0.f, .8f);  // the sun's side of a sky is the warm one
        if (score[c] > best) { best = score[c]; at = c; }
    }
    int ax = at % N, ay = at / N;
    simd_float3 color = 0;
    float mx = 0, my = 0, all = 1e-6f, most = 1e-6f, bright = 0;
    for (int y = MAX(0, ay - 12); y <= MIN(rows - 1, ay + 12); y++) for (int x = MAX(0, ax - 12); x <= MIN(cols - 1, ax + 12); x++) {
        int c = y * N + x;
        float r = (x - ax) * (x - ax) + (y - ay) * (y - ay), a = MAX(score[c] / best - .93f, 0) * expf(-r / 40), l = simd_dot(sum[c].xyz, eye);
        mx += a * (x + .5f); my += a * (y + .5f); all += a;
        // The light itself is often burnt out to white; what is around it still has its color.
        float b = l * l * (1.02f - simd_reduce_min(simd_min(sum[c].xyz, 1))) * expf(-r / 60);
        color += b * sum[c].xyz; most += b;
        if (r <= 2) bright = MAX(bright, l);
    }
    color /= most;
    float top = MAX(simd_reduce_max(color), 1e-4f);
    sun[0] = MIN(mx / all / k / w, 1); sun[1] = MIN(my / all / k / h, 1);
    for (int c = 0; c < 3; c++) sun[2 + c] = color[c] / top;
    sun[5] = powf(MIN(bright, 1), 1 / 2.2f);
}

BOOL sl_depth_fit(const float *small, const float *given, const float *guide, uint32_t w, uint32_t h,
                  __fp16 *map, __fp16 *shape, float air[3]) {
    size_t n = (size_t)w * h;
    float *d = malloc(DEPTH_W * DEPTH_H * sizeof *d);
    // Averages of the color with the depth, their product, and the products of the colors.
    simd_float4 *m = malloc(n * 16), *cd = malloc(n * 16), *s1 = malloc(n * 16), *s2 = malloc(n * 16), *t = malloc(n * 16);
    BOOL ok = d && m && cd && s1 && s2 && t;
    if (ok && given) memcpy(d, given, DEPTH_W * DEPTH_H * sizeof *d);
    else ok = ok && predict(small, d);
    float floor = 0;
    ok = ok && stretch(d, &floor);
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
        simd_float3 far = 0;
        float all = 1e-6f;
        for (size_t i = 0; i < n; i++) {
            for (int c = 0; c < 4; c++) map[i * 4 + c] = cd[i][c];
            simd_float3 g = {guide[i * 4], guide[i * 4 + 1], guide[i * 4 + 2]};
            float p = simd_clamp(simd_dot(cd[i].xyz, g) + cd[i].w, 0.f, 1.f), away = (1 - p) * (1 - p);
            m[i] = p;
            far += g * away * away;
            all += away * away;
        }
        // Fog has the color of the distance, but paler and brighter.
        far /= all;
        far = simd_mix((simd_float3)simd_dot(far, (simd_float3){.2126f, .7152f, .0722f}), far, (simd_float3).6f);
        far += (1 - far) * .35f;
        for (int c = 0; c < 3; c++) air[c] = far[c];
        // Slopes, from the side where depth changes least: across an outline there is none.
        int s = MAX(1, (int)MAX(w, h) / 256), soft = MAX(1, (int)MAX(w, h) / 200);
        float k = (float)MAX(w, h) / s;
        for (int y = 0; y < (int)h; y++) for (int x = 0; x < (int)w; x++) {
            size_t i = (size_t)y * w + x;
            float p = m[i].x;
            s1[i] = (simd_float4){
                gentler(p - m[(size_t)y * w + MAX(x - s, 0)].x, m[(size_t)y * w + MIN(x + s, (int)w - 1)].x - p) * k,
                gentler(p - m[(size_t)MAX(y - s, 0) * w + x].x, m[(size_t)MIN(y + s, (int)h - 1) * w + x].x - p) * k, 0, 0};
        }
        blur(s1, t, w, h, soft); blur(s1, t, w, h, soft);
        int fine = MAX(1, soft / 2);  // single hairs would draw lines in shadows
        blur(m, t, w, h, fine); blur(m, t, w, h, fine);
        for (size_t i = 0; i < n; i++) {
            shape[i * 4] = s1[i].x;
            shape[i * 4 + 1] = s1[i].y;
            shape[i * 4 + 2] = m[i].x;
            shape[i * 4 + 3] = floor + (1 - floor) * m[i].x;
        }
    }
    free(d); free(m); free(cd); free(s1); free(s2); free(t);
    return ok;
}
