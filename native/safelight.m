// PhotoKit, image decoding and Metal for Safelight. READ ONLY towards Photos: nothing here may
// call performChanges or open files inside the .photoslibrary package.
#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <Photos/Photos.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <unistd.h>
#include "safelight.h"

// ---- events ----

static int g_pipe[2] = {-1, -1};
static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSValue *> *g_events;

static void push_event(sl_event ev) {
    // Numbers only: never log names, dates, places or pixels.
    if (ev.kind != SL_EV_PROGRESS) {
        printf("event %u status %u count %llu size %ux%u heic %u orientation %u\n",
               ev.kind, ev.status, ev.count, ev.w, ev.h, ev.heic, ev.orient);
        fflush(stdout);
    }
    os_unfair_lock_lock(&g_mu);
    [g_events addObject:[NSValue valueWithBytes:&ev objCType:@encode(sl_event)]];
    os_unfair_lock_unlock(&g_mu);
    char b = 1;
    (void)!write(g_pipe[1], &b, 1);  // a full pipe already means a wake is pending
}

static id<MTLDevice> g_dev;
static id<MTLCommandQueue> g_queue;
static id<MTLComputePipelineState> g_pso;

// Exposure alone, step 7 of docs/image-pipeline.md. In benchmark mode a block in the middle of
// the photo carries the render's number, so a finished frame can be matched to its input.
static NSString *const kShader = @"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct P { float gain; uint stamp; };\n"
"kernel void expose(texture2d<float, access::read> src [[texture(0)]],\n"
"                   texture2d<float, access::write> dst [[texture(1)]],\n"
"                   constant P &p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {\n"
"    uint2 size = uint2(dst.get_width(), dst.get_height());\n"
"    if (g.x >= size.x || g.y >= size.y) return;\n"
"    float3 c = src.read(g).rgb;\n"
"    c = pow(pow(c, 2.2) * p.gain, 1.0 / 2.2);\n"
"    int2 d = abs(int2(g) - int2(size / 2));\n"
"    if (p.stamp != 0 && d.x < 48 && d.y < 48)\n"
"        c = float3(p.stamp & 15, (p.stamp >> 4) & 15, (p.stamp >> 8) & 15) / 15.0;\n"
"    dst.write(float4(saturate(c), 1), g);\n"
"}\n";

int32_t sl_init(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_events = [NSMutableArray new];
        if (pipe(g_pipe) != 0) { g_pipe[0] = g_pipe[1] = -1; return; }
        for (int i = 0; i < 2; i++) {
            fcntl(g_pipe[i], F_SETFL, O_NONBLOCK);
            fcntl(g_pipe[i], F_SETFD, FD_CLOEXEC);
        }
        g_dev = MTLCreateSystemDefaultDevice();
        g_queue = [g_dev newCommandQueue];
        NSError *err = nil;
        id<MTLLibrary> lib = [g_dev newLibraryWithSource:kShader options:nil error:&err];
        if (lib) g_pso = [g_dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"expose"] error:&err];
        if (!g_pso) NSLog(@"safelight: Metal setup failed: %@", err);
    });
    return g_pso ? g_pipe[0] : -1;
}

uint32_t sl_next_event(sl_event *out) {
    char buf[64];
    while (read(g_pipe[0], buf, sizeof buf) > 0) {}
    uint32_t got = 0;
    os_unfair_lock_lock(&g_mu);
    if (g_events.count) {
        [g_events[0] getValue:out size:sizeof *out];
        [g_events removeObjectAtIndex:0];
        got = 1;
    }
    os_unfair_lock_unlock(&g_mu);
    return got;
}

uint32_t sl_mode(void) {
    NSArray *a = NSProcessInfo.processInfo.arguments;
    if ([a containsObject:@"--bench-photo"]) return 3;
    if ([a containsObject:@"--bench"]) return 2;
    return [a containsObject:@"--test-image"] ? 1 : 0;
}

// ---- the open image ----

static id<MTLTexture> g_src;          // sRGB-encoded RGBA8, upright
static IOSurfaceRef g_surf[3];
static id<MTLTexture> g_dst[3];

static void push_error(uint32_t code) { push_event((sl_event){.kind = SL_EV_ERROR, .status = code}); }

