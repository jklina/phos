// Removing things from photos, the thorough way: FLUX.2 klein 4B makes up what could be behind them. It runs
// in a program of its own, safelight-fill (native/fill), which gives its many gigabytes back when it ends.
// See docs/image-pipeline.md, "Repairs".
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/sysctl.h>
#include "safelight.h"
#import "render.h"
#import "repair.h"

#define MOST 1024   // the longest side the model works at; larger pictures drift from what was there
#define REST 120    // seconds without work until the program ends

static NSURL *models(void) {
    return [[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil]
        URLByAppendingPathComponent:@"Safelight/fill-model"];
}

static NSURL *part(NSString *name, NSString *otherwise) {
    NSURL *at = [name isEqual:@"safelight-fill"] ? [NSBundle.mainBundle.executableURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:name]
                                                 : [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:name];
    return [at checkResourceIsReachableAndReturnError:nil] ? at : [NSURL fileURLWithPath:otherwise];  // tests run outside the app
}
static NSURL *program(void) { return part(@"safelight-fill", @"build/fill/MacOS/safelight-fill"); }
static NSURL *asking(void) { return part(@"Fill-words.bin", @"native/fill/Fill-words.bin"); }

static uint64_t memory(void) {
    uint64_t n = 0;
    size_t len = sizeof n;
    sysctlbyname("hw.memsize", &n, &len, NULL, 0);
    return n >> 30;
}

uint32_t sl_fill_there(void) {
    if (memory() < 24) return 0;  // it takes up to 16 GB
    for (NSURL *at in @[program(), asking(), [models() URLByAppendingPathComponent:@"transformer.safetensors"], [models() URLByAppendingPathComponent:@"vae.safetensors"]])
        if (![at checkResourceIsReachableAndReturnError:nil]) return 0;
    return 1;
}

// ---- the program; started and spoken to on queue() ----

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static NSTask *g_task;    // under g_mu: stopping it comes from another thread
static uint32_t g_stops;  // under g_mu
static int g_in = -1, g_out = -1;
static uint32_t g_turn;

static dispatch_queue_t queue(void) {
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{ q = dispatch_queue_create("safelight.fill", dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
    return q;
}

static BOOL get(void *to, size_t n) {
    for (size_t at = 0; at < n;) {
        ssize_t k = read(g_out, (char *)to + at, n - at);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return NO;
        at += k;
    }
    return YES;
}

static BOOL put(const void *from, size_t n) {
    for (size_t at = 0; at < n;) {
        ssize_t k = write(g_in, (const char *)from + at, n - at);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return NO;
        at += k;
    }
    return YES;
}

// What the program says next: kind, two numbers, and what comes with them. nil when it ended.
static NSData *answer(uint32_t head[4]) {
    if (!get(head, 16) || head[3] > 64 << 20) return nil;
    NSMutableData *body = [NSMutableData dataWithLength:head[3]];
    return !head[3] || get(body.mutableBytes, head[3]) ? body : nil;
}
enum { READY = 1, STEP, PICTURE, PROBLEM };

static void end(void) {
    pthread_mutex_lock(&g_mu);
    NSTask *was = g_task;
    g_task = nil;
    if (was.running) kill(was.processIdentifier, SIGKILL);
    pthread_mutex_unlock(&g_mu);
    if (g_in >= 0) close(g_in);
    if (g_out >= 0) close(g_out);
    g_in = g_out = -1;
}

static BOOL begin(uint32_t stops) {
    pthread_mutex_lock(&g_mu);
    BOOL there = g_task.running, late = stops != g_stops;
    pthread_mutex_unlock(&g_mu);
    if (late) return NO;
    if (there) return YES;
    end();
    if (!sl_fill_there()) return NO;
    int in[2], out[2];
    if (pipe(in)) return NO;
    if (pipe(out)) { close(in[0]); close(in[1]); return NO; }
    fcntl(in[1], F_SETFD, FD_CLOEXEC);  // it has to see when Safelight is gone
    fcntl(out[0], F_SETFD, FD_CLOEXEC);
    fcntl(in[1], F_SETNOSIGPIPE, 1);
    NSTask *task = [NSTask new];
    task.executableURL = program();
    task.arguments = @[models().path, asking().path];
    task.standardInput = [[NSFileHandle alloc] initWithFileDescriptor:in[0] closeOnDealloc:NO];
    task.standardOutput = [[NSFileHandle alloc] initWithFileDescriptor:out[1] closeOnDealloc:NO];
    NSError *e = nil;
    pthread_mutex_lock(&g_mu);
    BOOL ok = stops == g_stops && [task launchAndReturnError:&e];
    if (ok) g_task = task;
    pthread_mutex_unlock(&g_mu);
    close(in[0]); close(out[1]);
    g_in = in[1]; g_out = out[0];
    if (e) fprintf(stderr, "fill: %s\n", e.localizedDescription.UTF8String);
    uint32_t head[4] = {0};
    NSData *said = ok ? answer(head) : nil;
    if (said && head[0] == READY) return YES;
    if (said) fprintf(stderr, "fill: %.*s\n", (int)said.length, (const char *)said.bytes);
    end();
    return NO;
}

static void rest_later(void) {
    uint32_t turn = ++g_turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, REST * NSEC_PER_SEC), queue(), ^{ if (turn == g_turn) end(); });
}

