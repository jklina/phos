// The C interface between Safelight's Blood code and macOS.
// Plain C types only. Work finished on other threads is queued as sl_event; a byte on the wake
// pipe tells the Blood side to drain the queue with sl_next_event.
#pragma once
#include <stdint.h>

enum {
    SL_EV_ACCESS = 1,    // status: the new access
    SL_EV_READING = 2,   // count of total photos read; status: albums
    SL_EV_LIBRARY = 3,   // a new snapshot is ready: sl_library_copy, sl_album_*
    SL_EV_INFO = 4,      // status: key; sl_info_text has its name and date
    SL_EV_NAMES = 5,     // count: names read; status 1 when all are, and sl_names_order works
    SL_EV_THUMBS = 6,    // sl_thumb_next has something
};
// Access, in PHAuthorizationStatus order.
enum { SL_NOT_DETERMINED = 0, SL_RESTRICTED = 1, SL_DENIED = 2, SL_AUTHORIZED = 3, SL_LIMITED = 4 };

typedef struct { uint32_t kind, status; uint64_t count, total; } sl_event;

int32_t  sl_init(void);                       // read end of the wake pipe, or -1
uint32_t sl_next_event(sl_event *out);        // 1 when an event was written
void     sl_push_event(sl_event ev);          // native code only

uint32_t sl_photos_status(void);              // always authorized with the developer library
void     sl_photos_request_access(void);
void     sl_photos_open_settings(void);

// ---- the library ----
// A photo is known by its key, 1 and up, which stays the same until the app quits.

typedef struct { uint32_t key, w, h, favorite; } sl_asset;
typedef struct { uint32_t id, count, title_len; } sl_album;
typedef struct { uint32_t key, w, h, rough; } sl_thumb;   // rough: a sharper one follows

void     sl_library_open(void);                             // reads now, and again when Photos changes
uint64_t sl_library_copy(sl_asset *out, uint64_t cap);      // oldest first; returns the count
uint32_t sl_album_count(void);
uint32_t sl_album_get(uint32_t ix, sl_album *out, uint8_t *title, uint64_t cap);
uint64_t sl_album_keys(uint32_t ix, uint32_t *out, uint64_t cap);
void     sl_info_request(uint32_t key);
uint64_t sl_info_text(uint32_t which, uint8_t *out, uint64_t cap);  // 0 name, 1 date taken
uint32_t sl_key_of(const uint8_t *id, uint64_t len);        // 0 when Photos hasn't shown this photo
uint64_t sl_id_of(uint32_t key, uint8_t *out, uint64_t cap);   // its localIdentifier
uint64_t sl_fold(const uint8_t *text, uint64_t len, uint8_t *out, uint64_t cap);  // no case, no accents
void     sl_name_put(uint32_t key, const uint8_t *name, uint64_t len);  // a name read in an earlier run
void     sl_names_load(void);                               // reads the names not known yet
uint32_t sl_name_next(uint32_t *key, uint8_t *out, uint64_t cap, uint64_t *len);  // 1 per name read
uint64_t sl_names_order(uint32_t *out, uint64_t cap);       // every key, by name
void     sl_thumb_request(uint32_t key, uint32_t w, uint32_t h);    // pixels
void     sl_thumb_cancel(uint32_t key);
uint32_t sl_thumb_next(sl_thumb *out);                      // 1 when there is one
uint64_t sl_thumb_take(uint8_t *out, uint64_t cap);         // its RGBA pixels; removes it

// ---- developer options ----
// -stock FILE [-stock-count N] shows stock pictures instead of Photos; -snapshot PNG saves the
// window, and only works with -stock; --bench-scroll scrolls for 55 seconds and prints timings.
uint64_t sl_dev_text(uint32_t which, uint8_t *out, uint64_t cap);  // 0 snapshot path, 1 scene, 2 database
uint32_t sl_is_stock(void);
void     sl_log(const uint8_t *line, uint64_t len);
uint32_t sl_bench_scroll(void);
void     sl_bench_frame(uint64_t host, uint32_t seen, uint32_t missing, double at);  // once a turn
