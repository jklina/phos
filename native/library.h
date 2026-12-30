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
    BOOL favorite, shot;    // shot: a screenshot
    BOOL shared;            // only in a shared album, often someone else's
}
@end

SLItem *sl_item(uint32_t key);         // nil when it isn't in the library any more
NSString *sl_item_name(SLItem *it);    // its original filename
