// The image engine: one Metal shader that turns a photo and an edit into pixels. The steps and
// numbers come from mockups/js/engine.js; docs/image-pipeline.md explains them.
#import "raw.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <simd/simd.h>
#include <os/lock.h>
#include "phos.h"
#import "render.h"
#import "depth.h"
#import "hdr.h"
#import "shared.h"

#define CURVE_STEPS 1024  // for each of red, green and blue
#define CURVE_FLOATS (CURVE_STEPS * 3)
#define FILM_FLOATS (32 + 128 * 6)  // of a film, before its colors
// Where some of them are: FILM_PARTS in src/films.blood.
enum { FILM_CLOUD = 21, FILM_HALO_SIZE = 25, FILM_SOFT, FILM_REACH, FILM_FRAME };

// What the shader gets: the recipe, then what only this file knows. Mirrored in SHADER.
typedef struct {
    sl_recipe r;
    float look_min[3], look_max[3];
    float look_n;   // steps; below 0 for a table of three curves
    uint32_t w, h, x, y;
    uint32_t depth;  // 1 when there is a depth map to use
    float air[3];
    float sun[6];    // the photo's own light, from sl_light_find
    uint32_t raw;    // 1 for a photo with more than white in it
    uint32_t made;   // what to draw: MADE_*
    uint32_t gain;   // 1 when there is a map of what is brighter than white
    float fit;       // how much of that the screen can show, 0-1
    uint32_t pass;   // PASS_*
    uint32_t in_x, in_y;  // where this part starts in the pictures of the passes before
    uint32_t mask_depth;  // 1 when masks have a depth map to use
} job;

// A film and the glow need the photo around each spot, so those are drawn in passes: all up to the look, the glow's (glow_*)
// and the film's own (film_*), and the rest, with the film or without one.
enum { PASS_ALL, PASS_BEFORE, PASS_AFTER, PASS_AFTER_GLOW };

// Settings this file reads by number: edit.blood's order.
enum { V_BLOOM = 73, V_HALATION = 74, V_SHADOW_LUM = 75, V_OVERALL_LUM = 78 };

// The picture; the light to add to it on a screen that can go above white; how many stops above white that is, over HDR_STOPS;
// the picture with what is clipped marked, for the window only; the same with what is outside the shown mask in gray; that mask
// by itself; how far off everything is; the photo's colors as the masks see them.
enum { MADE_PICTURE, MADE_LIGHT, MADE_STOPS, MADE_MARKED, MADE_SHOWN, MADE_MASK, MADE_DISTANCE, MADE_COLOR };

static NSString *const SHADER = @R"MSL(
#include <metal_stdlib>
using namespace metal;

struct Mask {
    uint kind, inverted, deep;
    float at[2], turn[2], size[2], feather;
    float near, far, soft;
    float color[3], reach, low, high;
    float set[6];
    uint brush[2];
};

struct Job {
    float geo[6], lean[2];
    float exposure, contrast, highlights, shadows, whites, blacks, temp, tint, vibrance, saturation,
          clarity, dehaze, sharpen, noise, vignette, grain, sh_hue, sh_amt, hi_hue, hi_amt;
    float mix[24];
    float near_light, far_light, near_warm, far_warm, reach, softness;
    float fog, fog_start, lamp, lamp_warm, spread, lamp_depth, lamp_x, lamp_y;
    float cloud, cloud_height;
    float rays, rays_warm, rays_length, rays_x, rays_y, rays_placed, rays_shadows;
    float hdr;
    float mid_hue, mid_amt, all_hue, all_amt;
    float fade;
    float bloom, halation;
    float sh_lum, mid_lum, hi_lum, all_lum;
    float look_amount;
    uint look;
    uint mended;
    uint mask_n, mask_shown;
    Mask masks[SL_MASKS];
    float look_min[3], look_max[3];
    float look_n;
    uint w, h, x, y;
    uint depth;
    float air[3];
    float sun[6];
    uint raw, made, gain;
    float fit;
    uint pass, in_x, in_y;
    uint mask_depth;
};

// Whether there is perspective. Built in, not asked of j, so that pictures without it come out the same to the last bit.
constant bool LEANS [[function_constant(0)]];
// Whether grading changes brightness: the same, for the same reason.
constant bool LIFTS [[function_constant(1)]];

constant float C[8] = {0, 30, 60, 120, 180, 220, 270, 315};
constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler smp3(filter::linear, address::clamp_to_edge);

static float lum(float3 c) { return dot(c, float3(.2126, .7152, .0722)); }

static float3 hsv(float3 c) {
    float4 K = float4(0, -1. / 3., 2. / 3., -1);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6 * d + 1e-6)), d / (q.x + 1e-6), q.x);
}

static float3 rgb(float3 c) {
    float3 p = abs(fract(c.xxx + float3(1, 2. / 3., 1. / 3.)) * 6 - 3);
    return c.z * mix(float3(1), clamp(p - 1, 0., 1.), c.y);
}

static float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * .1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

// Grain sits on the photo at a fixed size, so it moves with it and looks the same in an export.
static float grain_at(float2 p) {
    float2 i = floor(p), f = p - i;
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x),
               mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

static float curve_at(constant float *curve, float x) {
    float at = clamp(x, 0., 1.) * (CURVE_STEPS - 1);
    uint i = min(uint(at), 1022u);
    return mix(curve[i], curve[i + 1], at - i);
}

// Brightened colors near white without reaching it, and keep their hue.
static float3 held_back(float3 c, float was) {
    float top = max3(c.r, c.g, c.b), knee = max(.7, was);
    return top > knee && knee < 1 ? c * (knee + (1 - knee) * (1 - exp((knee - top) / (1 - knee)))) / top : c;
}

// How much of the lamp reaches a spot. Lengths are in long edges; depth is RELIEF deep.
constant float RELIEF = .45;
static float lamplight(constant Job &j, texture2d<float> shape, float2 uv, float2 sides, float d) {
    float3 lamp = float3(float2(j.lamp_x, j.lamp_y) * sides, (j.lamp_depth * 1.6 - .15) * RELIEF);
    float4 form = shape.sample(smp, uv);
    float3 here = float3(uv * sides, d * RELIEF);
    float2 slope = form.xy * RELIEF;
    slope /= 1 + .3 * length(slope);  // an outline isn't a cliff
    float3 to = lamp - here;
    float away = max(length(to), 1e-4), range = .06 + .9 * j.spread * j.spread;
    float facing = clamp((dot(normalize(float3(-slope, 1)), to / away) + .2) / 1.2, 0., 1.);
    float fall = 1 / (1 + away * away / (range * range));
    // Shadows: is something between here and the lamp? Things are taken to be a hand's breadth thick.
    // Looked at from several places on the bulb, which makes their edges soft.
    float dark = 0;
    for (int k = 0; k < 6; k++) {
        float3 bulb = lamp + float3(cos(k * 1.0472), sin(k * 1.0472), 0) * (k % 2 ? .07 : .035);
        float most = 0;
        for (int i = 0; i < 16; i++) {
            float3 p = mix(here, bulb, (i + (k + .5) / 6) / 16);  // staggered, or edges repeat
            float over = shape.sample(smp, p.xy / sides).z * RELIEF - p.z;
            most = max(most, smoothstep(.01, .07, over) * (1 - smoothstep(.07, .25, over)));
        }
        dark += most / 6;
    }
    // Sky and mountains are out of any lamp's reach.
    return facing * fall * fall * (1 - .6 * dark) * smoothstep(.01, .08, form.w);
}

static float lump(float3 p) {
    float3 i = floor(p), f = p - i;
    f = f * f * (3 - 2 * f);
    float2 a = i.xy + i.z * float2(37, 17), b = a + float2(37, 17), r = float2(1, 0);
    float4 lo = float4(hash(a), hash(a + r), hash(a + r.yx), hash(a + 1)), hi = float4(hash(b), hash(b + r), hash(b + r.yx), hash(b + 1));
    float4 m = mix(lo, hi, f.z);
    return mix(mix(m.x, m.y, f.x), mix(m.z, m.w, f.x), f.y);
}

// How thick the clouds are at a place: across, up from their middle, away. They are flat below and billow above.
static float cloud_at(float3 p, float cover, bool fine) {
    float e = p.y / (p.y > 0 ? .1 : .055), less = .53 + .2 * e * e - .13 * cover;
    if (less >= 1) return 0;
    // Drawn out along the line of sight, or the lumps behind each other would even out.
    float3 q = p * float3(6, 15, 2.5) + float3(11, 5, 3);
    q.xy += (float2(lump(q * .9 + 20), lump(q * 1.3 + 40)) - .5) * float2(1.8, 1.6);
    float n = lump(q) * .46 + lump(q * float3(2.1, 2.1, 1.4) + 7) * .27;
    if (n + .27 <= less) return 0;
    n += !fine ? .135 : lump(q * float3(4.4, 4.4, 1.8) + 3) * .17 + lump(q * float3(9.2, 9.2, 2.2)) * .1;
    return clamp((n - less) * 7, 0., 1.);
}

// Low clouds between here and distance `far`, followed along the line of sight. xyz: their light, w: what they let through.
static float4 clouds(constant Job &j, float2 at, float far, float3 air) {
    const int N = 28;
    float from = .065 + .6 * j.fog_start, step = max(far - from, 0.) / N, clear = 1;
    if (step <= 0) return float4(0, 0, 0, 1);
    float3 light = 0, white = mix(air, float3(max3(air.r, air.g, air.b)), .5) * 1.5;
    white /= max(1., max3(white.r, white.g, white.b) / .92);
    for (int i = 0; i < N && clear > .01; i++) {
        float t = from + (i + .5) * step;
        float3 p = float3(at * t, t);
        float thick = cloud_at(p, j.cloud, true) * smoothstep(0., .12, t - from);
        if (thick <= 0) continue;
        float over = cloud_at(p + float3(.012, .03, 0), j.cloud, false);  // the light comes from above
        float pass = exp(-thick * step * (4 + 16 * j.cloud) * min(j.cloud * 5, 1.));
        light += clear * (1 - pass) * mix(mix(air, white, .1), white, exp(-2.2 * over));
        clear *= pass;
    }
    return float4(light, clear);
}

// Light that falls through the air from a place in or outside the photo, and how much of it is seen at `at`.
// Lengths are in long edges. What is near or dark stands in its way; outside the photo nothing does.
static float rays(constant Job &j, texture2d<float> img, texture2d<float> shape, float2 at, float2 sides) {
    const int N = 40;
    float2 from = j.rays_placed > 0 ? float2(j.rays_x, j.rays_y) : float2(j.sun[0], j.sun[1]), to = from * sides - at;
    // A light in the photo, such as a window, isn't blocked by what is as near as itself.
    float top = max(j.sun[5], .2), itself = 0;
    if (all(from == clamp(from, 0., 1.))) itself = shape.sample(smp, from, level(3)).z * smoothstep(.75, .95, lum(img.sample(smp, from, level(max(0., log2(float(max(img.get_width(), img.get_height()))) - 6))).rgb) / top);
    float away = length(to), step = away / N, open = 0;
    float img_lod = max(0., log2(step * max(img.get_width(), img.get_height()))), form_lod = max(0., log2(step * max(shape.get_width(), shape.get_height())));
    for (int i = 0; i < N; i++) {
        float2 p = (at + to * ((i + .5) / N)) / sides;
        float2 out = max(max(-p, p - 1), 0.);
        float light = smoothstep(.4, .95, lum(img.sample(smp, p, level(img_lod)).rgb) / top);
        float clear = (1 - smoothstep(.04, .22, shape.sample(smp, p, level(form_lod)).z - itself)) * (.3 + .7 * light);
        open += mix(clear, 1., smoothstep(0., .03, max(out.x, out.y)));
    }
    open /= N;
    // Beams: the light is uneven around its middle, as if it came through gaps.
    float2 way = to / max(away, 1e-4);
    float beam = lump(float3(way * 5 + 9, 1)) * .55 + lump(float3(way * 14 + 30, 5)) * .3 + lump(float3(way * 34 + 70, 9)) * .15;
    beam = mix(1, smoothstep(.28, .72, beam), .75 * smoothstep(0., .12, away));
    return open * sqrt(open) * beam * exp(-away / (.12 + 1.1 * j.rays_length * j.rays_length));
}

// How much of the rays' light is held up on its way to a place: x on what is seen at `at`, y in the air before it.
// The map is 1 / distance, where straight lines stay straight and the sun is at 0, so the way to the light can be
// followed in it. Something is in the way where the photo shows a thing just nearer than that line.
static float in_the_way(texture2d<float> shape, float3 here, float3 light, float2 sides, int steps, float shift, float gap) {
    float most = 0, across = max(shape.get_width(), shape.get_height());
    for (int i = 0; i < steps; i++) {
        float3 p = mix(light, here, exp(-3 * (i + shift) / steps));  // each step as much farther off as the last
        float2 spot = p.xy / sides;
        if (any(spot != clamp(spot, 0., 1.))) break;
        // Shadows get softer the farther they fall.
        float away = length(p.xy - here.xy);
        float over = shape.sample(smp, spot, level(clamp(log2(away * across * .06), 1., 5.))).w / max(p.z, .004);
        // Things are taken to be thin: behind them there is light again. Only what stands apart counts,
        // or all that faces the camera would be in its own shadow.
        most = max(most, smoothstep(1.02, 1.08, over) * (1 - smoothstep(1.25, 1.5, over)) * gap * smoothstep(.008, .03, away));
        gap = max(gap, smoothstep(.02, .07, 1 - over));
    }
    return most;
}
static float2 ray_shadows(constant Job &j, texture2d<float> shape, float2 at, float2 sides, float d) {
    float2 from = j.rays_placed > 0 ? float2(j.rays_x, j.rays_y) : float2(j.sun[0], j.sun[1]);
    float3 light = float3(from * sides, 0);
    // The shape is a little soft. At an outline the farther of it and the sharp map counts, or it would show as a dark line.
    float4 form = shape.sample(smp, at / sides);
    float floor = clamp((form.w - form.z) / max(1 - form.z, .01), 0., 1.), w = min(form.w, mix(floor, 1., d));
    float2 dark = 0;
    for (int k = 0; k < 6; k++) {  // from several places on the light, for soft edges
        float3 spot = light + float3(cos(k * 1.0472 + .6), sin(k * 1.0472 + .6), 0) * (k % 2 ? .05 : .025);
        dark.x += in_the_way(shape, float3(at, w), spot, sides, 32, (k + .5) / 6, 0) / 6;
    }
    dark.x *= smoothstep(.01, .06, d);  // the sky is behind everything
    const int N = 6;
    float far = .07 / (w + .07);
    for (int i = 0; i < N; i++) {
        float t = mix(.055, far, (i + .5) / N);
        dark.y += in_the_way(shape, float3(at, .07 / t - .07), light, sides, 20, (i + .5) / N, 1) / N;
    }
    return dark;
}

