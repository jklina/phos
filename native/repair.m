// Removing things from photos, the quick way: LaMa, run by Core ML on this Mac, fills in what was brushed
// over. fill.m does it with a larger model; both end in the patches made here. What
// comes out is a patch, a small picture with a soft-edged mask, which render.m lays over the photo at
// any size. The photo itself is never changed. See docs/image-pipeline.md, "Repairs".
#import <CoreGraphics/CoreGraphics.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#include <pthread.h>
#include "safelight.h"
#import "render.h"
#import "repair.h"

#define SIDE 800         // the square picture the model takes
#define PATCH_MOST 1600  // the longest side of a patch in pixels
#define VIEW 3.3         // how wide it looks, in holes; at 2.2 it saw too little to go by

// ---- the model; only used on queue() ----

static MLModel *g_model;
static BOOL g_no_gpu;    // it failed there

static dispatch_queue_t queue(void) {
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{ q = dispatch_queue_create("safelight.repair", dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
    return q;
}

static MLModel *model(void) {
    if (g_model) return g_model;
    NSURL *at = [NSBundle.mainBundle URLForResource:@"Repair" withExtension:@"mlmodelc"];
    if (!at) at = [NSURL fileURLWithPath:@"native/repair-model/Repair.mlmodelc"];  // tests run outside the app
    NSError *e = nil;
    MLModelConfiguration *how = [MLModelConfiguration new];
    if (g_no_gpu) how.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
    g_model = [MLModel modelWithContentsOfURL:at configuration:how error:&e];
    if (!g_model) fprintf(stderr, "repair model: %s\n", e.localizedDescription.UTF8String ?: "not found");
    return g_model;
}

static CVPixelBufferRef buffer(OSType kind) {
    CVPixelBufferRef b = NULL;
    CVPixelBufferCreate(NULL, SIDE, SIDE, kind, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &b);
    return b;
}

static uint8_t byte_of(float v) { return (uint8_t)(MIN(MAX(v, 0), 1) * 255 + .5f); }

// rgba: SIDE by SIDE, 0-1. mask: the same size, what to fill in. Returns RGB, 0-1, yours to free.
static float *fill_in(const float *rgba, const uint8_t *mask) {
    CVPixelBufferRef in = buffer(kCVPixelFormatType_32BGRA), hole = buffer(kCVPixelFormatType_OneComponent8);
    float *out = NULL;
    if (in && hole) {
        CVPixelBufferLockBaseAddress(in, 0);
        CVPixelBufferLockBaseAddress(hole, 0);
        for (int y = 0; y < SIDE; y++) {
            uint8_t *a = (uint8_t *)CVPixelBufferGetBaseAddress(in) + y * CVPixelBufferGetBytesPerRow(in);
            uint8_t *b = (uint8_t *)CVPixelBufferGetBaseAddress(hole) + y * CVPixelBufferGetBytesPerRow(hole);
            for (int x = 0; x < SIDE; x++) {
                const float *p = rgba + (y * SIDE + x) * 4;
                for (int c = 0; c < 3; c++) a[x * 4 + c] = byte_of(p[2 - c]);
                a[x * 4 + 3] = 255;
                b[x] = mask[y * SIDE + x] ? 255 : 0;
            }
        }
        CVPixelBufferUnlockBaseAddress(hole, 0);
        CVPixelBufferUnlockBaseAddress(in, 0);
        id<MLFeatureProvider> got = nil;
        NSError *e = nil;
        for (int i = 0; i < 2 && !got; i++) {  // like depth.m: it can throw on the graphics chip
            MLModel *m = model();
            if (!m) break;
            @try {
                MLDictionaryFeatureProvider *ask = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{
                    @"image": [MLFeatureValue featureValueWithPixelBuffer:in],
                    @"mask": [MLFeatureValue featureValueWithPixelBuffer:hole]} error:&e];
                if (ask) got = [m predictionFromFeatures:ask error:&e];
            } @catch (NSException *why) { fprintf(stderr, "repair: %s\n", why.reason.UTF8String); }
            if (!got) { g_model = nil; g_no_gpu = YES; }
        }
        CVPixelBufferRef to = [got featureValueForName:@"output"].imageBufferValue;
        if (to && CVPixelBufferGetWidth(to) == SIDE && CVPixelBufferGetHeight(to) == SIDE
            && CVPixelBufferGetPixelFormatType(to) == kCVPixelFormatType_32BGRA) out = malloc(SIDE * SIDE * 3 * sizeof *out);
        else fprintf(stderr, "repair: %s\n", e.localizedDescription.UTF8String ?: "no picture came out");
        if (out) {
            CVPixelBufferLockBaseAddress(to, kCVPixelBufferLock_ReadOnly);
            for (int y = 0; y < SIDE; y++) {
                const uint8_t *a = (const uint8_t *)CVPixelBufferGetBaseAddress(to) + y * CVPixelBufferGetBytesPerRow(to);
                for (int x = 0; x < SIDE; x++) for (int c = 0; c < 3; c++) out[(y * SIDE + x) * 3 + c] = a[x * 4 + 2 - c] / 255.f;
            }
            CVPixelBufferUnlockBaseAddress(to, kCVPixelBufferLock_ReadOnly);
        }
    }
    if (in) CVPixelBufferRelease(in);
    if (hole) CVPixelBufferRelease(hole);
    return out;
}

#define CELL 4
#define CELLS (SIDE / CELL)

// The fill can be a shade off where it meets the photo, which shows as a line in a sky. This takes the
// difference along the edge and spreads it over the inside, ever weaker, so that the edge goes.
static void settle(float *out, const float *rgba, const uint8_t *mask) {
    float *off = calloc(CELLS * CELLS * 3, sizeof *off);
    int *n = calloc(CELLS * CELLS, sizeof *n);
    uint8_t *in = calloc(CELLS * CELLS, 1);  // 1 inside, 2 at the edge
    if (off && n && in) {
        static const int dx[4] = {1, -1, 0, 0}, dy[4] = {0, 0, 1, -1};
        for (int y = 1; y < SIDE - 1; y++) for (int x = 1; x < SIDE - 1; x++) {
            int i = y * SIDE + x, cell = y / CELL * CELLS + x / CELL;
            if (!mask[i]) continue;
            if (!in[cell]) in[cell] = 1;
            for (int k = 0; k < 4; k++) {
                int o = i + dy[k] * SIDE + dx[k];
                if (mask[o]) continue;
                float d[3], most = 0;
                for (int c = 0; c < 3; c++) { d[c] = rgba[o * 4 + c] - out[i * 3 + c]; most = MAX(most, fabsf(d[c])); }
                if (most > .1f) continue;  // the edge of something, not a shade
                for (int c = 0; c < 3; c++) off[cell * 3 + c] += d[c];
                n[cell]++;
            }
        }
        for (int i = 0; i < CELLS * CELLS; i++) if (n[i] > 1) { in[i] = 2; for (int c = 0; c < 3; c++) off[i * 3 + c] /= n[i]; }
            else for (int c = 0; c < 3; c++) off[i * 3 + c] = 0;
        for (int k = 0; k < 400; k++) for (int y = 0; y < CELLS; y++) for (int x = 0; x < CELLS; x++) {
            int i = y * CELLS + x;
            if (in[i] != 1) continue;
            float sum[3] = {0}; int count = 0;
            for (int j = 0; j < 4; j++) {
                int u = x + dx[j], v = y + dy[j];
                if (u < 0 || v < 0 || u >= CELLS || v >= CELLS || !in[v * CELLS + u]) continue;
                for (int c = 0; c < 3; c++) sum[c] += off[(v * CELLS + u) * 3 + c];
                count++;
            }
            if (count) for (int c = 0; c < 3; c++) off[i * 3 + c] += 1.85f * (sum[c] / count - off[i * 3 + c]);
        }
        for (int y = 0; y < SIDE; y++) for (int x = 0; x < SIDE; x++) {
            if (!mask[y * SIDE + x]) continue;
            float fx = (x + .5f) / CELL - .5f, fy = (y + .5f) / CELL - .5f, all = 0, sum[3] = {0};
            int i = floorf(fx), j = floorf(fy);
            for (int b = 0; b < 2; b++) for (int a = 0; a < 2; a++) {
                int u = i + a, v = j + b;
                if (u < 0 || v < 0 || u >= CELLS || v >= CELLS || !in[v * CELLS + u]) continue;
                float w = (a ? fx - i : 1 - fx + i) * (b ? fy - j : 1 - fy + j);
                for (int c = 0; c < 3; c++) sum[c] += w * off[(v * CELLS + u) * 3 + c];
                all += w;
            }
            if (all > 0) for (int c = 0; c < 3; c++) out[(y * SIDE + x) * 3 + c] += sum[c] / all;
        }
    }
    free(off); free(n); free(in);
}

// ---- the brush ----

// The brushed area seen in `area` (photo pixels) as w by h bytes: 255 inside, fading out over `grow`
// photo pixels in `steps`, or with 1 step solid to the end.
uint8_t *sl_brushed(const float *spots, uint64_t n, BOOL fill, CGRect area, CGSize photo, int w, int h, double grow, int steps) {
    uint8_t *px = calloc((size_t)w * h, 1);
    CGColorSpaceRef gray = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    CGContextRef cx = px ? CGBitmapContextCreate(px, w, h, 8, w, gray, (CGBitmapInfo)kCGImageAlphaNone) : NULL;
    CGColorSpaceRelease(gray);
    if (!cx) { free(px); return NULL; }
    CGContextTranslateCTM(cx, 0, h);
    CGContextScaleCTM(cx, w / area.size.width, -h / area.size.height);
    CGContextTranslateCTM(cx, -area.origin.x, -area.origin.y);
    CGContextSetLineCap(cx, kCGLineCapRound);
    CGContextSetLineJoin(cx, kCGLineJoinRound);
    double longest = MAX(photo.width, photo.height);
    for (int k = steps - 1; k >= 0; k--) {
        double more = steps == 1 ? grow : grow * k / steps;
        CGContextSetGrayFillColor(cx, 1 - (double)k / steps, 1);
        CGContextSetGrayStrokeColor(cx, 1 - (double)k / steps, 1);
        for (uint64_t i = 0; i < n;) {
            uint64_t from = i;
            double r = spots[i * 4 + 2] * longest;
            CGContextBeginPath(cx);
            CGContextMoveToPoint(cx, spots[i * 4] * photo.width, spots[i * 4 + 1] * photo.height);
            for (i++; i < n && spots[i * 4 + 3] != 0; i++) CGContextAddLineToPoint(cx, spots[i * 4] * photo.width, spots[i * 4 + 1] * photo.height);
            if (i == from + 1) CGContextAddLineToPoint(cx, spots[from * 4] * photo.width + .01, spots[from * 4 + 1] * photo.height);
            CGContextSetLineWidth(cx, 2 * (r + more));
            if (fill && i > from + 2) CGContextClosePath(cx);
            CGContextDrawPath(cx, fill && i > from + 2 ? kCGPathFillStroke : kCGPathStroke);
        }
    }
    CGContextRelease(cx);
    return px;
}

// ---- grain ----

static int by_size(const void *a, const void *b) { float x = *(const float *)a, y = *(const float *)b; return (x > y) - (x < y); }

// How strong the finest variation is where want says so. Half of all spots vary less: lines and leaves
// hardly count. at: the brightness of a spot.
static float grain_of(int w, int h, BOOL (^want)(int x, int y), float (^at)(int x, int y)) {
    int step = MAX(1, (int)sqrt((double)w * h / 40000));
    float *v = malloc(((size_t)(w / step) + 1) * (h / step + 1) * sizeof *v);
    size_t n = 0;
    for (int y = 1; v && y < h - 1; y += step) for (int x = 1; x < w - 1; x += step)
        if (want(x, y)) v[n++] = fabsf(at(x, y) - (at(x - 1, y) + at(x + 1, y) + at(x, y - 1) + at(x, y + 1)) / 4);
    float out = 0;
    if (n > 50) { qsort(v, n, sizeof *v, by_size); out = v[n / 2] * 1.4826f / sqrtf(1.25f); }
    free(v);
    return out;
}

static float some_noise(uint32_t *seed) {  // about normal, 1 wide
    float sum = 0;
    for (int i = 0; i < 4; i++) {
        *seed ^= *seed << 13; *seed ^= *seed >> 17; *seed ^= *seed << 5;
        sum += *seed / 4294967296.f - .5f;
    }
    return sum * 1.7320508f;
}

// ---- detail ----

// What the model saw is blown up again, so its fill is softer than the photo. The detail that is missing
// comes from the photo itself: for each piece of the fill, the finest part of a spot nearby that looks
// alike once both are blurred. Only from even spots, such as grass, water or plaster: a copied line shows.
#define FEW 4       // samples along a piece
#define DIMS (FEW * FEW * 3)
#define SPOTS 4000  // places to copy from, at most

#define EVEN 3.5f    // how much more detail one part of a spot may have than the whole
#define REUSE .0004f // what counts against a spot, next to how much it differs: each time it was used,
#define TURN .003f   // and lines that run another way
#define FAR_OFF .09f // differs so much that nothing is copied
#define CLOSE 32    // of those that look most alike, how many vote on what is usual

typedef struct { int x, y, used; float strong, runs[2], fine[2], look[DIMS]; } spot;  // runs: see direction()

static void blur(float *px, int w, int h, float s) {  // RGB
    int r = MAX(1, (int)ceilf(s * 2.5f));
    float *k = malloc((2 * r + 1) * sizeof *k), *mid = malloc((size_t)w * h * 3 * sizeof *mid), sum = 0;
    if (k && mid) {
        for (int i = -r; i <= r; i++) sum += k[i + r] = expf(-i * i / (2 * s * s));
        for (int i = 0; i <= 2 * r; i++) k[i] /= sum;
        dispatch_apply(h, DISPATCH_APPLY_AUTO, ^(size_t y) {
            const float *from = px + y * w * 3;
            for (int x = 0; x < w; x++) {
                float a = 0, b = 0, c = 0;
                for (int i = -r; i <= r; i++) {
                    const float *p = from + MIN(MAX(x + i, 0), w - 1) * 3;
                    a += k[i + r] * p[0]; b += k[i + r] * p[1]; c += k[i + r] * p[2];
                }
                float *to = mid + (y * w + x) * 3;
                to[0] = a; to[1] = b; to[2] = c;
            }
        });
        dispatch_apply(h, DISPATCH_APPLY_AUTO, ^(size_t y) {
            float *to = px + y * w * 3;
            memset(to, 0, (size_t)w * 3 * sizeof *to);
            for (int i = -r; i <= r; i++) {
                const float *from = mid + (size_t)MIN(MAX((int)y + i, 0), h - 1) * w * 3;
                float by = k[i + r];
                for (int x = 0; x < w * 3; x++) to[x] += by * from[x];
            }
        });
    }
    free(k); free(mid);
}

static float light(const float *p) { return .2126f * p[0] + .7152f * p[1] + .0722f * p[2]; }

static void look_at(const float *low, int w, int x, int y, int piece, float *look) {
    for (int b = 0; b < FEW; b++) for (int a = 0; a < FEW; a++)
        memcpy(look + (b * FEW + a) * 3, low + ((size_t)(y + (2 * b + 1) * piece / (2 * FEW)) * w + x + (2 * a + 1) * piece / (2 * FEW)) * 3, 12);
}

// Whether the detail is spread evenly over a piece, rather than being a line or an edge.
static BOOL is_even(const float *px, const float *low, int w, int x, int y, int piece) {
    float all = 0, most = 0;
    int part = piece / 4;
    for (int b = 0; b < 4; b++) for (int a = 0; a < 4; a++) {
        float sum = 0;
        for (int v = 0; v < part; v += 2) for (int u = 0; u < part; u += 2) {
            size_t i = ((size_t)(y + b * part + v) * w + x + a * part + u) * 3;
            float d = light(px + i) - light(low + i);
            sum += d * d;
        }
        all += sum / 16;
        most = MAX(most, sum);
    }
    return most <= EVEN * all;
}

// Which way lines run in a piece, as a vector at twice the angle: 0 long when they run all ways, at most 1.
// less: what to take off first, or NULL. Returns how strong the lines are.
static float direction(const float *px, const float *less, int w, int x, int y, int piece, float *way) {
    float xx = 0, yy = 0, xy = 0;
    size_t down = (size_t)w * 3;
    for (int v = 1; v < piece - 1; v += 2) for (int u = 1; u < piece - 1; u += 2) {
        size_t i = ((size_t)(y + v) * w + x + u) * 3;
        float gx = light(px + i + 3) - light(px + i - 3), gy = light(px + i + down) - light(px + i - down);
        if (less) { gx -= light(less + i + 3) - light(less + i - 3); gy -= light(less + i + down) - light(less + i - down); }
        xx += gx * gx; yy += gy * gy; xy += gx * gy;
    }
    float all = xx + yy, part = 1 / (all + 1e-9f);
    way[0] = (xx - yy) * part; way[1] = 2 * xy * part;
    return sqrtf(all * 4 / (piece * piece));
}

static float apart(const float *a, const float *b) { return (a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]); }

