// The C interface between Phos's Blood code and macOS.
// Plain C types only. Work finished on other threads is queued as sl_event; a byte on the wake
// pipe tells the Blood side to drain the queue with sl_next_event.
#pragma once
#include <stdint.h>

enum {
    SL_EV_ACCESS = 1,    // status: the new access
    SL_EV_READING = 2,   // count of total photos read; status: albums
    SL_EV_LIBRARY = 3,   // a new snapshot is ready: sl_library_copy, sl_album_*
    SL_EV_INFO = 4,      // status: key; sl_info_text has its name and date, or a moment later, with count 1, its facts
    SL_EV_NAMES = 5,     // count: names read; status 1 when all are, and sl_names_order works
    SL_EV_THUMBS = 6,    // sl_thumb_next has something
    SL_EV_PHOTO = 7,     // status: key; count: the image, yours to drop; total 1: a sharper one follows
    SL_EV_PROGRESS = 8,  // status: key; count: percent of the original downloaded from iCloud
    SL_EV_FAILED = 9,    // status: key; the photo couldn't be opened
    SL_EV_DROP = 10,     // status 1: files are being dragged over the window; 0: they left
    SL_EV_FILES = 11,    // files were dropped: sl_file_next has their paths
    // For all of these, status is the number sl_export_open gave.
    SL_EV_EXPORT_READY = 12,     // count: the image, yours to pass on or drop; total: its size, sl_export_open
    SL_EV_EXPORT_PROGRESS = 13,  // count: percent of the original downloaded from iCloud
    SL_EV_EXPORT_SAVED = 14,     // sl_export_path has the new file; total 1: without its depth light
    SL_EV_EXPORT_FAILED = 15,    // total: why, one of SL_NO_*
    SL_EV_MENU = 16,     // status: the menu item chosen
    SL_EV_DEPTH = 17,    // count: the image whose depth map is done; status 0: it couldn't be made
    SL_EV_PEEK = 18,     // status: key; count: the image, yours to drop, or 0; total: 1 when there is only a small one here
    SL_EV_DELETED = 19,  // status: 0 done, 1 the user said no, 2 Photos doesn't allow it for some, 3 failed; count: photos
    SL_EV_SEEN = 20,     // sl_seen_next has something
    SL_EV_TEXT = 21,     // status: the number given to sl_text_want; sl_text_take has it
    SL_EV_REPAIR = 22,   // status: the number given to sl_repair; count: the patch's length, 0 when it failed
    SL_EV_REPAIRING = 23, // status: the same number; count: steps done, of total
    SL_EV_PINCH = 24,    // two fingers on the trackpad. status: how much larger, in millionths; count and total: where, in points from the top left
    SL_EV_ADDED = 25,    // count: the ix given to sl_add_photo; status: one of SL_ADD_*; total: the new photo's key
    SL_EV_FACES = 26,    // sl_faces_next has something
    SL_EV_UPDATE = 27,   // status: SL_UP_*, from SL_UP_INFO on; count of total bytes with SL_UP_GETTING
    SL_EV_CAMERA = 29,   // cameras came or went, or what is on them changed: sl_camera_get
    SL_EV_TAKEN = 30,    // count: the key given to sl_camera_take; status: one of SL_ADD_*; total: the new photo's key
    SL_EV_WIPED = 31,    // status: the camera; count of total photos were deleted from it
    SL_EV_EJECTED = 32,  // status 1: the camera couldn't be ejected
    SL_EV_PROOF = 33,    // of sl_export_try. count: an image, yours to drop, or 0; total: a number, plus what * 2^40, plus the turn's last 16 bits * 2^48
    SL_EV_SCREEN = 34,   // the window is on another screen, or its screen's brightness changed
    SL_EV_TITLE = 28,    // status: 0 when names can't be found on this Mac now; sl_title_take has the name
};
enum { SL_ADD_DONE = 0, SL_ADD_NO_PHOTO = 1, SL_ADD_NO_SPACE = 2, SL_ADD_NO_ACCESS = 3, SL_ADD_FAILED = 4,
       SL_ADD_NOT_COPIED = 5, SL_ADD_GONE = 6, SL_ADD_STOPPED = 7 };  // these only from cameras
