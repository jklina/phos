// Puts frames and watermarks on finished pictures. Native code only.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include "phos.h"

@interface SLFinish : NSObject { @public sl_finish how; NSString *text; } @end

// whole and light: picture and stops with what finish says, or the same ones for nil, both yours to release. whole is NULL when
// there isn't enough memory. mark: the watermark's size. Returns one of SL_MARK_* when its picture couldn't be read; whole is then
// without it. saving: one that was read before will do when its file is gone.
uint32_t sl_finished(SLFinish *finish, CGImageRef picture, CGImageRef stops, BOOL saving, CGImageRef *whole, CGImageRef *light, uint32_t *mark);
// Five colors of a picture, as 0xrrggbb.
void sl_colors(CGImageRef picture, uint32_t *out);
// Changes when the file at path does.
NSData *sl_mark_stamp(NSString *path);