// px: RGB, the photo with the fill in it. hole: nonzero where the fill is. soft: how many pixels the
// model's own became. share: how much of the detail was found, 0-1.
static void sharpen(float *px, const uint8_t *hole, int w, int h, float soft, float *share) {
    float s = MAX(1.5f, soft * 1.2f);
    int piece = MAX(48, (int)(s * 10) / 8 * 8), step = piece / 2;
    size_t size = (size_t)w * h;
    if (w < piece * 2 || h < piece * 2) return;
    float *low = malloc(size * 3 * sizeof *low), *add = calloc(size * 3, sizeof *add), *all = calloc(size, sizeof *all);
    float *gate = calloc(size, sizeof *gate), *win = malloc(piece * sizeof *win);
    int *sum = calloc((size_t)(w + 1) * (h + 1), sizeof *sum);  // of the hole, to see at once if a piece touches it
    spot *spots = malloc(SPOTS * sizeof *spots);
    if (low && add && all && gate && win && sum && spots) {
        memcpy(low, px, size * 3 * sizeof *low);
        blur(low, w, h, s);
        for (int i = 0; i < piece; i++) win[i] = sinf((i + .5f) / piece * M_PI);  // squared, two halves make 1
        int l = w, t = h, r = 0, b = 0;
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            BOOL in = hole[(size_t)y * w + x] != 0;
            if (in) { l = MIN(l, x); r = MAX(r, x + 1); t = MIN(t, y); b = MAX(b, y + 1); }
            sum[(size_t)(y + 1) * (w + 1) + x + 1] = in + sum[(size_t)y * (w + 1) + x + 1] + sum[(size_t)(y + 1) * (w + 1) + x] - sum[(size_t)y * (w + 1) + x];
        }
        int (^inside)(int, int) = ^(int x, int y) {
            return sum[(size_t)(y + piece) * (w + 1) + x + piece] - sum[(size_t)y * (w + 1) + x + piece] - sum[(size_t)(y + piece) * (w + 1) + x] + sum[(size_t)y * (w + 1) + x];
        };
        int n = 0;
        uint32_t seed = 0x2545f491;
        for (int i = 0; i < SPOTS * 4 && n < SPOTS; i++) {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
            int x = (seed & 0xffff) * (uint64_t)(w - piece) >> 16, y = (seed >> 16) * (uint64_t)(h - piece) >> 16;
            if (inside(x, y) || !is_even(px, low, w, x, y, piece)) continue;
            spots[n] = (spot){.x = x, .y = y};
            spots[n].strong = direction(px, low, w, x, y, piece, spots[n].fine);
            direction(low, NULL, w, x, y, piece, spots[n].runs);
            look_at(low, w, x, y, piece, spots[n++].look);
        }
        float far = hypotf(w, h);
        for (int y = MAX(0, t - step); n > 20 && y < b; y += step) for (int x = MAX(0, l - step); x < r; x += step) {
            int px0 = MIN(x, w - piece), py0 = MIN(y, h - piece);
            if (!inside(px0, py0)) continue;
            float look[DIMS], runs[2], cost[CLOSE], off[CLOSE], strong[CLOSE], fine[2] = {0}, best = INFINITY;
            int near[CLOSE], count = 0, pick = 0;
            look_at(low, w, px0, py0, piece, look);
            direction(low, NULL, w, px0, py0, piece, runs);
            for (int i = 0; i < n; i++) {
                float d = 0;
                for (int j = 0; j < DIMS; j++) { float e = spots[i].look[j] - look[j]; d += e * e; }
                d /= DIMS;
                float away = hypotf(spots[i].x - px0, spots[i].y - py0) / far;
                float c = d + .002f * away * away + REUSE * spots[i].used + TURN * apart(spots[i].runs, runs);  // the same spot twice shows
                if (count == CLOSE && c >= cost[CLOSE - 1]) continue;
                int j = count < CLOSE ? count++ : CLOSE - 1;
                for (; j && cost[j - 1] > c; j--) { cost[j] = cost[j - 1]; off[j] = off[j - 1]; near[j] = near[j - 1]; }
                cost[j] = c; off[j] = d; near[j] = i;
            }
            for (int i = 0; i < count; i++) {
                strong[i] = spots[near[i]].strong;
                for (int c = 0; c < 2; c++) fine[c] += spots[near[i]].fine[c] / count;
            }
            qsort(strong, count, sizeof *strong, by_size);
            // Twigs that look like the fog behind them once blurred are not fog: take what is usual here.
            for (int i = 0; i < count; i++) {
                float c = cost[i] + TURN * apart(spots[near[i]].fine, fine);
                if (spots[near[i]].strong <= strong[count * 2 / 5] * 1.15f && c < best) { best = c; pick = i; }
            }
            float best_off = off[pick];
            spot at = spots[near[pick]];
            for (int i = 0; i < n; i++) if (abs(spots[i].x - at.x) < step && abs(spots[i].y - at.y) < step) spots[i].used++;
            float ok = MIN(MAX((FAR_OFF - sqrtf(best_off)) / (FAR_OFF / 2), 0), 1);
            for (int v = 0; v < piece; v++) for (int u = 0; u < piece; u++) {
                size_t from = (size_t)(at.y + v) * w + at.x + u, to = (size_t)(py0 + v) * w + px0 + u;
                float by = win[u] * win[v];
                for (int c = 0; c < 3; c++) add[to * 3 + c] += by * ok * (px[from * 3 + c] - low[from * 3 + c]);
                all[to] += by * by;
                gate[to] += by * by * ok;
            }
        }
        for (int y = MAX(1, t); y < MIN(b, h - 1); y++) for (int x = MAX(1, l); x < MIN(r, w - 1); x++) {
            size_t i = (size_t)y * w + x;
            if (!hole[i] || all[i] < 1e-4f) continue;
            // An edge in the fill stays as it is: detail from elsewhere would run across it.
            float gx = (light(low + (i + 1) * 3) - light(low + (i - 1) * 3)) / 2, gy = (light(low + (i + w) * 3) - light(low + (i - w) * 3)) / 2;
            float g = MIN(MAX(1.5f - hypotf(gx, gy) * s * 12, 0), 1), part = MIN(g * gate[i] / all[i], 1), by = g / sqrtf(MAX(all[i], .05f));
            for (int c = 0; c < 3; c++) px[i * 3 + c] = (px[i * 3 + c] * (1 - part) + low[i * 3 + c] * part) + add[i * 3 + c] * by;
            share[i] = part;
        }
    }
    free(low); free(add); free(all); free(gate); free(win); free(sum); free(spots);
}