// Converts to sRGB and hands the pixels to the main thread's next sl_render.
static BOOL adopt_image(CGImageRef img, uint64_t count, BOOL heic, uint32_t orient) {
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    if (!w || !h) return NO;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, srgb,
        (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    if (!cx) return NO;
    CGContextDrawImage(cx, CGRectMake(0, 0, w, h), img);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [g_dev newTextureWithDescriptor:td];
    [tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0
             withBytes:CGBitmapContextGetData(cx) bytesPerRow:w * 4];
    CGContextRelease(cx);
    if (!tex) return NO;
    os_unfair_lock_lock(&g_mu);
    g_src = tex;
    os_unfair_lock_unlock(&g_mu);
    push_event((sl_event){.kind = SL_EV_IMAGE, .count = count, .w = (uint32_t)w, .h = (uint32_t)h,
                          .heic = heic, .orient = orient});
    return YES;
}

// ---- Photos ----

uint32_t sl_photos_status(void) {
    uint32_t s = (uint32_t)[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    printf("photos access status %u\n", s);
    fflush(stdout);
    return s;
}

void sl_photos_request_access(void) {
    // There is no read-only level; see docs/blood-notes.md.
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s) {
        push_event((sl_event){.kind = SL_EV_ACCESS, .status = (uint32_t)s});
    }];
}

void sl_photos_open_settings(void) {
    [NSWorkspace.sharedWorkspace openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"]];
}

static BOOL is_heic(PHAsset *a) {
    for (PHAssetResource *r in [PHAssetResource assetResourcesForAsset:a]) {
        if (r.type == PHAssetResourceTypePhoto) {
            return [r.uniformTypeIdentifier isEqualToString:UTTypeHEIC.identifier];
        }
    }
    return NO;
}

void sl_photos_load(uint32_t heic_only, uint32_t long_edge) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        PHFetchOptions *fo = [PHFetchOptions new];
        fo.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:NO]];
        PHFetchResult<PHAsset *> *all = [PHAsset fetchAssetsWithMediaType:PHAssetMediaTypeImage options:fo];
        if (all.count == 0) { push_error(SL_ERR_NO_PHOTOS); return; }
        PHAsset *asset = nil;
        if (heic_only) {
            for (NSUInteger i = 0; i < MIN(all.count, 500u) && !asset; i++) {
                if (is_heic(all[i])) asset = all[i];
            }
            if (!asset) { push_error(SL_ERR_NO_HEIC); return; }
        } else {
            asset = all.firstObject;
        }
        PHImageRequestOptions *ro = [PHImageRequestOptions new];
        ro.version = PHImageRequestOptionsVersionCurrent;
        ro.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat;
        ro.networkAccessAllowed = YES;  // the user opened this photo; it may live only in iCloud
        ro.progressHandler = ^(double p, NSError *e, BOOL *stop, NSDictionary *info) {
            push_event((sl_event){.kind = SL_EV_PROGRESS, .status = (uint32_t)(p * 100)});
        };
        [PHImageManager.defaultManager requestImageDataAndOrientationForAsset:asset options:ro
            resultHandler:^(NSData *data, NSString *uti, CGImagePropertyOrientation o, NSDictionary *info) {
            if (!data) { push_error(SL_ERR_FETCH); return; }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
                CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, CGImageSourceGetPrimaryImageIndex(src),
                    (__bridge CFDictionaryRef)@{
                        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                        (id)kCGImageSourceThumbnailMaxPixelSize: @(long_edge),
                    }) : NULL;
                BOOL heic = [uti isEqualToString:UTTypeHEIC.identifier];
                if (!img || !adopt_image(img, all.count, heic, (uint32_t)o)) push_error(SL_ERR_DECODE);
                if (img) CGImageRelease(img);
                if (src) CFRelease(src);
            });
        }];
    });
}

