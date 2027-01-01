// The iOS app around Phos's Blood code: the screen it draws on, touches, and when it runs.
// What finger movements mean is settled here; everything else is in src/ios.blood.
//
// The functions named blood_ui_* are the window Blood's ui package draws into. The ones for text, frames and
// VoiceOver follow ios/BloodViewController.m of that package, which has no pictures or momentum:
// Copyright (c) 2026 Anomaly, under the MIT License, whose text is in LICENSE.
#import "host.h"
#import <QuartzCore/CAMetalLayer.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "BloodApp.h"
#import "mac/ui_abi.h"
#include "../phos.h"

// Blood's events: points in sixteenths.
enum { TICK = 1, RESIZE, MOVE, DOWN, UP, SCROLL };
// What phos_ios_event answers.
enum { WANTS_FRAME = 1, AGAIN = 2, PANELED = 4 };
// What phos_ios_holds answers: a finger there scrolls, takes hold at once, or takes hold when it goes sideways.
enum { SCROLLS = 0, HOLDS = 1, SIDEWAYS = 2 };
// The one window.
enum { HOST = 1 };

typedef enum { IDLE, UNDECIDED, HELD, SCROLLING, PINCHING, DONE } Mode;

@interface PhosView : UIView
@property(nonatomic) UiMetal *metal;
@property(nonatomic) uint64_t phos;
@property(nonatomic, weak) UIView *below;
@property(nonatomic) NSDictionary<NSNumber *, UIAccessibilityElement *> *elements;
- (BOOL)send:(uint32_t)kind a:(int32_t)a b:(int32_t)b mods:(uint32_t)mods;
@end

static __weak PhosView *g_view;

static UiMetal *metal(uint64_t host) { return host == HOST && NSThread.isMainThread ? g_view.metal : NULL; }
static int32_t wire(CGFloat x) { return (int32_t)lrint(x * 16); }

// ---- the window Blood draws into ----

uint64_t blood_ui_capabilities(void) { return UI_CAP_TRIS | UI_CAP_ICONS | UI_CAP_EXTERNAL_TEX | UI_CAP_A11Y; }
uint64_t blood_ui_now_ns(void) { return (uint64_t)(CACurrentMediaTime() * 1e9); }
uint64_t blood_ui_adopt(uint64_t host) { return metal(host) ? host : 0; }
uint64_t blood_ui_close(uint64_t host) { return 0; }
uint64_t blood_ui_set_theme(uint64_t host, uint64_t light) { return 1; }
uint64_t blood_ui_set_min_size(uint64_t host, float w, float h) { return 1; }

float blood_ui_measure_text(uint64_t host, const uint8_t *p, uint64_t n, float pt, uint64_t weight, const uint8_t *family, uint64_t len) {
    return ui_metal_measure_text(metal(host), p, n, pt, (uint32_t)weight, family, len);
}

uint64_t blood_ui_font_metrics(uint64_t host, float size, uint64_t face, float *out, uint64_t cap) {
    float m[4] = {0};
    if (!metal(host) || cap < 4 || !ui_metal_font_metrics(metal(host), size, (uint32_t)face, m)) return 0;
    memcpy(out, m, sizeof m);
    return 4;
}

uint64_t blood_ui_field_offsets(uint64_t host, const uint8_t *text, uint64_t len, float size, uint64_t face, const uint64_t *bytes, uint64_t count, float *out, uint64_t cap) {
    return metal(host) ? ui_metal_field_offsets(metal(host), text, len, size, face, bytes, count, out, cap) : 0;
}

uint64_t blood_ui_image(uint64_t host, uint64_t image, const uint8_t *rgba, uint64_t len, uint64_t w, uint64_t h) {
    if (!metal(host) || image > UINT32_MAX || w > UINT32_MAX || h > UINT32_MAX) return 0;
    @autoreleasepool { return ui_metal_upload_image(metal(host), (uint32_t)image, rgba, len, (uint32_t)w, (uint32_t)h); }
}