// ---- patches ----

// As saved: this, then a JPEG with the colors, then a PNG with the mask. at: where it goes, 0-1.
typedef struct { char is[4]; float at[4]; uint32_t color, mask; } patch_head;

static NSData *file_of(const uint8_t *px, int w, int h, BOOL mask) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(mask ? kCGColorSpaceGenericGrayGamma2_2 : kCGColorSpaceSRGB);
    size_t row = (size_t)w * (mask ? 1 : 4);
    CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)[NSData dataWithBytes:px length:row * h]);
    CGImageRef img = CGImageCreate(w, h, 8, mask ? 8 : 32, row, cs, (CGBitmapInfo)(mask ? kCGImageAlphaNone : kCGImageAlphaNoneSkipLast),
                                   from, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(from);
    CGColorSpaceRelease(cs);
    NSMutableData *data = [NSMutableData new];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, mask ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, NULL);
    BOOL ok = NO;
    if (img && to) {
        CGImageDestinationAddImage(to, img, (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @.95});
        ok = CGImageDestinationFinalize(to);
    }
    if (to) CFRelease(to);
    if (img) CGImageRelease(img);
    return ok ? data : nil;
}

static uint8_t *pixels_of(NSData *file, BOOL mask, size_t *w, size_t *h) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL);
    CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    if (src) CFRelease(src);
    if (!img) return NULL;
    *w = CGImageGetWidth(img); *h = CGImageGetHeight(img);
    size_t row = *w * (mask ? 1 : 4);
    uint8_t *px = *w && *h && *w <= PATCH_MOST && *h <= PATCH_MOST ? calloc(row, *h) : NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(mask ? kCGColorSpaceGenericGrayGamma2_2 : kCGColorSpaceSRGB);
    CGContextRef cx = px ? CGBitmapContextCreate(px, *w, *h, 8, row, cs, (CGBitmapInfo)(mask ? kCGImageAlphaNone : kCGImageAlphaNoneSkipLast)) : NULL;
    CGColorSpaceRelease(cs);
    if (cx) { CGContextDrawImage(cx, CGRectMake(0, 0, *w, *h), img); CGContextRelease(cx); } else { free(px); px = NULL; }
    CGImageRelease(img);
    return px;
}