// ---- the picture ----

typedef struct { float *px; int w, h; } level;  // three colors and how much is known of them

// The model changes the colors of everything a little. This takes the difference around the hole and
// spreads it over the inside: averaged to ever smaller pictures, then back up into what isn't known.
static void match(float *got, const float *seen, const uint8_t *hole, int w, int h) {
    enum { RING = 10 };
    uint8_t *near = calloc((size_t)w * h, 1);
    level at[12] = {{calloc((size_t)w * h * 4, sizeof(float)), w, h}};
    int n = 1;
    if (!near || !at[0].px) goto done;
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
        if (!hole[y * w + x]) continue;
        BOOL edge = !x || !y || x == w - 1 || y == h - 1 || !hole[y * w + x - 1] || !hole[y * w + x + 1] || !hole[(y - 1) * w + x] || !hole[(y + 1) * w + x];
        if (!edge) continue;
        for (int v = MAX(0, y - RING); v <= MIN(h - 1, y + RING); v++) for (int u = MAX(0, x - RING); u <= MIN(w - 1, x + RING); u++)
            if ((u - x) * (u - x) + (v - y) * (v - y) <= RING * RING) near[v * w + u] = 1;
    }
    for (int i = 0; i < w * h; i++) {
        if (hole[i] || !near[i]) continue;
        float d[3], most = 0;
        for (int c = 0; c < 3; c++) { d[c] = seen[i * 4 + c] - got[i * 3 + c]; most = MAX(most, fabsf(d[c])); }
        if (most >= .2f) continue;  // something else is there now, not another shade
        for (int c = 0; c < 3; c++) at[0].px[i * 4 + c] = d[c];
        at[0].px[i * 4 + 3] = 1;
    }
    while (n < 12 && (at[n - 1].w > 2 || at[n - 1].h > 2)) {
        level a = at[n - 1], b = {NULL, (a.w + 1) / 2, (a.h + 1) / 2};
        if (!(b.px = calloc((size_t)b.w * b.h * 4, sizeof(float)))) goto done;
        for (int y = 0; y < a.h; y++) for (int x = 0; x < a.w; x++) {
            const float *p = a.px + (y * a.w + x) * 4;
            float *q = b.px + (y / 2 * b.w + x / 2) * 4;
            for (int c = 0; c < 3; c++) q[c] += p[c] * p[3];
            q[3] += p[3];
        }
        for (int i = 0; i < b.w * b.h; i++) if (b.px[i * 4 + 3] > 0) {
            for (int c = 0; c < 3; c++) b.px[i * 4 + c] /= b.px[i * 4 + 3];
            b.px[i * 4 + 3] = MIN(b.px[i * 4 + 3], 1);
        }
        at[n++] = b;
    }
    for (int k = n - 2; k >= 0; k--) {
        level a = at[k], b = at[k + 1];
        for (int y = 0; y < a.h; y++) for (int x = 0; x < a.w; x++) {
            float *p = a.px + (y * a.w + x) * 4;
            if (p[3] >= 1) continue;
            float fx = MIN(MAX((x + .5f) / 2 - .5f, 0), b.w - 1), fy = MIN(MAX((y + .5f) / 2 - .5f, 0), b.h - 1);
            int i = (int)fx, j = (int)fy, r = MIN(i + 1, b.w - 1), d = MIN(j + 1, b.h - 1);
            float u = fx - i, v = fy - j;
            for (int c = 0; c < 3; c++) {
                float up = (b.px[(j * b.w + i) * 4 + c] * (1 - u) + b.px[(j * b.w + r) * 4 + c] * u) * (1 - v)
                         + (b.px[(d * b.w + i) * 4 + c] * (1 - u) + b.px[(d * b.w + r) * 4 + c] * u) * v;
                p[c] = p[c] * p[3] + up * (1 - p[3]);
            }
        }
    }
    // Smoothed, as what is known differs from pixel to pixel.
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
        if (!hole[y * w + x] && !near[y * w + x]) continue;
        for (int c = 0; c < 3; c++) {
            float sum = 0; int count = 0;
            for (int v = -9; v <= 9; v += 3) for (int u = -9; u <= 9; u += 3) {
                int a = x + u, b = y + v;
                if (a < 0 || b < 0 || a >= w || b >= h || !(hole[b * w + a] || near[b * w + a])) continue;
                sum += at[0].px[(b * w + a) * 4 + c]; count++;
            }
            if (count) got[(y * w + x) * 3 + c] += sum / count;
        }
    }
