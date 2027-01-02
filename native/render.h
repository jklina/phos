// The part of render.m that only native code uses.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include "phos.h"

#define MAX_SIDE 16384  // the largest picture the graphics chip takes

uint32_t sl_image_adopt(CGImageRef img);  // an upright picture

typedef struct { uint32_t w, h, smaller; } sl_loaded;
// The photo in file, upright and at most edge pixels long. plain: as an ordinary program shows it, so of a RAW file the
// picture the camera put in it, and nothing above white.
uint32_t sl_image_load(NSData *file, uint32_t edge, BOOL plain, sl_loaded *out);

// For repair.m and fill.m. The photo with its patches as it is now, and part of it (in its pixels) as w by h RGBA, 0-1,
// yours to free. Patches are made from that, and sl_image_mend gives those of a RAW photo back what is above white.
@class SLSource;
SLSource *sl_image_source(uint32_t image, uint32_t *w, uint32_t *h);
float *sl_source_part(SLSource *seen, CGRect part, uint32_t w, uint32_t h);
uint32_t sl_patch_hold(const uint8_t *rgba, uint32_t w, uint32_t h, const float at[4]);

// A finished picture of w by h RGBA pixels, which it frees.
CGImageRef sl_picture(uint8_t *px, size_t w, size_t h) CF_RETURNS_RETAINED;

// Draws a whole w by h picture on another thread, one at a time. The image may be dropped right after. done
// gets NULL when it failed or stopped() said so, and flat YES when the depth light had to be left out.
// light: also make stops, if the photo has any.
// sl_hold takes the image and its look, as the window may let go of either before the drawing starts.
@class SLHeld;
SLHeld *sl_hold(uint32_t image, const sl_recipe *r);
void sl_draw_whole(SLHeld *held, const sl_recipe *r, const float *curve, uint64_t curve_len, uint32_t w, uint32_t h, BOOL light,
                   BOOL (^stopped)(void), void (^done)(CGImageRef picture, CGImageRef stops, BOOL flat));