uint64_t blood_ui_image_release(uint64_t host, uint64_t image) {
    if (!metal(host) || !image || image > UINT32_MAX) return 0;
    ui_metal_release_image(metal(host), (uint32_t)image);
    return 1;
}

uint64_t blood_mac_set_external_texture(uint64_t host, uint64_t slot, uint64_t kind, uint64_t object, uint64_t flags) {
    if (!metal(host) || !object) return 0;
    @autoreleasepool { return ui_metal_set_external(metal(host), (uint32_t)slot, (uint32_t)kind, (void *)(uintptr_t)object, (uint32_t)flags); }
}

uint64_t blood_ui_upload_external_pixels(uint64_t host, uint64_t slot, const uint8_t *px, uint64_t len, uint64_t w, uint64_t h, uint64_t row, uint64_t order) {
    if (!metal(host) || w > UINT32_MAX || h > UINT32_MAX) return 0;
    @autoreleasepool { return ui_metal_upload_external(metal(host), (uint32_t)slot, px, len, (uint32_t)w, (uint32_t)h, row, (uint32_t)order); }
}

uint64_t blood_ui_gpu_fence(uint64_t host, uint64_t token) { return metal(host) ? ui_metal_gpu_fence(metal(host), token) : 0; }
uint64_t blood_ui_clear_external_texture(uint64_t host, uint64_t slot) { return metal(host) ? ui_metal_clear_external(metal(host), (uint32_t)slot) : 0; }

uint64_t blood_ui_present_frame(uint64_t host, const QuadInst *q, uint64_t nq, const TriInst *tri, uint64_t nt, const IconRun *icons, uint64_t ni,
    const TextRun *runs, uint64_t nr, const uint8_t *bytes, uint64_t nb, const StrokeInst *lines, uint64_t nl, const ImageInst *images, uint64_t nm,
    const ClipRect *clips, uint64_t nc, uint64_t flags, uint64_t sidebar) {
    if (!metal(host) || (nq | nt | ni | nr | nl | nm | nc) > UINT32_MAX) return 0;
    return ui_metal_render_frame(metal(host), q, (uint32_t)nq, tri, (uint32_t)nt, icons, (uint32_t)ni, runs, (uint32_t)nr, bytes, nb,
                                 lines, (uint32_t)nl, images, (uint32_t)nm, clips, (uint32_t)nc, 0, 0);
}

// ---- VoiceOver ----

@interface PhosElement : UIAccessibilityElement
@property(nonatomic) uint64_t node;
@end

@implementation PhosElement
- (BOOL)accessibilityActivate {
    if (!(self.accessibilityTraits & UIAccessibilityTraitButton) || (self.accessibilityTraits & UIAccessibilityTraitNotEnabled)) return NO;
    PhosView *v = self.accessibilityContainer;
    if (v.elements[@(_node)] != self) return NO;
    return [v send:UI_EV_A11Y_ACTION a:(int32_t)_node b:(int32_t)(_node >> 32) mods:UI_A11Y_ACT_PRESS];
}
@end

static NSString *span(const uint8_t *p, uint64_t n, uint32_t start, uint32_t size) {
    if (!size || start > n || size > n - start) return nil;
    return [[NSString alloc] initWithBytes:p + start length:size encoding:NSUTF8StringEncoding];
}

static UIAccessibilityTraits traits_of(const UiA11yNode *node) {
    UIAccessibilityTraits t = node->role == UI_A11Y_ROLE_BUTTON || node->role == UI_A11Y_ROLE_SWITCH ? UIAccessibilityTraitButton
        : node->role == UI_A11Y_ROLE_IMAGE ? UIAccessibilityTraitImage | UIAccessibilityTraitButton
        : node->role == UI_A11Y_ROLE_HEADING ? UIAccessibilityTraitHeader : UIAccessibilityTraitStaticText;
    if (node->flags & UI_A11Y_FLAG_DISABLED) t |= UIAccessibilityTraitNotEnabled;
    if (node->flags & (UI_A11Y_FLAG_SELECTED | UI_A11Y_FLAG_CHECKED)) t |= UIAccessibilityTraitSelected;
    return t;
}

