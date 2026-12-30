// Removing things from photos: LaMa, run by Core ML on this Mac, fills in what was brushed over. What
// comes out is a patch, a small picture with a soft-edged mask, which render.m lays over the photo at
// any size. The photo itself is never changed. See docs/image-pipeline.md, "Repairs".
#import <CoreGraphics/CoreGraphics.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#include <pthread.h>
#include "safelight.h"
#import "render.h"

#define SIDE 800         // the square picture the model takes
#define PATCH_MOST 1600  // the longest side of a patch in pixels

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
static uint8_t *brushed(const float *spots, uint64_t n, BOOL fill, CGRect area, CGSize photo, int w, int h, double grow, int steps) {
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

static NSData *repair(id tex, uint32_t pw, uint32_t ph, const float *spots, uint64_t n, BOOL fill) {
    CGSize photo = CGSizeMake(pw, ph);
    double longest = MAX(pw, ph), l = INFINITY, t = INFINITY, r = -INFINITY, b = -INFINITY;
    for (uint64_t i = 0; i < n; i++) {
        double x = spots[i * 4] * pw, y = spots[i * 4 + 1] * ph, wide = spots[i * 4 + 2] * longest;
        l = MIN(l, x - wide); t = MIN(t, y - wide); r = MAX(r, x + wide); b = MAX(b, y + wide);
    }
    // What the model sees: over twice as much as the hole, and never blown up from fewer pixels than it takes.
    CGRect whole = CGRectMake(0, 0, pw, ph);
    double side = MAX(MAX(r - l, b - t) * 2.2, SIDE), soft = MAX(1.5, 3 * MIN(side, longest) / SIDE);
    double cw = MIN(side, pw), ch = MIN(side, ph);
    CGRect see = CGRectMake(MIN(MAX((l + r) / 2 - cw / 2, 0), pw - cw), MIN(MAX((t + b) / 2 - ch / 2, 0), ph - ch), cw, ch);
    CGRect box = CGRectIntersection(CGRectIntegral(CGRectMake(l - soft, t - soft, r - l + 2 * soft, b - t + 2 * soft)), CGRectIntersection(whole, CGRectIntegral(see)));
    if (CGRectIsEmpty(box)) return nil;
    double k = MIN(1, PATCH_MOST / MAX(box.size.width, box.size.height));
    int w = MAX(4, (int)lround(box.size.width * k)), h = MAX(4, (int)lround(box.size.height * k));
    // The patch and some of what is around it, to compare their grain.
    CGRect near = CGRectIntersection(CGRectInset(box, -box.size.width * .2 - 8, -box.size.height * .2 - 8), whole);
    int nw = MAX(4, (int)lround(near.size.width * k)), nh = MAX(4, (int)lround(near.size.height * k));

    float *in = sl_texture_part(tex, see, SIDE, SIDE), *around = sl_texture_part(tex, near, nw, nh);
    uint8_t *hole = brushed(spots, n, fill, see, photo, SIDE, SIDE, soft, 1);
    uint8_t *edge = brushed(spots, n, fill, box, photo, w, h, soft, 8);
    uint8_t *not = brushed(spots, n, fill, near, photo, nw, nh, soft, 1);
    float *got = in && around && hole && edge && not ? fill_in(in, hole) : NULL;
    if (got) settle(got, in, hole);
    uint8_t *rgb = got ? malloc((size_t)w * h * 4) : NULL;
    float *big = rgb ? malloc((size_t)w * h * 3 * sizeof *big) : NULL;
    NSData *out = nil;
    if (big) {
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            double fx = (box.origin.x + (x + .5) * box.size.width / w - see.origin.x) / see.size.width * SIDE - .5;
            double fy = (box.origin.y + (y + .5) * box.size.height / h - see.origin.y) / see.size.height * SIDE - .5;
            fx = MIN(MAX(fx, 0), SIDE - 1.001); fy = MIN(MAX(fy, 0), SIDE - 1.001);
            int i = (int)fx, j = (int)fy;
            float u = fx - i, v = fy - j;
            const float *p = got + (j * SIDE + i) * 3;
            for (int c = 0; c < 3; c++) big[(y * w + x) * 3 + c] =
                (p[c] * (1 - u) + p[3 + c] * u) * (1 - v) + (p[SIDE * 3 + c] * (1 - u) + p[SIDE * 3 + 3 + c] * u) * v;
        }
        float have = grain_of(w, h, ^BOOL(int x, int y) { return edge[y * w + x] == 255; }, ^float(int x, int y) {
            const float *p = big + (y * w + x) * 3; return .2126f * p[0] + .7152f * p[1] + .0722f * p[2]; });
        float want = grain_of(nw, nh, ^BOOL(int x, int y) { return !not[y * nw + x]; }, ^float(int x, int y) {
            const float *p = around + (y * nw + x) * 4; return .2126f * p[0] + .7152f * p[1] + .0722f * p[2]; });
        float add = MIN(sqrtf(MAX(0, want * want - have * have)), .03f);
        uint32_t seed = 0x9e3779b9;
        for (int i = 0; i < w * h; i++) {
            float g = some_noise(&seed) * add;
            for (int c = 0; c < 3; c++) rgb[i * 4 + c] = byte_of(big[i * 3 + c] + g);
            rgb[i * 4 + 3] = 255;
        }
        NSData *color = file_of(rgb, w, h, NO), *mask = file_of(edge, w, h, YES);
        if (color && mask) {
            patch_head head = {{'S', 'L', 'R', '1'}, {box.origin.x / pw, box.origin.y / ph, box.size.width / pw, box.size.height / ph},
                               (uint32_t)color.length, (uint32_t)mask.length};
            NSMutableData *all = [NSMutableData dataWithBytes:&head length:sizeof head];
            [all appendData:color];
            [all appendData:mask];
            out = all;
        }
    }
    free(in); free(around); free(hole); free(edge); free(not); free(got); free(rgb); free(big);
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

void sl_repair(uint32_t image, const float *spots, uint64_t len, uint32_t fill, uint32_t ask) {
    uint32_t w = 0, h = 0;
    id tex = sl_image_texture(image, &w, &h);  // taken now, as the photo may change or close
    BOOL ok = tex && len >= 4 && len % 4 == 0 && len <= 40000;
    for (uint64_t i = 0; ok && i < len; i++) ok = isfinite(spots[i]) && (i % 4 == 2 ? spots[i] > 0 && spots[i] < 1 : fabsf(spots[i]) < 4);
    NSData *brush = ok ? [NSData dataWithBytes:spots length:len * sizeof(float)] : nil;
    dispatch_async(queue(), ^{
        @autoreleasepool {
            NSData *patch = brush ? repair(tex, w, h, brush.bytes, len / 4, fill != 0) : nil;
            pthread_mutex_lock(&g_mu);
            if (!g_done) g_done = [NSMutableDictionary new];
            if (patch) g_done[@(ask)] = patch;
            pthread_mutex_unlock(&g_mu);
            sl_push_event((sl_event){.kind = SL_EV_REPAIR, .status = ask, .count = patch.length});
        }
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
