// One photo of the library, shared by the native files only.
#pragma once
#import <Photos/Photos.h>

@interface SLItem : NSObject {
@public
    uint32_t key;
    PHAsset *asset;
    NSString *lid;          // localIdentifier
    NSString *path, *name;  // only for the developer stock library
    NSDate *date;
    uint32_t w, h;
    int32_t lat, lon;       // where it was taken, in 1/100,000 degree; both 0 when not known
    BOOL favorite, shot;    // shot: a screenshot
    BOOL shared;            // only in a shared album, often someone else's
}
@end

SLItem *sl_item(uint32_t key);         // nil when it isn't in the library any more
NSString *sl_item_name(SLItem *it);    // its original filename
// Its picture, about edge pixels, or the largest smaller one on this Mac: nothing is downloaded. Waits for
// it. NULL when there is none. To be released.
CGImageRef sl_item_picture(SLItem *it, uint32_t edge) CF_RETURNS_RETAINED;