uint32_t sl_patch_put(const uint8_t *data, uint64_t len) {
    patch_head head;
    if (len < sizeof head) return 0;
    memcpy(&head, data, sizeof head);
    if (memcmp(head.is, "SLR1", 4) || (uint64_t)head.color + head.mask != len - sizeof head) return 0;
    for (int i = 0; i < 4; i++) if (!(head.at[i] >= -.01f && head.at[i] <= 1.01f)) return 0;
    if (!(head.at[2] > 0 && head.at[3] > 0)) return 0;
    @autoreleasepool {
        size_t w = 0, h = 0, mw = 0, mh = 0;
        uint8_t *rgb = pixels_of([NSData dataWithBytes:data + sizeof head length:head.color], NO, &w, &h);
        uint8_t *mask = pixels_of([NSData dataWithBytes:data + sizeof head + head.color length:head.mask], YES, &mw, &mh);
        uint32_t out = 0;
        if (rgb && mask && w == mw && h == mh) {
            for (size_t i = 0; i < w * h; i++) rgb[i * 4 + 3] = mask[i];
            out = sl_patch_hold(rgb, (uint32_t)w, (uint32_t)h, head.at);
        }
        free(rgb); free(mask);
        return out;
    }
}

sl_hole sl_hole_of(uint32_t pw, uint32_t ph, const float *spots, uint64_t n, double view, double least, double most) {
    double longest = MAX(pw, ph), l = INFINITY, t = INFINITY, r = -INFINITY, b = -INFINITY;
    for (uint64_t i = 0; i < n; i++) {
        double x = spots[i * 4] * pw, y = spots[i * 4 + 1] * ph, wide = spots[i * 4 + 2] * longest;
        l = MIN(l, x - wide); t = MIN(t, y - wide); r = MAX(r, x + wide); b = MAX(b, y + wide);
    }
    // Never blown up from fewer pixels than the model takes.
    double side = MAX(MAX(r - l, b - t) * view, least);
    sl_hole at = {.pw = pw, .ph = ph, .spots = spots, .n = n, .soft = MAX(1.5, 3 * MIN(side, longest) / most)};
    double cw = MIN(side, pw), ch = MIN(side, ph);
    at.see = CGRectMake(MIN(MAX((l + r) / 2 - cw / 2, 0), pw - cw), MIN(MAX((t + b) / 2 - ch / 2, 0), ph - ch), cw, ch);
    at.box = CGRectIntersection(CGRectIntegral(CGRectMake(l - at.soft, t - at.soft, r - l + 2 * at.soft, b - t + 2 * at.soft)),
                                CGRectIntersection(CGRectMake(0, 0, pw, ph), CGRectIntegral(at.see)));
    return at;
}

