// For the benchmark: what the app saved files with before, and ImageIO to open pictures and files.
//   rivals open PICTURE OUT.raw            writes 32-bit width, height, then RGBX pixels
//   rivals about FILE                      prints when and where the photo was taken and its copyright, from the file's Exif data
//   rivals jpeg|png|webp|jxl IN.raw OUT QUALITY LOSSLESS TIMES   prints each time in ms, then the size
//   rivals compare A.raw B.raw             prints the PSNR of R, G and B together, and the largest difference
#import <ImageIO/ImageIO.h>
#import "libraries.h"

static NSData *opened(CGImageSourceRef src) {
    CGImageRef im = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    if (!im) return nil;
    uint32_t size[2] = {(uint32_t)CGImageGetWidth(im), (uint32_t)CGImageGetHeight(im)};
    NSMutableData *out = [NSMutableData dataWithLength:8 + (size_t)size[0] * size[1] * 4];
    memcpy(out.mutableBytes, size, 8);
    uint8_t *px = (uint8_t *)out.mutableBytes + 8;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(px, size[0], size[1], 8, (size_t)size[0] * 4, srgb, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGContextSetBlendMode(cx, kCGBlendModeCopy);
    CGContextDrawImage(cx, CGRectMake(0, 0, size[0], size[1]), im);
    CGContextRelease(cx);
    CGColorSpaceRelease(srgb);
    for (size_t i = 3; i < (size_t)size[0] * size[1] * 4; i += 4) px[i] = 255;
    return out;
}

int main(int n, char **a) {
    @autoreleasepool {
        NSString *what = @(a[1]);
        if ([what isEqual:@"open"]) {
            NSData *d = opened(CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(a[2])], NULL));
            if (!d) { fprintf(stderr, "ImageIO can't open %s\n", a[2]); return 1; }
            return ![d writeToFile:@(a[3]) atomically:NO];
        }
        if ([what isEqual:@"about"]) {
            CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(a[2])], NULL);
            NSDictionary *all = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
            NSDictionary *gps = all[(id)kCGImagePropertyGPSDictionary];
            printf("%s|%s|%.4f%s %.4f%s\n", [all[(id)kCGImagePropertyExifDictionary][(id)kCGImagePropertyExifDateTimeOriginal] ?: @"none" UTF8String],
                [all[(id)kCGImagePropertyTIFFDictionary][(id)kCGImagePropertyTIFFCopyright] ?: @"none" UTF8String],
                [gps[(id)kCGImagePropertyGPSLatitude] doubleValue], [gps[(id)kCGImagePropertyGPSLatitudeRef] ?: @"" UTF8String],
                [gps[(id)kCGImagePropertyGPSLongitude] doubleValue], [gps[(id)kCGImagePropertyGPSLongitudeRef] ?: @"" UTF8String]);
            return 0;
        }
        if ([what isEqual:@"compare"]) {
            NSData *x = [NSData dataWithContentsOfFile:@(a[2])], *y = [NSData dataWithContentsOfFile:@(a[3])];
            if (x.length != y.length || memcmp(x.bytes, y.bytes, 8)) { printf("different sizes\n"); return 1; }
            const uint8_t *p = x.bytes, *q = y.bytes;
            double sum = 0; int most = 0;
            for (size_t i = 8; i < x.length; i++) { if (i % 4 == 3) continue; int d = abs(p[i] - q[i]); sum += d * d; if (d > most) most = d; }
            printf("%.3f %d\n", sum ? 10 * log10(65025.0 * ((x.length - 8) / 4 * 3) / sum) : 99, most);
            return 0;
        }
        NSData *in = [NSData dataWithContentsOfFile:@(a[2])];
        const uint32_t *size = in.bytes;
        uint32_t w = size[0], h = size[1];
        float quality = atof(a[4]);
        BOOL lossless = atoi(a[5]);
        NSDictionary *exif = @{(id)kCGImagePropertyExifDateTimeOriginal: @"2026:12:31 12:00:00"};
        NSData *file;
        for (int i = 0; i < atoi(a[6]); i++) @autoreleasepool {
            NSData *px = [NSData dataWithBytesNoCopy:(void *)((const uint8_t *)in.bytes + 8) length:(size_t)w * h * 4 freeWhenDone:NO];
            CGDataProviderRef from = CGDataProviderCreateWithCFData((__bridge CFDataRef)px);
            CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGImageRef im = CGImageCreate(w, h, 8, 32, (size_t)w * 4, srgb, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big, from, NULL, false, kCGRenderingIntentDefault);
            uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            // The calls the app made.
            if ([what isEqual:@"webp"]) file = sl_webp_of(im, exif, quality, lossless, ^BOOL { return NO; });
            else if ([what isEqual:@"jxl"]) file = sl_jxl_of(im, exif, quality, lossless);
            else {
                BOOL png = [what isEqual:@"png"];
                NSMutableData *data = [NSMutableData new];
                CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, png ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, NULL);
                NSMutableDictionary *props = [@{(id)kCGImagePropertyExifDictionary: exif} mutableCopy];
                if (!png) props[(id)kCGImageDestinationLossyCompressionQuality] = @(quality);
                CGImageDestinationAddImage(to, im, (__bridge CFDictionaryRef)props);
                file = CGImageDestinationFinalize(to) ? data : nil;
                CFRelease(to);
            }
            printf("%.2f ", (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t) / 1e6);
            CGImageRelease(im);
            CGColorSpaceRelease(srgb);
            CGDataProviderRelease(from);
        }
        printf("%lu\n", (unsigned long)file.length);
        return ![file writeToFile:@(a[3]) atomically:NO];
    }
}