// Every frame tells all that is in view, so what isn't told is gone.
uint64_t blood_ui_a11y_update(uint64_t host, const UiA11yNode *nodes, uint64_t count, const uint64_t *removed, uint64_t gone,
    const uint8_t *p, uint64_t n, uint64_t focus, uint64_t moved) {
    PhosView *v = g_view;
    if (!metal(host) || (count && !nodes) || (n && !p)) return 0;
    NSMutableArray *order = [NSMutableArray arrayWithCapacity:count];
    NSMutableDictionary *next = [NSMutableDictionary dictionaryWithCapacity:count];
    for (uint64_t i = 0; i < count; i++) {
        PhosElement *e = (PhosElement *)v.elements[@(nodes[i].id)] ?: [[PhosElement alloc] initWithAccessibilityContainer:v];
        e.node = nodes[i].id;
        e.accessibilityLabel = span(p, n, nodes[i].label_at, nodes[i].label_len);
        e.accessibilityValue = span(p, n, nodes[i].value_at, nodes[i].value_len);
        e.accessibilityTraits = traits_of(&nodes[i]);
        e.accessibilityFrameInContainerSpace = CGRectMake(nodes[i].x, nodes[i].y, nodes[i].w, nodes[i].h);
        next[@(nodes[i].id)] = e;
        [order addObject:e];
    }
    BOOL other = v.accessibilityElements.count != count;
    v.elements = next;
    v.accessibilityElements = order;
    if (other) UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
    return 1;
}

uint64_t blood_ui_a11y_announce(uint64_t host, const uint8_t *p, uint64_t n, uint64_t polite) {
    NSString *s = metal(host) && n <= UINT32_MAX ? span(p, n, 0, (uint32_t)n) : nil;
    if (s) UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
        [[NSAttributedString alloc] initWithString:s attributes:@{UIAccessibilitySpeechAttributeQueueAnnouncement: @(polite != 0)}]);
    return s != nil;
}

// ---- the view ----

@implementation PhosView {
    CADisplayLink *_link;
    dispatch_source_t _ears;
    CGSize _size;
    BOOL _busy, _asleep, _dropped;
    Mode _mode;
    NSMutableArray<UITouch *> *_fingers;
    CGPoint _origin, _last, _speed;
    CFTimeInterval _when, _tick;
    CGFloat _apart;
    BOOL _gliding, _caught;   // caught: the finger stopped a glide, so it isn't a tap
}

+ (Class)layerClass { return CAMetalLayer.class; }

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.multipleTouchEnabled = YES;
    _fingers = [NSMutableArray new];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(sleep) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(awake) name:UIApplicationWillEnterForegroundNotification object:nil];
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_link invalidate];
    _link = nil;
    if (!self.window) return;
    g_view = self;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    _link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    _link.paused = YES;
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = CGSizeMake(floor(self.bounds.size.width), floor(self.bounds.size.height));
    if (!self.window || size.width < 1 || size.height < 1 || CGSizeEqualToSize(size, _size)) return;
    CGFloat scale = self.window.screen.scale;
    _size = size;
    [self letGo];
    if (!_metal) {
        _metal = ui_metal_create((__bridge void *)self.layer, size.width, size.height, scale, false);
        if (!_metal) { NSLog(@"Phos: no Metal"); return; }
        _phos = phos_ios_open(size.width, size.height, scale);
        if (!_phos) { NSLog(@"Phos couldn't start: %s", blood_last_trap_msg()); return; }
        // Native code wakes the loop through a pipe, as on the Mac.
        _ears = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, sl_init(), 0, dispatch_get_main_queue());
        __weak PhosView *me = self;
        dispatch_source_set_event_handler(_ears, ^{ [me pump]; });
        dispatch_resume(_ears);
    } else {
        ui_metal_resize(_metal, size.width, size.height, scale);
    }
    [self send:RESIZE a:wire(size.width) b:wire(size.height) mods:0];
}