// A RAW photo's values as they are shown, for what only knows up to white: above .8 they come ever closer to 1. And back.
static float3 bent(float3 c) { return select(c, .8 + .2 * (1 - exp(-(c - .8) * 5)), c > .8); }
static float3 unbent(float3 c) { return select(c, min(.8 - log(max(1 - (c - .8) * 5, 1e-3)) / 5, 1.8), c > .8); }

// ---- masks: docs/image-pipeline.md ----

#if MASKS  // left out, not skipped, in the program for photos without them: even code that never runs can change the last bit

// 1 from lo to hi, with soft ends of about s. An end at the limit has none.
static float band(float v, float lo, float hi, float s) {
    float a = lo <= .001 ? 1 : smoothstep(lo - s, lo + .3 * s, v);
    float b = hi >= .999 ? 1 : 1 - smoothstep(hi - .3 * s, hi + s, v);
    return a * b;
}

// 0 for the nearest to 1 for the farthest. source: the photo there, which the map's formulas take.
static float distance_at(texture2d<float> depth, float2 uv, float3 source) {
    float4 a = depth.sample(smp, uv);
    return 1 - clamp(dot(a.rgb, min(source, 1.)) + a.a, 0., 1.);
}

// How much a mask acts at a place of the photo, 0-1. It looks at the photo before any editing, so that no slider moves it.
// soft: the photo there, without its finest detail; away: distance_at.
static float mask_at(constant Mask &m, float2 uv, float2 sides, float3 soft, float away, bool deep, texture2d<float> brush) {
    if (m.deep && !deep) return 0;  // also when it is inverted
    float w = 1;
    if (m.kind < 2) {
        float2 p = (uv - float2(m.at[0], m.at[1])) * sides;  // in long edges
        float2 q = float2(p.x * m.turn[0] + p.y * m.turn[1], p.y * m.turn[0] - p.x * m.turn[1]);
        w = m.kind == 0 ? 1 - smoothstep(-m.feather, m.feather, q.y)
                        : 1 - smoothstep(1 - m.feather, 1., length(q / float2(m.size[0], m.size[1])));
    } else if (m.kind == 3) {
        float3 want = float3(m.color[0], m.color[1], m.color[2]);
        float off = distance(soft / (lum(soft) + .08), want / (lum(want) + .08));
        w = 1 - smoothstep(m.reach * .45, m.reach * .45 + .04 + m.feather * .3, off);
    } else if (m.kind == 4) w = band(lum(soft), m.low, m.high, .02 + m.feather * .3);
    else if (m.kind == 5) w = brush.sample(smp, uv).r;
    if (m.deep) w *= band(away, m.near, m.far, .01 + m.soft * .35);
    return m.inverted ? 1 - w : w;
}

static float3 softened(texture2d<float> img, float2 uv, float lod) { return clamp(img.sample(smp, uv, level(lod)).rgb, 0., 1.); }
#endif

// A setting with what masks add to it here. Without masks it is read where it is used: in a variable of its own it can change the last bit.
#if MASKS
#define OWN(x) x##_
#else
#define OWN(x) j.x
#endif

// Steps 2 to 16 of develop. stops: how far above white it was, step 11b; g: how bright it was before grading.
static float3 settled(constant Job &j, texture2d<float> img, texture2d<float> depth, texture2d<float> shape, texture2d<float> gain_map, constant float *curve,
                      float2 uv, float2 gx, float2 gy, float2 size, thread float &stops, thread float &g
#if MASKS
                      , array<texture2d<float>, SL_MASKS> brushes
#endif
                      ) {
    float2 px = 1 / size;
    float longest = max(size.x, size.y), lod = max(0., log2(max(length(gx * size) / j.w, length(gy * size) / j.h)));
    // Distances in pixels were tuned on photos 1300 px long.
    float scale = max(longest / 1300, 1.), near_lod = max(lod, log2(scale));
    float4 here = img.sample(smp, uv, level(lod));
    float3 source = here.rgb, c = source;
    // 1b. What the masks add to those here
#if MASKS
    float exposure_ = j.exposure, contrast_ = j.contrast, highlights_ = j.highlights, shadows_ = j.shadows, temp_ = j.temp, saturation_ = j.saturation;
    {
        float add[6] = {0, 0, 0, 0, 0, 0}, away = j.mask_depth ? distance_at(depth, uv, source) : 0;
        float3 soft = softened(img, uv, near_lod);
        for (uint i = 0; i < min(j.mask_n, uint(SL_MASKS)); i++) {
            float w = mask_at(j.masks[i], uv, size / longest, soft, away, j.mask_depth, brushes[i]);
            for (int k = 0; k < 6; k++) add[k] += w * j.masks[i].set[k];
        }
        exposure_ = clamp(exposure_ + add[0], -8., 8.);
        contrast_ = clamp(contrast_ + add[1], -1., 1.);
        highlights_ = clamp(highlights_ + add[2], -2., 2.);
        shadows_ = clamp(shadows_ + add[3], -2., 2.);
        temp_ = clamp(temp_ + add[4], -2., 2.);
        saturation_ = clamp(saturation_ + add[5], -1., 2.);
    }
#endif

    // 2. Noise reduction
    if (j.noise > 0) {
        float3 s = 0; float t = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
            float3 n = img.sample(smp, uv + float2(x, y) * px * 1.3 * scale, level(near_lod)).rgb, d = n - c;
            float w = exp(-dot(d, d) * 60);
            s += n * w; t += w;
        }
        c = mix(c, s / t, j.noise);
    }
    // 3. Sharpening
    if (j.sharpen > 0) {
        float2 dx = float2(px.x * scale, 0), dy = float2(0, px.y * scale);
        float3 b = (img.sample(smp, uv + dx, level(near_lod)).rgb + img.sample(smp, uv - dx, level(near_lod)).rgb
                  + img.sample(smp, uv + dy, level(near_lod)).rgb + img.sample(smp, uv - dy, level(near_lod)).rgb) * .25;
        c += (source - b) * j.sharpen * 2;
    }
    // 4. Wide blur
    float3 wide = 0;
    if (j.clarity != 0 || OWN(shadows) != 0 || OWN(highlights) != 0 || (j.depth && j.lamp > 0)) {
        float far = max(0., log2(longest) - 5.5);
        float2 s = exp2(far) * px;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float w = (x == 0 ? 2 : 1) * (y == 0 ? 2 : 1);
            wide += w * img.sample(smp, uv + float2(x, y) * s, level(far)).rgb;
        }
        wide /= 16;
    }
    // 5. Clarity
    if (j.clarity != 0) {
        float l = lum(c);
        c += (l - lum(wide)) * j.clarity * (1 - abs(l * 2 - 1) * .7) * .8;
    }
    c = max(c, 0.);
    // 6. Dehaze
    if (j.dehaze != 0) {
        float k = j.dehaze * .22;
        c = max((c - k) / (1 - k), 0.);
        c = mix(float3(lum(c)), c, 1 + j.dehaze * .25);
    }
    float3 L = pow(max(c, 0.), 2.2);  // dehaze can leave a channel just below 0
    // 6b. Fog, and what the lamp will add
    float d = 0;
    float3 lit = 0, beams = 0;
    if (j.depth) {
        float4 a = depth.sample(smp, uv);
        d = clamp(dot(a.rgb, min(source, 1.)) + a.a, 0., 1.);
        if (j.lamp > 0) {
            // Dividing by the light around gives dark parts their share.
            float3 paint = L / (lum(pow(max(wide, 0.), 2.2)) * .9 + .12) * .5;
            float3 glow = float3(1 + .5 * j.lamp_warm, 1, 1 - .6 * j.lamp_warm);
            lit = paint * glow * j.lamp * 9 * lamplight(j, shape, uv, size / longest, d);
        }
        // The map is about 1 / distance. This is distance again, 1 for the farthest.
        float away = .07 / (d + .07);
        float3 air = pow(float3(j.air[0], j.air[1], j.air[2]), 2.2);
        if (j.fog > 0) {
            float from = .065 + .6 * j.fog_start, x = clamp((away - from) / (1 - from), 0., 1.);
            // With low clouds the fog gathers in them.
            float clear = exp(-3 * j.fog * (1 - .7 * j.cloud) * x);
            L = mix(air, L, clear);
            lit *= clear;
        }
        if (j.cloud > 0) {
            // Level in the picture as it is turned now, and at the same place however it is cropped.
            // With perspective as it is turned in the middle of the photo.
            float2 lx = gx, ly = gy;
            if (LEANS) { lx = float2(j.geo[0], j.geo[1]) - .5 * j.lean[0]; ly = float2(j.geo[2], j.geo[3]) - .5 * j.lean[1]; }
            float2 sides = size / longest, right = normalize(lx * size), up = -normalize(ly * size), at = (uv - .5) * sides;
            if (lx.x * ly.y < lx.y * ly.x) right = -right;  // a flipped photo takes its clouds along
            float2 spot = float2(dot(at, right), dot(at, up) - (j.cloud_height - .5) * dot(abs(up), sides));
            float4 bank = clouds(j, spot, away, air);
            L = L * bank.w + bank.xyz;
            lit *= bank.w;
        }
        if (j.rays > 0) {
            // There is less lit air before near things, and the sky is bright as it is.
            float3 glow = float3(j.sun[2], j.sun[3], j.sun[4]) * float3(1 + .25 * j.rays_warm, 1 - .1 * abs(j.rays_warm), 1 - .65 * j.rays_warm);
            beams = glow * j.rays * 1.6 * rays(j, img, shape, uv * size / longest, size / longest) * mix(.35, 1., smoothstep(.07, .5, away)) * (1 - .4 * smoothstep(.85, 1., away));
            if (j.rays_shadows > 0) {
                float2 dark = j.rays_shadows * ray_shadows(j, shape, uv * size / longest, size / longest, d);
                // Burnt-out parts would only turn a flat gray.
                L *= 1 - .7 * dark.x * min(j.rays * 2, 1.) * (1 - .6 * smoothstep(.75, 1., lum(source)));
                beams *= 1 - .9 * dark.y;
            }
        }
    }
    // 7. Exposure and white balance
    float gain = exp2(OWN(exposure));
    L *= gain;
    L *= float3(1 + OWN(temp) * .38, 1 + OWN(temp) * .03 - j.tint * .2, 1 - OWN(temp) * .42)
       * float3(1 + j.tint * .1, 1, 1 + j.tint * .1);
    // 7b. Depth light: brightness and warmth by how near things are
    if (j.depth) {
        float half_w = .02 + .48 * j.softness, mid = 1 + half_w - j.reach * (1 + 2 * half_w);
        float near = smoothstep(mid - half_w, mid + half_w, d);
        float ev = mix(j.far_light, j.near_light, near) * 2, warm = mix(j.far_warm, j.near_warm, near);
        // Blown-out parts have nothing to darken or tint: they would turn flat gray, or green.
        float keep = 1 - .85 * smoothstep(.7, 1., lum(source));
        ev *= ev < 0 ? keep : 1;
        warm *= keep;
        float was = max3(L.r, L.g, L.b);
        L *= exp2(ev) * float3(1 + warm * .38, 1 + warm * .03, 1 - warm * .42);
        L = held_back(L, was);
        // The lamp comes last, so that a darkened scene can be lit by it.
        was = max3(L.r, L.g, L.b);
        L = held_back(L + lit, was);
        L = mix(L, max(L, 1.), 1 - exp(-beams));
    }
    c = pow(max(L, 0.), 1 / 2.2);
    // 8, 9. Shadows and highlights, by how bright the surroundings are
    float wl = pow(lum(pow(max(wide, 0.), 2.2)) * gain, 1 / 2.2);
    c *= exp2(OWN(shadows) * 1.15 * (1 - smoothstep(0., .62, wl)));
    c *= exp2(OWN(highlights) * .85 * smoothstep(.35, 1., wl));
    // 10. Whites and blacks
    c += j.whites * .28 * c * c;
    float3 inv = 1 - clamp(c, 0., 1.);
    c += j.blacks * .18 * inv * inv * inv;
    // 11. Soft highlight edge
    float3 soft = 1 - exp(-(c - .8) * 5) * .2, high = step(.8, c), full = c;
    // A RAW photo goes up to 1.2: it ends there, about as macOS would have ended it.
    if (j.raw) c = mix(c, min(.8 + (soft - .8) / (1 - exp(-2.)), 1.), high);
    c = mix(c, soft, high * clamp(OWN(exposure), 0., 1.));
    c = clamp(c, 0., 1.);
    // 11b. What a screen for normal brightness has to leave out, in stops
    if (j.made > 0 || j.pass == 1) {
        if (j.raw) stops = clamp(2.2 * log2(max3(full.r, full.g, full.b) / max(max3(c.r, c.g, c.b), .01)), 0., 3.);
        else if (j.gain) {
            stops = gain_map.sample(smp, uv).r;
            // Where a lamp was taken out of the photo its light goes too: under a patch alpha is 0.
            stops *= mix(smoothstep(.45, .8, max3(source.r, source.g, source.b)), 1., here.a);
        }
    }
    // 12. Contrast
    c = OWN(contrast) > 0 ? mix(c, c * c * (3 - 2 * c), OWN(contrast)) : mix(c, .5 + (c - .5) * .55, -OWN(contrast));
    // 13. Curve
    c = float3(curve_at(curve, c.r), curve_at(curve + CURVE_STEPS, c.g), curve_at(curve + CURVE_STEPS * 2, c.b));
    // 13b. Fade
    c += j.fade * (.16 * (1 - c) * (1 - c) - .05 * c * c);
    // 14. Color mixer
    float3 h = hsv(c), shift = 0;
    float deg = h.x * 360;
    for (int i = 0; i < 8; i++) {
        float n = i == 7 ? 360 : C[i + 1], p = i == 0 ? -45 : C[i - 1], d = deg - C[i];
        if (d > 180) d -= 360;
        if (d < -180) d += 360;
        float w = d >= 0 ? 1 - d / (n - C[i]) : 1 + d / (C[i] - p);
        shift += float3(j.mix[i * 3], j.mix[i * 3 + 1], j.mix[i * 3 + 2]) * clamp(w, 0., 1.);
    }
    float gate = smoothstep(.04, .25, h.y);
    c = rgb(float3(fract(h.x + shift.x * gate / 12), clamp(h.y * (1 + shift.y * gate), 0., 1.), h.z));
    c *= 1 + shift.z * gate * .55 * h.y;
    // 15. Vibrance and saturation
    float s = hsv(clamp(c, 0., 1.)).y;
    g = lum(c);
    c = mix(float3(g), c, 1 + j.vibrance * (1 - s) * .9);
    c = mix(float3(g), c, 1 + OWN(saturation));
    // 16. Grading. Brightness first: black and white stay, and no gray overtakes another whatever the four are.
    if (LIFTS) {
        float4 part = float4(1 - smoothstep(0., .65, g), smoothstep(0., .5, g) * (1 - smoothstep(.5, 1., g)), smoothstep(.35, 1., g), 1);
        float4 lift = float4(j.sh_lum, j.mid_lum, j.hi_lum, j.all_lum) * float4(.8, .6, .8, .5) * part;
        for (int i = 0; i < 4; i++) {
            float3 q = clamp(c, 0., 1.);
            c += lift[i] * q * (1 - q);
        }
    }
    c += (rgb(float3(j.sh_hue / 360, 1, 1)) - .5) * j.sh_amt * .32 * (1 - smoothstep(0., .65, g));
    c += (rgb(float3(j.hi_hue / 360, 1, 1)) - .5) * j.hi_amt * .26 * smoothstep(.35, 1., g);
    c += (rgb(float3(j.mid_hue / 360, 1, 1)) - .5) * j.mid_amt * .28 * smoothstep(0., .5, g) * (1 - smoothstep(.5, 1., g));
    c += (rgb(float3(j.all_hue / 360, 1, 1)) - .5) * j.all_amt * .24;
    return c;
}

