// The parts of phos.h that are different on iOS, or aren't there: no menus, dropped files, cameras,
// updates or large repair model, and nothing that changes the Photos library.
#import <UIKit/UIKit.h>
#include <signal.h>
#include "../phos.h"
#import "../shared.h"
#import "host.h"

int32_t sl_init(void) { return sl_events_open(); }

void sl_photos_open_settings(void) {
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:UIApplicationOpenSettingsURLString] options:@{} completionHandler:nil];
}

uint64_t sl_app_path(uint8_t *out, uint64_t cap) { return sl_put_text(NSBundle.mainBundle.bundlePath, out, cap); }
uint32_t sl_reduce_motion(void) { return UIAccessibilityIsReduceMotionEnabled(); }
uint32_t sl_old_open(void) { return 0; }

// The file exported last goes to the share sheet.
void sl_share(const uint8_t *path, uint64_t len) {
    NSString *s = sl_text_of(path, len);
    if (s.length) phos_share([NSURL fileURLWithPath:s]);
}

void sl_copy_text(const uint8_t *text, uint64_t len) {}
void sl_drops_allow(uint64_t host, uint32_t on) {}
uint32_t sl_file_next(uint8_t *out, uint64_t cap, uint64_t *len) { return 0; }
uint32_t sl_file_kind(const uint8_t *path, uint64_t len) { return 0; }
void sl_menu_bar(uint64_t on, uint64_t marks) {}

// Nothing on iOS asks for these two; if something did, nothing would change.
void sl_delete_photos(const uint32_t *keys, uint64_t n) { sl_push_event((sl_event){.kind = SL_EV_DELETED, .status = 3, .count = n}); }
void sl_add_photo(const uint8_t *path, uint64_t len, uint64_t ix) { sl_push_event((sl_event){.kind = SL_EV_ADDED, .status = SL_ADD_NO_ACCESS, .count = ix}); }

void sl_camera_start(void) {}
void sl_camera_before(const uint8_t *seen, uint64_t len) {}
uint32_t sl_camera_get(uint32_t ix, sl_camera *out) { return 0; }
uint64_t sl_camera_text(uint32_t cid, uint32_t which, uint8_t *out, uint64_t cap) { return 0; }
uint64_t sl_camera_shots(uint32_t cid, sl_shot *out, uint64_t cap) { return 0; }
uint64_t sl_shot_text(uint32_t key, uint32_t which, uint8_t *out, uint64_t cap) { return 0; }
void sl_shot_picture(uint32_t key, uint32_t edge, void (^with)(CGImageRef)) { with(NULL); }
void sl_camera_take(uint32_t key) {}
void sl_camera_stop(void) {}
void sl_camera_delete(uint32_t cid, const uint32_t *keys, uint64_t n) {}
void sl_camera_eject(uint32_t cid) {}

uint32_t sl_update_can(void) { return SL_UP_NEVER; }
uint64_t sl_update_text(uint32_t which, uint8_t *out, uint64_t cap) { return 0; }
void sl_update_look(void) {}
void sl_update_get(const uint8_t *version, uint64_t version_len, const uint8_t *file, uint64_t file_len, uint64_t bytes) {}
void sl_update_stop(void) {}
uint32_t sl_update_swap(void) { return 0; }

uint32_t sl_fill_there(void) { return 0; }
void sl_fill_warm(void) {}
void sl_fill_stop(void) {}
void sl_fill(uint32_t image, const float *spots, uint64_t len, uint32_t fill, uint32_t seed, uint32_t ask) {}