- (void)sleep {
    [self letGo];
    _asleep = YES;
    _link.paused = YES;
    if (_phos && !_busy) phos_ios_rest(_phos);
}

- (void)awake {
    _asleep = NO;
    [self pump];
    [self send:RESIZE a:wire(_size.width) b:wire(_size.height) mods:0];
}

// After every call into Blood: whether to go on by itself.
- (void)answer:(uint32_t)bits {
    if (blood_last_trap_code()) { NSLog(@"Phos stopped: %s", blood_last_trap_msg()); abort(); }
    self.below.hidden = !(bits & PANELED);
    _link.paused = _asleep || !(bits & (WANTS_FRAME | AGAIN) || _gliding || _dropped);
}

- (BOOL)send:(uint32_t)kind a:(int32_t)a b:(int32_t)b mods:(uint32_t)mods {
    if (_asleep || _busy || !_phos) return NO;
    _busy = YES;
    uint64_t lost = ui_metal_dropped_frames(_metal);
    uint32_t bits = phos_ios_event(_phos, kind, mods, a, b, blood_ui_now_ns());
    _dropped = ui_metal_dropped_frames(_metal) != lost;
    _busy = NO;
    [self answer:bits];
    return YES;
}

- (void)pump {
    if (_busy) { dispatch_async(dispatch_get_main_queue(), ^{ [self pump]; }); return; }
    [self send:TICK a:wire(_size.width) b:wire(_size.height) mods:0];
}

- (void)at:(uint32_t)kind point:(CGPoint)p { [self send:kind a:wire(p.x) b:wire(p.y) mods:0]; }

// A finger that is up points nowhere, or what it touched last would look pointed at.
- (void)nowhere { [self at:MOVE point:CGPointMake(-1, -1)]; }

- (void)tick:(CADisplayLink *)link {
    CFTimeInterval now = link.targetTimestamp, dt = MIN(MAX(now - _tick, 0.001), 0.05);
    _tick = now;
    if (_gliding) {
        // As iOS does: 0.998 of the speed is left after each millisecond.
        CGFloat keep = pow(0.998, dt * 1000);
        _speed = CGPointMake(_speed.x * keep, _speed.y * keep);
        if (hypot(_speed.x, _speed.y) > 15) {
            [self send:SCROLL a:wire(_speed.x * dt) b:wire(_speed.y * dt) mods:UI_WHEEL_PRECISE];
            return;
        }
        _gliding = NO;
        [self nowhere];
        return;
    }
    [self send:_dropped ? RESIZE : TICK a:wire(_size.width) b:wire(_size.height) mods:0];
}

// ---- fingers ----

- (void)press:(CGPoint)p {
    _caught = _gliding;
    _gliding = NO;
    _origin = _last = p;
    _speed = CGPointZero;
    _when = CACurrentMediaTime();
    _mode = UNDECIDED;
    if (!_caught && _phos && phos_ios_holds(_phos, p.x, p.y) == HOLDS) {
        _mode = HELD;
        [self at:DOWN point:p];
    }
}

- (void)moveTo:(CGPoint)p {
    if (_mode == UNDECIDED) {
        CGFloat dx = fabs(p.x - _origin.x), dy = fabs(p.y - _origin.y);
        if (hypot(dx, dy) < 8) return;
        if (dx > dy && phos_ios_holds(_phos, _origin.x, _origin.y) == SIDEWAYS) {
            _mode = HELD;
            [self at:DOWN point:_origin];
        } else {
            _mode = SCROLLING;
            _last = p;
            _when = CACurrentMediaTime();
            [self at:MOVE point:_origin];  // what is under it scrolls
            return;
        }
    }
    if (_mode == HELD) [self at:MOVE point:p];
    if (_mode == SCROLLING) {
        CFTimeInterval now = CACurrentMediaTime(), dt = MAX(now - _when, 0.001);
        CGPoint d = CGPointMake(p.x - _last.x, p.y - _last.y);
        // The speed of the last few moves, so that one odd one doesn't throw the page.
        CGFloat k = MIN(dt / 0.04, 1);
        _speed = CGPointMake(_speed.x + (d.x / dt - _speed.x) * k, _speed.y + (d.y / dt - _speed.y) * k);
        _when = now;
        [self send:SCROLL a:wire(d.x) b:wire(d.y) mods:UI_WHEEL_PRECISE];
    }
    _last = p;
}

