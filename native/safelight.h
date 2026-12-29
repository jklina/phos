// The C interface between Safelight's Blood code and macOS.
// Plain C types only. Work finished on other threads is queued as sl_event; a byte on the wake
// pipe tells the Blood side to drain the queue with sl_next_event.
#pragma once
#include <stdint.h>

enum { SL_EV_ACCESS = 1, SL_EV_IMAGE = 2, SL_EV_PROGRESS = 3, SL_EV_ERROR = 4 };
// sl_event.status for SL_EV_ACCESS; same order as PHAuthorizationStatus.
enum { SL_NOT_DETERMINED = 0, SL_RESTRICTED = 1, SL_DENIED = 2, SL_AUTHORIZED = 3, SL_LIMITED = 4 };
// sl_event.status for SL_EV_ERROR.
enum { SL_ERR_NO_PHOTOS = 1, SL_ERR_NO_HEIC = 2, SL_ERR_FETCH = 3, SL_ERR_DECODE = 4 };

typedef struct {
    uint32_t kind;
    uint32_t status;   // access status, error, or percent
    uint64_t count;    // SL_EV_IMAGE: images in the library
    uint32_t w, h;     // SL_EV_IMAGE: decoded size, upright
    uint32_t heic;     // SL_EV_IMAGE: 1 when the file is HEIC
    uint32_t orient;   // SL_EV_IMAGE: EXIF orientation of the file, 1-8
} sl_event;

int32_t  sl_init(void);                       // read end of the wake pipe, or -1
uint32_t sl_next_event(sl_event *out);        // 1 when an event was written
uint32_t sl_mode(void);                       // 0 normal, 1 test image, 2 benchmark on test image,
                                              // 3 benchmark on a real photo
uint32_t sl_photos_status(void);
void     sl_photos_request_access(void);
void     sl_photos_open_settings(void);
void     sl_photos_load(uint32_t heic_only, uint32_t long_edge);
void     sl_test_image(uint32_t long_edge);
uint64_t sl_render(float exposure);           // IOSurfaceRef valid until two renders later, or 0
// Tells the diagnostics where things are on screen, in points from the top left.
void     sl_diag_layout(uint64_t host, float photo_x, float photo_y, float photo_w, float photo_h,
                        float slider_x, float slider_y, float slider_w);