kernel void develop(texture2d<float> img [[texture(0)]],
                    texture3d<float> look [[texture(1)]],
                    texture2d<float, access::write> out [[texture(2)]],
                    texture2d<float> depth [[texture(3)]],
                    texture2d<float> shape [[texture(4)]],
                    texture2d<float> gain_map [[texture(5)]],
                    texture2d<float, access::read> before [[texture(6)]],
                    texture2d<float, access::read> film [[texture(7)]],
#if MASKS
                    array<texture2d<float>, SL_MASKS> brushes [[texture(8)]],
#endif
                    constant Job &j [[buffer(0)]],
                    constant float *curve [[buffer(1)]],
                    device const packed_float3 *line [[buffer(2)]],
                    uint2 gid [[thread_position_in_grid]]) {
    // 1. Geometry
    float2 v = (float2(gid + uint2(j.x, j.y)) + .5) / float2(j.w, j.h);
    float2 gx = float2(j.geo[0], j.geo[1]), gy = float2(j.geo[2], j.geo[3]);
    float2 uv = gx * v.x + gy * v.y + float2(j.geo[4], j.geo[5]);
    if (LEANS) {  // from here on gx and gy are for this spot only
        float by = 1 + j.lean[0] * v.x + j.lean[1] * v.y;
        uv /= by;
        gx = (gx - uv * j.lean[0]) / by;
        gy = (gy - uv * j.lean[1]) / by;
    }
    float2 size = float2(img.get_width(), img.get_height());

#if MASKS
    float shown = 0;
    if (j.made > 3) {
        float longest = max(size.x, size.y), lod = max(0., log2(max(length(gx * size) / j.w, length(gy * size) / j.h)));
        float away = j.mask_depth ? distance_at(depth, uv, img.sample(smp, uv, level(lod)).rgb) : 0;
        float3 soft = softened(img, uv, max(lod, log2(max(longest / 1300, 1.))));
        if (j.made > 5) { out.write(float4(j.made == 6 ? float3(away) : soft, 1), gid); return; }
        if (j.mask_shown > 0 && j.mask_shown <= SL_MASKS)
            shown = mask_at(j.masks[j.mask_shown - 1], uv, size / longest, soft, away, j.mask_depth, brushes[j.mask_shown - 1]);
        if (j.made == 5) { out.write(float4(float3(shown), 1), gid); return; }
    }
#endif

    float stops = 0, g;
    float3 c;
    uint2 in = gid + uint2(j.in_x, j.in_y);
    if (j.pass >= 2) {
        float4 was = before.read(in);
        c = was.rgb; stops = was.a; g = lum(c);
    } else c = settled(j, img, depth, shape, gain_map, curve, uv, gx, gy, size, stops, g
#if MASKS
                     , brushes
#endif
                     );
    if (j.pass == 1) { out.write(float4(c, stops), gid); return; }
    // 17. Look
    if (j.pass == 2) {
        c = mix(c, film.read(in).rgb, j.look_amount);
        stops *= 1 - j.look_amount;  // the film has used that light, and paper has nothing above white
    } else if (j.look_amount > 0) {
        float3 lo = float3(j.look_min[0], j.look_min[1], j.look_min[2]);
        float3 hi = float3(j.look_max[0], j.look_max[1], j.look_max[2]);
        float3 q = clamp((clamp(c, 0., 1.) - lo) / (hi - lo), 0., 1.);
        float3 to;
        if (j.look_n > 0) {
            to = look.sample(smp3, (q * (j.look_n - 1) + .5) / j.look_n).rgb;
        } else {
            float3 at = q * (-j.look_n - 1);
            uint3 a = min(uint3(at), uint3(-j.look_n - 2));
            for (int i = 0; i < 3; i++) to[i] = mix(line[a[i]][i], line[a[i] + 1][i], at[i] - a[i]);
        }
        c = mix(c, to, j.look_amount);
    }
    // 18. Vignette
    float vg = smoothstep(.3, 1.05, length((v - .5) * 1.4142));
    c = j.vignette < 0 ? c * (1 + j.vignette * .85 * vg) : mix(c, float3(1), j.vignette * .7 * vg);
    // 19. Grain. A picture smaller than the grain averages it out, as shrinking a print would.
    if (j.grain > 0) {
        float cells = max(size.x, size.y) / 1300, step = max(length(gx * size) / j.w, length(gy * size) / j.h) / cells;
        c += (grain_at(uv * size / cells - .5) - .5) * j.grain * .24 / max(step, 1.) * (1 - abs(g * 2 - 1) * .6);
    }
    c = clamp(c, 0., 1.);
    stops *= j.hdr;
    if (j.made == 1) out.write(float4(c * (exp2(stops * j.fit / 2.2) - 1), 0), gid);
    else if (j.made == 2) out.write(float4(float3(stops / HDR_STOPS), 1), gid);
    else {
        // Clipped as it ends up in 8 bits: a color at its end, or nothing left of any. The colors are MARK_LIGHT and MARK_DARK in src/edit_view.blood.
        float top = max3(c.r, c.g, c.b) * 255;
        if (j.made == 3) c = top >= 254.5 ? float3(1, .251, .188) : top < .5 ? float3(.251, .478, 1) : c;
#if MASKS
        if (j.made == 4) c = mix(float3(lum(c) * .38 + .05), c, shown);
#endif
        out.write(float4(c, 1), gid);
    }
}

// ---- glow: docs/image-pipeline.md ----

struct Glow { float2 from, span; uint x, y; float bloom, halation; };

static float3 linear_of(float3 c) { return pow(clamp(c, 0., 1.), 2.2); }

// The light of bright parts, which is what spreads: its color, and in w how much of it gets through to the back of a film.
// Above white it counts for more, but not in full: a sun would flood the photo.
static float4 shine(float4 was) {
    float3 c = clamp(was.rgb, 0., 1.);
    float3 L = linear_of(c) * smoothstep(.55, 1., max3(c.r, c.g, c.b)) * exp2(min(was.a, 3.) * .5);
    return float4(L, dot(L, float3(.6, .35, .05)));
}

kernel void glow_light(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    out.write(shine(in.read(gid)), gid);
}