done:
    for (int i = 0; i < n; i++) free(at[i].px);
    free(near);
}

static NSData *fill_in(id tex, uint32_t pw, uint32_t ph, const float *spots, uint64_t n, BOOL fill, uint32_t seed, uint32_t ask) {
    sl_hole at = sl_hole_of(pw, ph, spots, n, 2, MOST, MOST);
    if (CGRectIsEmpty(at.box)) return nil;
    double k = MIN(1, MOST / MAX(at.see.size.width, at.see.size.height));
    int w = MAX(64, (int)lround(at.see.size.width * k / 16) * 16), h = MAX(64, (int)lround(at.see.size.height * k / 16) * 16);
    float *seen = sl_texture_part(tex, at.see, w, h), *got = NULL;
    uint8_t *hole = sl_brushed(spots, n, fill, at.see, CGSizeMake(pw, ph), w, h, at.soft, 1);
    NSMutableData *ask_for = [NSMutableData dataWithLength:16 + (size_t)w * h * 3];
    NSData *out = nil;
    if (seen && hole) {
        uint8_t *px = ask_for.mutableBytes;
        uint32_t head[4] = {0, w, h, seed};
        memcpy(head, "SLF1", 4);
        memcpy(px, head, 16);
        px += 16;
        for (int i = 0; i < w * h; i++) for (int c = 0; c < 3; c++)
            px[i * 3 + c] = hole[i] ? 128 : (uint8_t)(MIN(MAX(seen[i * 4 + c], 0), 1) * 255 + .5f);
        NSData *body = put(ask_for.bytes, ask_for.length) ? answer(head) : nil;
        while (body && head[0] == STEP) {
            sl_push_event((sl_event){.kind = SL_EV_REPAIRING, .status = ask, .count = head[1], .total = head[2]});
            body = answer(head);
        }
        if (body && head[0] == PICTURE && body.length == (size_t)w * h * 3) got = malloc(body.length * sizeof *got);
        else if (body) fprintf(stderr, "fill: %.*s\n", (int)MIN(body.length, 500), (const char *)body.bytes);
        if (got) {
            const uint8_t *from = body.bytes;
            for (size_t i = 0; i < body.length; i++) got[i] = from[i] / 255.f;
            match(got, seen, hole, w, h);
            out = sl_patch_from(tex, at, fill, got, w, h, NO);
        }
    }
    free(seen); free(hole); free(got);
    return out;
}

// ---- asking ----

static uint32_t stops(void) {
    pthread_mutex_lock(&g_mu);
    uint32_t n = g_stops;
    pthread_mutex_unlock(&g_mu);
    return n;
}

void sl_fill_warm(void) {
    uint32_t n = stops();
    dispatch_async(queue(), ^{ @autoreleasepool { if (begin(n)) rest_later(); } });
}

void sl_fill_stop(void) {
    pthread_mutex_lock(&g_mu);
    g_stops++;
    if (g_task.running) kill(g_task.processIdentifier, SIGKILL);  // what waits for its answer gets none
    g_task = nil;
    pthread_mutex_unlock(&g_mu);
}

void sl_fill(uint32_t image, const float *spots, uint64_t len, uint32_t fill, uint32_t seed, uint32_t ask) {
    uint32_t w = 0, h = 0, n = stops();
    id tex = sl_image_texture(image, &w, &h);  // taken now, as the photo may change or close
    NSData *brush = tex ? sl_brush_of(spots, len) : nil;
    dispatch_async(queue(), ^{
        @autoreleasepool {
            NSData *patch = brush && begin(n) ? fill_in(tex, w, h, brush.bytes, len / 4, fill != 0, seed, ask) : nil;
            if (patch) rest_later();
            else if (n == stops()) end();  // whatever went wrong, start over
            sl_repair_done(ask, patch);
        }
    });
}
