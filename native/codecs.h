// Makes the files of an export. Native code only.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include "phos.h"

// A picture of sl_draw_whole as a file, nil when the format can't hold it. about: ImageIO's properties for it, of
// which the capture date, copyright and place are written. Takes well under a second even for the largest, so it can't be stopped.
// stops: what sl_draw_whole gives with the picture, for formats that can hold light above white, or NULL.
NSData *sl_file_of(CGImageRef picture, CGImageRef stops, NSDictionary *about, sl_format format);
