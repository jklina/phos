// RAW files, developed by macOS from what the sensor saw. Without this, ImageIO hands out the small picture
// most cameras put in the file, with 8 bits.
#pragma once
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

BOOL sl_raw_is(CGImageSourceRef src);
// The photo in file, upright and at most edge pixels long, as RGBA in 16-bit float, sRGB, yours to free. What is
// brighter than white goes up to about 1.2, for the shader to bring back. smaller: 1 when edge made it so.
// NULL when macOS doesn't know this camera.
__fp16 *sl_raw_develop(NSData *file, CGImageSourceRef src, uint32_t edge, uint32_t *w, uint32_t *h, uint32_t *smaller);
