// Saves WebP with libwebp and JPEG XL with libjxl, as the app did before its own encoders. build-libraries.sh builds both.
#import <ImageIO/ImageIO.h>
#include <jxl/encode.h>
#include <jxl/thread_parallel_runner.h>
#include <webp/encode.h>
#include <webp/mux.h>
#import "libraries.h"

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

static int going_on(int percent, const WebPPicture *p) { return !((__bridge BOOL (^)(void))p->user_data)(); }

static NSData *owned(const void *bytes, size_t n) {
    return [[NSData alloc] initWithBytesNoCopy:(void *)bytes length:n deallocator:^(void *b, NSUInteger _) { WebPFree(b); }];
}

NSData *sl_webp_of(CGImageRef picture, NSDictionary *exif, float quality, BOOL lossless, BOOL (^stopped)(void)) {
    int w = (int)CGImageGetWidth(picture), h = (int)CGImageGetHeight(picture);
    WebPConfig how;
    WebPPicture p;
    if (w > WEBP_MAX_DIMENSION || h > WEBP_MAX_DIMENSION || !WebPConfigInit(&how) || !WebPPictureInit(&p)) return nil;
    // More work than level 2 makes lossless files about 2% smaller, and takes a third longer.
    if (lossless) WebPConfigLosslessPreset(&how, 2); else how.quality = quality * 100;
    how.thread_level = 1;
    WebPMemoryWriter to;
    WebPMemoryWriterInit(&to);
    p.width = w; p.height = h; p.use_argb = lossless;
    p.writer = WebPMemoryWrite; p.custom_ptr = &to;
    p.progress_hook = going_on; p.user_data = (__bridge void *)stopped;
    // Freed as soon as libwebp has its own copy: a large photo has hundreds of megabytes.
    CFDataRef px = CGDataProviderCopyData(CGImageGetDataProvider(picture));
    BOOL ok = px && WebPPictureImportRGBX(&p, CFDataGetBytePtr(px), (int)CGImageGetBytesPerRow(picture));
    if (px) CFRelease(px);
    ok = ok && WebPEncode(&how, &p);
    WebPPictureFree(&p);
    NSData *file = ok ? owned(to.mem, to.size) : nil;
    if (!ok) WebPMemoryWriterClear(&to);
    NSData *date = file ? exif_block(exif) : nil;
    if (!date) return file;
    WebPMux *mux = WebPMuxCreate(&(WebPData){file.bytes, file.length}, 0);
    WebPData all = {0};
    ok = mux && WebPMuxSetChunk(mux, "EXIF", &(WebPData){date.bytes, date.length}, 0) == WEBP_MUX_OK && WebPMuxAssemble(mux, &all) == WEBP_MUX_OK;
    WebPMuxDelete(mux);
    return ok ? owned(all.bytes, all.size) : nil;
}

NSData *sl_jxl_of(CGImageRef picture, NSDictionary *exif, float quality, BOOL lossless) {
    size_t w = CGImageGetWidth(picture), h = CGImageGetHeight(picture), row = CGImageGetBytesPerRow(picture);
    CFDataRef px = CGDataProviderCopyData(CGImageGetDataProvider(picture));
    uint8_t *rgb = px && (size_t)CFDataGetLength(px) >= row * h ? malloc(w * h * 3) : NULL, *to = rgb;
    if (!rgb) { if (px) CFRelease(px); return nil; }
    for (size_t y = 0; y < h; y++) {
        const uint8_t *from = CFDataGetBytePtr(px) + y * row;
        for (size_t x = 0; x < w; x++, from += 4, to += 3) { to[0] = from[0]; to[1] = from[1]; to[2] = from[2]; }
    }
    CFRelease(px);
    JxlEncoder *enc = JxlEncoderCreate(NULL);
    void *threads = JxlThreadParallelRunnerCreate(NULL, JxlThreadParallelRunnerDefaultNumWorkerThreads());
    JxlBasicInfo info;
    JxlEncoderInitBasicInfo(&info);
    info.xsize = (uint32_t)w; info.ysize = (uint32_t)h;
    info.bits_per_sample = 8;
    info.uses_original_profile = lossless;
    JxlColorEncoding srgb;
    JxlColorEncodingSetToSRGB(&srgb, JXL_FALSE);
    BOOL ok = enc && threads && !JxlEncoderSetParallelRunner(enc, JxlThreadParallelRunner, threads)
        && !JxlEncoderSetBasicInfo(enc, &info) && !JxlEncoderSetColorEncoding(enc, &srgb);
    NSData *date = ok ? exif_block(exif) : nil;
    if (date) {
        NSMutableData *box = [NSMutableData dataWithLength:4];  // where the TIFF file starts after these four: at once
        [box appendData:date];
        ok = !JxlEncoderUseBoxes(enc) && !JxlEncoderAddBox(enc, "Exif", box.bytes, box.length, JXL_FALSE);
        JxlEncoderCloseBoxes(enc);
    }
    JxlEncoderFrameSettings *how = ok ? JxlEncoderFrameSettingsCreate(enc, NULL) : NULL;
    // 100 would ask for something only lossless gives. Lossless with the usual effort takes many times as long.
    ok = how && !(lossless ? JxlEncoderSetFrameLossless(how, JXL_TRUE) : JxlEncoderSetFrameDistance(how, MAX(JxlEncoderDistanceFromQuality(quality * 100), .1f)))
        && !JxlEncoderFrameSettingsSetOption(how, JXL_ENC_FRAME_SETTING_EFFORT, lossless ? 4 : 7)
        && !JxlEncoderAddImageFrame(how, &(JxlPixelFormat){3, JXL_TYPE_UINT8, JXL_NATIVE_ENDIAN, 0}, rgb, w * h * 3);
    free(rgb);  // libjxl has its own copy
    NSMutableData *out = [NSMutableData dataWithLength:ok ? MAX(w * h / 4, (size_t)4096) : 0];
    size_t used = 0;
    if (ok) {
        JxlEncoderCloseInput(enc);
        JxlEncoderStatus is;
        do {
            uint8_t *next = (uint8_t *)out.mutableBytes + used;
            size_t left = out.length - used;
            is = JxlEncoderProcessOutput(enc, &next, &left);
            used = next - (uint8_t *)out.mutableBytes;
            if (is == JXL_ENC_NEED_MORE_OUTPUT) out.length *= 2;
        } while (is == JXL_ENC_NEED_MORE_OUTPUT);
        ok = is == JXL_ENC_SUCCESS;
    }
    if (threads) JxlThreadParallelRunnerDestroy(threads);
    if (enc) JxlEncoderDestroy(enc);
    out.length = used;
    return ok ? out : nil;
}
