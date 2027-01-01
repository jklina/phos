// For the benchmark: saves WebP and JPEG XL with libwebp and libjxl.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// A picture as a file, nil when it failed or stopped() said so. exif: ImageIO's properties of
// that name, of which the capture date is kept. quality: 0-1, for lossless without meaning.
NSData *sl_webp_of(CGImageRef picture, NSDictionary *exif, float quality, BOOL lossless, BOOL (^stopped)(void));
NSData *sl_jxl_of(CGImageRef picture, NSDictionary *exif, float quality, BOOL lossless);
