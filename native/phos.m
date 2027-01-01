// The Mac app itself: its window, menus and dropped files.
#import <objc/runtime.h>
#import <AppKit/AppKit.h>
#import <Photos/Photos.h>
#include <fcntl.h>
#include <os/lock.h>
#include <signal.h>
#include <unistd.h>
#include "phos.h"
#import "shared.h"

// Developer runs that only take a picture or answer a script (-snapshot, -quiet 1) stay behind the other windows
// and leave the keyboard to the app that has it. Blood's window always asks to be in front.
static void stay_back(void) {
    void (^put)(Class, SEL, id) = ^(Class c, SEL s, id block) {
        Method m = class_getInstanceMethod(c, s);
        if (m) method_setImplementation(m, imp_implementationWithBlock(block));
    };
    [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyAccessory];
    put(NSApplication.class, @selector(setActivationPolicy:), ^BOOL(id a, NSInteger p) { return YES; });
    put(NSApplication.class, @selector(activateIgnoringOtherApps:), ^(id a, BOOL b) {});
    put(NSApplication.class, @selector(activate), ^(id a) {});
    for (NSString *s in @[@"makeKeyAndOrderFront:", @"orderFront:"])
        put(NSWindow.class, NSSelectorFromString(s), ^(NSWindow *w, id from) { [w orderBack:nil]; });
    put(NSWindow.class, @selector(orderFrontRegardless), ^(NSWindow *w) { [w orderBack:nil]; });
    put(NSWindow.class, @selector(makeKeyWindow), ^(id w) {});
}

int32_t sl_init(void) {
    signal(SIGPIPE, SIG_IGN);  // an AI app that hangs up early must not end Phos
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        if ([ud stringForKey:@"stock"] && ([ud stringForKey:@"snapshot"] || [ud boolForKey:@"quiet"])) stay_back();
    });
    return sl_events_open();
}

void sl_photos_open_settings(void) {
    [NSWorkspace.sharedWorkspace openURL:
        [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"]];
}

// ---- dropped files ----

// Lies behind the whole window, only to notice dragged files. Above Blood's own view it would
// change how Blood draws.
@interface SLDropView : NSView { @public BOOL on; } @end
static NSMutableArray<NSString *> *g_files;

@implementation SLDropView
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSDictionary *)only { return @{NSPasteboardURLReadingFileURLsOnlyKey: @YES}; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)d {
    if (!on || ![d.draggingPasteboard canReadObjectForClasses:@[NSURL.class] options:self.only]) return NSDragOperationNone;
    sl_push_event((sl_event){.kind = SL_EV_DROP, .status = 1});
    return NSDragOperationCopy;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)d { return on ? NSDragOperationCopy : NSDragOperationNone; }
- (void)draggingExited:(id<NSDraggingInfo>)d { sl_push_event((sl_event){.kind = SL_EV_DROP}); }
- (void)draggingEnded:(id<NSDraggingInfo>)d { sl_push_event((sl_event){.kind = SL_EV_DROP}); }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)d {
    NSArray<NSURL *> *urls = [d.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:self.only];
    if (!on || !urls.count) return NO;
    if (!g_files) g_files = [NSMutableArray new];
    for (NSURL *u in urls) if (u.path) [g_files addObject:u.path];
    sl_push_event((sl_event){.kind = SL_EV_FILES, .count = urls.count});
    return YES;
}
@end

extern void *blood_mac_nswindow(uint64_t host);

void sl_drops_allow(uint64_t host, uint32_t allow) {
    static __weak SLDropView *view;
    NSView *all = host ? ((__bridge NSWindow *)blood_mac_nswindow(host)).contentView : nil;
    if (!all) return;
    if (view.superview != all) {
        SLDropView *v = [[SLDropView alloc] initWithFrame:all.bounds];
        v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [v registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
        [all addSubview:v positioned:NSWindowBelow relativeTo:nil];
        view = v;
    }
    SLDropView *now = view;
    now->on = allow != 0;
}

// Drags arrive on the main thread, which also calls this.
uint32_t sl_file_next(uint8_t *out, uint64_t cap, uint64_t *len) {
    if (!g_files.count) return 0;
    const char *s = g_files[0].UTF8String;
    *len = MIN(strlen(s), cap);
    memcpy(out, s, *len);
    [g_files removeObjectAtIndex:0];
    return 1;
}

uint64_t sl_app_path(uint8_t *out, uint64_t cap) {
    @autoreleasepool {
        NSData *d = [NSBundle.mainBundle.bundlePath dataUsingEncoding:NSUTF8StringEncoding];
        if (d.length > cap) return 0;
        memcpy(out, d.bytes, d.length);
        return d.length;
    }
}

void sl_copy_text(const uint8_t *text, uint64_t len) {
    @autoreleasepool {
        NSString *s = sl_text_of(text, len);
        if (!s) return;
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:s forType:NSPasteboardTypeString];
    }
}

