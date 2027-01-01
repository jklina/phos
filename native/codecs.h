// Makes the files of an export. Native code only.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include "phos.h"

// A picture of sl_draw_whole as a file, nil when the format can't hold it. exif: ImageIO's properties of that name,
// of which the capture date is kept. Takes well under a second even for the largest, so it can't be stopped.
// stops: what sl_draw_whole gives with the picture, for formats that can hold light above white, or NULL.
NSData *sl_file_of(CGImageRef picture, CGImageRef stops, NSDictionary *exif, sl_format format);