// Access, in PHAuthorizationStatus order.
enum { SL_NOT_DETERMINED = 0, SL_RESTRICTED = 1, SL_DENIED = 2, SL_AUTHORIZED = 3, SL_LIMITED = 4 };

enum { SL_NO_PHOTO = 1, SL_NO_ORIGINAL = 2, SL_NO_PICTURE = 3, SL_NO_SPACE = 4, SL_NO_PERMISSION = 5, SL_NO_FOLDER = 6, SL_NO_WRITE = 7, SL_NO_MARK = 8 };

typedef struct { uint32_t kind, status; uint64_t count, total; } sl_event;

int32_t  sl_init(void);                       // read end of the wake pipe, or -1
uint32_t sl_next_event(sl_event *out);        // 1 when an event was written
void     sl_push_event(sl_event ev);          // native code only
void     sl_access_check(void);               // native code only: sends SL_EV_ACCESS

uint32_t sl_photos_status(void);              // always authorized with the developer library
void     sl_photos_request_access(void);
void     sl_photos_open_settings(void);

// ---- the library ----
// A photo is known by its key, 1 and up, which stays the same until the app quits.

// shared: only in a shared album. raw: has a RAW file. lat, lon: where it was taken, in 1/100,000 degree; both 0 when not known.
typedef struct { uint32_t key, w, h, favorite, shot, shared, raw; int32_t lat, lon; } sl_asset;
typedef struct { uint32_t id, count, title_len, shared; } sl_album;
typedef struct { uint32_t key, w, h, rough; } sl_thumb;   // rough: a sharper one follows

void     sl_library_open(void);                             // reads now, and again when Photos changes
uint64_t sl_library_copy(sl_asset *out, uint64_t cap);      // oldest first; returns the count
uint32_t sl_album_count(void);
uint32_t sl_album_get(uint32_t ix, sl_album *out, uint8_t *title, uint64_t cap);
uint64_t sl_album_lid(uint32_t ix, uint8_t *out, uint64_t cap);  // what Photos calls it, for good
uint64_t sl_album_keys(uint32_t ix, uint32_t *out, uint64_t cap);
void     sl_info_request(uint32_t key);
uint64_t sl_info_text(uint32_t which, uint8_t *out, uint64_t cap);  // 0 name, 1 date taken, 2 facts, as sl_file_facts
// What a photo's file says about the camera, for src/facts.blood, and for tests also its date, copyright and place: a line
// each, such as "iso 100". In the library, "cloud" when the file is only in iCloud: nothing is downloaded for this.
uint64_t sl_file_facts(const uint8_t *path, uint64_t len, uint8_t *out, uint64_t cap);
uint32_t sl_key_of(const uint8_t *id, uint64_t len);        // 0 when Photos hasn't shown this photo
uint64_t sl_id_of(uint32_t key, uint8_t *out, uint64_t cap);   // its localIdentifier
uint64_t sl_photo_name(uint32_t key, uint8_t *out, uint64_t cap);   // its original filename
uint64_t sl_taken(uint32_t key, uint8_t *out, uint64_t cap);  // "2026-12-29 14:05", or nothing
double   sl_when(uint32_t key);                              // when it was taken, seconds since 1970; 0 if unknown
int32_t  sl_day(uint32_t key);                               // the local day it was taken, days since 1970; one starts at 4 in the morning
uint64_t sl_fold(const uint8_t *text, uint64_t len, uint8_t *out, uint64_t cap);  // no case, no accents
void     sl_name_put(uint32_t key, const uint8_t *name, uint64_t len);  // a name read in an earlier run
void     sl_names_load(void);                               // reads the names not known yet
uint32_t sl_name_next(uint32_t *key, uint8_t *out, uint64_t cap, uint64_t *len);  // 1 per name read
uint64_t sl_names_order(uint32_t *out, uint64_t cap);       // every key, by name
void     sl_thumb_request(uint32_t key, uint32_t w, uint32_t h);    // pixels
void     sl_thumb_cancel(uint32_t key);
uint32_t sl_thumb_next(sl_thumb *out);                      // 1 when there is one
uint64_t sl_thumb_take(uint8_t *out, uint64_t cap);         // its RGBA pixels; removes it