static float cubic(float t) {  // Catmull-Rom
    t = fabsf(t);
    return t < 1 ? 1 + t * t * (1.5f * t - 2.5f) : t < 2 ? 2 + t * (-4 + t * (2.5f - .5f * t)) : 0;
}

NSData *sl_patch_from(id tex, sl_hole at, BOOL fill, const float *got, int gw, int gh, BOOL copy) {
    CGSize photo = CGSizeMake(at.pw, at.ph);
    CGRect see = at.see, box = at.box;
    const float *spots = at.spots;
    uint64_t n = at.n;
    uint32_t pw = at.pw, ph = at.ph;
    double soft = at.soft;
    if (CGRectIsEmpty(box)) return nil;
    double k = MIN(1, PATCH_MOST / MAX(box.size.width, box.size.height));
    int w = MAX(4, (int)lround(box.size.width * k)), h = MAX(4, (int)lround(box.size.height * k));
    // The patch and what is around it, to take detail from and compare the grain. Its pixels are the patch's.
    double more = MAX(MAX(box.size.width, box.size.height) * .5, 160);
    int nl = (int)(MIN(more, box.origin.x) * k), nt = (int)(MIN(more, box.origin.y) * k);
    int nw = nl + w + (int)(MIN(more, pw - CGRectGetMaxX(box)) * k), nh = nt + h + (int)(MIN(more, ph - CGRectGetMaxY(box)) * k);
    double kx = box.size.width / w, ky = box.size.height / h;
    CGRect near = CGRectMake(box.origin.x - nl * kx, box.origin.y - nt * ky, nw * kx, nh * ky);

    float *around = sl_texture_part(tex, near, nw, nh);
    uint8_t *edge = sl_brushed(spots, n, fill, box, photo, w, h, soft, 8);
    uint8_t *not = sl_brushed(spots, n, fill, near, photo, nw, nh, soft, 1);
    uint8_t *rgb = around && edge && not ? malloc((size_t)w * h * 4) : NULL;
    float *big = rgb ? malloc((size_t)w * h * 3 * sizeof *big) : NULL, *all = big ? malloc((size_t)nw * nh * 3 * sizeof *all) : NULL;
    float *share = all ? calloc((size_t)nw * nh, sizeof *share) : NULL;
    NSData *out = nil;
    if (share) {
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            double fx = (box.origin.x + (x + .5) * box.size.width / w - see.origin.x) / see.size.width * gw - .5;
            double fy = (box.origin.y + (y + .5) * box.size.height / h - see.origin.y) / see.size.height * gh - .5;
            int i = (int)floor(fx), j = (int)floor(fy);
            float sum[3] = {0};
            for (int b = -1; b < 3; b++) for (int a = -1; a < 3; a++) {
                const float *p = got + (MIN(MAX(j + b, 0), gh - 1) * gw + MIN(MAX(i + a, 0), gw - 1)) * 3;
                float by = cubic(fx - i - a) * cubic(fy - j - b);
                for (int c = 0; c < 3; c++) sum[c] += by * p[c];
            }
            for (int c = 0; c < 3; c++) big[(y * w + x) * 3 + c] = MIN(MAX(sum[c], 0), 1);
        }
        float have = grain_of(w, h, ^BOOL(int x, int y) { return edge[y * w + x] == 255; }, ^float(int x, int y) {
            return light(big + (y * w + x) * 3); });
        float want = grain_of(nw, nh, ^BOOL(int x, int y) { return !not[y * nw + x]; }, ^float(int x, int y) {
            return light(around + (y * nw + x) * 4); });
        float add = MIN(sqrtf(MAX(0, want * want - have * have)), .03f);
        for (int y = 0; y < nh; y++) for (int x = 0; x < nw; x++) {
            int i = y * nw + x, u = x - nl, v = y - nt;
            BOOL in = not[i] && u >= 0 && v >= 0 && u < w && v < h;
            memcpy(all + i * 3, in ? big + (v * w + u) * 3 : around + i * 4, 3 * sizeof *all);
        }
        if (copy) sharpen(all, not, nw, nh, MAX(see.size.width / kx / gw, see.size.height / ky / gh), share);
        uint32_t seed = 0x9e3779b9;
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            int i = y * w + x, j = (y + nt) * nw + x + nl;
            float g = some_noise(&seed) * add * sqrtf(1 - share[j] * share[j]);
            const float *p = not[j] ? all + j * 3 : big + i * 3;
            for (int c = 0; c < 3; c++) rgb[i * 4 + c] = byte_of(p[c] + g);
            rgb[i * 4 + 3] = 255;
        }
        NSData *color = file_of(rgb, w, h, NO), *mask = file_of(edge, w, h, YES);
        if (color && mask) {
            patch_head head = {{'S', 'L', 'R', '1'}, {box.origin.x / pw, box.origin.y / ph, box.size.width / pw, box.size.height / ph},
                               (uint32_t)color.length, (uint32_t)mask.length};
            NSMutableData *file = [NSMutableData dataWithBytes:&head length:sizeof head];
            [file appendData:color];
            [file appendData:mask];
            out = file;
        }
    }
    free(around); free(edge); free(not); free(rgb); free(big); free(all); free(share);
    return out;
}

