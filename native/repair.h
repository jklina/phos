// What the two ways of repairing share. Native code only.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// Where something was brushed over: the photo's size, the spots of sl_repair, what the model gets to see
// and where the patch goes, both in photo pixels, and how far the patch's edge fades out.
typedef struct {
    uint32_t pw, ph;
    const float *spots;
    uint64_t n;
    CGRect see, box;
    double soft;
} sl_hole;

// view: what the model sees, in holes. least: the same in photo pixels. most: the longest side it works at.
sl_hole sl_hole_of(uint32_t pw, uint32_t ph, const float *spots, uint64_t n, double view, double least, double most);
uint8_t *sl_brushed(const float *spots, uint64_t n, BOOL fill, CGRect area, CGSize photo, int w, int h, double grow, int steps);
// got: RGB, 0-1, gw by gh, what the model made of at.see. copy: take fine detail from the photo.
NSData *sl_patch_from(SLSource *src, sl_hole at, BOOL fill, const float *got, int gw, int gh, BOOL copy);
NSData *sl_brush_of(const float *spots, uint64_t len);  // nil when they make no sense
void sl_repair_done(uint32_t ask, NSData *patch);       // nil: it failed