// Gray steps across the top, color bars below, and a mark in the top left corner that shows
// whether the picture is upright.
void sl_test_image(uint32_t long_edge) {
    size_t w = long_edge, h = long_edge * 2 / 3;
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, srgb,
        (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    for (int i = 0; i < 8; i++) {
        double g = (i * 32) / 255.0, x = w * i / 8.0;
        CGContextSetRGBFillColor(cx, g, g, g, 1);
        CGContextFillRect(cx, CGRectMake(x, h / 2.0, w / 8.0 + 1, h / 2.0));
        CGContextSetRGBFillColor(cx, (i & 1) ? .75 : .25, (i & 2) ? .75 : .25, (i & 4) ? .75 : .25, 1);
        CGContextFillRect(cx, CGRectMake(x, 0, w / 8.0 + 1, h / 2.0));
    }
    CGContextSetRGBFillColor(cx, 1, 0, 0, 1);
    CGContextFillRect(cx, CGRectMake(40, h - 140, 100, 100));
    CGImageRef img = CGBitmapContextCreateImage(cx);
    CGContextRelease(cx);
    adopt_image(img, 0, NO, 1);
    CGImageRelease(img);
}

// ---- rendering ----

static BOOL make_targets(size_t w, size_t h) {
    if (g_dst[0] && g_dst[0].width == w && g_dst[0].height == h) return YES;
    for (int i = 0; i < 3; i++) {
        g_dst[i] = nil;
        if (g_surf[i]) CFRelease(g_surf[i]);
        size_t row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, w * 4);
        g_surf[i] = IOSurfaceCreate((__bridge CFDictionaryRef)@{
            (id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @4,
            (id)kIOSurfaceBytesPerRow: @(row), (id)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA),
        });
        if (!g_surf[i]) return NO;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageShaderWrite;
        g_dst[i] = [g_dev newTextureWithDescriptor:td iosurface:g_surf[i] plane:0];
        if (!g_dst[i]) return NO;
    }
    return YES;
}

static uint32_t diag_stamp(float exposure);
static _Atomic uint32_t g_calls, g_busy, g_unstamped, g_hooks;
static void diag_rendered(uint32_t stamp, double ms);

uint64_t sl_render(float exposure) {
    @autoreleasepool {
        os_unfair_lock_lock(&g_mu);
        id<MTLTexture> src = g_src;
        os_unfair_lock_unlock(&g_mu);
        if (!src || !make_targets(src.width, src.height)) return 0;
        // Blood marks a surface in use for as long as it, or a frame on the GPU, holds it.
        static int last = 0;
        int ix = -1;
        for (int k = 1; k <= 3 && ix < 0; k++) {
            if (!IOSurfaceIsInUse(g_surf[(last + k) % 3])) ix = (last + k) % 3;
        }
        atomic_fetch_add(&g_calls, 1);
        if (ix < 0) { atomic_fetch_add(&g_busy, 1); return 0; }
        last = ix;
        double t0 = CACurrentMediaTime();
        struct { float gain; uint32_t stamp; } p = { powf(2, exposure), diag_stamp(exposure) };
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setComputePipelineState:g_pso];
        [e setTexture:src atIndex:0];
        [e setTexture:g_dst[ix] atIndex:1];
        [e setBytes:&p length:sizeof p atIndex:0];
        NSUInteger tw = g_pso.threadExecutionWidth, th = g_pso.maxTotalThreadsPerThreadgroup / tw;
        [e dispatchThreadgroups:MTLSizeMake((src.width + tw - 1) / tw, (src.height + th - 1) / th, 1)
          threadsPerThreadgroup:MTLSizeMake(tw, th, 1)];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];  // the window samples this from another queue
        if (cb.status != MTLCommandBufferStatusCompleted) return 0;
        diag_rendered(p.stamp, (CACurrentMediaTime() - t0) * 1000);
        return (uint64_t)(uintptr_t)g_surf[ix];
    }
}

// ---- diagnostics: --test-image, --bench and --bench-photo ----
//
// The benchmark posts real mouse events to this app's own window at 120 a second for 30 seconds.
// Each finished window frame is read back at the middle of the photo, where the shader wrote the
// render's number, giving the exact time from input to a finished frame.

typedef void (*post_pass_fn)(void *, void *, void *, void *, uint32_t, uint32_t, float);
extern void blood_mac_set_post_pass(uint64_t host, post_pass_fn fn, void *ctx);
extern void *blood_mac_nswindow(uint64_t host);

#define BENCH_S 30.0
#define STAMPS 4096
static struct { float px, py, pw, ph, sx, sy, sw; } g_lay;
static struct { double t; float ev; } g_post[256];
static uint32_t g_posts;
static double g_stamp_t[STAMPS];
static uint32_t g_stamp_n;
static _Atomic bool g_running;
static NSMutableArray<NSNumber *> *g_lat, *g_gap, *g_render;
static double g_prev_frame;
static uint32_t g_prev_stamp;