// Opens one photo for editing, long_edge pixels at most, and stops opening the one before. The
// original is downloaded when it is only in iCloud. Results come as SL_EV_PHOTO.
void     sl_photo_open(uint32_t key, uint32_t long_edge);
void     sl_photo_close(void);
// The one call that changes the Photos library. macOS asks the user first, every time, and Photos keeps
// the photos in Recently Deleted. Ends with SL_EV_DELETED. Stock photos only leave the pretend library.
void     sl_delete_photos(const uint32_t *keys, uint64_t n);
// A picture of one photo for an AI app, about long_edge pixels, from what is on this Mac: nothing is
// downloaded. Ends with SL_EV_PEEK.
void     sl_peek(uint32_t key, uint32_t long_edge);

// ---- finding photos by what is in them (search.m) ----
// Turns pictures and descriptions into SL_SEEN_N numbers, at length 1. The more a description fits a
// picture, the larger the sum of their products.
enum { SL_SEEN_N = 512, SL_PRINT_N = 24 };
enum { SL_SEEN_NO_PICTURE = 0, SL_SEEN_OK = 1, SL_SEEN_NO_MODEL = 2 };
// Looks at one photo in the background, from what is on this Mac: nothing is downloaded.
void     sl_see(uint32_t key);
// small: SL_PRINT_N by SL_PRINT_N shades of gray, for finding copies.
uint32_t sl_seen_next(uint32_t *key, uint32_t *how, float *out, uint64_t cap, uint8_t *small, uint64_t small_cap);  // 1 per photo, in any order
// How many photos are looked at at once: 0 to stop for now. heat: NSProcessInfoThermalState, 0 to 3;
// saving: Low Power Mode. Followed by itself; here for the tests.
uint32_t sl_seen_workers(uint32_t cores, uint32_t heat, uint32_t saving);

// ---- naming events (title.m) ----
// Finds a name for what these photos, of one event, show, with Apple's model on this Mac. One at a time; ends
// with SL_EV_TITLE. The name is "" when there is none.
void     sl_title_want(const uint32_t *keys, uint64_t n);
uint64_t sl_title_take(uint8_t *out, uint64_t cap);

// ---- finding who is in photos (faces.m) ----
// Looks for faces in one photo in the background, like sl_see. Each takes SL_FACE_SIZE bytes: left, top, width
// and height in 65,535ths of the photo, 2 bytes each, low byte first; how good a picture of the face it is,
// 0 to 255; half its width in pixels, at most 255; and SL_FACE_N numbers, 128 being zero, that point the same
// way for the same person.
enum { SL_FACE_N = 512, SL_FACE_SIZE = 522 };
// With `pets` it looks for cats and dogs instead, and the byte for how good a picture it is says 1 for a dog.
void     sl_face_look(uint32_t pets, uint32_t key);
uint32_t sl_faces_next(uint32_t pets, uint32_t *key, uint32_t *how, uint8_t *out, uint64_t cap, uint64_t *len);  // 1 per photo, in any order
// Like sl_thumb_request, for a square around a face in photo key. It comes as the thumbnail of `as`.
void     sl_face_thumb(uint32_t as, uint32_t key, float x, float y, float w, float h, uint32_t side);

// tokens: at most 77, see src/sight.blood. ask: any number, which comes back with SL_EV_TEXT.
void     sl_text_want(const int32_t *tokens, uint64_t n, uint32_t ask);
uint32_t sl_text_take(uint32_t ask, float *out, uint64_t cap);  // 0 when it couldn't be done

// ---- the image engine (render.m) ----
// Preview, thumbnails, preset tiles and export all go through the same shader.
// Images and looks are numbers, 1 and up; 0 means it failed.