- (void)lift:(CGPoint)p {
    if (_mode == UNDECIDED && !_caught) {
        [self at:DOWN point:_origin];
        [self at:UP point:_origin];
        [self nowhere];
    } else if (_mode == HELD) {
        [self at:UP point:p];
        [self nowhere];
    } else if (_mode == SCROLLING) {
        // A finger that rested before it was lifted lets the page lie.
        _gliding = CACurrentMediaTime() - _when < 0.08 && hypot(_speed.x, _speed.y) > 60;
        if (_gliding) { _tick = CACurrentMediaTime(); _link.paused = NO; } else [self nowhere];
    }
    _mode = IDLE;
}

- (void)letGo {
    if (_mode == HELD) [self at:UI_EV_BLUR point:_last];
    if (_mode != IDLE || _gliding) { _gliding = NO; [self nowhere]; }
    _mode = _fingers.count ? DONE : IDLE;
}

- (void)pinch:(CGPoint)mid apart:(CGFloat)apart {
    if (_mode != PINCHING) {
        [self letGo];
        _mode = PINCHING;
        [self at:MOVE point:mid];
    } else {
        sl_push_event((sl_event){.kind = SL_EV_PINCH, .status = (uint32_t)(MIN(MAX(apart / _apart, 0.1), 10) * 1e6), .count = (uint64_t)MAX(_last.x, 0), .total = (uint64_t)MAX(_last.y, 0)});
        // Both fingers going the same way move the photo.
        [self send:SCROLL a:wire(mid.x - _last.x) b:wire(mid.y - _last.y) mods:UI_WHEEL_PRECISE];
    }
    _last = mid;
    _apart = MAX(apart, 1);
}

- (void)two {
    CGPoint a = [_fingers[0] locationInView:self], b = [_fingers[1] locationInView:self];
    [self pinch:CGPointMake((a.x + b.x) / 2, (a.y + b.y) / 2) apart:hypot(a.x - b.x, a.y - b.y)];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) if (_fingers.count < 2) [_fingers addObject:t];
    if (_fingers.count == 2) [self two]; else if (_fingers.count == 1 && _mode == IDLE) [self press:[_fingers[0] locationInView:self]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_fingers.count == 2) [self two]; else if (_fingers.count == 1 && [touches containsObject:_fingers[0]]) [self moveTo:[_fingers[0] locationInView:self]];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) {
        if (![_fingers containsObject:t]) continue;
        [_fingers removeObject:t];
        if (_mode == PINCHING) { _mode = DONE; [self nowhere]; }
        if (_fingers.count) continue;
        if (_mode == DONE) _mode = IDLE; else [self lift:[t locationInView:self]];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *t in touches) [_fingers removeObject:t];
    [self letGo];
}

- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)way {
    if (way != UIAccessibilityScrollDirectionDown && way != UIAccessibilityScrollDirectionUp) return NO;
    [self at:MOVE point:CGPointMake(_size.width / 2, _size.height / 2)];
    [self send:SCROLL a:0 b:wire(_size.height / 3 * (way == UIAccessibilityScrollDirectionDown ? -1 : 1)) mods:0];
    UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, nil);
    return YES;
}

// ---- developer runs ----