// Adds the light that spread, near, farther and far, in a way that never reaches white.
kernel void glow_add(texture2d<float, access::read> in [[texture(0)]], texture2d<float> near [[texture(1)]], texture2d<float> mid [[texture(2)]],
                     texture2d<float> far [[texture(3)]], texture2d<float, access::write> out [[texture(4)]],
                     constant Glow &w [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float4 was = in.read(gid);
    float2 at = w.from + (float2(gid + uint2(w.x, w.y)) + .5) * w.span;
    float4 a = near.sample(smp3, at), b = mid.sample(smp3, at), c = far.sample(smp3, at);
    float3 add = w.bloom * (a.rgb * .2 + b.rgb * .4 + c.rgb * .4);
    // Inside a bright part as much light leaves as comes back, so only what is beside one turns red.
    add += w.halation * 2 * float3(1, .22, .03) * max(a.a * .65 + b.a * .35 - shine(was).a, 0.);
    float3 L = linear_of(was.rgb), to = L + (1 - L) * (1 - exp(-add));
    out.write(float4(was.rgb + pow(to, 1 / 2.2) - pow(L, 1 / 2.2), was.a), gid);
}

// ---- film: docs/film.md ----

// Where things are in the numbers of a film: FILM_PARTS in src/films.blood, then the curves.
constant int EXPOSE = 0, HOLD = 9, GRAIN = 18, HALO = 22, MONO = 29, FILM_CURVES = 32;
constant float GREY = .184;

// What layer k of six gives for a log exposure of -3 to 4.
static float answer(constant float *f, int k, float x) {
    float at = clamp((x + 3) / 7 * 127, 0., 126.999);
    int i = int(at);
    return mix(f[FILM_CURVES + i * 6 + k], f[FILM_CURVES + i * 6 + 6 + k], at - i);
}

// The light each layer catches. A picture ready to look at has had its contrast raised and its highlights bent, which film
// does by itself, so that is taken back first: gray stays, and white is about three stops above it.
kernel void film_light(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       constant float *f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float4 was = in.read(gid);
    float3 y = clamp(was.rgb, 0., 1.);
    y = select(pow((y + .055) / 1.055, 2.4), y / 12.92, y <= .04045);
    float k = -log(1 - GREY) / pow(GREY, 1.4);
    float3 L = pow(-log(1 - min(y, .985)) / k, 1 / 1.4) * exp2(was.a), e;
    for (int i = 0; i < 3; i++) e[i] = dot(float3(f[EXPOSE + i * 3], f[EXPOSE + i * 3 + 1], f[EXPOSE + i * 3 + 2]), L);
    out.write(float4(max(e, 0.), 1), gid);
}

// Adds the light that came back from behind the film. Gives the log exposure, and what the layers then let out into each other.
kernel void film_hold(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::read> back [[texture(1)]],
                      texture2d<float, access::write> out [[texture(2)]], texture2d<float, access::write> held [[texture(3)]],
                      constant float *f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float3 e = mix(in.read(gid).rgb, back.read(gid).rgb, float3(f[HALO], f[HALO + 1], f[HALO + 2]));
    float3 x = log10(max(e, 1e-6) / GREY);
    out.write(float4(x, 1), gid);
    held.write(float4(answer(f, 3, x.r), answer(f, 4, x.g), answer(f, 5, x.b), 1), gid);
}

static uint mixed(uint x) { x = (x ^ (x >> 16)) * 0x45d9f3b; x = (x ^ (x >> 16)) * 0x45d9f3b; return x ^ (x >> 16); }

// Random numbers around 0 that belong to a place in the picture, so that parts of it fit together.
kernel void film_grain(texture2d<float, access::write> out [[texture(0)]], constant uint2 &from [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    uint2 p = gid + from;
    uint h = mixed(p.x + mixed(p.y + 77));
    float4 u;
    for (int i = 0; i < 4; i++) { h = mixed(h + 0x9e3779b9); u[i] = (float(h >> 8) + .5) / 16777216; }
    float2 r = sqrt(-2 * log(u.xz)), a = 2 * M_PI_F * u.yw;
    out.write(float4(r.x * cos(a.x), r.x * sin(a.x), r.y * cos(a.y), 1), gid);
}

// Develops with the layers holding each other back, adds the grain and looks the color up.
kernel void film_print(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::read> held [[texture(1)]],
                       texture2d<float, access::read> grain [[texture(2)]], texture3d<float> colors [[texture(3)]],
                       texture2d<float, access::write> out [[texture(4)]],
                       constant float *f [[buffer(0)]], constant float4 &top [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    float3 x = in.read(gid).rgb, h = held.read(gid).rgb, n = grain.read(gid).rgb, d;
    for (int i = 0; i < 3; i++) {
        d[i] = answer(f, i, x[i] - dot(float3(f[HOLD + i * 3], f[HOLD + i * 3 + 1], f[HOLD + i * 3 + 2]), h));
        // Grain is measured at density 1 through a hole 48 thousandths of a millimeter wide; top.w turns that into a pixel.
        // More silver makes more of it, until most of what could develop has.
        float most = max(top[i] / 1.12, 1.);
        d[i] += f[GRAIN + i] * top.w * n[f[MONO] > 0 ? 0 : i] * sqrt(max(d[i], 0.) * max(1 - .8 * d[i] / most, .1) / (1 - .8 / most) + .02);
    }
    float steps = colors.get_width();
    out.write(float4(colors.sample(smp3, (clamp(d / top.rgb, 0., 1.) * (steps - 1) + .5) / steps).rgb, 1), gid);
}

// The part of the photo at `at` (x, y, w, h, 0-1) at the size of out, whatever its shape. The models know nothing above
// white: it is cut off, or with bend comes out as it is shown.
kernel void shrink(texture2d<float> img [[texture(0)]],
                   texture2d<float, access::write> out [[texture(1)]],
                   constant float4 &at [[buffer(0)]],
                   constant uint &bend [[buffer(1)]],
                   uint2 gid [[thread_position_in_grid]]) {
    float2 to = float2(out.get_width(), out.get_height());
    float2 step = float2(img.get_width(), img.get_height()) * at.zw / to / 4;
    float lod = max(0., log2(max(min(step.x, step.y), 1e-3)));
    float2 wide = clamp(step * 4 - 1, 0., 1.);  // at the photo's own size, just the pixel: more would blur it
    float3 sum = 0;
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++)
        sum += img.sample(smp, at.xy + at.zw * (float2(gid) + .5 + ((float2(x, y) + .5) / 4 - .5) * wide) / to, level(lod)).rgb;
    out.write(float4(min(bend ? bent(sum / 16) : sum / 16, 1.), 1), gid);
}

// The first screen's eclipse, the one of the icon (scripts/icon.swift): light added up from its wavelengths, each bent a
// little differently. `waves` has the color of each; `at` the angle of the open side and how open it is.
kernel void eclipse(texture2d<float, access::write> out [[texture(0)]],
                    constant float4 *waves [[buffer(0)]], constant uint &n [[buffer(1)]], constant float2 &at [[buffer(2)]],
                    uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(out.get_width(), out.get_height());
    float k = 278 / (.41 * min(size.x, size.y));     // the sun's edge is at 278, as in the icon
    float2 d = (float2(gid) + .5 - size / 2) * float2(k, -k), to = float2(cos(at.x), sin(at.x));
    float r = length(d), side = pow((1 + dot(d, to) / max(r, 1e-3)) / 2, 2.2), moon = 278 - 17 * (.6 + .4 * at.y);
    float3 sum = 0;
    for (uint i = 0; i < n; i++) {
        float s = 2 * float(i) / float(n - 1) - 1;   // -1 violet, 1 red
        float in = 278 + s * (8 + 16 * (1 - side)) - r;
        float past = length(d + to * 29.7 * at.y * (1 - s * .24)) - moon;
        float v = exp(-max(in, 0.) / (26 + 60 * side)) * sqrt(30 / (max(in, 0.) + 10)) / (1 + exp(-clamp(in / (3.2 + 3 * (1 - side)), -40., 40.)));
        v *= (.2 + 2.8 * side) / (1 + exp(-clamp(past / 3, -40., 40.)));
        v += .45 * exp(-max(-in, 0.) / (26 + 34 * side - 10 * s)) * pow(side, 1.6) / (1 + exp(clamp(in / 6, -40., 40.)));
        sum += v * waves[i].rgb;
    }
    sum = max(sum, 0.) * 1.5 + .0172;                // on the gray of the tiles
    float top = max3(sum.r, sum.g, sum.b);
    float3 c = sum / top * (1 - exp(-top));
    c += (1 - c) * saturate((top - 1.1) / 2.6);      // the brightest burns out to white
    c = select(1.055 * pow(c, 1 / 2.4) - .055, c * 12.92, c <= .0031308);
    out.write(float4(saturate(c + (hash(float2(gid)) - .5) / 255), 1), gid);
}

// Lays a patch over the photo at `at`, and leaves in alpha how much is left of the photo itself. gid counts from `from`.
kernel void mend(texture2d<float> patch [[texture(0)]],
                 texture2d<float, access::read_write> img [[texture(1)]],
                 constant float4 &at [[buffer(0)]],
                 constant uint2 &from [[buffer(1)]],
                 constant uint &raw [[buffer(2)]],
                 uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(img.get_width(), img.get_height());
    uint2 p = gid + from;
    float2 q = ((float2(p) + .5) / size - at.xy) / at.zw;
    if (any(q < 0) || any(q > 1)) return;
    float2 step = float2(patch.get_width(), patch.get_height()) / (at.zw * size);
    float4 c = patch.sample(smp, q, level(max(0., log2(max(step.x, step.y)))));
    float4 was = img.read(p);
    img.write(float4(mix(was.rgb, raw ? unbent(c.rgb) : c.rgb, c.a), was.a * (1 - c.a)), p);
}
)MSL";

// ---- the device, photos and looks ----

// A cube in tex, or three curves in line. A film has both: its colors, and its other numbers.
@interface SLLook : NSObject { @public id<MTLTexture> tex; id<MTLBuffer> line; float range[6]; uint32_t n; BOOL film; }
@end
@implementation SLLook
@end

// What sl_depth_fit makes.
@interface SLDepth : NSObject { @public id<MTLTexture> map, shape; float air[3], sun[6]; }
@end
@implementation SLDepth
@end

// A photo, the depth its file came with, and what was made of it once something needed it.
enum { DEPTH_NONE, DEPTH_COMING, DEPTH_READY, DEPTH_FAILED };
// fixed: with its patches, or nil when there are none or they are in tex itself. turn: counts the changes of those.
// raw and gain: what it has above white, see hdr.h; stops: how far that goes, 0 for nothing.
// What was painted for a mask: how much at each pixel, and the line it was made from.
@interface SLBrush : NSObject { @public id<MTLTexture> tex; uint64_t name; float feather; NSData *line; NSMutableData *px; }
@end
@implementation SLBrush
@end

@interface SLPhoto : NSObject { @public id<MTLTexture> tex, fixed; NSArray<NSNumber *> *patches; int turn; float *given; SLDepth *map; int depth; BOOL raw; id<MTLTexture> gain; float stops; NSArray<SLBrush *> *brushes; }
@end
@implementation SLPhoto
- (void)dealloc { free(given); }
@end
// What a repair looks at, which stays as it is when the photo changes or closes.
@interface SLSource : NSObject { @public id<MTLTexture> tex; BOOL raw; }
@end
@implementation SLSource
@end

@interface SLHeld : NSObject { @public SLPhoto *img; SLLook *look; NSArray<SLBrush *> *brushes; }
@end
@interface SLPatch : NSObject { @public id<MTLTexture> tex; uint8_t *mask; uint32_t w, h; float at[4]; }
@end
@implementation SLHeld
@end
@implementation SLPatch
- (void)dealloc { free(mask); }
@end

static id<MTLDevice> g_dev;
static id<MTLCommandQueue> g_queue;
static id<MTLLibrary> g_lib;
static id<MTLComputePipelineState> g_pso, g_shrink, g_mend, g_eclipse, g_film[4], g_glow_light, g_glow_add;
static id<MTLTexture> g_no_look, g_no_brush;
static id<MTLBuffer> g_no_line;
static os_unfair_lock g_mu = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSNumber *, id> *g_held;  // photos (SLPhoto), looks (SLLook) and patches (SLPatch)
static uint32_t g_last;
static _Atomic double g_ms;

static id<MTLTexture> cube_texture(uint32_t n) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = MTLTextureType3D;
    d.pixelFormat = MTLPixelFormatRGBA16Float;
    d.width = d.height = d.depth = n;
    d.usage = MTLTextureUsageShaderRead;
    return [g_dev newTextureWithDescriptor:d];
}

static id<MTLLibrary> shader_made(BOOL masks, NSError **e) {
    MTLCompileOptions *how = [MTLCompileOptions new];
    how.preprocessorMacros = @{@"HDR_STOPS": @(HDR_STOPS), @"MASKS": @(masks), @"SL_MASKS": @(SL_MASKS), @"CURVE_STEPS": @(CURVE_STEPS)};
    return [g_dev newLibraryWithSource:SHADER options:how error:e];
}

static id<MTLComputePipelineState> develop_made(id<MTLLibrary> lib, BOOL leans, BOOL lifts, NSError **e) {
    MTLFunctionConstantValues *with = [MTLFunctionConstantValues new];
    [with setConstantValue:&leans type:MTLDataTypeBool atIndex:0];
    [with setConstantValue:&lifts type:MTLDataTypeBool atIndex:1];
    id<MTLFunction> fn = [lib newFunctionWithName:@"develop" constantValues:with error:e];
    return fn ? [g_dev newComputePipelineStateWithFunction:fn error:e] : nil;
}

static MTLTextureDescriptor *flat(MTLPixelFormat kind, NSUInteger w, NSUInteger h, MTLTextureUsage use);

static BOOL ready(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_held = [NSMutableDictionary new];
        g_dev = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        id<MTLLibrary> lib = shader_made(NO, &e);
        g_lib = lib;
        g_pso = develop_made(lib, NO, NO, &e);
        id<MTLFunction> small = [lib newFunctionWithName:@"shrink"];
        if (small) g_shrink = [g_dev newComputePipelineStateWithFunction:small error:&e];
        id<MTLFunction> lay = [lib newFunctionWithName:@"mend"];
        if (lay) g_mend = [g_dev newComputePipelineStateWithFunction:lay error:&e];
        id<MTLFunction> sun = [lib newFunctionWithName:@"eclipse"];
        if (sun) g_eclipse = [g_dev newComputePipelineStateWithFunction:sun error:&e];
        NSArray<NSString *> *films = @[@"film_light", @"film_hold", @"film_grain", @"film_print"];
        for (int i = 0; i < 4; i++) {
            id<MTLFunction> one = [lib newFunctionWithName:films[i]];
            if (one) g_film[i] = [g_dev newComputePipelineStateWithFunction:one error:&e];
            if (!g_film[i]) g_pso = nil;
        }
        id<MTLFunction> shine = [lib newFunctionWithName:@"glow_light"], add = [lib newFunctionWithName:@"glow_add"];
        if (shine) g_glow_light = [g_dev newComputePipelineStateWithFunction:shine error:&e];
        if (add) g_glow_add = [g_dev newComputePipelineStateWithFunction:add error:&e];
        if (!g_glow_light || !g_glow_add) g_pso = nil;
        if (!g_pso) { fprintf(stderr, "image engine: %s\n", e.localizedDescription.UTF8String ?: "no Metal device"); return; }
        g_queue = [g_dev newCommandQueue];
        g_no_look = cube_texture(1);
        g_no_brush = [g_dev newTextureWithDescriptor:flat(MTLPixelFormatR8Unorm, 1, 1, MTLTextureUsageShaderRead)];
        [g_no_brush replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:"" bytesPerRow:1];
        g_no_line = [g_dev newBufferWithLength:12 options:MTLResourceStorageModeShared];
    });
    return g_pso != nil;
}

static uint32_t hold(id thing) {
    os_unfair_lock_lock(&g_mu);
    uint32_t n = ++g_last;
    g_held[@(n)] = thing;
    os_unfair_lock_unlock(&g_mu);
    return n;
}

static id held(uint32_t n, Class kind) {
    os_unfair_lock_lock(&g_mu);
    id thing = g_held[@(n)];
    os_unfair_lock_unlock(&g_mu);
    return [thing isKindOfClass:kind] ? thing : nil;
}

static void drop(uint32_t n) {
    os_unfair_lock_lock(&g_mu);
    id thing = g_held[@(n)];
    [g_held removeObjectForKey:@(n)];
    os_unfair_lock_unlock(&g_mu);
    (void)thing;  // freed here, outside the lock
}

static id<MTLTexture> photo_texture(size_t w, size_t h) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                 width:w height:h mipmapped:YES];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    return [g_dev newTextureWithDescriptor:d];
}

static BOOL can_hold(uint32_t w, uint32_t h) { return w && h && w <= MAX_SIDE && h <= MAX_SIDE && ready(); }

static MTLTextureDescriptor *flat(MTLPixelFormat kind, NSUInteger w, NSUInteger h, MTLTextureUsage use) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kind width:w height:h mipmapped:NO];
    d.usage = use;
    return d;
}

static BOOL ran(id<MTLCommandBuffer> cb) {
    [cb commit];
    [cb waitUntilCompleted];
    return cb.status == MTLCommandBufferStatusCompleted;
}

static void go(id<MTLComputeCommandEncoder> e, id<MTLComputePipelineState> p, NSUInteger w, NSUInteger h) {
    NSUInteger tw = p.threadExecutionWidth;
    [e dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(tw, p.maxTotalThreadsPerThreadgroup / tw, 1)];
    [e endEncoding];
}