// One mask as the shader reads it: MaskArgs in src/masks.blood, which says what the numbers mean.
enum { SL_MASKS = 8 };
typedef struct {
    uint32_t kind, inverted, deep;   // deep 1: it needs the depth map, and does nothing without one
    float at[2], turn[2], size[2], feather;
    float near, far, soft;           // distances, 0 for the nearest
    float color[3], reach, low, high;
    float set[6];                    // exposure, contrast, highlights, shadows, temperature, saturation
    uint32_t brush[2];               // what was painted, as sl_image_brush was told to call it
} sl_mask;

typedef struct {
    float geo[6];        // output 0-1 to photo 0-1: x column, y column, origin
    float lean[2];       // perspective: all that divided by 1 + lean[0] * x + lean[1] * y
    float v[79];         // the settings in edit.blood's order, over 100 except exposure and hues
    float look_amount;
    uint32_t look;       // 0 for none
    uint32_t mended;     // 1: with the patches of sl_image_mend
    uint32_t mask_n, mask_shown;  // mask_shown: 1 and up for the one whose area is asked for, 0 for none
    sl_mask masks[SL_MASKS];
} sl_recipe;
typedef struct { uint32_t x, y, w, h; } sl_part;

uint32_t sl_image_put(const uint8_t *rgba, uint64_t len, uint32_t w, uint32_t h);  // sRGB, upright
// A photo file, for tests: as sl_photo_open loads it, or with plain as an ordinary program shows it. 0 when it can't be read.
uint32_t sl_image_file(const uint8_t *path, uint64_t len, uint32_t edge, uint32_t plain);
void     sl_image_drop(uint32_t image);
uint32_t sl_image_hdr(uint32_t image);  // 1 when it has something brighter than white
// Draws the light the picture has above white and lays it over the window, for screens that can show it: w, h and part as
// for sl_render_surface, and the place in points from the top left. room: of sl_glow_room, stops above white the screen has
// now, 0 for none; SL_EV_SCREEN says it may have changed. 0: nothing was drawn, try again.
uint32_t sl_glow(uint64_t host, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                 uint32_t w, uint32_t h, const sl_part *part, float room, float left, float top, float wide, float high);
void     sl_glow_off(void);
float    sl_glow_room(uint64_t host);
// dims 3: n*n*n rows of red, green, blue with red changing fastest. dims 1: n rows, a curve per
// channel. dims SL_FILM: a film, as src/films.blood makes it. range: 3 minimums, 3 maximums.
enum { SL_FILM = 4 };
uint32_t sl_look_put(const float *rgb, uint64_t len, uint32_t dims, uint32_t n, const float *range, uint64_t range_len);
void     sl_look_drop(uint32_t look);
// Depth light, fog, lamp and rays (settings 44 to 47, 50, 52, 58 and 60) need a map of how near things are. Asks for one, which is made on
// another thread, ending with SL_EV_DEPTH; until then renders leave them out. soon 1: for
// the photo on screen; 0: for thumbnails. Exports make their own.
enum { SL_DEPTH_NONE = 0, SL_DEPTH_COMING = 1, SL_DEPTH_READY = 2, SL_DEPTH_FIRST = 3 };  // NONE: can't be made
uint32_t sl_depth_want(uint32_t image, uint32_t soon);      // FIRST: coming, but macOS has to get the model ready
// Where the photo's own light is, 0-1 across and down; 0 until its depth map is there.
uint32_t sl_light(uint32_t image, float *out, uint64_t cap);
// Lays patches over a photo, in this order; the same ones again cost nothing. keep 1: it can still be
// drawn without them, and get others later, which takes twice the memory.
uint32_t sl_image_mend(uint32_t image, const uint32_t *patches, uint64_t n, uint32_t keep);
uint32_t sl_patch_put(const uint8_t *data, uint64_t len);    // from sl_repair_take; 0 when it is damaged
// Makes what was painted for a mask, for drawing masks that name it; the same again costs nothing. line: for each spot x and y on
// the photo (0-1), the radius (1 is the long edge), and 0 when a stroke starts there or 1 when it goes on, plus 2 to erase.
// feather: 0-1, how much of the radius is soft. A photo keeps the last SL_BRUSHES.
enum { SL_BRUSHES = 24 };
uint32_t sl_image_brush(uint32_t image, uint32_t name, uint32_t name2, const float *line, uint64_t len, float feather);
// Draws one part of a w by h picture into out as RGBA; 1 when it worked. curve: 1024 steps each for red, green and blue.
uint32_t sl_render_pixels(uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                          uint32_t w, uint32_t h, const sl_part *part, uint8_t *out, uint64_t cap);
// What masks go by, in the place of the picture: where the shown one acts, white on black; how far off everything is, black for
// the nearest; or the photo's colors before any editing. 0 when that takes a depth map that isn't there.
enum { SL_MASK_AREA = 0, SL_MASK_DISTANCE = 1, SL_MASK_COLOR = 2 };
uint32_t sl_mask_pixels(uint32_t image, const sl_recipe *r, uint32_t w, uint32_t h, const sl_part *part, uint32_t what, uint8_t *out, uint64_t cap);
// The same into a surface the window can show: an IOSurfaceRef that stays valid until two renders
// later in the same slot, or 0 when it failed or the window still uses all of them. slot: 0 or 1.
// marks 1: with what is clipped in flat red and blue; 2: with what is outside the shown mask in gray. Nothing else can draw
// those, so they stay in the window.
uint64_t sl_render_surface(uint32_t slot, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                           uint32_t w, uint32_t h, const sl_part *part, uint32_t marks);
// The first screen's eclipse, the same way. turn: 0-1, how far around its light is.
uint64_t sl_eclipse(uint32_t w, uint32_t h, float turn);
void     sl_surface_drop(uint32_t slot);   // frees a slot's surfaces; the eclipse has slot 2
double   sl_render_ms(void);   // time the last render took on the graphics chip

