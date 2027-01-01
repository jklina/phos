#import "hdr.h"
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#include "phos.h"
#import "shared.h"

#define SIDE 2048  // the gain maps of cameras aren't larger either
#define FLOATS ((CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little)

static BOOL has_hdr(CGImageSourceRef src, size_t ix) {
    for (id kind in @[(id)kCGImageAuxiliaryDataTypeISOGainMap, (id)kCGImageAuxiliaryDataTypeHDRGainMap]) {
        CFDictionaryRef info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, ix, (__bridge CFStringRef)kind);
        if (info) { CFRelease(info); return YES; }
    }
    CGImageRef img = CGImageSourceCreateImageAtIndex(src, ix, (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache: @NO});
    CGColorSpaceRef space = img ? CGImageGetColorSpace(img) : NULL;
    BOOL is = space && CGColorSpaceUsesITUR_2100TF(space);
    if (img) CGImageRelease(img);
    return is;
}

// plain at w by h, drawn as render.m does: in PQ and HLG it would still have its light above white.
static CGImageRef tamed(CGImageRef plain, size_t w, size_t h) {
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(NULL, w, h, 16, w * 8, srgb, FLOATS);
    CGColorSpaceRelease(srgb);
    if (!cx) return NULL;
    CGContextSetInterpolationQuality(cx, kCGInterpolationHigh);
    CGContextDrawImage(cx, CGRectMake(0, 0, w, h), plain);
    CGImageRef out = CGBitmapContextCreateImage(cx);
    CGContextRelease(cx);
    return out;
}

static float bright(const __fp16 *p) { return MAX(.2126f * p[0] + .7152f * p[1] + .0722f * p[2], 0.f); }

__fp16 *sl_hdr_read(NSData *file, CGImageSourceRef src, size_t ix, CGImageRef plain, uint32_t *w, uint32_t *h, float *most) {
    size_t pw = CGImageGetWidth(plain), ph = CGImageGetHeight(plain);
    if (!pw || !ph || !has_hdr(src, ix)) return NULL;
    CIImage *img = [CIImage imageWithData:file options:@{kCIImageExpandToHDR: @YES, kCIImageApplyOrientationProperty: @YES}];
    CGRect all = img ? img.extent : CGRectZero;
    // Of a photo in another shape than its plain picture nothing would fit.
    if (CGRectIsEmpty(all) || CGRectIsInfinite(all) || fabs(all.size.width / all.size.height * ph / pw - 1) > .01) return NULL;
    double f = MIN(1, (double)SIDE / MAX(pw, ph));
    size_t gw = MAX(1, (size_t)round(pw * f)), gh = MAX(1, (size_t)round(ph * f)), n = gw * gh;
    __fp16 *hdr = calloc(n, 8), *out = malloc(n * 2);
    CGColorSpaceRef linear = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    CGContextRef cx = CGBitmapContextCreate(NULL, gw, gh, 16, gw * 8, linear, FLOATS);
    CGImageRef normal = tamed(plain, gw, gh);
    BOOL ok = hdr && out && cx && normal;
    if (ok) {
        img = [img imageByApplyingTransform:CGAffineTransformMakeTranslation(-all.origin.x, -all.origin.y)];
        img = [[img imageByClampingToExtent] imageByApplyingTransform:CGAffineTransformMakeScale(gw / all.size.width, gh / all.size.height) highQualityDownsample:YES];
        [sl_ci() render:img toBitmap:hdr rowBytes:(ptrdiff_t)gw * 8 bounds:CGRectMake(0, 0, gw, gh) format:kCIFormatRGBAh colorSpace:linear];
        CGContextDrawImage(cx, CGRectMake(0, 0, gw, gh), normal);
        const uint8_t *base = CGBitmapContextGetData(cx);
        size_t row = CGBitmapContextGetBytesPerRow(cx);
        float top = 0;
        for (size_t y = 0; y < gh; y++) for (size_t x = 0; x < gw; x++) {
            // The small number keeps noise in the dark from counting.
            float stops = log2f((bright(hdr + (y * gw + x) * 4) + .015f) / (bright((const __fp16 *)(base + y * row) + x * 4) + .015f));
            stops = stops > 0 ? MIN(stops, HDR_STOPS) : 0;  // also what isn't a number
            out[y * gw + x] = stops;
            top = MAX(top, stops);
        }
        *w = (uint32_t)gw; *h = (uint32_t)gh; *most = top;
        ok = top > .15f;  // less than that is only rounding
    }
    if (cx) CGContextRelease(cx);
    CGImageRelease(normal);
    CGColorSpaceRelease(linear);
    free(hdr);
    if (!ok) { free(out); return NULL; }
    return out;
}

// ---- in the window ----

// Blood draws the window in normal brightness. This lies over it and only adds light: a color with alpha 0 does that.
@interface SLGlowView : NSView
@end
@implementation SLGlowView
- (NSView *)hitTest:(NSPoint)at { return nil; }
- (BOOL)isAccessibilityElement { return NO; }
@end

static __weak SLGlowView *g_glow;

float sl_glow_room(uint64_t host) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // How much room there is changes with the screen's brightness, and grows once something needs it.
        for (NSNotificationName n in @[NSApplicationDidChangeScreenParametersNotification, NSWindowDidChangeScreenNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *x) { sl_push_event((sl_event){.kind = SL_EV_SCREEN}); }];
    });
    NSScreen *on = sl_window(host).screen;
    if (!on || on.maximumPotentialExtendedDynamicRangeColorComponentValue < 1.2) return 0;
    // Until the first light is there macOS gives next to none. In steps, as it grows little by little.
    return MAX(1.f, roundf(log2f(on.maximumExtendedDynamicRangeColorComponentValue) * 10) / 10);
}

void sl_hdr_lay(uint64_t host, IOSurfaceRef surface, CGRect at) {
    SLGlowView *v = g_glow;
    if (!surface) {
        if (v && !v.hidden) { v.hidden = YES; v.layer.contents = nil; }
        return;
    }
    NSView *all = sl_window(host).contentView;
    if (!all) return;
    if (!v || v.superview != all) {
        v = [[SLGlowView alloc] initWithFrame:NSZeroRect];
        v.wantsLayer = YES;
        v.layer.opaque = NO;
        v.layer.contentsGravity = kCAGravityResize;
        v.layer.wantsExtendedDynamicRangeContent = YES;
        [all addSubview:v positioned:NSWindowAbove relativeTo:nil];
        g_glow = v;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!all.flipped) at.origin.y = all.bounds.size.height - at.origin.y - at.size.height;
    v.frame = at;
    v.hidden = NO;
    v.layer.contents = (__bridge id)surface;
    [CATransaction commit];
}
