// The part of depth.m that only native code uses.
#pragma once
#import <Foundation/Foundation.h>

#define DEPTH_W 518  // the picture the depth model takes, whatever the photo's shape
#define DEPTH_H 392

// 0: the model can't be used. 1: not loaded yet. 2: loaded.
int sl_depth_model(void);

// How far away things are, as a formula per spot: red, green and blue factors and a number to add
// turn a photo's color there into 0 (far) to 1 (near). That way the edges of near things follow the
// photo at any size. small: the photo squeezed to DEPTH_W by DEPTH_H; guide: the photo at w by h;
// both RGBA, sRGB, 0-1. out: w by h by 4. Loads the model the first time, which can take seconds.
BOOL sl_depth_fit(const float *small, const float *guide, uint32_t w, uint32_t h, __fp16 *out);
