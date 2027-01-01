#import "raw.h"
#import <CoreImage/CoreImage.h>
#import <CoreImage/CIRAWFilter.h>
#import <Metal/Metal.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

BOOL sl_raw_is(CGImageSourceRef src) {
    NSString *kind = (__bridge NSString *)CGImageSourceGetType(src);
    return kind && [[UTType typeWithIdentifier:kind] conformsToType:UTTypeRAWImage];
}

__fp16 *sl_raw_develop(NSData *file, CGImageSourceRef src, uint32_t edge, uint32_t *w, uint32_t *h, uint32_t *smaller) {
    static dispatch_once_t once;
    static CIContext *cx;
    dispatch_once(&once, ^{
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSDictionary *how = @{kCIContextWorkingFormat: @(kCIFormatRGBAh), kCIContextCacheIntermediates: @NO};
        cx = dev ? [CIContext contextWithMTLDevice:dev options:how] : [CIContext contextWithOptions:how];
    });
    CIRAWFilter *f = [CIRAWFilter filterWithImageData:file identifierHint:(__bridge NSString *)CGImageSourceGetType(src)];
    double whole = f ? MAX(f.nativeSize.width, f.nativeSize.height) : 0;
    if (!(whole >= 1)) return NULL;
    f.extendedDynamicRangeAmount = 2;
    if (whole > edge) f.scaleFactor = edge / whole;
    CIImage *img = f.outputImage;
    CGRect all = CGRectIntegral(img.extent);
    if (!img || CGRectIsEmpty(all) || CGRectIsInfinite(all)) return NULL;
    // Rounding up can add a row that is only partly there, or one more than edge.
    uint32_t pw = MIN(edge, (uint32_t)MAX(1, floor(img.extent.size.width + .01))), ph = MIN(edge, (uint32_t)MAX(1, floor(img.extent.size.height + .01)));
    __fp16 *px = malloc((size_t)pw * ph * 8);
    if (!px) return NULL;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    [cx render:img toBitmap:px rowBytes:(ptrdiff_t)pw * 8 bounds:CGRectMake(ceil(img.extent.origin.x - .01), ceil(img.extent.origin.y - .01), pw, ph)
        format:kCIFormatRGBAh colorSpace:srgb];
    CGColorSpaceRelease(srgb);
    BOOL drawn = NO;
    for (size_t i = 0; i < (size_t)pw * ph; i++) {
        __fp16 *p = px + i * 4;
        drawn |= p[3] > 0;
        for (int c = 0; c < 3; c++) p[c] = p[c] > 0 ? (p[c] < 2 ? p[c] : 2) : 0;  // also what isn't a number
        p[3] = 1;
    }
    if (!drawn) { free(px); return NULL; }
    *w = pw; *h = ph; *smaller = whole > edge;
    return px;
}