// ---- removing things (repair.m) ----
// spots: x and y in the photo (0-1), the brush's radius (1 is the long edge), and 1 when the line goes on
// from the spot before, 0 when a new one starts. fill 1: also what a line goes around. The photo is
// taken as last mended. ask: any number, which comes back with SL_EV_REPAIR.
void     sl_repair(uint32_t image, const float *spots, uint64_t len, uint32_t fill, uint32_t ask);
uint64_t sl_repair_take(uint32_t ask, float *at, uint64_t at_len, uint8_t *out, uint64_t cap);  // at: x, y, w, h, 0-1
void     sl_repair_warm(void);  // gets the model ready, which takes seconds
void     sl_repair_rest(void);  // lets go of it, hundreds of megabytes

// The thorough way (fill.m): the same, by a model that makes up what isn't there. seed: another one, another
// result. It takes many seconds, with SL_EV_REPAIRING after each step.
void     sl_fill(uint32_t image, const float *spots, uint64_t len, uint32_t fill, uint32_t seed, uint32_t ask);
uint32_t sl_fill_there(void);   // 1 when its model is on this Mac, and enough memory
void     sl_fill_warm(void);
void     sl_fill_stop(void);    // at once: gives up what it is doing, and frees many gigabytes

// ---- export ----
// One photo at a time: open it, then save it when it is ready. Files are only ever added.

enum { SL_JPEG = 0, SL_PNG = 1, SL_WEBP = 2, SL_JXL = 3, SL_HEIF = 4, SL_TIFF = 5, SL_FORMATS = 6,
       SL_PROOF_DRAWN = 16, SL_PROOF_DONE = 17, SL_PROOF_FAILED = 18,
       SL_PROOF_COLOR = 19 /* and the four after it */, SL_PROOF_MARK = 24, SL_PROOF_NO_MARK = 25 };