static NSData *repair(id tex, uint32_t pw, uint32_t ph, const float *spots, uint64_t n, BOOL fill) {
    sl_hole at = sl_hole_of(pw, ph, spots, n, VIEW, SIDE, SIDE);
    if (CGRectIsEmpty(at.box)) return nil;
    float *in = sl_texture_part(tex, at.see, SIDE, SIDE);
    uint8_t *hole = sl_brushed(spots, n, fill, at.see, CGSizeMake(pw, ph), SIDE, SIDE, at.soft, 1);
    float *got = in && hole ? fill_in(in, hole) : NULL;
    if (got) settle(got, in, hole);
    NSData *out = got ? sl_patch_from(tex, at, fill, got, SIDE, SIDE, YES) : nil;
    free(in); free(hole); free(got);
    return out;
}

// ---- asking ----

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary<NSNumber *, NSData *> *g_done;

void sl_repair_warm(void) {
    dispatch_async(queue(), ^{
        @autoreleasepool {
            if (g_model) return;
            float *px = calloc(SIDE * SIDE * 4, sizeof *px);
            uint8_t *mask = calloc(SIDE * SIDE, 1);
            if (px && mask) { mask[SIDE * SIDE / 2] = 255; free(fill_in(px, mask)); }  // the first one is slow
            free(px); free(mask);
        }
    });
}

