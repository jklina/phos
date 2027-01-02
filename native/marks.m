// Draws watermarks, from text or a picture the user chose, and hands them to Blood with the photo: src/frames.blood puts
// everything together. The picture can be anything, so its file is checked before macOS opens it, and nothing leaves the Mac.
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>
#import "marks.h"

extern void phos_finish(const uint8_t *px, size_t len, uint64_t stride, uint32_t w, uint32_t h, const uint8_t *mark, size_t mark_len,
                        uint32_t mw, uint32_t mh, const sl_finish *f, uint8_t *out, size_t out_len);
extern void phos_finish_stops(const uint8_t *px, size_t len, uint32_t sw, uint32_t sh, uint32_t w, uint32_t h, const uint8_t *mark,
                              size_t mark_len, uint32_t mw, uint32_t mh, const sl_finish *f, uint8_t *out, size_t out_len);
extern void phos_colors(const uint8_t *px, size_t len, uint32_t w, uint32_t h, uint64_t stride, uint32_t *out, size_t out_len);

@implementation SLFinish
@end

static const off_t FILE_MAX = 20 << 20;        // bytes of a watermark's file
static const double SIDE_MAX = 12000, AREA_MAX = 50e6;  // and its pixels
static const int KEPT_SIDE = 2048;             // as large as it is kept

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;  // guards the three
static CGImageRef g_mark;  // the picture read last
static NSString *g_from;
static NSData *g_from_as;

// Empty, and see-through, 4 bytes for each pixel.
static CGContextRef canvas(size_t w, size_t h) {
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    return cx;
}

// Whether anything was drawn on it.
static BOOL seen(CGContextRef cx) {
    const uint8_t *px = CGBitmapContextGetData(cx);
    for (size_t i = 3, n = CGBitmapContextGetBytesPerRow(cx) * CGBitmapContextGetHeight(cx); i < n; i += 4) if (px[i]) return YES;
    return NO;
}

NSData *sl_mark_stamp(NSString *path) {
    struct stat st;
    if (!path.length || stat(path.fileSystemRepresentation, &st)) return NSData.data;
    int64_t as[] = {st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec, st.st_size, (int64_t)st.st_ino};
    return [NSData dataWithBytes:as length:sizeof as];
}

static NSData *contents(NSString *path, uint32_t *wrong) {
    *wrong = SL_MARK_GONE;
    // Not waiting, as it could be something like a pipe.
    int fd = path.length ? open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC) : -1;
    if (fd < 0) return nil;
    struct stat st;
    NSMutableData *data;
    if (!fstat(fd, &st)) {
        *wrong = !S_ISREG(st.st_mode) ? SL_MARK_BROKEN : st.st_size > FILE_MAX ? SL_MARK_LARGE : 0;
        if (!*wrong) {
            data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
            size_t got = 0;
            for (ssize_t n; got < data.length && (n = read(fd, (uint8_t *)data.mutableBytes + got, data.length - got)) > 0;) got += n;
            if (got < data.length) { *wrong = SL_MARK_BROKEN; data = nil; }
        }
    }
    close(fd);
    return data;
}

// Whether a PNG or JPEG is cut off, which macOS doesn't say: it leaves the rest of the picture empty or gray.
static BOOL cut_off(NSData *data, NSString *kind) {
    NSRange all = NSMakeRange(0, data.length);
    if ([kind isEqual:@"public.png"]) return [data rangeOfData:[NSData dataWithBytes:"IEND" length:4] options:NSDataSearchBackwards range:all].location == NSNotFound;
    if (![kind isEqual:@"public.jpeg"]) return NO;
    // The end comes after the last start of pixels; a small preview inside the file has both too.
    NSUInteger from = [data rangeOfData:[NSData dataWithBytes:"\xff\xda" length:2] options:NSDataSearchBackwards range:all].location;
    return from == NSNotFound || [data rangeOfData:[NSData dataWithBytes:"\xff\xd9" length:2] options:0 range:NSMakeRange(from, data.length - from)].location == NSNotFound;
}