enum { SL_MARK_GONE = 1, SL_MARK_LARGE = 2, SL_MARK_BROKEN = 3, SL_MARK_BLANK = 4 };  // what is wrong with a watermark's picture, or nothing of it can be seen
// quality: 0-1, not for PNG and TIFF. lossless: only for WebP and JPEG XL.
typedef struct { uint32_t kind, lossless; float quality; uint32_t hdr; } sl_format;  // hdr 1: with what is brighter than white, in a JPEG

// Loads the original at full size, from iCloud if need be, and returns a number for this export.
// The size comes as width, plus height * 2^16, plus 2^32 when it was too large and got smaller.
// awake 1: keeps the Mac from sleeping until sl_export_stop.
uint32_t sl_export_open(uint32_t key, uint32_t awake);
// The same for a file, for tests, as if Photos said it was taken there (1/100,000 degree).
uint32_t sl_export_file(const uint8_t *path, uint64_t len, int32_t lat, int32_t lon);
// What is put around and on a picture, all in pixels; w is 0 for nothing. src/frames.blood says what each is. The text that
// goes with it is the watermark's, or the path of its picture.
typedef struct { uint32_t w, h, x, y, ink, rgb, mark, black, strength, edge, room_w, room_h; float tall, across, down; } sl_finish;
// Draws the image as w by h pixels and saves it as "stem.jpg" in dir, with the ending of its format, or
// "stem 2.jpg" and so on when that exists. Takes the image. The file says when the photo was taken, the copyright unless
// that is "", and with place 1 where it was taken.
void     sl_export_save(uint32_t run, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                        uint32_t w, uint32_t h, const uint8_t *dir, uint64_t dir_len, const uint8_t *stem, uint64_t stem_len,
                        const sl_format *format, const sl_finish *how, const uint8_t *text, uint64_t text_len,
                        const uint8_t *copyright, uint64_t copyright_len, uint32_t place);
// Makes the files without saving them, and leaves the image alone. They don't have the copyright and place: it's a few
// bytes, and needn't be made again while the user types. In SL_EV_PROOF, what is SL_PROOF_DRAWN with the
// picture as drawn, and its size as width plus height * 2^16; then the format, with the bytes of its file, 0 when it
// couldn't be made; the first is the one asked for, and has the file as it looks when opened. Then SL_PROOF_DONE.
// Before all that SL_PROOF_COLOR and on with the photo's colors, and SL_PROOF_MARK with the watermark's size in the same way,
// or SL_PROOF_NO_MARK with one of SL_MARK_*: the picture is then shown without it, but a file isn't saved.
// A new call takes the place of the last one, whose events may still come.
void     sl_export_try(uint32_t run, uint32_t turn, uint32_t image, const sl_recipe *r, const float *curve, uint64_t curve_len,
                       uint32_t w, uint32_t h, const sl_format *format, const sl_finish *how, const uint8_t *text, uint64_t text_len);
uint64_t sl_export_path(uint8_t *out, uint64_t cap);        // the file saved last
// Call when all are done, or to give up. wait 1: returns once no file is half written.
void     sl_export_stop(uint32_t wait);

// ---- dropped files ----
void     sl_drops_allow(uint64_t host, uint32_t on);         // Blood's window, or 0 when there is none yet
uint32_t sl_file_next(uint8_t *out, uint64_t cap, uint64_t *len);  // 1 per path

uint32_t sl_file_kind(const uint8_t *path, uint64_t len);  // 1 a photo by its name, 2 a video, 3 a folder, 0 anything else
// Copies a file into Apple Photos; the file stays where it is. Only for photos the user drops on the
// window. One after another; each is answered with SL_EV_ADDED. With the developer library it only
// joins that.
void     sl_add_photo(const uint8_t *path, uint64_t len, uint64_t ix);