// -play "wait 2; tap 100 200; drag 10 20 10 300; pinch 200 300 2" does that with the pictures of -stock, or in a simulator, through
// the same code as fingers. "shot NAME" says that the screen is ready for a picture, and waits for it.
- (void)play:(NSArray<NSString *> *)steps from:(NSUInteger)i {
    if (i >= steps.count) { printf("played\n"); fflush(stdout); return; }
    NSArray<NSString *> *w = [[steps[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsSeparatedByString:@" "];
    double v[4] = {0};
    for (NSUInteger k = 1; k < w.count && k < 5; k++) v[k - 1] = w[k].doubleValue;
    CGPoint from = CGPointMake(v[0], v[1]), to = CGPointMake(v[2], v[3]);
    double wait = 0.35;
    if ([w[0] isEqual:@"wait"]) wait = v[0];
    if ([w[0] isEqual:@"shot"]) { printf("shot %s\n", w.lastObject.UTF8String); fflush(stdout); wait = 3; }
    if ([w[0] isEqual:@"tap"]) { [self press:from]; [self lift:from]; }
    if ([w[0] isEqual:@"turn"]) {
        wait = 2;
        [self.window.windowScene requestGeometryUpdateWithPreferences:[[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscapeRight] errorHandler:^(NSError *e) { NSLog(@"turn: %@", e); }];
    }
    BOOL drag = [w[0] isEqual:@"drag"], pinch = [w[0] isEqual:@"pinch"];
    if (drag || pinch) {
        if (drag) [self press:from]; else [self pinch:from apart:100];
        for (int k = 1; k <= 20; k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, k * 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            CGPoint p = CGPointMake(from.x + (to.x - from.x) * k / 20, from.y + (to.y - from.y) * k / 20);
            if (drag) [self moveTo:p]; else [self pinch:from apart:100 * pow(to.x, k / 20.0)];
            if (k < 20) return;
            if (drag) [self lift:p]; else { self->_mode = IDLE; [self nowhere]; }
        });
        wait += 0.35;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self play:steps from:i + 1]; });
}
@end

// ---- the app ----

@interface PhosController : UIViewController
@end

@implementation PhosController
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }
- (void)viewDidLoad {
    [super viewDidLoad];
    // BG in src/widgets.blood.
    self.view.backgroundColor = [UIColor colorWithWhite:0x14 / 255.0 alpha:1];
    PhosView *v = [[PhosView alloc] initWithFrame:CGRectZero];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:v];
    // What is below goes on behind the home indicator: PANEL.
    UIView *below = [UIView new];
    below.backgroundColor = [UIColor colorWithWhite:0x1f / 255.0 alpha:1];
    below.translatesAutoresizingMaskIntoConstraints = NO;
    below.hidden = YES;
    [self.view addSubview:below];
    v.below = below;
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:safe.topAnchor], [v.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [v.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [v.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [below.topAnchor constraintEqualToAnchor:safe.bottomAnchor], [below.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [below.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor], [below.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]]];
    NSString *play = sl_is_stock() || TARGET_OS_SIMULATOR ? [NSUserDefaults.standardUserDefaults stringForKey:@"play"] : nil;
    if (play) dispatch_async(dispatch_get_main_queue(), ^{ [v play:[play componentsSeparatedByString:@";"] from:0]; });
}
@end

void phos_share(NSURL *file) {
    UIViewController *root = g_view.window.rootViewController;
    void (^tidy)(void) = ^{ [NSFileManager.defaultManager removeItemAtURL:file error:nil]; };
    if (!root || root.presentedViewController) { tidy(); return; }
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    // Phos doesn't add to the Photos library here.
    sheet.excludedActivityTypes = @[UIActivityTypeSaveToCameraRoll];
    sheet.popoverPresentationController.sourceView = g_view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(g_view.bounds.size.width - 52, 8, 44, 44);
    sheet.completionWithItemsHandler = ^(UIActivityType type, BOOL done, NSArray *items, NSError *e) { tidy(); };
    [root presentViewController:sheet animated:YES completion:nil];
}

@interface PhosScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end

@implementation PhosScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    _window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    _window.rootViewController = [PhosController new];
    [_window makeKeyAndVisible];
}
@end

@interface PhosDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation PhosDelegate
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PhosDelegate.class)); }
}