static CGImageRef read_picture(NSString *path, uint32_t *wrong) CF_RETURNS_RETAINED;
static CGImageRef read_picture(NSString *path, uint32_t *wrong) {
    NSData *data = contents(path, wrong);
    if (!data) return NULL;
    *wrong = SL_MARK_BROKEN;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return NULL;
    CGImageRef out = NULL;
    // Plain pictures only: macOS would also open PDFs and the like.
    NSSet *kinds = [NSSet setWithObjects:@"public.png", @"public.jpeg", @"public.heic", @"public.heif", @"public.tiff", @"org.webmproject.webp", @"com.compuserve.gif", nil];
    NSString *kind = (__bridge NSString *)CGImageSourceGetType(src);
    NSDictionary *about = kind && [kinds containsObject:kind] && !cut_off(data, kind) ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
    double w = [about[(id)kCGImagePropertyPixelWidth] doubleValue], h = [about[(id)kCGImagePropertyPixelHeight] doubleValue];
    if (w > SIDE_MAX || h > SIDE_MAX || w * h > AREA_MAX) *wrong = SL_MARK_LARGE;
    else if (w >= 1 && h >= 1) {
        NSDictionary *how = @{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                              (id)kCGImageSourceThumbnailMaxPixelSize: @(MIN(MAX(w, h), KEPT_SIDE))};
        CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)how);
        CGContextRef cx = img ? canvas(CGImageGetWidth(img), CGImageGetHeight(img)) : NULL;
        if (cx) {
            CGContextDrawImage(cx, CGRectMake(0, 0, CGImageGetWidth(img), CGImageGetHeight(img)), img);
            if (seen(cx)) out = CGBitmapContextCreateImage(cx);  // a damaged one can draw nothing at all
            CGContextRelease(cx);
        }
        CGImageRelease(img);
    }
    CFRelease(src);
    if (out) *wrong = 0;
    return out;
}

static CGImageRef picture_at(NSString *path, BOOL saving, uint32_t *wrong) CF_RETURNS_RETAINED;
static CGImageRef picture_at(NSString *path, BOOL saving, uint32_t *wrong) {
    pthread_mutex_lock(&g_mu);
    NSData *as = sl_mark_stamp(path);
    BOOL same = g_mark && [g_from isEqual:path] && ([g_from_as isEqual:as] || (saving && !as.length));
    if (!same) {
        CGImageRelease(g_mark);
        g_mark = read_picture(path, wrong);
        g_from = path;
        g_from_as = as;
    } else *wrong = 0;
    CGImageRef out = CGImageRetain(g_mark);
    pthread_mutex_unlock(&g_mu);
    return out;
}

static CGContextRef draw_text(NSString *text, const sl_finish *f) {
    CGColorRef ink = CGColorCreateSRGB(!f->black, !f->black, !f->black, 1);
    CGContextRef cx = NULL;
    CGFloat size = f->tall;
    // Once more, smaller, when it is too wide for the photo.
    for (int turn = 0; turn < 3 && !cx; turn++) {
        NSFont *font = [NSFont systemFontOfSize:size weight:NSFontWeightSemibold];
        NSAttributedString *s = [[NSAttributedString alloc] initWithString:text attributes:@{(id)kCTFontAttributeName: font, (id)kCTForegroundColorAttributeName: (__bridge id)ink}];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s);
        CGFloat up, down;
        double wide = CTLineGetTypographicBounds(line, &up, &down, NULL);
        // Some letters reach out of their line.
        CGRect all = CGRectUnion(CGRectMake(0, -down, wide, up + down), CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds));
        size_t w = (size_t)ceil(all.size.width), h = (size_t)ceil(all.size.height);
        if (w && h && ((w <= f->room_w && h <= f->room_h) || turn == 2)) {
            cx = canvas(MIN(w, f->room_w), MIN(h, f->room_h));
            if (cx) {
                CGContextSetShouldSmoothFonts(cx, false);
                CGContextSetTextPosition(cx, -all.origin.x, -all.origin.y);
                CTLineDraw(line, cx);
            }
        } else if (w && h) size *= MIN(f->room_w / (all.size.width + 1), f->room_h / (all.size.height + 1));
        CFRelease(line);
    }
    CGColorRelease(ink);
    return cx;
}

