#import "shared.h"
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>

dispatch_queue_t sl_queue(const char *name, qos_class_t how) {
    return dispatch_queue_create(name, dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, how, 0));
}

MLModel *sl_model(NSString *name, NSString *folder, BOOL no_gpu) {
    NSURL *at = [NSBundle.mainBundle URLForResource:name withExtension:@"mlmodelc"];
    if (!at) at = [NSURL fileURLWithPath:[NSString stringWithFormat:@"native/%@/%@.mlmodelc", folder, name]];
    NSError *e = nil;
    MLModelConfiguration *how = [MLModelConfiguration new];
    if (no_gpu) how.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
    MLModel *m = [MLModel modelWithContentsOfURL:at configuration:how error:&e];
    if (!m) fprintf(stderr, "%s: %s\n", name.UTF8String, e.localizedDescription.UTF8String ?: "not found");
    return m;
}

id<MLFeatureProvider> sl_ask(MLModel *model, NSDictionary<NSString *, MLFeatureValue *> *inputs, const char *who) {
    NSError *e = nil;
    id<MLFeatureProvider> got = nil;
    @try {
        MLDictionaryFeatureProvider *ask = [[MLDictionaryFeatureProvider alloc] initWithDictionary:inputs error:&e];
        if (ask) got = [model predictionFromFeatures:ask error:&e];
    } @catch (NSException *why) { fprintf(stderr, "%s: %s\n", who, why.reason.UTF8String); }
    if (e) fprintf(stderr, "%s: %s\n", who, e.localizedDescription.UTF8String);
    return got;
}

CVPixelBufferRef sl_buffer(int w, int h, OSType kind) {
    CVPixelBufferRef b = NULL;
    CVPixelBufferCreate(NULL, w, h, kind, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &b);
    return b;
}

void sl_buffer_fill(CVPixelBufferRef to, const float *rgba, int w, int h) {
    for (int y = 0; y < h; y++) {
        uint8_t *row = (uint8_t *)CVPixelBufferGetBaseAddress(to) + y * CVPixelBufferGetBytesPerRow(to);
        for (int x = 0; x < w; x++) {
            const float *p = rgba + ((size_t)y * w + x) * 4;
            for (int c = 0; c < 3; c++) row[x * 4 + c] = sl_byte(p[2 - c]);
            row[x * 4 + 3] = 255;
        }
    }
}

int sl_by_size(const void *a, const void *b) {
    float x = *(const float *)a, y = *(const float *)b;
    return (x > y) - (x < y);
}

uint64_t sl_put_text(NSString *s, uint8_t *out, uint64_t cap) {
    if (!s) return 0;
    NSUInteger used = 0;  // stops at a whole character when it does not fit
    [s getBytes:out maxLength:cap usedLength:&used encoding:NSUTF8StringEncoding options:0
          range:NSMakeRange(0, s.length) remainingRange:NULL];
    return used;
}

NSString *sl_text_of(const uint8_t *s, uint64_t len) {
    return [[NSString alloc] initWithBytes:s length:len encoding:NSUTF8StringEncoding];
}

CIContext *sl_ci(void) {
    static dispatch_once_t once;
    static CIContext *cx;
    dispatch_once(&once, ^{ cx = [CIContext contextWithOptions:@{kCIContextWorkingFormat: @(kCIFormatRGBAh), kCIContextCacheIntermediates: @NO}]; });
    return cx;
}

extern void *blood_mac_nswindow(uint64_t host);

NSWindow *sl_window(uint64_t host) { return host ? (__bridge NSWindow *)blood_mac_nswindow(host) : nil; }