// Fills in the smaller sizes.
static BOOL shrink_into(id<MTLTexture> t) {
    if (t.mipmapLevelCount > 1) {
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
        [b generateMipmapsForTexture:t];
        [b endEncoding];
        if (!ran(cb)) return NO;
    }
    return YES;
}

static uint32_t finish(id<MTLTexture> t) {
    if (!shrink_into(t)) return 0;
    SLPhoto *p = [SLPhoto new];
    p->tex = t;
    return hold(p);
}

uint32_t sl_image_put(const uint8_t *rgba, uint64_t len, uint32_t w, uint32_t h) {
    if (!w || !h || w > MAX_SIDE || h > MAX_SIDE || len != (uint64_t)w * h * 4 || !ready()) return 0;
    @autoreleasepool {
        id<MTLTexture> t = photo_texture(w, h);
        __fp16 half_of[256], *row = malloc((size_t)w * 8);
        if (!t || !row) { free(row); return 0; }
        for (int i = 0; i < 256; i++) half_of[i] = i / 255.f;
        for (uint32_t y = 0; y < h; y++) {
            const uint8_t *from = rgba + (size_t)y * w * 4;
            for (size_t i = 0; i < (size_t)w * 4; i++) row[i] = half_of[from[i]];
            [t replaceRegion:MTLRegionMake2D(0, y, w, 1) mipmapLevel:0 withBytes:row bytesPerRow:(NSUInteger)w * 8];
        }
        free(row);
        return finish(t);
    }
}

// Converts to sRGB in 16-bit float, so photos with more than 8 bits keep them.
uint32_t sl_image_adopt(CGImageRef img) {
    size_t w = img ? CGImageGetWidth(img) : 0, h = img ? CGImageGetHeight(img) : 0;
    if (!w || !h || w > MAX_SIDE || h > MAX_SIDE || !ready()) return 0;
    @autoreleasepool {
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef cx = CGBitmapContextCreate(NULL, w, h, 16, w * 8, srgb,
            (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little);
        CGColorSpaceRelease(srgb);
        if (!cx) return 0;
        CGContextDrawImage(cx, CGRectMake(0, 0, w, h), img);
        __fp16 *px = CGBitmapContextGetData(cx);
        size_t row = CGBitmapContextGetBytesPerRow(cx);
        CGImageAlphaInfo a = CGImageGetAlphaInfo(img);
        BOOL solid = a == kCGImageAlphaNone || a == kCGImageAlphaNoneSkipFirst || a == kCGImageAlphaNoneSkipLast;
        // A damaged file can give an image that draws nothing at all.
        if (solid && !(px[h / 2 * (row / 2) + w / 2 * 4 + 3] > 0)) { CGContextRelease(cx); return 0; }
        CGContextSetBlendMode(cx, kCGBlendModeDestinationOver);
        CGContextSetRGBFillColor(cx, 1, 1, 1, 1);  // transparent PNGs sit on white, as in Photos
        CGContextFillRect(cx, CGRectMake(0, 0, w, h));
        for (size_t y = 0; y < h; y++) {  // colors sRGB can't show would otherwise be outside 0-1
            __fp16 *p = (__fp16 *)((uint8_t *)px + y * row);
            for (size_t i = 0; i < w * 4; i++) p[i] = p[i] > 0 ? (p[i] < 1 ? p[i] : 1) : 0;
        }
        id<MTLTexture> t = photo_texture(w, h);
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:row];
        CGContextRelease(cx);
        return t ? finish(t) : 0;
    }
}

static uint32_t load_raw(NSData *file, CGImageSourceRef src, uint32_t edge, sl_loaded *out) {
    uint32_t w, h, smaller, image = 0;
    __fp16 *px = sl_raw_develop(file, src, MIN(edge, MAX_SIDE), &w, &h, &smaller);
    id<MTLTexture> t = px && can_hold(w, h) ? photo_texture(w, h) : nil;
    if (t) {
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:(NSUInteger)w * 8];
        image = finish(t);
    }
    free(px);
    SLPhoto *p = image ? held(image, SLPhoto.class) : nil;
    if (!p) return 0;
    p->raw = YES;
    p->stops = 2;  // few reach the 3 the shader allows
    p->given = sl_depth_given(src, CGImageSourceGetPrimaryImageIndex(src), (double)w / h);
    if (out) *out = (sl_loaded){w, h, smaller};
    return image;
}

static void add_gain(SLPhoto *p, NSData *file, CGImageSourceRef src, size_t ix, CGImageRef img) {
    uint32_t w, h;
    float most;
    __fp16 *stops = sl_hdr_read(file, src, ix, img, &w, &h, &most);
    id<MTLTexture> t = stops ? [g_dev newTextureWithDescriptor:flat(MTLPixelFormatR16Float, w, h, MTLTextureUsageShaderRead)] : nil;
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:stops bytesPerRow:(NSUInteger)w * 2];
    free(stops);
    if (t) { p->gain = t; p->stops = most; }
}

static uint32_t load_plain(NSData *file, CGImageSourceRef src, uint32_t edge, BOOL hdr, sl_loaded *out) {
    size_t ix = CGImageSourceGetPrimaryImageIndex(src);
    // Also at full size: this turns the photo upright.
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, ix, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @(edge),
    });
    if (!img) return 0;
    if (out) {
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, ix, NULL));
        BOOL smaller = MAX([props[(id)kCGImagePropertyPixelWidth] doubleValue], [props[(id)kCGImagePropertyPixelHeight] doubleValue]) > edge;
        *out = (sl_loaded){(uint32_t)CGImageGetWidth(img), (uint32_t)CGImageGetHeight(img), smaller};
    }
    uint32_t image = sl_image_adopt(img);
    SLPhoto *p = image ? held(image, SLPhoto.class) : nil;
    if (p) p->given = sl_depth_given(src, ix, (double)CGImageGetWidth(img) / CGImageGetHeight(img));
    if (p && hdr) add_gain(p, file, src, ix, img);
    CGImageRelease(img);
    return image;
}

uint32_t sl_image_load(NSData *file, uint32_t edge, BOOL plain, sl_loaded *out) {
    CGImageSourceRef src = file ? CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL) : NULL;
    if (!src) return 0;
    uint32_t image = !plain && sl_raw_is(src) ? load_raw(file, src, edge, out) : 0;
    if (!image) image = load_plain(file, src, edge, !plain, out);  // also for a camera macOS doesn't know
    CFRelease(src);
    return image;
}

uint32_t sl_image_file(const uint8_t *path, uint64_t len, uint32_t edge, uint32_t plain) {
    @autoreleasepool { return sl_image_load([NSData dataWithContentsOfFile:sl_text_of(path, len)], edge, plain, NULL); }
}

uint32_t sl_image_hdr(uint32_t image) {
    SLPhoto *p = g_held ? held(image, SLPhoto.class) : nil;
    return p && p->stops > 0;
}

void sl_image_drop(uint32_t image) { if (g_held) drop(image); }

uint32_t sl_look_put(const float *rgb, uint64_t len, uint32_t dims, uint32_t n, const float *range, uint64_t range_len) {
    BOOL film = dims == SL_FILM;
    uint64_t first = film ? FILM_FLOATS : 0;
    if (film && len < first) return 0;
    if (n < 2 || (dims == 1 ? len != (uint64_t)n * 3 : (dims != 3 && !film) || n > 129 || len - first != (uint64_t)n * n * n * 3)
        || range_len != 6 || !ready()) return 0;
    for (int i = 0; i < 3; i++) if (!(range[i] < range[i + 3])) return 0;
    @autoreleasepool {
        SLLook *l = [SLLook new];
        l->n = n;
        memcpy(l->range, range, sizeof l->range);
        if (dims == 1) {
            l->line = [g_dev newBufferWithBytes:rgb length:len * sizeof(float) options:MTLResourceStorageModeShared];
            return l->line ? hold(l) : 0;
        }
        if (film) {
            l->film = YES;
            l->line = [g_dev newBufferWithBytes:rgb length:first * sizeof(float) options:MTLResourceStorageModeShared];
            if (!l->line) return 0;
            rgb += first;
        }
        l->tex = cube_texture(n);
        size_t cells = (size_t)n * n * n;
        __fp16 *px = malloc(cells * 8);
        if (!l->tex || !px) { free(px); return 0; }
        for (size_t i = 0; i < cells; i++) {
            for (int c = 0; c < 3; c++) px[i * 4 + c] = rgb[i * 3 + c];
            px[i * 4 + 3] = 1;
        }
        [l->tex replaceRegion:MTLRegionMake3D(0, 0, 0, n, n, n) mipmapLevel:0 slice:0 withBytes:px
                  bytesPerRow:(NSUInteger)n * 8 bytesPerImage:(NSUInteger)n * n * 8];
        free(px);
        return hold(l);
    }
}

void sl_look_drop(uint32_t look) { if (g_held) drop(look); }

// ---- patches ----

uint32_t sl_patch_hold(const uint8_t *rgba, uint32_t w, uint32_t h, const float at[4]) {
    if (!can_hold(w, h)) return 0;
    @autoreleasepool {
        SLPatch *a = [SLPatch new];
        size_t n = (size_t)w * h;
        a->tex = photo_texture(w, h);
        a->mask = malloc(n);
        __fp16 *px = malloc(n * 8);
        if (!a->tex || !a->mask || !px) { free(px); return 0; }
        for (size_t i = 0; i < n * 4; i++) px[i] = rgba[i] / 255.f;
        for (size_t i = 0; i < n; i++) a->mask[i] = rgba[i * 4 + 3];
        [a->tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:(NSUInteger)w * 8];
        free(px);
        a->w = w; a->h = h;
        memcpy(a->at, at, sizeof a->at);
        return shrink_into(a->tex) ? hold(a) : 0;
    }
}

// ---- what is painted for masks ----

#define BRUSH_SIDE 1280  // the long edge of what is painted, whatever is drawn with it

static NSArray<SLBrush *> *brushes_of(SLPhoto *p) {
    os_unfair_lock_lock(&g_mu);
    NSArray *out = p->brushes;
    os_unfair_lock_unlock(&g_mu);
    return out;
}

// Puts it last, and lets the one not used for longest go when there are too many.
static void keep_brush(SLPhoto *p, SLBrush *b) {
    os_unfair_lock_lock(&g_mu);
    NSMutableArray *now = [p->brushes mutableCopy] ?: [NSMutableArray new];
    [now removeObjectIdenticalTo:b];
    [now addObject:b];
    if (now.count > SL_BRUSHES) [now removeObjectAtIndex:0];
    p->brushes = now;
    os_unfair_lock_unlock(&g_mu);
}

// Paints spots from..n of a line, in order, in rows y0 to y1.
static void paint_rows(uint8_t *px, int w, int h, const float *line, size_t from, size_t n, float feather, int y0, int y1) {
    for (size_t i = from; i < n; i++) {
        const float *b = line + i * 4, *a = i && ((int)b[3] & 1) ? b - 4 : b;
        float ax = a[0] * w, ay = a[1] * h, ar = a[2] * BRUSH_SIDE, dx = b[0] * w - ax, dy = b[1] * h - ay, dr = b[2] * BRUSH_SIDE - ar;
        float most = fmaxf(ar, ar + dr) + 1, len = dx * dx + dy * dy;
        int top = MAX(y0, (int)floorf(ay + fminf(dy, 0) - most)), low = MIN(y1, (int)ceilf(ay + fmaxf(dy, 0) + most));
        int left = MAX(0, (int)floorf(ax + fminf(dx, 0) - most)), right = MIN(w, (int)ceilf(ax + fmaxf(dx, 0) + most));
        BOOL erase = (int)b[3] & 2;
        for (int y = top; y < low; y++) for (int x = left; x < right; x++) {
            float px_ = x + .5f - ax, py = y + .5f - ay;
            float t = len > 0 ? fminf(fmaxf((px_ * dx + py * dy) / len, 0), 1) : 0, r = ar + dr * t, out = r + .5f;
            float qx = px_ - dx * t, qy = py - dy * t, d2 = qx * qx + qy * qy;
            if (d2 >= out * out) continue;
            float in = fminf(r * (1 - feather), r - .5f), s = fminf(fmaxf((out - sqrtf(d2)) / (out - in), 0), 1);
            uint8_t v = lrintf(s * s * (3 - 2 * s) * 255), *to = px + (size_t)y * w + x;
            *to = erase ? MIN(*to, 255 - v) : MAX(*to, v);
        }
    }
}

uint32_t sl_image_brush(uint32_t image, uint32_t name, uint32_t name2, const float *line, uint64_t len, float feather) {
    SLPhoto *p = ready() ? held(image, SLPhoto.class) : nil;
    if (!p || len % 4) return 0;
    uint64_t id = (uint64_t)name2 << 32 | name;
    NSArray<SLBrush *> *had = brushes_of(p);
    SLBrush *from = nil;
    for (SLBrush *b in had) {
        if (b->name == id) { keep_brush(p, b); return 1; }
        // While painting, only what is new has to be added.
        if (b->feather == feather && b->line.length <= len * 4 && b->line.length > (from ? from->line.length : 0) && !memcmp(b->line.bytes, line, b->line.length)) from = b;
    }
    @autoreleasepool {
        float side = BRUSH_SIDE / (float)MAX(p->tex.width, p->tex.height);
        int w = MAX(1, (int)roundf(p->tex.width * side)), h = MAX(1, (int)roundf(p->tex.height * side));
        SLBrush *b = [SLBrush new];
        b->name = id;
        b->feather = feather;
        b->line = [NSData dataWithBytes:line length:len * 4];
        b->px = from ? [from->px mutableCopy] : [NSMutableData dataWithLength:(size_t)w * h];
        b->tex = [g_dev newTextureWithDescriptor:flat(MTLPixelFormatR8Unorm, w, h, MTLTextureUsageShaderRead)];
        if (!b->tex || !b->px) return 0;
        uint8_t *px = b->px.mutableBytes;
        size_t start = from ? from->line.length / 16 : 0, rows = 32;
        dispatch_apply((h + rows - 1) / rows, DISPATCH_APPLY_AUTO, ^(size_t i) { paint_rows(px, w, h, line, start, len / 4, feather, (int)(i * rows), MIN(h, (int)((i + 1) * rows))); });
        [b->tex replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:w];
        keep_brush(p, b);
        return 1;
    }
}