void sl_repair_rest(void) { dispatch_async(queue(), ^{ g_model = nil; }); }

NSData *sl_brush_of(const float *spots, uint64_t len) {
    BOOL ok = len >= 4 && len % 4 == 0 && len <= 40000;
    for (uint64_t i = 0; ok && i < len; i++) ok = isfinite(spots[i]) && (i % 4 == 2 ? spots[i] > 0 && spots[i] < 1 : fabsf(spots[i]) < 4);
    return ok ? [NSData dataWithBytes:spots length:len * sizeof(float)] : nil;
}

void sl_repair_done(uint32_t ask, NSData *patch) {
    pthread_mutex_lock(&g_mu);
    if (!g_done) g_done = [NSMutableDictionary new];
    if (patch) g_done[@(ask)] = patch;
    pthread_mutex_unlock(&g_mu);
    sl_push_event((sl_event){.kind = SL_EV_REPAIR, .status = ask, .count = patch.length});
}

void sl_repair(uint32_t image, const float *spots, uint64_t len, uint32_t fill, uint32_t ask) {
    uint32_t w = 0, h = 0;
    id tex = sl_image_texture(image, &w, &h);  // taken now, as the photo may change or close
    NSData *brush = tex ? sl_brush_of(spots, len) : nil;
    dispatch_async(queue(), ^{
        @autoreleasepool { sl_repair_done(ask, brush ? repair(tex, w, h, brush.bytes, len / 4, fill != 0) : nil); }
    });
}

uint64_t sl_repair_take(uint32_t ask, float *at, uint64_t at_len, uint8_t *out, uint64_t cap) {
    pthread_mutex_lock(&g_mu);
    NSData *patch = g_done[@(ask)];
    [g_done removeObjectForKey:@(ask)];
    pthread_mutex_unlock(&g_mu);
    if (!patch || patch.length > cap || at_len < 4) return 0;
    memcpy(at, ((const patch_head *)patch.bytes)->at, 16);
    memcpy(out, patch.bytes, patch.length);
    return patch.length;
}
