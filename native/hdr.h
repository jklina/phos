// Light brighter than white: reading it from photo files, and showing it in the window.
#pragma once
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <IOSurface/IOSurface.h>

#define HDR_STOPS 4.f  // the most a photo can be brighter than white, in doublings

// How many stops each part of the photo is brighter than in `plain`, its picture for normal screens: rows of w, yours to
// free, upright, and smaller than the photo. NULL when the file has nothing brighter than white. most: the highest.
__fp16 *sl_hdr_read(NSData *file, CGImageSourceRef src, size_t ix, CGImageRef plain, uint32_t *w, uint32_t *h, float *most);

// How many stops above white the window's screen can show now. 0 when it can't at all.
float sl_hdr_room(uint64_t host);
// Adds the light in `surface`, 16-bit float with alpha 0, over a place in the window, in points from its top left. NULL takes it away.
void sl_hdr_lay(uint64_t host, IOSurfaceRef surface, CGRect at);
