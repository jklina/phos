// The part of render.m that only native code uses.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include "safelight.h"

#define MAX_SIDE 16384  // the largest picture the graphics chip takes

uint32_t sl_image_adopt(CGImageRef img);  // an upright picture

typedef struct { uint32_t w, h, smaller; } sl_loaded;
// The photo in src, upright and at most edge pixels long.
uint32_t sl_image_load(CGImageSourceRef src, uint32_t edge, sl_loaded *out);

// Draws a whole w by h picture on another thread, one at a time, and lets go of the image. done
// gets NULL when it failed or stopped() said so, and flat YES when the depth light had to be left out.
void sl_draw_whole(uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len, uint32_t w, uint32_t h,
                   BOOL (^stopped)(void), void (^done)(CGImageRef picture, BOOL flat));
