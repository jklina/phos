// The part of depth.m that only native code uses.
#pragma once
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

#define DEPTH_W 518  // the picture the depth model takes, whatever the photo's shape
#define DEPTH_H 392

// 0: the model can't be used. 1: not loaded yet. 2: loaded.
int sl_depth_model(void);

// How far away things are, as a formula per spot: red, green and blue factors and a number to add
// turn a photo's color there into 0 (far) to 1 (near). That way the edges of near things follow the
// photo at any size. small: the photo squeezed to DEPTH_W by DEPTH_H; guide: the photo at w by h;
// both RGBA, sRGB, 0-1. given: from sl_depth_given, or NULL to use the model, which loads the first
// time and can take seconds. map, w by h by 4: the formulas. shape, the same size: how depth changes
// to the right and down, per long edge, the depth, and the depth with 0 for endlessly far. air: the color far things fade to.
// The photo's own light: the middle of its brightest place, as far off as can be. guide and shape as below.
// sun: where, 0-1 across and down; its color, the largest channel 1; how bright it is, 0-1.
void sl_light_find(const float *guide, const __fp16 *shape, uint32_t w, uint32_t h, float sun[6]);
BOOL sl_depth_fit(const float *small, const float *given, const float *guide, uint32_t w, uint32_t h,
                  __fp16 *map, __fp16 *shape, float air[3]);

// The depth the camera saved in the file, as in Portrait photos: DEPTH_W by DEPTH_H, upright, larger
// is nearer, yours to free. NULL when there is none, or none worth using. aspect: the upright photo's
// width over height.
float *sl_depth_given(CGImageSourceRef src, size_t ix, double aspect);