static CGContextRef draw_picture(CGImageRef img, const sl_finish *f) {
    double w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    double k = MIN(f->tall / h, MIN(f->room_w / w, f->room_h / h));
    size_t to_w = MIN(MAX((size_t)llround(w * k), 1), f->room_w), to_h = MIN(MAX((size_t)llround(h * k), 1), f->room_h);
    CGContextRef cx = canvas(to_w, to_h);
    if (!cx) return NULL;
    CGContextSetInterpolationQuality(cx, kCGInterpolationHigh);
    CGContextDrawImage(cx, CGRectMake(0, 0, to_w, to_h), img);
    return cx;
}

static void free_pixels(void *info, const void *data, size_t size) { free((void *)data); }

// A picture of px, which it frees, as sl_draw_whole makes them.
static CGImageRef picture_of(uint8_t *px, size_t w, size_t h) CF_RETURNS_RETAINED;
static CGImageRef picture_of(uint8_t *px, size_t w, size_t h) {
    CGDataProviderRef data = CGDataProviderCreateWithData(NULL, px, w * h * 4, free_pixels);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef out = CGImageCreate(w, h, 8, 32, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big,
                                   data, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(srgb);
    CGDataProviderRelease(data);
    return out;
}

uint32_t sl_finished(SLFinish *finish, CGImageRef picture, CGImageRef stops, BOOL saving, CGImageRef *whole, CGImageRef *light, uint32_t *mark) {
    if (!finish) { *whole = CGImageRetain(picture); *light = CGImageRetain(stops); return 0; }
    const sl_finish *f = &finish->how;
    uint32_t wrong = 0;
    CGContextRef cx = NULL;
    if (f->mark == 1) cx = draw_text(finish->text, f);
    if (f->mark == 2) {
        CGImageRef img = picture_at(finish->text, saving, &wrong);
        if (img) cx = draw_picture(img, f);
        CGImageRelease(img);
    }
    // A text can have nothing to see in it, and memory can run out: no photo is saved as if it had its watermark.
    if (f->mark && !wrong && !(cx && seen(cx))) wrong = SL_MARK_BLANK;
    uint32_t mw = cx ? (uint32_t)CGBitmapContextGetWidth(cx) : 0, mh = cx ? (uint32_t)CGBitmapContextGetHeight(cx) : 0;
    const uint8_t *drawn = cx ? CGBitmapContextGetData(cx) : NULL;
    if (mark) { mark[0] = mw; mark[1] = mh; }
    uint32_t w = (uint32_t)CGImageGetWidth(picture), h = (uint32_t)CGImageGetHeight(picture);
    BOOL fits = (uint64_t)f->x + w <= f->w && (uint64_t)f->y + h <= f->h;
    size_t size = (size_t)f->w * f->h * 4;
    uint8_t *out = fits ? malloc(size) : NULL;
    if (out) {
        CFDataRef px = CGDataProviderCopyData(CGImageGetDataProvider(picture));
        phos_finish(CFDataGetBytePtr(px), CFDataGetLength(px), CGImageGetBytesPerRow(picture), w, h, drawn, (size_t)mw * mh * 4, mw, mh, f, out, size);
        CFRelease(px);
        *whole = picture_of(out, f->w, f->h);
    }
    size_t lw = (f->w + 1) / 2, lh = (f->h + 1) / 2;
    uint8_t *dim = out && stops ? malloc(lw * lh * 4) : NULL;
    if (dim) {
        CFDataRef px = CGDataProviderCopyData(CGImageGetDataProvider(stops));
        phos_finish_stops(CFDataGetBytePtr(px), CFDataGetLength(px), (uint32_t)CGImageGetWidth(stops), (uint32_t)CGImageGetHeight(stops), w, h,
                          drawn, (size_t)mw * mh * 4, mw, mh, f, dim, lw * lh * 4);
        CFRelease(px);
        *light = picture_of(dim, lw, lh);
    }
    CGContextRelease(cx);
    return wrong;
}

void sl_colors(CGImageRef picture, uint32_t *out) {
    CFDataRef px = CGDataProviderCopyData(CGImageGetDataProvider(picture));
    phos_colors(CFDataGetBytePtr(px), CFDataGetLength(px), (uint32_t)CGImageGetWidth(picture), (uint32_t)CGImageGetHeight(picture), CGImageGetBytesPerRow(picture), out, 5);
    CFRelease(px);
}
