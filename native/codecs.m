// Hands an export's picture to the encoders, which are in Blood: src/encoding.blood and codecs/. macOS writes HEIF and TIFF.
#import <ImageIO/ImageIO.h>
#include <pthread.h>
#import "codecs.h"

// Exif data is a small TIFF file: blocks of tags, each followed by what doesn't fit in them.
typedef struct { uint16_t tag, kind; NSData *data; } sl_tag;
enum { TEXT = 2, LONG = 4, PARTS = 5, BYTES = 1 };  // kinds of tags; PARTS is a fraction

// A block that starts at byte `at`. The tags have to be in order.
static NSData *block(uint32_t at, const sl_tag *tags, uint16_t count) {
    NSMutableData *out = [NSMutableData data], *more = [NSMutableData data];
    [out appendBytes:&count length:2];
    for (int i = 0; i < count; i++) {
        uint32_t n = (uint32_t)tags[i].data.length, many = tags[i].kind == LONG ? n / 4 : tags[i].kind == PARTS ? n / 8 : n;
        uint32_t there = at + 2 + count * 12 + 4 + (uint32_t)more.length;
        [out appendBytes:&tags[i].tag length:2];
        [out appendBytes:&tags[i].kind length:2];
        [out appendBytes:&many length:4];
        if (n <= 4) { [out appendData:tags[i].data]; [out increaseLengthBy:4 - n]; } else { [out appendBytes:&there length:4]; [more appendData:tags[i].data]; }
    }
    [out increaseLengthBy:4];
    [out appendData:more];
    return out;
}

static NSData *text_data(id text, size_t most) {
    const char *s = [text isKindOfClass:NSString.class] ? [text UTF8String] : NULL;
    return s && *s && strlen(s) <= most ? [NSData dataWithBytes:s length:strlen(s) + 1] : nil;
}

// Degrees as whole ones, minutes and thousandths of a second.
static NSData *angle(double v) {
    uint32_t all = (uint32_t)llround(fabs(v) * 3600000);
    return [NSData dataWithBytes:(uint32_t[]){all / 3600000, 1, all / 60000 % 60, 1, all % 60000, 1000} length:24];
}

// The capture date, copyright and place as Exif data, or nil without any.
static NSData *exif_block(NSDictionary *about) {
    NSDictionary *exif = about[(id)kCGImagePropertyExifDictionary], *gps = about[(id)kCGImagePropertyGPSDictionary];
    const struct { CFStringRef key; uint16_t tag; } kept[] = {
        {kCGImagePropertyExifDateTimeOriginal, 0x9003}, {kCGImagePropertyExifOffsetTimeOriginal, 0x9011},
        {kCGImagePropertyExifSubsecTimeOriginal, 0x9291} };
    sl_tag date[3], place[5], first[3];
    uint16_t dates = 0, places = 0, firsts = 0;
    for (int i = 0; i < 3; i++) {
        NSData *text = text_data(exif[(__bridge id)kept[i].key], 100);
        if (text) date[dates++] = (sl_tag){kept[i].tag, TEXT, text};
    }
    NSNumber *lat = gps[(id)kCGImagePropertyGPSLatitude], *lon = gps[(id)kCGImagePropertyGPSLongitude];
    if (lat && lon) {
        place[places++] = (sl_tag){0, BYTES, [NSData dataWithBytes:"\2\3\0\0" length:4]};
        place[places++] = (sl_tag){1, TEXT, text_data(gps[(id)kCGImagePropertyGPSLatitudeRef], 1)};
        place[places++] = (sl_tag){2, PARTS, angle(lat.doubleValue)};
        place[places++] = (sl_tag){3, TEXT, text_data(gps[(id)kCGImagePropertyGPSLongitudeRef], 1)};
        place[places++] = (sl_tag){4, PARTS, angle(lon.doubleValue)};
    }
    // Exif says plain ASCII, but UTF-8 is what other programs write and read here.
    NSMutableData *owner = [text_data(about[(id)kCGImagePropertyTIFFDictionary][(id)kCGImagePropertyTIFFCopyright], 1000) mutableCopy];
    if (!dates && !places && !owner) return nil;
    uint32_t zero = 0;
    NSMutableData *to_date = [NSMutableData dataWithBytes:&zero length:4], *to_place = [to_date mutableCopy];
    if (owner.length > 4 && owner.length % 2) [owner increaseLengthBy:1];  // blocks start at even bytes
    if (owner) first[firsts++] = (sl_tag){0x8298, TEXT, owner};
    if (dates) first[firsts++] = (sl_tag){0x8769, LONG, to_date};
    if (places) first[firsts++] = (sl_tag){0x8825, LONG, to_place};
    uint32_t at = 8 + (uint32_t)block(8, first, firsts).length;
    NSData *when = dates ? block(at, date, dates) : NSData.data;
    [to_date setData:[NSData dataWithBytes:&at length:4]];
    uint32_t odd = places && when.length % 2;
    at += when.length + odd;
    [to_place setData:[NSData dataWithBytes:&at length:4]];
    NSMutableData *out = [NSMutableData dataWithBytes:"II*\0\x08\0\0\0" length:8];
    [out appendData:block(8, first, firsts)];
    [out appendData:when];
    [out increaseLengthBy:odd];
    if (places) [out appendData:block(at, place, places)];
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
        CGImageRef stops = j->format.kind == SL_JPEG && j->format.hdr ? j->stops : NULL;
        NSData *map = stops ? CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(stops))) : nil;
        size_t w = CGImageGetWidth(j->picture), h = CGImageGetHeight(j->picture), row = CGImageGetBytesPerRow(j->picture);
        if (px && w && h && (size_t)CFDataGetLength(px) >= row * (h - 1) + w * 4)
            phos_encode((uintptr_t)j, CFDataGetBytePtr(px), CFDataGetLength(px), (uint32_t)w, (uint32_t)h, row, &j->format, j->exif.bytes, j->exif.length,
                        map.bytes, map.length, (uint32_t)CGImageGetWidth(stops), (uint32_t)CGImageGetHeight(stops));
        if (px) CFRelease(px);
    }
    return NULL;
}

// HEIF and TIFF, by ImageIO.
static NSData *by_macos(CGImageRef picture, NSDictionary *about, sl_format format) {
    BOOL heif = format.kind == SL_HEIF;
    NSMutableDictionary *how = [NSMutableDictionary dictionaryWithDictionary:about ?: @{}];
    if (heif) how[(id)kCGImageDestinationLossyCompressionQuality] = @(format.quality);
    else {
        NSMutableDictionary *tiff = [NSMutableDictionary dictionaryWithDictionary:how[(id)kCGImagePropertyTIFFDictionary] ?: @{}];
        tiff[(id)kCGImagePropertyTIFFCompression] = @5;  // LZW, lossless. Every program reads it, and ImageIO's Deflate is larger
        how[(id)kCGImagePropertyTIFFDictionary] = tiff;
    }
    NSMutableData *file = [NSMutableData new];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)file, heif ? CFSTR("public.heic") : CFSTR("public.tiff"), 1, NULL);
    if (!to) return nil;
    CGImageDestinationAddImage(to, picture, (__bridge CFDictionaryRef)how);
    BOOL done = CGImageDestinationFinalize(to);
    CFRelease(to);
    return done ? file : nil;
}

NSData *sl_file_of(CGImageRef picture, CGImageRef stops, NSDictionary *about, sl_format format) {
    if (format.kind == SL_HEIF || format.kind == SL_TIFF) return by_macos(picture, about, format);
    struct job j = {.picture = picture, .stops = stops, .exif = exif_block(about), .format = format};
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