static double footprint_mb(void) {
    task_vm_info_data_t i;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n) == KERN_SUCCESS
        ? i.phys_footprint / 1048576.0 : -1;
}

static uint32_t diag_stamp(float ev) {
    if (!atomic_load(&g_running)) return 0;
    os_unfair_lock_lock(&g_mu);
    double t = 0, best = 1e9;
    for (uint32_t k = 0; k < 64 && k < g_posts; k++) {  // the newest event that asked for this value
        uint32_t i = (g_posts - 1 - k) % 256;
        double d = fabs(g_post[i].ev - ev);
        if (d < best - 1e-3) { best = d; t = g_post[i].t; }
    }
    uint32_t s = 0;
    if (best >= 0.05) atomic_fetch_add(&g_unstamped, 1);
    if (best < 0.05) { s = g_stamp_n % (STAMPS - 1) + 1; g_stamp_n++; g_stamp_t[s] = t; }
    os_unfair_lock_unlock(&g_mu);
    return s;
}

static void diag_rendered(uint32_t stamp, double ms) {
    if (!stamp) return;
    os_unfair_lock_lock(&g_mu);
    [g_render addObject:@(ms)];
    os_unfair_lock_unlock(&g_mu);
}

static NSString *stats(NSArray<NSNumber *> *a) {
    if (!a.count) return @"no samples";
    NSArray<NSNumber *> *s = [a sortedArrayUsingSelector:@selector(compare:)];
    double (^at)(double) = ^(double q) { return s[(NSUInteger)(q * (s.count - 1))].doubleValue; };
    return [NSString stringWithFormat:@"n=%lu p50=%.2f p95=%.2f p99=%.2f max=%.2f ms",
        s.count, at(.5), at(.95), at(.99), at(1)];
}

static void bench_hook(void *ctx, void *dev, void *cbp, void *tp, uint32_t w, uint32_t h, float scale) {
    if (!atomic_load(&g_running)) return;
    atomic_fetch_add(&g_hooks, 1);
    id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)cbp;
    id<MTLTexture> t = (__bridge id<MTLTexture>)tp;
    NSUInteger x = (g_lay.px + g_lay.pw / 2) * scale, y = (g_lay.py + g_lay.ph / 2) * scale;
    if (x >= t.width || y >= t.height) return;
    id<MTLBuffer> buf = [t.device newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(x, y, 0)
            sourceSize:MTLSizeMake(1, 1, 1) toBuffer:buf destinationOffset:0
        destinationBytesPerRow:256 destinationBytesPerImage:256];
    [b endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        double now = CACurrentMediaTime();
        const uint8_t *p = buf.contents;  // BGRA
        uint32_t s = (uint32_t)((p[2] + 8) / 17 | (p[1] + 8) / 17 << 4 | (p[0] + 8) / 17 << 8);
        os_unfair_lock_lock(&g_mu);
        if (s && s != g_prev_stamp && s < STAMPS && g_stamp_t[s] > 0) {
            [g_lat addObject:@((now - g_stamp_t[s]) * 1000)];
            if (g_prev_frame > 0) [g_gap addObject:@((now - g_prev_frame) * 1000)];
            g_prev_frame = now;
            g_prev_stamp = s;
        }
        os_unfair_lock_unlock(&g_mu);
    }];
}