uint32_t sl_image_mend(uint32_t image, const uint32_t *patches, uint64_t n, uint32_t keep) {
    SLPhoto *p = ready() && g_mend ? held(image, SLPhoto.class) : nil;
    if (!p) return 0;
    @autoreleasepool {
        NSMutableArray<NSNumber *> *list = [NSMutableArray new];
        for (uint64_t i = 0; i < n; i++) [list addObject:@(patches[i])];
        if ([list isEqualToArray:p->patches ?: @[]]) return 1;
        if (p->patches.count && !p->fixed) return 0;  // they are in the photo itself
        id<MTLTexture> to = nil;
        if (n) {
            id<MTLCommandBuffer> cb = [g_queue commandBuffer];
            to = keep ? photo_texture(p->tex.width, p->tex.height) : p->tex;
            if (!to) return 0;
            if (keep) {
                id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
                [b copyFromTexture:p->tex sourceSlice:0 sourceLevel:0 toTexture:to destinationSlice:0 destinationLevel:0 sliceCount:1 levelCount:1];
                [b endEncoding];
            }
            uint32_t raw = p->raw;
            for (NSNumber *k in list) {
                SLPatch *a = held(k.unsignedIntValue, SLPatch.class);
                if (!a) continue;
                uint32_t x = MAX(0, floorf(a->at[0] * to.width)), y = MAX(0, floorf(a->at[1] * to.height));
                uint32_t r = MIN(to.width, ceilf((a->at[0] + a->at[2]) * to.width)), b = MIN(to.height, ceilf((a->at[1] + a->at[3]) * to.height));
                if (r <= x || b <= y) continue;
                uint32_t from[2] = {x, y};
                id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
                [e setComputePipelineState:g_mend];
                [e setTexture:a->tex atIndex:0];
                [e setTexture:to atIndex:1];
                [e setBytes:a->at length:16 atIndex:0];
                [e setBytes:from length:8 atIndex:1];
                [e setBytes:&raw length:4 atIndex:2];
                go(e, g_mend, r - x, b - y);
            }
            if (!ran(cb) || !shrink_into(to)) return 0;
        }
        os_unfair_lock_lock(&g_mu);
        p->fixed = keep ? to : nil;
        p->patches = list;
        p->turn++;
        p->depth = DEPTH_NONE;  // the old map stays until the new one is there
        os_unfair_lock_unlock(&g_mu);
        return 1;
    }
}

SLSource *sl_image_source(uint32_t image, uint32_t *w, uint32_t *h) {
    SLPhoto *p = ready() ? held(image, SLPhoto.class) : nil;
    if (!p) return nil;
    *w = (uint32_t)p->tex.width; *h = (uint32_t)p->tex.height;
    SLSource *seen = [SLSource new];
    seen->tex = p->fixed ?: p->tex;
    seen->raw = p->raw;
    return seen;
}

// ---- depth ----

static BOOL masks_depth(const sl_recipe *r) {
    for (uint32_t i = 0; i < MIN(r->mask_n, SL_MASKS); i++) if (r->masks[i].deep) return YES;
    return NO;
}

static BOOL lights_depth(const sl_recipe *r) {
    const float *v = r->v;
    return v[44] != 0 || v[45] != 0 || v[46] != 0 || v[47] != 0 || v[50] != 0 || v[52] != 0 || v[58] != 0 || v[60] != 0;
}

static BOOL wants_depth(const sl_recipe *r) { return lights_depth(r) || masks_depth(r); }

static float *shrunk(id<MTLTexture> img, const float at[4], uint32_t w, uint32_t h, uint32_t bend) {
    id<MTLTexture> to = g_shrink ? [g_dev newTextureWithDescriptor:flat(MTLPixelFormatRGBA32Float, w, h, MTLTextureUsageShaderWrite)] : nil;
    float *px = to ? malloc((size_t)w * h * 16) : NULL;
    if (!px) return NULL;
    id<MTLCommandBuffer> cb = [g_queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:g_shrink];
    [e setTexture:img atIndex:0];
    [e setTexture:to atIndex:1];
    [e setBytes:at length:16 atIndex:0];
    [e setBytes:&bend length:4 atIndex:1];
    go(e, g_shrink, w, h);
    if (!ran(cb)) { free(px); return NULL; }
    [to getBytes:px bytesPerRow:(NSUInteger)w * 16 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    return px;
}

// The depth the camera saved, without what the patches took away: there it runs on from the sides.
static float *smoothed(const float *given, NSArray<NSNumber *> *patches) {
    float *d = malloc(DEPTH_W * DEPTH_H * sizeof *d);
    uint8_t *hole = calloc(DEPTH_W * DEPTH_H, 1);
    if (!d || !hole) { free(d); free(hole); return NULL; }
    memcpy(d, given, DEPTH_W * DEPTH_H * sizeof *d);
    for (NSNumber *n in patches) {
        SLPatch *a = held(n.unsignedIntValue, SLPatch.class);
        if (!a) continue;
        int l = MAX(1, a->at[0] * DEPTH_W - 3), r = MIN(DEPTH_W - 2, (a->at[0] + a->at[2]) * DEPTH_W + 3);
        int t = MAX(1, a->at[1] * DEPTH_H - 3), b = MIN(DEPTH_H - 2, (a->at[1] + a->at[3]) * DEPTH_H + 3);
        float edge = 0; int count = 0;
        for (int y = t; y <= b; y++) for (int x = l; x <= r; x++) {
            hole[y * DEPTH_W + x] = 0;
            for (int j = -2; j <= 2; j++) for (int i = -2; i <= 2; i++) {  // camera depth is blurry at outlines
                float u = ((x + i + .5f) / DEPTH_W - a->at[0]) / a->at[2], v = ((y + j + .5f) / DEPTH_H - a->at[1]) / a->at[3];
                if (u >= 0 && v >= 0 && u < 1 && v < 1 && a->mask[(size_t)(v * a->h) * a->w + (size_t)(u * a->w)] > 127) hole[y * DEPTH_W + x] = 1;
            }
            if (!hole[y * DEPTH_W + x]) { edge += d[y * DEPTH_W + x]; count++; }
        }
        for (int y = t; count && y <= b; y++) for (int x = l; x <= r; x++) if (hole[y * DEPTH_W + x]) d[y * DEPTH_W + x] = edge / count;
        for (int k = 0; k < 400; k++) for (int y = t; y <= b; y++) for (int x = l; x <= r; x++) {
            float *p = d + y * DEPTH_W + x;
            if (hole[y * DEPTH_W + x]) *p += 1.8f * ((p[-1] + p[1] + p[-DEPTH_W] + p[DEPTH_W]) / 4 - *p);
        }
    }
    free(hole);
    return d;
}

// The depth map of a photo. 1024 pixels are enough at any size, as it only holds formulas.
static SLDepth *depth_map(SLPhoto *p) {
    static const float all[4] = {0, 0, 1, 1};
    os_unfair_lock_lock(&g_mu);
    id<MTLTexture> img = p->fixed ?: p->tex;
    NSArray<NSNumber *> *patches = p->patches;
    os_unfair_lock_unlock(&g_mu);
    float *given = p->given ? smoothed(p->given, patches) : NULL;
    double k = MIN(1, 1024. / MAX(img.width, img.height));
    uint32_t w = MAX(1, lround(img.width * k)), h = MAX(1, lround(img.height * k));
    float *small = given ? NULL : shrunk(img, all, DEPTH_W, DEPTH_H, 0), *guide = shrunk(img, all, w, h, 0);
    __fp16 *px = malloc((size_t)w * h * 8), *shape = malloc((size_t)w * h * 8);
    SLDepth *out = [SLDepth new];
    BOOL ok = (small || given) && guide && px && shape && sl_depth_fit(small, given, guide, w, h, px, shape, out->air);
    if (ok) {
        sl_light_find(guide, shape, w, h, out->sun);
        MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA16Float, w, h, MTLTextureUsageShaderRead);
        out->map = [g_dev newTextureWithDescriptor:d];
        d.mipmapLevelCount = 1 + (NSUInteger)log2(MAX(w, h));  // rays look at it from afar
        out->shape = [g_dev newTextureWithDescriptor:d];
        [out->map replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px bytesPerRow:(NSUInteger)w * 8];
        [out->shape replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:shape bytesPerRow:(NSUInteger)w * 8];
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
        if (out->shape.mipmapLevelCount > 1) [b generateMipmapsForTexture:out->shape];
        [b endEncoding];
        ok = ran(cb);
    }
    free(given); free(small); free(guide); free(px); free(shape);
    return ok && out->map && out->shape ? out : nil;
}

float *sl_source_part(SLSource *seen, CGRect part, uint32_t w, uint32_t h) {
    id<MTLTexture> img = seen->tex;
    float at[4] = {part.origin.x / img.width, part.origin.y / img.height, part.size.width / img.width, part.size.height / img.height};
    return shrunk(img, at, w, h, seen->raw);
}

static SLDepth *map_of(SLPhoto *p) {
    os_unfair_lock_lock(&g_mu);
    SLDepth *map = p->map;
    os_unfair_lock_unlock(&g_mu);
    return map;
}

uint32_t sl_depth_want(uint32_t image, uint32_t soon) {
    static dispatch_once_t once;
    static dispatch_queue_t first, later;
    dispatch_once(&once, ^{
        first = sl_queue("phos.depth", QOS_CLASS_USER_INITIATED);
        later = sl_queue("phos.depth.thumbs", QOS_CLASS_UTILITY);
    });
    SLPhoto *p = ready() ? held(image, SLPhoto.class) : nil;
    if (!p) return SL_DEPTH_NONE;
    os_unfair_lock_lock(&g_mu);
    int was = p->depth, turn = p->turn;
    if (was == DEPTH_NONE) p->depth = DEPTH_COMING;
    os_unfair_lock_unlock(&g_mu);
    if (was == DEPTH_READY) return SL_DEPTH_READY;
    if (was == DEPTH_FAILED) return SL_DEPTH_NONE;
    if (was == DEPTH_NONE) dispatch_async(soon ? first : later, ^{
        @autoreleasepool {
            if (!held(image, SLPhoto.class)) return;  // dropped while it waited
            SLDepth *map = depth_map(p);
            os_unfair_lock_lock(&g_mu);
            BOOL old = p->turn != turn;  // it was mended meanwhile, and another map is or will be asked for
            if (!old) {
                p->map = map;
                p->depth = map ? DEPTH_READY : DEPTH_FAILED;
            }
            os_unfair_lock_unlock(&g_mu);
            if (!old) sl_push_event((sl_event){.kind = SL_EV_DEPTH, .status = map != nil, .count = image});
        }
    });
    return sl_depth_model() == 1 && !p->given ? SL_DEPTH_FIRST : SL_DEPTH_COMING;
}

uint32_t sl_light(uint32_t image, float *out, uint64_t cap) {
    SLPhoto *p = held(image, SLPhoto.class);
    SLDepth *map = p ? map_of(p) : nil;
    if (!map || cap < 2) return 0;
    memcpy(out, map->sun, 2 * sizeof *out);
    return 1;
}

// ---- rendering ----

static id<MTLTexture> picture_of(SLPhoto *p, const sl_recipe *r) { return r->mended && p->fixed ? p->fixed : p->tex; }

static BOOL leans(const sl_recipe *r) { return r->lean[0] != 0 || r->lean[1] != 0; }

static BOOL lifts(const sl_recipe *r) {
    for (int i = V_SHADOW_LUM; i <= V_OVERALL_LUM; i++) if (r->v[i] != 0) return YES;
    return NO;
}

static SLLook *look_of(const sl_recipe *r) { return r->look ? held(r->look, SLLook.class) : nil; }

// What a part is drawn from. glow: the light that spreads over the picture, near, farther and far, made for the first part;
// edge: how far it goes on past the picture's sides, in parts of its own.
typedef struct { uint32_t made; float fit; SLPhoto *p; SLDepth *map; SLLook *l; const sl_recipe *r; const float *curve; uint32_t w, h; NSArray<SLBrush *> *brushes; __strong id<MTLTexture> glow[3]; float edge[2]; } drawing;

static id<MTLLibrary> masks_lib(void) {
    static dispatch_once_t once;
    static id<MTLLibrary> lib;
    dispatch_once(&once, ^{
        NSError *e = nil;
        lib = shader_made(YES, &e);
        if (!lib) fprintf(stderr, "image engine, masks: %s\n", e.localizedDescription.UTF8String);
    });
    return lib;
}

static BOOL masks_drawn(const drawing *d) { return d->r->mask_n || d->made >= MADE_SHOWN; }

