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
    BOOL raw;               // has a RAW file, as its original or next to it
    BOOL shared;            // only in a shared album, often someone else's
}
@end

SLItem *sl_item(uint32_t key);         // nil when it isn't in the library any more
// The version of its file that Edit and export both start from: the RAW file if there is one. Only Original gives that:
// Current is a JPEG even when the RAW file is all there is.
PHImageRequestOptionsVersion sl_item_version(SLItem *it);
NSData *sl_item_file(SLItem *it);      // only for the developer stock library
NSArray<SLItem *> *sl_items(void);     // all of them, oldest first
NSString *sl_item_name(SLItem *it);    // its original filename
// Its picture, about edge pixels, or the largest smaller one on this Mac: nothing is downloaded. Waits for
// it. NULL when there is none. To be released.
CGImageRef sl_item_picture(SLItem *it, uint32_t edge) CF_RETURNS_RETAINED;
// Copies a file into Apple Photos, with the RAW file of the same shot if there is one. For sl_add_photo and
// sl_camera_take only. when: its date in the developer library. Then calls done with the new photo's key, or
// 0 and why, on another thread.
void sl_add_file(NSURL *url, NSURL *raw, NSDate *when, void (^done)(uint32_t key, NSString *lid, uint32_t why));
// Which of these localIdentifiers are in the library now, asked anew.
NSSet<NSString *> *sl_there(NSArray<NSString *> *lids);
// The picture of a photo on a camera, about edge pixels, on another thread. Not called when there is none.
void sl_shot_picture(uint32_t key, uint32_t edge, void (^with)(CGImageRef img));