static void bench(uint64_t host, NSWindow *win) {
    CGFloat H = win.contentView.bounds.size.height;
    NSInteger num = win.windowNumber;
    double hz = win.screen.maximumFramesPerSecond;
    blood_mac_set_post_pass(host, bench_hook, NULL);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        void (^post)(NSEventType, float) = ^(NSEventType type, float ev) {
            float x = g_lay.sx + 8 + (g_lay.sw - 16) * (ev + 4) / 8;
            double now = CACurrentMediaTime();
            os_unfair_lock_lock(&g_mu);
            g_post[g_posts % 256].t = now;
            g_post[g_posts % 256].ev = ev;
            g_posts++;
            os_unfair_lock_unlock(&g_mu);
            [NSApp postEvent:[NSEvent mouseEventWithType:type location:NSMakePoint(x, H - g_lay.sy)
                modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:num
                context:nil eventNumber:0 clickCount:1 pressure:1] atStart:NO];
        };
        usleep(1500000);
        atomic_store(&g_running, true);
        double start = CACurrentMediaTime(), next = start;
        bool hidden = false;
        printf("display %.0f Hz, photo on screen %.0f x %.0f pt\n", hz, g_lay.pw, g_lay.ph);
        printf("memory at start: %.1f MB\n", footprint_mb());
        post(NSEventTypeLeftMouseDown, 0);
        for (int i = 1; next < start + BENCH_S; i++) {
            next = start + i / 120.0;
            double wait = next - CACurrentMediaTime();
            if (wait > 0) usleep((useconds_t)(wait * 1e6));
            post(NSEventTypeLeftMouseDragged, (float)(3.5 * sin(2 * M_PI * i / 120.0 / 4)));  // 4 s a sweep
            if (i % 300 == 0) {
                __block bool active, visible, key;
                dispatch_sync(dispatch_get_main_queue(), ^{
                    active = NSApp.active; key = win.keyWindow;
                    visible = (win.occlusionState & NSWindowOcclusionStateVisible) != 0;
                });
                hidden |= !visible;
                os_unfair_lock_lock(&g_mu);
                unsigned long seen = g_lat.count;
                os_unfair_lock_unlock(&g_mu);
                printf("%4.1f s: %.1f MB, renders %u, no free surface %u, unmatched %u, frames %u, new frames %lu, active %d key %d visible %d buttons %lu\n",
                    next - start, footprint_mb(), g_calls, g_busy, g_unstamped, g_hooks, seen, active, key, visible,
                    (unsigned long)NSEvent.pressedMouseButtons);
                fflush(stdout);
            }
        }
        post(NSEventTypeLeftMouseUp, 0);
        usleep(300000);
        atomic_store(&g_running, false);
        os_unfair_lock_lock(&g_mu);
        printf("events sent: %u\n", g_posts);
        printf("exposure pass, CPU wait included: %s\n", stats(g_render).UTF8String);
        printf("input to finished frame:          %s\n", stats(g_lat).UTF8String);
        printf("time between new frames:          %s\n", stats(g_gap).UTF8String);
        os_unfair_lock_unlock(&g_mu);
        if (hidden) printf("INVALID: the window was covered, so drawing paused. Run it again and leave it in front.\n");
        printf("bench done\n");
        fflush(stdout);
        [NSApp terminate:nil];
    });
}

// Saves one finished window frame. Only ever called with the test image on screen.
static void snapshot_hook(void *ctx, void *dev, void *cbp, void *tp, uint32_t w, uint32_t h, float scale) {
    static _Atomic int n;
    if (atomic_fetch_add(&n, 1) != 2) return;
    id<MTLTexture> t = (__bridge id<MTLTexture>)tp;
    NSUInteger tw = t.width, th = t.height, row = (tw * 4 + 255) & ~255ul;
    id<MTLBuffer> buf = [t.device newBufferWithLength:row * th options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = (__bridge id<MTLCommandBuffer>)cbp;
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(tw, th, 1) toBuffer:buf destinationOffset:0
        destinationBytesPerRow:row destinationBytesPerImage:row * th];
    [b endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef cx = CGBitmapContextCreate(buf.contents, tw, th, 8, row, srgb,
            (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
        CGImageRef img = CGBitmapContextCreateImage(cx);
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
        NSString *path = [NSUserDefaults.standardUserDefaults stringForKey:@"snapshot"];
        BOOL ok = [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
        printf("snapshot %s\n", ok ? "saved" : "failed");
        fflush(stdout);
        CGImageRelease(img);
        CGContextRelease(cx);
        CGColorSpaceRelease(srgb);
    }];
}

void sl_diag_layout(uint64_t host, float px, float py, float pw, float ph, float sx, float sy, float sw) {
    g_lay.px = px; g_lay.py = py; g_lay.pw = pw; g_lay.ph = ph;
    g_lay.sx = sx; g_lay.sy = sy; g_lay.sw = sw;
    static bool started;
    uint32_t mode = sl_mode();
    if (started || mode == 0) return;
    started = true;
    if (mode == 1) {
        if ([NSUserDefaults.standardUserDefaults stringForKey:@"snapshot"]) blood_mac_set_post_pass(host, snapshot_hook, NULL);
        return;
    }
    g_lat = [NSMutableArray new]; g_gap = [NSMutableArray new]; g_render = [NSMutableArray new];
    bench(host, (__bridge NSWindow *)blood_mac_nswindow(host));
}