// Those for perspective, grading's luminance and masks are made once a photo with it is drawn: few need them, and it takes a while.
static id<MTLComputePipelineState> develop_for(const drawing *d) {
    BOOL lean = leans(d->r), lift = lifts(d->r), masks = masks_drawn(d);
    int at = lean + 2 * lift + 4 * masks;
    if (!at) return g_pso;
    static dispatch_once_t once[8];
    static id<MTLComputePipelineState> made[8];
    dispatch_once(&once[at], ^{
        NSError *e = nil;
        made[at] = develop_made(masks ? masks_lib() : g_lib, lean, lift, &e);
        if (!made[at]) fprintf(stderr, "image engine, perspective, grading or masks: %s\n", e.localizedDescription.UTF8String);
    });
    return made[at] ?: g_pso;
}

// One pass of develop. before and film: what the passes before made, for PASS_AFTER, and where the part starts in those.
static void encode_pass(id<MTLCommandBuffer> cb, const drawing *d, uint32_t pass, uint32_t x, uint32_t y, id<MTLTexture> to,
                        id<MTLTexture> before, id<MTLTexture> film, uint32_t in_x, uint32_t in_y) {
    SLPhoto *p = d->p; SLDepth *map = d->map; SLLook *l = d->l;
    job j = { .r = *d->r, .w = d->w, .h = d->h, .x = x, .y = y, .raw = p->raw, .made = d->made, .gain = p->gain != nil, .fit = d->fit, .pass = pass, .in_x = in_x, .in_y = in_y };
    id<MTLTexture> img = picture_of(p, d->r);
    if (l) {
        memcpy(j.look_min, l->range, sizeof j.look_min);
        memcpy(j.look_max, l->range + 3, sizeof j.look_max);
        j.look_n = l->line ? -(float)l->n : l->n;
    } else {
        j.r.look_amount = 0;
    }
    j.depth = map && lights_depth(d->r);
    j.mask_depth = map && (d->made == MADE_DISTANCE || masks_depth(d->r));
    if (map) { memcpy(j.air, map->air, sizeof j.air); memcpy(j.sun, map->sun, sizeof j.sun); }
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    id<MTLComputePipelineState> with = develop_for(d);
    [e setComputePipelineState:with];
    [e setTexture:img atIndex:0];
    [e setTexture:l && l->tex ? l->tex : g_no_look atIndex:1];
    [e setTexture:to atIndex:2];
    [e setTexture:map ? map->map : img atIndex:3];
    [e setTexture:map ? map->shape : img atIndex:4];
    [e setTexture:p->gain ?: img atIndex:5];
    [e setTexture:before ?: img atIndex:6];
    [e setTexture:film ?: img atIndex:7];
    for (uint32_t i = 0; masks_drawn(d) && i < SL_MASKS; i++) {
        id<MTLTexture> t = g_no_brush;
        const uint32_t *n = d->r->masks[i].brush;
        for (SLBrush *b in d->brushes) if (b->name == ((uint64_t)n[1] << 32 | n[0])) t = b->tex;
        [e setTexture:t atIndex:8 + i];
    }
    [e setBytes:&j length:sizeof j atIndex:0];
    // More than setBytes takes.
    [e setBuffer:[g_dev newBufferWithBytes:d->curve length:CURVE_FLOATS * sizeof(float) options:MTLResourceStorageModeShared] offset:0 atIndex:1];
    [e setBuffer:l && l->line ? l->line : g_no_line offset:0 atIndex:2];
    go(e, with, to.width, to.height);
}

static id<MTLTexture> between(NSUInteger w, NSUInteger h) {
    MTLTextureDescriptor *d = flat(MTLPixelFormatRGBA16Float, w, h, MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    d.storageMode = MTLStorageModePrivate;
    return [g_dev newTextureWithDescriptor:d];
}

static id<MTLTexture> blurred(id<MTLCommandBuffer> cb, id<MTLTexture> t, float sigma) {
    if (sigma < .25f) return t;
    id<MTLTexture> to = between(t.width, t.height);
    if (!to) return nil;
    MPSImageGaussianBlur *g = [[MPSImageGaussianBlur alloc] initWithDevice:g_dev sigma:sigma];
    g.edgeMode = MPSImageEdgeModeClamp;
    [g encodeToCommandBuffer:cb sourceTexture:t destinationTexture:to];
    return to;
}

// Pixels of the photo across a picture `wide` times as wide as high. With perspective, which makes some parts larger than others, in the photo's middle.
static float photo_across(const sl_recipe *r, float w, float h, double wide) {
    const float *m = r->geo, *p = r->lean;
    if (!leans(r)) return hypotf(m[0] * w, m[1] * h);
    double a = m[1] * p[1] - m[3] * p[0], b = m[2] * p[0] - m[0] * p[1], c = m[0] * m[3] - m[2] * m[1];
    double det = m[4] * a + m[5] * b + c, k = (.5 * a + .5 * b + c) / det;
    return sqrt(fabs(det * k * k * k) * w * h * wide);
}

#define GLOW_SIDE 1024  // the long edge of the photo while its light is spread
static const float GLOW_SIZE[3] = {.0035f, .011f, .035f};  // how far it goes, in long edges

static BOOL glows(const drawing *d) { return d->made != MADE_STOPS && (d->r->v[V_BLOOM] > 0 || d->r->v[V_HALATION] > 0); }

// Spreads the light of the whole picture, and of what a crop left out beside it. Always at the same size, whatever is being
// drawn: so thumbnails, Edit and exports glow alike, and parts fit together.
static BOOL spread_glow(id<MTLCommandBuffer> cb, drawing *d) {
    const float *geo = d->r->geo, *lean = d->r->lean;
    id<MTLTexture> img = d->p->tex;
    float scale = (float)GLOW_SIDE / MAX(img.width, img.height), most = GLOW_SIZE[2] * GLOW_SIDE;
    float across = scale * photo_across(d->r, img.width, img.height, (double)d->w / d->h);
    uint32_t w = MAX(1, lroundf(across)), h = MAX(1, lroundf(leans(d->r) ? across * d->h / d->w : scale * hypotf(geo[2] * img.width, geo[3] * img.height)));
    uint32_t more = ceilf(3 * most);
    float ex, ey, by;
    for (;; more /= 2) {
        ex = (float)more / w; ey = (float)more / h;
        by = 1 - lean[0] * ex - lean[1] * ey;
        // With perspective there is a horizon beside the picture, past which there is no photo: stays well before it.
        float least = 1 + MIN(-lean[0] * ex, lean[0] * (1 + ex)) + MIN(-lean[1] * ey, lean[1] * (1 + ey));
        if (least > .1f || !more) break;
    }
    sl_recipe r = *d->r;
    for (int i = 0; i < 2; i++) {
        r.geo[4 + i] = (geo[4 + i] - geo[i] * ex - geo[2 + i] * ey) / by;
        r.geo[i] = geo[i] * (1 + 2 * ex) / by;
        r.geo[2 + i] = geo[2 + i] * (1 + 2 * ey) / by;
    }
    r.lean[0] = lean[0] * (1 + 2 * ex) / by;
    r.lean[1] = lean[1] * (1 + 2 * ey) / by;
    drawing all = *d;
    all.r = &r; all.w = w + 2 * more; all.h = h + 2 * more;
    id<MTLTexture> before = between(all.w, all.h), light = between(all.w, all.h);
    if (!before || !light) return NO;
    encode_pass(cb, &all, PASS_BEFORE, 0, 0, before, nil, nil, 0, 0);
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:g_glow_light];
    [e setTexture:before atIndex:0];
    [e setTexture:light atIndex:1];
    go(e, g_glow_light, all.w, all.h);
    for (int i = 0; i < 3; i++) if (!(d->glow[i] = blurred(cb, light, GLOW_SIZE[i] * GLOW_SIDE))) return NO;
    d->edge[0] = ex; d->edge[1] = ey;
    return YES;
}

// `before`, which starts at x, y in the picture, with the light that falls on it from around; `before` itself without a glow.
static id<MTLTexture> with_glow(id<MTLCommandBuffer> cb, drawing *d, id<MTLTexture> before, uint32_t x, uint32_t y) {
    if (!glows(d)) return before;
    if (!d->glow[2] && !spread_glow(cb, d)) return nil;
    id<MTLTexture> to = between(before.width, before.height);
    if (!to) return nil;
    float sx = 1 + 2 * d->edge[0], sy = 1 + 2 * d->edge[1];
    struct { float from[2], span[2]; uint32_t x, y; float bloom, halation; } how = {
        {d->edge[0] / sx, d->edge[1] / sy}, {1 / (sx * d->w), 1 / (sy * d->h)}, x, y, d->r->v[V_BLOOM], d->r->v[V_HALATION]};
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:g_glow_add];
    [e setTexture:before atIndex:0];
    for (int i = 0; i < 3; i++) [e setTexture:d->glow[i] atIndex:1 + i];
    [e setTexture:to atIndex:4];
    [e setBytes:&how length:sizeof how atIndex:0];
    go(e, g_glow_add, to.width, to.height);
    return to;
}

// What film pass n makes of `from`: the last of them. more: what it needs besides the numbers of the film.
static void film_pass(id<MTLCommandBuffer> cb, int n, NSArray<id<MTLTexture>> *from, id<MTLBuffer> film, const void *more, size_t len) {
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:g_film[n]];
    for (NSUInteger i = 0; i < from.count; i++) [e setTexture:from[i] atIndex:i];
    [e setBuffer:film offset:0 atIndex:0];
    if (more) [e setBytes:more length:len atIndex:1];
    go(e, g_film[n], from.lastObject.width, from.lastObject.height);
}

// Adds the drawing of a part with a film to cb: on a larger part, as light spreads, of which the rest is cut away at the end.
static BOOL encode_film(id<MTLCommandBuffer> cb, drawing *d, uint32_t x, uint32_t y, id<MTLTexture> to) {
    const float *f = d->l->line.contents;
    id<MTLTexture> img = d->p->tex;
    // Thousandths of a millimeter to a pixel: the longer side of the photo, without its crop, is that of the film.
    float pitch = f[FILM_FRAME] * photo_across(d->r, img.width, img.height, (double)d->w / d->h) / d->w / MAX(img.width, img.height);
    float soft = MIN(f[FILM_SOFT] / pitch, 100), halo = MIN(f[FILM_HALO_SIZE] / pitch, 100), reach = MIN(f[FILM_REACH] / pitch, 100), cloud = MIN(.3f * f[FILM_CLOUD] / pitch, 100);
    uint32_t more = ceilf(3 * MAX(soft + halo + reach, cloud)) + 2;
    uint32_t left = MIN(x, more), up = MIN(y, more), x0 = x - left, y0 = y - up;
    uint32_t w = MIN(d->w, x + to.width + more) - x0, h = MIN(d->h, y + to.height + more) - y0;
    id<MTLTexture> before = between(w, h), light = between(w, h), log = between(w, h), held = between(w, h), dots = between(w, h), film = between(w, h);
    if (!before || !light || !log || !held || !dots || !film) return NO;
    encode_pass(cb, d, PASS_BEFORE, x0, y0, before, nil, nil, 0, 0);
    if (!(before = with_glow(cb, d, before, x0, y0))) return NO;
    id<MTLBuffer> all = d->l->line;
    film_pass(cb, 0, @[before, light], all, NULL, 0);
    light = blurred(cb, light, soft);
    id<MTLTexture> back = light ? blurred(cb, light, halo) : nil;
    if (!back) return NO;
    film_pass(cb, 1, @[light, back, log, held], all, NULL, 0);
    held = blurred(cb, held, reach);
    uint32_t from[2] = {x0, y0};
    film_pass(cb, 2, @[dots], all, from, sizeof from);
    dots = blurred(cb, dots, cloud);
    if (!held || !dots) return NO;
    float top[4] = {d->l->range[3], d->l->range[4], d->l->range[5], 42.54f / pitch};  // the side of a square as large as the hole
    film_pass(cb, 3, @[log, held, dots, d->l->tex, film], all, top, sizeof top);
    encode_pass(cb, d, PASS_AFTER, x, y, to, before, film, left, up);
    return YES;
}

// Adds the drawing of one part of the picture to cb. `to` is the size of the part.
static BOOL encode(id<MTLCommandBuffer> cb, drawing *d, uint32_t x, uint32_t y, id<MTLTexture> to) {
    if (d->l && d->l->film) {
        if (d->r->look_amount > 0) return encode_film(cb, d, x, y, to);
        d->l = nil;
    }
    if (glows(d)) {
        id<MTLTexture> before = between(to.width, to.height);
        if (!before) return NO;
        encode_pass(cb, d, PASS_BEFORE, x, y, before, nil, nil, 0, 0);
        if (!(before = with_glow(cb, d, before, x, y))) return NO;
        encode_pass(cb, d, PASS_AFTER_GLOW, x, y, to, before, nil, 0, 0);
        return YES;
    }
    encode_pass(cb, d, PASS_ALL, x, y, to, nil, nil, 0, 0);
    return YES;
}

static drawing drawing_of(uint32_t made, SLPhoto *p, const sl_recipe *r, const float *curve, uint32_t w, uint32_t h) {
    return (drawing){.made = made, .p = p, .map = map_of(p), .l = look_of(r), .r = r, .curve = curve, .w = w, .h = h, .brushes = brushes_of(p)};
}

static BOOL can_draw(uint64_t curve_len, uint32_t w, uint32_t h, const sl_part *part) {
    return curve_len == CURVE_FLOATS && w && h && part->w && part->h && part->w <= MAX_SIDE && part->h <= MAX_SIDE && ready();
}

// Whether a film at full strength uses up all light above white, so that there is none to draw.
static BOOL no_light(SLLook *l, const sl_recipe *r) { return l && l->film && r->look_amount >= 1; }

