// The part of render.m that only native code uses.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include "phos.h"

#define MAX_SIDE 16384  // the largest picture the graphics chip takes

uint32_t sl_image_adopt(CGImageRef img);  // an upright picture

typedef struct { uint32_t w, h, smaller, raw; } sl_loaded;  // raw: 1 for a RAW file, whichever picture was taken
// The photo in file, upright and at most edge pixels long. Of a RAW file: developed from it, or with camera the
// picture ImageIO gives, mostly the one the camera put in it.
uint32_t sl_image_load(NSData *file, uint32_t edge, BOOL camera, sl_loaded *out);

// For repair.m. The photo with its patches, and part of one (in its pixels) as w by h RGBA, 0-1, yours to free.
id sl_image_texture(uint32_t image, uint32_t *w, uint32_t *h);
float *sl_texture_part(id texture, CGRect part, uint32_t w, uint32_t h);
uint32_t sl_patch_hold(const uint8_t *rgba, uint32_t w, uint32_t h, const float at[4]);

// Draws a whole w by h picture on another thread, one at a time. The image may be dropped right after. done
// gets NULL when it failed or stopped() said so, and flat YES when the depth light had to be left out.
// sl_hold takes the image and its look, as the window may let go of either before the drawing starts.
@class SLHeld;
SLHeld *sl_hold(uint32_t image, const sl_recipe *r);
void sl_draw_whole(SLHeld *held, const sl_recipe *r, const float *curve, uint64_t curve_len, uint32_t w, uint32_t h,
                   BOOL (^stopped)(void), void (^done)(CGImageRef picture, BOOL flat));