void sl_share(const uint8_t *path, uint64_t len) {}
uint32_t sl_reduce_motion(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

// ---- the menu bar ----

typedef struct { int item; NSString *title, *key; NSEventModifierFlags mods; } sl_item;
enum { CMD = NSEventModifierFlagCommand, SHIFT = NSEventModifierFlagShift, OPT = NSEventModifierFlagOption };

@interface SLMenuTarget : NSObject <NSMenuItemValidation> { @public uint64_t on, marks; } @end
@implementation SLMenuTarget
- (void)choose:(NSMenuItem *)i { sl_push_event((sl_event){.kind = SL_EV_MENU, .status = (uint32_t)i.tag}); }
- (void)about:(id)sender {
    NSDictionary *font = @{NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize], NSForegroundColorAttributeName: NSColor.labelColor};
    [NSApp orderFrontStandardAboutPanelWithOptions:@{NSAboutPanelOptionCredits:
        [[NSAttributedString alloc] initWithString:@"Edits, ratings and albums stay in Phos. Your Photos library only changes when you drop photos on the window, import them from a camera, or delete archived photos or an event.\n\nDepth light uses Depth Anything V2 Small by Lihe Yang et al., in Apple’s Core ML version, under the Apache License 2.0. Search uses MobileCLIP by Apple. Repair uses LaMa by Roman Suvorov et al. and FLUX.2 klein by Black Forest Labs. People uses AuraFace by fal, Pets uses DINOv2 by Meta. Places come from GeoNames, under CC BY 4.0. Their licenses are inside the app." attributes:font]}];
}
- (BOOL)validateMenuItem:(NSMenuItem *)i {
    if (!i.tag) return YES;
    i.state = (marks >> i.tag) & 1 ? NSControlStateValueOn : NSControlStateValueOff;
    return (on >> i.tag) & 1;
}
@end

static SLMenuTarget *g_menus;

// Puts items into menu from place at on; item 0 is a line.
static void fill(NSMenu *menu, NSInteger at, const sl_item *items, size_t n) {
    for (size_t k = 0; k < n; k++) {
        if (!items[k].item) { [menu insertItem:NSMenuItem.separatorItem atIndex:at++]; continue; }
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:items[k].title action:@selector(choose:) keyEquivalent:items[k].key ?: @""];
        i.keyEquivalentModifierMask = items[k].mods;
        i.tag = items[k].item;
        i.target = g_menus;
        [menu insertItem:i atIndex:at++];
    }
}
#define FILL(menu, at, ...) do { const sl_item items[] = {__VA_ARGS__}; fill(menu, at, items, sizeof items / sizeof *items); } while (0)

static NSMenu *add_menu(NSMenu *bar, NSInteger at, NSString *title) {
    NSMenuItem *i = [NSMenuItem new];
    i.submenu = [[NSMenu alloc] initWithTitle:title];
    [bar insertItem:i atIndex:at];
    return i.submenu;
}

static NSMenu *menu_called(NSMenu *bar, NSString *title) {
    for (NSMenuItem *i in bar.itemArray) if ([i.submenu.title isEqualToString:title]) return i.submenu;
    return nil;
}

void sl_menu_bar(uint64_t on, uint64_t marks) {
    if (!g_menus) {
        NSMenu *bar = NSApp.mainMenu, *app = bar.itemArray.firstObject.submenu;
        NSMenu *edit = menu_called(bar, @"Edit"), *view = menu_called(bar, @"View");
        if (!app || !edit || !view) return;
        g_menus = [SLMenuTarget new];
        // Blood has no event for pinching.
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMagnify handler:^NSEvent *(NSEvent *e) {
            NSView *all = e.window.contentView;
            if (!all) return e;
            NSPoint p = [all convertPoint:e.locationInWindow fromView:nil];
            CGFloat y = all.isFlipped ? p.y : all.bounds.size.height - p.y;
            sl_push_event((sl_event){.kind = SL_EV_PINCH, .status = (uint32_t)(MIN(MAX(1 + e.magnification, 0.1), 10) * 1e6),
                                     .count = (uint64_t)MAX(p.x, 0), .total = (uint64_t)MAX(y, 0)});
            return e;
        }];
        NSMenuItem *about = [[NSMenuItem alloc] initWithTitle:@"About Phos" action:@selector(about:) keyEquivalent:@""];
        about.target = g_menus;
        [app insertItem:about atIndex:0];
        FILL(app, 1, {40, @"Check for Updates…"}, {0}, {37, @"AI Access…"}, {0});
        FILL(edit, edit.numberOfItems, {0}, {26, @"Copy Edits"}, {27, @"Paste Edits"}, {28, @"Reset Edits"}, {0}, {8, @"Find", @"f", CMD});
        FILL(view, 0, {4, @"Library", @"1", CMD}, {5, @"Edit", @"2", CMD}, {6, @"Presets", @"3", CMD}, {0},
             {7, @"Sidebar", @"s", CMD | OPT}, {9, @"Original"}, {10, @"Compare"}, {11, @"Zoom In", @"+", CMD}, {39, @"Zoom Out", @"-", CMD}, {0});
        FILL(add_menu(bar, 1, @"File"), 0, {1, @"Import Presets and Looks…", @"i", CMD}, {2, @"New Album…", @"n", CMD | SHIFT}, {0}, {3, @"Export…", @"e", CMD});
        FILL(add_menu(bar, 4, @"Photo"), 0, {12, @"No Stars"}, {13, @"1 Star"}, {14, @"2 Stars"}, {15, @"3 Stars"}, {16, @"4 Stars"}, {17, @"5 Stars"}, {0},
             {18, @"Pick"}, {19, @"Reject"}, {20, @"Remove Flag"}, {21, @"Favorite in Phos"}, {22, @"Add to Album…"}, {35, @"Rename…"}, {36, @"Tags…"}, {34, @"Archive"}, {0},
             {38, @"Repair"}, {23, @"Crop"}, {24, @"Rotate"}, {25, @"Flip"});
        FILL(add_menu(bar, 5, @"Presets"), 0, {29, @"Save as Preset…"}, {30, @"Apply to Selected Photos"}, {0}, {31, @"Rename Preset…"}, {32, @"Delete Preset…"});
        NSMenu *help = add_menu(bar, bar.numberOfItems, @"Help");
        FILL(help, 0, {33, @"Keyboard Shortcuts"});
        NSApp.helpMenu = help;
    }
    g_menus->on = on;
    g_menus->marks = marks;
}

uint32_t sl_old_open(void) { return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"local.safelight.app"].count > 0; }