uint32_t sl_render_pixels(uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                          uint32_t w, uint32_t h, const sl_part *part, uint8_t *out, uint64_t cap) {
    if (!can_draw(curve_len, w, h, part) || (uint64_t)part->x + part->w > w || (uint64_t)part->y + part->h > h
        || cap < (uint64_t)part->w * part->h * 4) return 0;
    @autoreleasepool {
        SLPhoto *img = held(image, SLPhoto.class);
        id<MTLTexture> to = img ? [g_dev newTextureWithDescriptor:flat(MTLPixelFormatRGBA8Unorm, part->w, part->h, MTLTextureUsageShaderWrite)] : nil;
        if (!to) return 0;
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        drawing d = drawing_of(MADE_PICTURE, img, r, curve, w, h);
        if (!encode(cb, &d, part->x, part->y, to) || !ran(cb)) return 0;
        g_ms = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
        [to getBytes:out bytesPerRow:(NSUInteger)part->w * 4 fromRegion:MTLRegionMake2D(0, 0, part->w, part->h) mipmapLevel:0];
        return 1;
    }
}

uint32_t sl_mask_pixels(uint32_t image, const sl_recipe *r, uint32_t w, uint32_t h, const sl_part *part, uint32_t what, uint8_t *out, uint64_t cap) {
    if (what > SL_MASK_COLOR || !can_draw(CURVE_FLOATS, w, h, part) || (uint64_t)part->x + part->w > w || (uint64_t)part->y + part->h > h || cap < (uint64_t)part->w * part->h * 4) return 0;
    @autoreleasepool {
        static const float no_curve[CURVE_FLOATS];
        SLPhoto *img = held(image, SLPhoto.class);
        id<MTLTexture> to = img ? [g_dev newTextureWithDescriptor:flat(MTLPixelFormatRGBA8Unorm, part->w, part->h, MTLTextureUsageShaderWrite)] : nil;
        drawing d = {.made = MADE_MASK + what, .p = img, .map = img ? map_of(img) : nil, .r = r, .curve = no_curve, .w = w, .h = h, .brushes = img ? brushes_of(img) : nil};
        BOOL deep = what == SL_MASK_DISTANCE || (what == SL_MASK_AREA && r->mask_shown && r->mask_shown <= SL_MASKS && r->masks[r->mask_shown - 1].deep);
        if (!to || (deep && !d.map)) return 0;
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        encode_pass(cb, &d, PASS_ALL, part->x, part->y, to, nil, nil, 0, 0);
        if (!ran(cb)) return 0;
        [to getBytes:out bytesPerRow:(NSUInteger)part->w * 4 fromRegion:MTLRegionMake2D(0, 0, part->w, part->h) mipmapLevel:0];
        return 1;
    }
}

// Three surfaces take turns in each slot, so none is drawn into while the window shows it.
typedef struct { IOSurfaceRef surf[3]; __strong id<MTLTexture> tex[3]; int last; } swap_set;
enum { SLOT_FIRST = 2, SLOT_LIGHT = 6, SLOTS };  // the first screen and light above white; 3 to 5 are for the export dialog
static swap_set g_swaps[SLOTS];

// half: 16-bit float, for light above white.
static BOOL size_set(swap_set *s, uint32_t w, uint32_t h, BOOL half) {
    uint32_t each = half ? 8 : 4;
    if (s->tex[0].width == w && s->tex[0].height == h) return YES;
    for (int i = 0; i < 3; i++) {
        s->tex[i] = nil;
        if (s->surf[i]) CFRelease(s->surf[i]);  // the window keeps its own hold on the one it shows
        s->surf[i] = IOSurfaceCreate((__bridge CFDictionaryRef)@{
            (id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @(each),
            (id)kIOSurfaceBytesPerRow: @(IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)w * each)),
            (id)kIOSurfacePixelFormat: @(half ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA),
        });
        if (!s->surf[i]) { s->tex[0] = nil; return NO; }  // the next call starts over
        if (half) {
            CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
            CFPropertyListRef as = CGColorSpaceCopyPropertyList(space);
            if (as) { IOSurfaceSetValue(s->surf[i], kIOSurfaceColorSpace, as); CFRelease(as); }
            CGColorSpaceRelease(space);
        }
        s->tex[i] = [g_dev newTextureWithDescriptor:flat(half ? MTLPixelFormatRGBA16Float : MTLPixelFormatBGRA8Unorm, w, h, MTLTextureUsageShaderWrite) iosurface:s->surf[i] plane:0];
        if (!s->tex[i]) { s->tex[0] = nil; return NO; }
    }
    return YES;
}

// One of s's surfaces that the window doesn't use, or -1.
static int free_one(swap_set *s) {
    for (int k = 1; k <= 3; k++) if (!IOSurfaceIsInUse(s->surf[(s->last + k) % 3])) return (s->last + k) % 3;
    return -1;
}

// Draws into one of the slot's surfaces. NULL when it didn't work.
static IOSurfaceRef draw_slot(uint32_t slot, drawing d, const sl_part *part) {
    swap_set *s = &g_swaps[slot];
    int ix = size_set(s, part->w, part->h, slot == SLOT_LIGHT) ? free_one(s) : -1;
    if (ix < 0) return NULL;
    id<MTLCommandBuffer> cb = [g_queue commandBuffer];
    if (!encode(cb, &d, part->x, part->y, s->tex[ix]) || !ran(cb)) return NULL;  // done before the window reads it from another queue
    if (d.made == MADE_PICTURE) g_ms = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
    s->last = ix;
    return s->surf[ix];
}

uint64_t sl_render_surface(uint32_t slot, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                           uint32_t w, uint32_t h, const sl_part *part, uint32_t marks) {
    if (slot == SLOT_FIRST || slot >= SLOT_LIGHT || !can_draw(curve_len, w, h, part)) return 0;
    @autoreleasepool {
        SLPhoto *img = held(image, SLPhoto.class);
        return img ? (uint64_t)(uintptr_t)draw_slot(slot, drawing_of(marks == 2 && r->mask_shown ? MADE_SHOWN : marks == 1 ? MADE_MARKED : MADE_PICTURE, img, r, curve, w, h), part) : 0;
    }
}

uint32_t sl_glow(uint64_t host, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                 uint32_t w, uint32_t h, const sl_part *part, float room, float left, float top, float wide, float high) {
    if (!can_draw(curve_len, w, h, part)) return 0;
    @autoreleasepool {
        SLPhoto *img = held(image, SLPhoto.class);
        if (!img || !(img->stops > 0)) return 0;
        drawing d = drawing_of(MADE_LIGHT, img, r, curve, w, h);
        d.fit = MIN(1, room / img->stops);
        if (no_light(d.l, r)) { sl_glow_off(); return 1; }
        IOSurfaceRef light = draw_slot(SLOT_LIGHT, d, part);
        if (light) sl_hdr_lay(host, light, CGRectMake(left, top, wide, high));
        return light != NULL;
    }
}

void sl_glow_off(void) {
    sl_hdr_lay(0, NULL, CGRectZero);
    sl_surface_drop(SLOT_LIGHT);
}

#define WAVES 21

static float bell(float l, float mid, float below, float above) { float t = (l - mid) / (l < mid ? below : above); return expf(-.5f * t * t); }

uint64_t sl_eclipse(uint32_t w, uint32_t h, float turn) {
    if (!can_hold(w, h) || !g_eclipse) return 0;
    static simd_float4 waves[WAVES];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Each wavelength's color in linear sRGB, from the eye's response (Wyman, Sloan and Shirley's fit). Together they are white.
        simd_float4 all = 0;
        for (int i = 0; i < WAVES; i++) {
            float l = 425 + 210.f * i / (WAVES - 1);
            float x = 1.056f * bell(l, 599.8f, 37.9f, 31) + .362f * bell(l, 442, 16, 26.7f) - .065f * bell(l, 501.1f, 20.4f, 26.2f);
            float y = .821f * bell(l, 568.8f, 46.9f, 40.5f) + .286f * bell(l, 530.9f, 16.3f, 31.1f);
            float z = 1.217f * bell(l, 437, 11.8f, 36) + .681f * bell(l, 459, 26, 13.8f);
            waves[i] = simd_max(simd_make_float4(3.2406f * x - 1.5372f * y - .4986f * z, -.9689f * x + 1.8758f * y + .0415f * z, .0557f * x - .2040f * y + 1.0570f * z, 1), -.05f);
            all += waves[i];
        }
        for (int i = 0; i < WAVES; i++) waves[i] /= all;
    });
    @autoreleasepool {
        swap_set *s = &g_swaps[SLOT_FIRST];
        int ix = size_set(s, w, h, NO) ? free_one(s) : -1;
        if (ix < 0) return 0;
        // The light goes around once a turn, clockwise from the upper right, and narrows twice on the way.
        simd_float2 at = {(float)M_PI / 6 - turn * 2 * (float)M_PI, .75f + .25f * cosf(turn * 4 * (float)M_PI)};
        uint32_t n = WAVES;
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
        [e setComputePipelineState:g_eclipse];
        [e setTexture:s->tex[ix] atIndex:0];
        [e setBytes:waves length:sizeof waves atIndex:0];
        [e setBytes:&n length:sizeof n atIndex:1];
        [e setBytes:&at length:sizeof at atIndex:2];
        go(e, g_eclipse, w, h);
        if (!ran(cb)) return 0;
        g_ms = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
        s->last = ix;
        return (uint64_t)(uintptr_t)s->surf[ix];
    }
}

void sl_surface_drop(uint32_t slot) {
    if (slot >= SLOTS) return;
    swap_set *s = &g_swaps[slot];
    for (int i = 0; i < 3; i++) {
        s->tex[i] = nil;
        if (s->surf[i]) CFRelease(s->surf[i]);
        s->surf[i] = NULL;
    }
}

#define STRIP 1024

static void free_pixels(void *info, const void *data, size_t size) { free((void *)data); }

CGImageRef sl_picture(uint8_t *px, size_t w, size_t h) {
    CGDataProviderRef data = CGDataProviderCreateWithData(NULL, px, w * h * 4, free_pixels);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef out = CGImageCreate(w, h, 8, 32, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big,
                                   data, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(srgb);
    CGDataProviderRelease(data);
    return out;
}

static CGImageRef draw_strips(drawing d, BOOL (^stopped)(void)) {
    uint32_t w = d.w, h = d.h;
    size_t row = (size_t)w * 4;
    uint8_t *px = malloc(row * h);
    id<MTLTexture> to = px ? [g_dev newTextureWithDescriptor:flat(MTLPixelFormatRGBA8Unorm, w, MIN(h, STRIP), MTLTextureUsageShaderWrite)] : nil;
    BOOL ok = to != nil;
    for (uint32_t y = 0; ok && y < h; y += STRIP) @autoreleasepool {
        id<MTLCommandBuffer> cb = [g_queue commandBuffer];
        ok = encode(cb, &d, 0, y, to) && ran(cb) && !stopped();
        if (ok) [to getBytes:px + row * y bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, w, MIN(h - y, STRIP)) mipmapLevel:0];
    }
    if (!ok) { free(px); return NULL; }
    return sl_picture(px, w, h);
}

// Makes the depth map and keeps it, for when the photo is drawn again.
static SLDepth *keep_map(SLPhoto *p) {
    os_unfair_lock_lock(&g_mu);
    int turn = p->turn;
    os_unfair_lock_unlock(&g_mu);
    SLDepth *map = depth_map(p);
    os_unfair_lock_lock(&g_mu);
    if (map && p->turn == turn) { p->map = map; p->depth = DEPTH_READY; }
    os_unfair_lock_unlock(&g_mu);
    return map;
}

SLHeld *sl_hold(uint32_t image, const sl_recipe *r) {
    SLHeld *it = [SLHeld new];
    it->img = ready() ? held(image, SLPhoto.class) : nil;
    it->look = it->img ? look_of(r) : nil;
    it->brushes = it->img ? brushes_of(it->img) : nil;
    return it;
}

void sl_draw_whole(SLHeld *held, const sl_recipe *r, const float *curve, uint64_t curve_len, uint32_t w, uint32_t h, BOOL light,
                   BOOL (^stopped)(void), void (^done)(CGImageRef, CGImageRef, BOOL)) {
    static dispatch_once_t once;
    static dispatch_queue_t q;
    dispatch_once(&once, ^{ q = sl_queue("phos.export", QOS_CLASS_USER_INITIATED); });
    BOOL fits = curve_len == CURVE_FLOATS && w && h && w <= MAX_SIDE && h <= MAX_SIDE;
    sl_recipe recipe = *r;
    NSData *steps = [NSData dataWithBytes:curve length:curve_len * sizeof(float)];
    dispatch_async(q, ^{
        @autoreleasepool {
            SLPhoto *img = held->img;
            SLDepth *map = img && wants_depth(&recipe) && !stopped() ? map_of(img) ?: keep_map(img) : nil;
            drawing d = {.made = MADE_PICTURE, .p = img, .map = map, .l = held->look, .r = &recipe, .curve = steps.bytes, .w = w, .h = h, .brushes = held->brushes};
            CGImageRef out = img && fits ? draw_strips(d, stopped) : NULL, stops = NULL;
            if (light && out && img->stops > 0 && recipe.v[67] > 0 && !no_light(d.l, &recipe)) {
                d.made = MADE_STOPS;
                d.w = (w + 1) / 2; d.h = (h + 1) / 2;  // half the size is enough, as in the files of phones
                stops = draw_strips(d, stopped);
            }
            d.p = nil;
            img = held->img = nil;  // hundreds of megabytes, not needed while the file is made
            done(out, stops, !map && wants_depth(&recipe));
            if (out) CGImageRelease(out);
            if (stops) CGImageRelease(stops);
        }
    });
}

double sl_render_ms(void) { return g_ms; }
