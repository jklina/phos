// Small things several native files need. Native code only.
#pragma once
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

// A queue that does one thing at a time.
dispatch_queue_t sl_queue(const char *name, qos_class_t how);

// The Core ML model called name: from the app, or from native/folder in tests, which run outside it.
// no_gpu: leave out the graphics chip. nil, and a line in the log, when it can't be loaded.
MLModel *sl_model(NSString *name, NSString *folder, BOOL no_gpu);
// What the model makes of inputs, or nil. Core ML now and then throws on the graphics chip, so far only when
// the Mac was busy just after a build. Try once more with a model loaded without it.
id<MLFeatureProvider> sl_ask(MLModel *model, NSDictionary<NSString *, MLFeatureValue *> *inputs, const char *who);
// A picture for a model, to be released.
CVPixelBufferRef sl_buffer(int w, int h, OSType kind) CF_RETURNS_RETAINED;
// 0-1 as a byte.
static inline uint8_t sl_byte(float v) { return (uint8_t)(MIN(MAX(v, 0), 1) * 255 + .5f); }
// RGBA floats, 0-1, into a locked BGRA buffer.
void sl_buffer_fill(CVPixelBufferRef to, const float *rgba, int w, int h);
// Where photos are looked at in the background, as many at once as suits this Mac right now.
NSOperationQueue *sl_seen_work(void);
// Draws Core Image pictures, in 16-bit float.
@class CIContext, NSWindow;
CIContext *sl_ci(void);
NSWindow *sl_window(uint64_t host);  // nil when it is gone
int sl_by_size(const void *a, const void *b);  // for qsort: floats, smallest first
// Text for Blood: as much of s as fits, in whole characters, and how many bytes that is. 0 for nil.
uint64_t sl_put_text(NSString *s, uint8_t *out, uint64_t cap);
// Text from Blood, nil when it isn't UTF-8.
NSString *sl_text_of(const uint8_t *s, uint64_t len);
