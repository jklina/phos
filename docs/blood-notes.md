# Notes on Blood

Researched on 29 December 2026 by reading the docs and source of **v0.0.26** at https://github.com/anomalyco/blood. **Nothing here has been compiled or run.** Items marked *general knowledge* are about macOS, not from Blood's docs; check them against Apple's documentation.

## The state of the language

- Pre-alpha, with releases nearly every day and no backward compatibility before 1.0.
- Its ownership checker has known gaps, and native code isn't sandboxed. Don't assume compiled code is memory-safe.
- MIT licensed. The project doesn't accept outside pull requests.
- Upgrade with `blood rewrite --to X.Y.Z`, which previews; add `--apply` to change files.

## Install

Ask the user first. Download, read, then run:

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
less install.sh
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"
```

`HEAD` installs the newest release. Pin with `blood toolchain use 0.0.26`, or `toolchain: "0.0.26"` in `package.blood`. If a newer version is clearly better for the experiments, say so and pin that instead.

Commands: `blood new`, `check`, `test`, `run`, `build app.main -o out`, `lint --fix`, `guide [topic]`, `show`, `pkg add`, `lsp`. No formatter was found. The repository's `skills/blood/SKILL.md` is written for coding agents; read it.

## Interface

- `ui` draws native windows, with a Metal backend on macOS. `ui.app` runs the window; `ui.kit` has sliders, selects, segmented controls, dialogs, menus, toasts and tooltips. `ui.desktop` has file dialogs.
- `v.list` is a virtual list. The photo grid can be a virtual list of justified rows.
- `v.canvas` draws at most 256 strokes and 128 triangles. That's tight for the histogram: use `v.tris`, or draw it into an image.
- `v.key` matches modifiers exactly.
- Tests can run without a window: `ui.Window.headless(.Dark)`, `ui.FakeShell`.
- Dependency entries: `ui` needs `allow_ffi: true, allow_callbacks: ["blood_ui_live_relayout_cb"]`; `ui.app` needs `allow_ffi: true`.

### Showing the edited photo

Blood can display a texture made outside it, which is how the live preview should work:

- `Window.bind_external(slot, source, object, premultiplied)` in `pkg/ui/window/shell.blood` binds a native object. `source` is `MetalTexture`, `PixelBuffer` or `Surface`. It needs `ui.MacUnsafeHost` and counts as unsafe.
- Show it with `v.image(key, size, ui.ImageId.external(slot))`. Check `sh.has_cap(ui.CAP_EXTERNAL_TEX)` first.
- A `MetalTexture` must come from the same Metal device as Blood's window and allow shader reads. A `Surface` (IOSurface) avoids that condition, so try it first.
- Blood keeps its own reference to the object until it's replaced or cleared. Rotate between two or three surfaces so you never draw into the one on screen.
- Surfaces are read as sRGB-encoded unless flagged linear. Check that mid gray looks right.
- `Window.upload_external` copies plain pixels instead. It's the simple fallback, up to 16,384 px a side, and `pkg/ui/examples/smoke.blood` shows it working.

Not found: an example that binds a native object, or how many external slots exist (`UI_MAX_EXTERNAL`). Look both up.

### The 256-image limit

`upload_image` has 256 slots for the whole window. A large window at the smallest thumbnail size, plus a filmstrip, gets close. Recycle slots for off-screen thumbnails from the start, and consider drawing a whole grid row into one image.

## Calling Mac frameworks

No example using PhotoKit, Core Image or ImageIO was found in Blood's repository. Two routes exist:

1. **Objective-C file with C functions (recommended).** Blood's own `ui` package works this way. List the `.m` file under `c_sources` and the frameworks under `frameworks` in the manifest's `Ffi.macos` `Link`, use `-fobjc-arc`, and declare the functions in an `extern service`. Every symbol must be listed in `ffi`. See `pkg/ui/package.blood`.
2. **`pkg/objc`**, calling classes and selectors directly from Blood, with blocks and main-thread dispatch. The docs disagree on whether apps outside Blood's repository can depend on it. PhotoKit is heavy on blocks and background threads, which is easier to get right in Objective-C.

Suggested interface: plain C types, integer handles, no Objective-C objects crossing over. Results arriving on other threads go into a queue the Blood side drains; wake the window with its event-posting function rather than calling Blood from another thread.

```c
void     sl_photos_request_access(void);          // result arrives as an event
uint64_t sl_photos_fetch(uint32_t kind, ...);     // assets, albums, album members
uint64_t sl_image_request(const char *asset_id, uint32_t long_edge, uint32_t flags);
void     sl_image_cancel(uint64_t request);
uint64_t sl_render(uint64_t image, const sl_edit *edit, uint32_t w, uint32_t h);
bool     sl_next_event(sl_event *out);
int      sl_export(uint64_t image, const sl_edit *edit, const char *path, ...);
```

## Photos (*general knowledge*)

- Ask for access with `requestAuthorizationForAccessLevel:` using read-write. There is no read-only level, so "never write" is our rule to keep: never call `performChanges`.
- Handle every status: not determined, authorized, limited, denied, restricted.
- Thumbnails: `PHCachingImageManager`. Full image: `requestImageDataAndOrientationForAsset:`. Both can call back more than once, first with a low-quality version.
- iCloud-only photos fail unless network access is allowed in the request options. Allow it when the user opens or exports a photo, with progress. Don't pull originals for the whole library.
- Changes while running: `PHPhotoLibraryChangeObserver`.
- `localIdentifier` is the key to store. It is specific to this Mac's library.
- **There is no public photo title.** The mockup shows names like "Waves on the rocks"; the real app should use the original filename (`PHAssetResource.originalFilename`). Reading it for a whole library is slow, so load it lazily and cache it.
- **Place names aren't directly available**, only coordinates. Turning them into names normally sends locations to Apple, so ask first. Until then, hide the Place row and leave places out of search.

## Images

- `pkg/image` reads JPEG, PNG, WebP and TIFF but not HEIC or RAW, and does nothing with rotation tags or color profiles. Most iPhone photos are HEIC, so decode with ImageIO or PhotoKit.
- Apply orientation and convert to sRGB on decode. Wide-gamut (Display P3) editing would be a later improvement; the formulas were tuned for sRGB.

## App bundle (*general knowledge*)

No tool for making a Mac app bundle was found in Blood, so write a script: `Safelight.app/Contents/{MacOS,Resources,Info.plist}`.

- `Info.plist` needs `NSPhotoLibraryUsageDescription`; without it macOS stops the app when it asks. Suggested text: "Safelight needs access to show and edit your photos." Also set a stable `CFBundleIdentifier`, `LSMinimumSystemVersion` 15.0 and `NSHighResolutionCapable`.
- Sign with the same certificate every time. With ad-hoc signing each build looks like a new app, and macOS may ask for permission again.
- Start it with `open Safelight.app`. Running the binary from a terminal can make macOS attribute the request to the terminal.
- `tccutil reset Photos <bundle id>` resets the prompt for testing. Always include the bundle id; without it, every app on the Mac is reset.

## Storage

`sql.sqlite` and `bsqlite`, a SQLite written in Blood, are both available. Prefer whichever is documented as stable at the pinned version. Foreign keys are off by default in `bsqlite`. Keep the database in `~/Library/Application Support/Safelight/`.

## Still unknown

1. Whether PhotoKit works from a Blood-built app at all.
2. Whether binding a surface every frame is smooth, and the cost of it.
3. Whether the permission prompt behaves in a hand-made bundle.
4. How well `ui` handles dropped files (it has a `FileDrop` capability on some platforms), sliders with typed values, and a crop overlay above an external image.
