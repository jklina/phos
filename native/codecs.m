// Hands an export's picture to the encoders, which are in Blood: src/encoding.blood and codecs/.
#import <ImageIO/ImageIO.h>
#include <pthread.h>
#import "codecs.h"

// The capture date as an Exif block, a small TIFF file, or nil without one.
static NSData *exif_block(NSDictionary *exif) {
    const struct { CFStringRef key; uint16_t tag; } kept[] = {  // the tags have to be in order
        {kCGImagePropertyExifDateTimeOriginal, 0x9003}, {kCGImagePropertyExifOffsetTimeOriginal, 0x9011},
        {kCGImagePropertyExifSubsecTimeOriginal, 0x9291} };
    NSMutableArray<NSData *> *texts = [NSMutableArray new];
    uint16_t tags[3], count = 0;
    for (int i = 0; i < 3; i++) {
        id text = exif[(__bridge id)kept[i].key];
        const char *s = [text isKindOfClass:NSString.class] ? [text UTF8String] : NULL;
        if (!s || !*s || strlen(s) > 100) continue;
        tags[count++] = kept[i].tag;
        [texts addObject:[NSData dataWithBytes:s length:strlen(s) + 1]];
    }
    if (!count) return nil;
    NSMutableData *out = [NSMutableData dataWithBytes:"II*\0\x08\0\0\0" length:8];
    void (^two)(uint16_t) = ^(uint16_t v) { [out appendBytes:&v length:2]; };
    void (^four)(uint32_t) = ^(uint32_t v) { [out appendBytes:&v length:4]; };
    two(1); two(0x8769); two(4); four(1); four(26); four(0);  // only says that the Exif part starts at 26
    two(count);
    uint32_t at = 26 + 2 + count * 12 + 4;
    for (int i = 0; i < count; i++) {
        uint32_t n = (uint32_t)texts[i].length;
        two(tags[i]); two(2); four(n);
        if (n <= 4) { [out appendData:texts[i]]; [out increaseLengthBy:4 - n]; } else { four(at); at += n; }
    }
    four(0);
    for (NSData *t in texts) if (t.length > 4) [out appendData:t];
    return out;
}

extern void phos_encode(uint64_t to, const uint8_t *px, size_t len, uint32_t w, uint32_t h, uint64_t stride, const sl_format *f,
                        const uint8_t *exif, size_t exif_len, const uint8_t *stops, size_t stops_len, uint32_t stops_w, uint32_t stops_h);

struct job { CGImageRef picture, stops; NSData *exif; sl_format format; NSData *file; };

// Blood hands over the file, which is gone when this returns.
void sl_file_made(uint64_t to, const uint8_t *file, uint64_t len) {
    struct job *j = (struct job *)(uintptr_t)to;
    if (len) j->file = [NSData dataWithBytes:file length:len];
}

static void *work(void *arg) {
    @autoreleasepool {
        struct job *j = arg;
        CFDataRef px = CGDataProviderCopyData(CGImageGetDataProvider(j->picture));
        CFDataRef map = j->stops && j->format.kind == SL_JPEG && j->format.hdr ? CGDataProviderCopyData(CGImageGetDataProvider(j->stops)) : NULL;
        size_t w = CGImageGetWidth(j->picture), h = CGImageGetHeight(j->picture), row = CGImageGetBytesPerRow(j->picture);
        if (px && w && h && (size_t)CFDataGetLength(px) >= row * (h - 1) + w * 4)
            phos_encode((uintptr_t)j, CFDataGetBytePtr(px), CFDataGetLength(px), (uint32_t)w, (uint32_t)h, row, &j->format, j->exif.bytes, j->exif.length,
                        map ? CFDataGetBytePtr(map) : NULL, map ? CFDataGetLength(map) : 0, map ? (uint32_t)CGImageGetWidth(j->stops) : 0, map ? (uint32_t)CGImageGetHeight(j->stops) : 0);
        if (map) CFRelease(map);
        if (px) CFRelease(px);
    }
    return NULL;
}

NSData *sl_file_of(CGImageRef picture, CGImageRef stops, NSDictionary *exif, sl_format format) {
    struct job j = {.picture = picture, .stops = stops, .exif = exif_block(exif), .format = format};
    // A thread of its own: those of dispatch queues have too little stack for the encoders.
    pthread_attr_t how;
    pthread_attr_init(&how);
    pthread_attr_setstacksize(&how, 8 << 20);
    pthread_attr_set_qos_class_np(&how, QOS_CLASS_USER_INITIATED, 0);
    pthread_t t;
    if (!pthread_create(&t, &how, work, &j)) pthread_join(t, NULL);
    pthread_attr_destroy(&how);
    return j.file;
}