// ---- cameras and cards (camera.m) ----
enum { SL_CAMERA_READING = 0, SL_CAMERA_READY = 1, SL_CAMERA_SHUT = 2, SL_CAMERA_FAILED = 3 };  // SHUT: a phone that has to be unlocked
#define SL_SHOT_KEY 0x30000000u   // photos on cameras have keys above this and below the next, and sl_thumb_request takes them
#define SL_SHOT_END 0x40000000u
// videos: how many are on it that belong to no photo. ejectable: sl_camera_eject works.
typedef struct { uint32_t id, state, percent, locked, shots, videos, ejectable; } sl_camera;
// known: imported before, or in the library. stays: can't be deleted. day: since 1970, 0 if unknown.
typedef struct { uint32_t key, w, h, known, stays; int32_t day; } sl_shot;
void     sl_camera_start(void);   // looks for cameras; again when the library changed
void     sl_camera_before(const uint8_t *seen, uint64_t len);  // sl_shot_text 1 of what was imported in an earlier run
uint32_t sl_camera_get(uint32_t ix, sl_camera *out);           // 1 while there is one
uint64_t sl_camera_text(uint32_t id, uint32_t which, uint8_t *out, uint64_t cap);  // 0 its name, 1 what it is known by next time
uint64_t sl_camera_shots(uint32_t id, sl_shot *out, uint64_t cap);                 // newest first
uint64_t sl_shot_text(uint32_t key, uint32_t which, uint8_t *out, uint64_t cap);   // 0 filename, 1 what it is remembered by
// Copies one photo into Apple Photos, only when the user imports from the camera. Ends with SL_EV_TAKEN.
// The next one after that.
void     sl_camera_take(uint32_t key);
void     sl_camera_stop(void);
// Deletes photos from the camera, only after the user was asked. Leaves out any that sl_camera_take didn't
// import in this run, or that isn't in the library now. Ends with SL_EV_WIPED.
void     sl_camera_delete(uint32_t id, const uint32_t *keys, uint64_t n);
void     sl_camera_eject(uint32_t id);

uint64_t sl_app_path(uint8_t *out, uint64_t cap);   // where Phos.app is
void     sl_copy_text(const uint8_t *text, uint64_t len);  // to the clipboard
uint32_t sl_reduce_motion(void);  // 1 when the user asked macOS for less motion

// ---- newer versions (update.m) ----
enum { SL_UP_NEVER = 0, SL_UP_CAN = 1, SL_UP_NOT_HERE = 2 };   // NOT_HERE: not from the folder it is in
enum { SL_UP_INFO = 1, SL_UP_NO_INFO = 2, SL_UP_GETTING = 3, SL_UP_CHECKING = 4, SL_UP_READY = 5, SL_UP_NOT_GOT = 6, SL_UP_BAD = 7, SL_UP_NO_SPACE = 8 };
uint32_t sl_update_can(void);    // NEVER in a copy that scripts/package.sh didn't make
uint64_t sl_update_text(uint32_t which, uint8_t *out, uint64_t cap);  // 0 this version, 1 its models, 2 the newest release's update.json, 3 the version of macOS
void     sl_update_look(void);   // ends with SL_UP_INFO or SL_UP_NO_INFO
// Downloads one file of a release and makes a whole app of it, signed by who signed this one.
void     sl_update_get(const uint8_t *version, uint64_t version_len, const uint8_t *file, uint64_t file_len, uint64_t bytes);
void     sl_update_stop(void);   // gives that up, and removes what it left
// After SL_UP_READY: 1 when the new app is where this one was. It opens once this one has quit.
uint32_t sl_update_swap(void);

// ---- the menu bar ----
// Adds Phos's items to Blood's menus on the first call. Items are numbered as in
// State.menu_msg; bit n of on enables item n, and of marks gives it a check mark.
void     sl_menu_bar(uint64_t on, uint64_t marks);

// ---- developer options ----
// -stock FILE [-stock-count N] shows stock pictures instead of Photos; -snapshot PNG saves the
// window, and only works with -stock.
uint64_t sl_dev_text(uint32_t which, uint8_t *out, uint64_t cap);  // 0 snapshot path, 1 scene, 2 database
uint32_t sl_old_open(void);   // 1 while Safelight is open, as Phos was called before
uint32_t sl_is_stock(void);
void     sl_log(const uint8_t *line, uint64_t len);
