# Notes

What the code and the git history don't show. Progress is in git.

## Known gaps

From Blood 0.0.26:
- VoiceOver calls sliders buttons. It reads their value, but its own adjust commands don't work; the arrow keys do.
- The focus ring is white and 1.5 points thick, not the design's 2-point accent ring.
- Reduce Motion is read when the app starts, not while it runs.

In Phos:
- The lamp and the shadows of light rays guess shapes from a rough map. Shadows can fall in the wrong place, and thumbnails of Portrait photos can differ slightly from Edit.
- Depth is an estimate. Glass, mirrors, and thin branches or hair against a bright sky can be lit wrongly at strong settings.
- Changing every photo of a large library at once freezes the window for 0.75 to 1.3 seconds.
- A lossy WebP can’t hold a file of about 16,383 × 16,383 pixels: what the format keeps about its blocks may take 512 KB at most. Those exports fail with a message. 12,000 × 12,000 worked. A long panorama in a square frame can get there.
- A JPEG that is cut off partway is exported with the missing part gray, without a message.
- Search by content guesses. It can miss things or show wrong matches, and reads text in photos poorly. A photo changed in Apple Photos isn't looked at again.
- People: about 1 face in 170 went to the wrong person in a test with public pictures, mostly of adults facing the camera. Expect more mistakes with children, relatives, and faces turned away. One person can also show up as two; giving both the same name joins them. Phos can't read the names given in Apple Photos.
- Pets: in a test with public pictures, naming 3 photos of a cat brought up 92% of its others, and 1 in 4 suggestions was wrong; for dogs 69% and 1 in 30. The photos of one animal were often taken on the same day, so expect less. Only cats and dogs are found. Animals found while suggestions are open are suggested after the next answer. Clear matches can be added without asking, once 5 are confirmed. Tried on animals the model was not trained on, with 40 strangers and a second pet, also the most alike one: 99% or more of what was added was right, and it added 60 to 80% of a cat's other photos and 20 to 50% of a dog's. A pet that shares the house with one that looks like it, not named yet, gets few or none: naming the other helps. For two pets that look too much alike it adds none. The animals trained on came from the same two collections, so other photos may do worse.
- Events: the numbers at the top of `src/events.blood` were checked with totals from one real library: halving or doubling them hardly changed how it was divided. Whether the events are the right ones was not checked. Two parties without a clear pause between them become one. A camera set to another time zone can make an event of its own. Scans with one wrong date all end up in one event.
- Places are towns only, no parks, beaches or venues, and come from a list inside the app. A place more than 100 km from any town has none.
- Names from what photos show need macOS 27 with Apple Intelligence on, and search to have looked at all photos. They take 1 to 3 seconds for each event, in the background. Of 18 groups of stock photos, 11 or so got a fitting one and the others kept place and date.
- Phos albums can't be renamed or deleted. Undo removes an album an AI app made.
- Edits can't be moved to another Mac, and there is no backup besides that of the Mac itself.
- Similar shots and accidental screenshots were set on made-up pictures, not real bursts or screenshots, and may need tuning. The numbers are in `src/twins.blood` and `src/sight.blood`.
- Two screenshots that differ in a few small letters, such as two receipts of the same layout, can count as copies under Duplicates.
- Photos shows apps only the chosen frame of a camera burst, so its other frames don't appear.
- Core ML sometimes throws "Failed to add operation to E5 stream" when the Mac is busy just after a build. The model then tries once more without the graphics chip. The cause wasn't found.
- Repair has two ways. Generate (FLUX.2 klein 4B) makes up what could be behind something, sharp and in place, but not what really was there. Now and then it adds something nobody asked for, such as a person or a flower pot, or leaves a scrap: Try again gives another result. It works at up to 1,024 pixels, so what it fills in is a little softer where the brushed part is larger than about 500 photo pixels. Quick (LaMa) takes under a second and is for dust, wires and small spots; larger things come out smeared.
- Generate takes about 25 seconds on an M5 Pro. Newer chips' matrix units matter: with them switched off, the same Mac took 53. No other Mac was tried. It uses up to 16 GB of memory while working, so it is only offered on Macs with 24 GB or more. Its program ends, and gives all memory back, on Cancel, on closing the tool or photo, and after 2 minutes without work.
- Generate's program was only run on macOS 27. On macOS 15 it would need `libswiftCompatibilitySpan.dylib` from Xcode next to it.
- Quick was tried on 11 full-size stock photos, at the 4,096 pixels Edit works with. The first one after opening the tool takes about a second longer.
- Other models were tried on the same photos in December 2026. MI-GAN (small) was worse than LaMa. Stable Diffusion XL took about 15 seconds and now and then put the thing back; RORem smeared. FLUX.2 klein at 1,536 pixels, or with a second pass at full size, drifted out of line with the photo.
- Changing a photo in Apple Photos after repairing it in Phos leaves the patches where they were.
- Dropping a photo that is already in the library adds it again; Duplicates finds it. A Live Photo's video isn't added with it. Photos dragged straight out of an app that has no file for them yet, such as some browsers, can't be dropped.
- Photos of shared albums show in their album only, and wherever the user puts them. They aren't archived, deleted, compared, looked at for search, or given to AI apps. Videos in them don't show, and a thumbnail that isn't on this Mac stays empty, as browsing never downloads.
- Apps can't add to iCloud shared albums. Asked on macOS 27 on 30 December 2026 (`canPerformEditOperation`), Photos said no for shared albums and yes for normal ones.
- Cameras: videos on them aren't shown or imported. A photo counts as imported before when Phos took one with its name and size, or the library has one with its name and time; whole quarters of an hour don't count, as cameras don't know time zones. So a photo renamed in Photos can show as new. Another app that uses the camera, such as Image Capture, can keep Phos from opening it. Phos can only import by itself while it is open.
- Tried once, on 31 December 2026: importing from a real card and deleting there.
- Never tried: ejecting a real card, a phone, a locked card, deleting archived photos or an event for real, adding dropped photos to a real library, photos that are only in iCloud, and a Mac that is really hot.

The model that removes things, LaMa, is under the Apache License 2.0 (`native/Repair-LICENSE.txt`), which allows any use.

The large one, FLUX.2 klein 4B by Black Forest Labs, is also under the Apache License 2.0; the license lies next to the model. `phos-fill` is built from flux-2-swift-mlx (MIT), Apple's MLX (MIT) and what they need; `scripts/build-fill.sh` collects all their licenses into the app (`Fill-LICENSES.txt`).

The search model's license (`native/Search-LICENSE.txt`) allows using and passing on this version. Apple's newer ones are for research only.

The model that tells people apart, AuraFace by fal, is under the Apache License 2.0 (`native/Face-LICENSE.txt`).

## Decisions

- Events are worked out again at each launch and whenever the library changes. Only what the user corrected is saved: lines before a photo, and holds from one photo to another, with a name. So corrections last when photos are added, and an event the user touched is never divided by itself.
- A pause between photos ends an event when it is much longer than those around it, as in Microsoft's PhotoTOC, but 8 hours always do: otherwise a photo every few hours would never end one. Days in a row more than 80 km from home are one trip. Home is where photos were taken in many different weeks, and there can be several. Fewer than 8 photos near home gather by month under "Everyday": on the Events page a thin row below that month's events, not counted as one.
- An event the user makes has exactly the photos they picked, whatever was taken in between. Those are saved one by one and left out before the others are divided, so the rest closes up around them; an event they came from is held together and keeps its name. Where home is still counts all photos. "Put photos back" ends such an event.
- Deleting an event takes every photo in it, also archived ones and those a filter hides; the dialog says how many. Videos, screenshots and photos of shared albums are in no event and stay. If the event changes while the dialog is open, nothing is deleted. The user's name for it and their lines stay saved but do nothing without its photos, so recovering them in Photos brings the event back as it was.
- Two models find an event's name. Apple's, on this Mac, looks at up to four of its photos and suggests one; the search model then checks that it fits all of them, or it isn't used. Apple's model on its servers is never asked. Events are named one at a time: four at once were only about 1.35 times as fast in Phos. A name has to fit clearly better than it fits the whole library, or very well: with a fixed limit alone, names for common things were turned down. On a sample from a real library that keeps over half of the names instead of a third, and 1 in 15 taken from another event would pass.
- People with a name who are in a third of an event's photos, and in 3 at least, join its name: "Birthday party with Anna", or "Anna and Ben in Lisbon" when there is none, or it only says "woman" or "family". It follows when someone is named, renamed or hidden. Apple's model isn't told who they are.
- Locations stay on the Mac: a geocoding service would name places more finely, but get their coordinates. AI apps don't see events.
- Only the packaged app updates itself. One built from source has another signature and more in it, such as Generate. A new version has to be signed by the same team; its certificate may be another one. When the models are the same, the download leaves them out and they are copied from the installed app; the signature then shows whether that fits.
- Pets are named by hand and suggested: telling them apart is much less sure than people. The user can have clear matches added for a pet. Those are marked, aren't saved, and never count as examples, so one mistake doesn't lead to more.
- Avito's pet model (DINOv2-small, 1.9 million photos) was tried in December 2026. At 99% right it added far fewer photos than ours, 43% against 73% for cats and 4% against 52% for dogs, and part of what it was trained on is for research only.
- The prompt that connects an AI app names no app or model, as every app adds MCP servers its own way.
- Faces and the names of people and pets stay in Phos's own data. AI apps get neither, and can't search by them.
- Repairs belong to one photo, like its crop: copying, pasting and presets leave them out, and an AI app can't add or remove them.
- Masks (local adjustments) belong to one photo too: plain pasting and presets leave them out. In Paste some edits they are a group that isn't ticked until the user ticks it, and then replace the photo's masks. Reset takes them away with everything else. AI apps see their names, can't change them, and their reset keeps them.
- There are at most 8 masks on a photo, each with six sliders. Color and brightness masks go by the unedited photo, in pieces of about 1/1,300 of its length, so fine hair or twigs against the sky keep a soft edge. Brush masks are 1,280 pixels long, so a hard edge is a few pixels wide in a large photo. One has room for 4,000 spots, some hundred long strokes; going over a place again doesn't add to it, and it can't be painted by keyboard. Distance in masks is as rough as the depth map.
- What looks at where a mask acts switches off the HDR layer and the marks for clipping.
- Presets as files: a LUT goes along, an imported film is only named, since Phos doesn't keep the credit its license may ask for, and a film in the app goes by its id. Imported ones always land in Imported presets or Looks, also the user's own coming back. `docs/import.md` has the format.
- Paste some edits (⇧⌘V) goes by group; `setting_group` in `src/paste.blood` says which setting is in which, and tests fail for a setting or a part of `Edit` that has none. A crop is pasted as fractions of the photo, so a square one isn't square on a photo of another shape. What isn't ticked is saved, so a group that comes later starts ticked.
- For the user's own Mac. No App Store, accounts, sync or cloud.
- Originals and Photos data are never modified, except that the user can move archived photos, or all photos of an event, to Recently Deleted, and add photos by dropping them on the window or importing them from a camera.
- Albums have a page of covers instead of a line each in the sidebar; the user can pin some there. The preference `pins` keeps the number of a Phos album, and what Photos calls one of its own.
- The Events page has a heading for each month, by the first day of an event. Its right edge follows the page, not the calendar: a year with more events gets more room, so dragging never runs ahead of the photos. On a page of up to 6 windows the plain scroll bar stays. The preview's photos are loaded once the pointer waits for a moment, or passing over the years would ask for all of them.
- "Last import" has what Phos added the last time, from a camera or dropped on the window; the preference `latest` keeps their ids. What Photos itself or iCloud adds isn't in it.
- A camera's photos are copied one at a time to a temporary folder, checked against the size the camera gave, added, and removed from there. A RAW file and its JPEG become one photo. `sl_camera_delete` checks everything again itself: imported in this run, not protected or part of a video, and found in the library that moment. AI apps don't see cameras.
- The export dialog really makes the files it shows. The chosen format is encoded and opened again, then the others are made for their sizes only. With the encoders in Blood the four in Blood take about 0.15 seconds together for a 17.6-megapixel photo. HEIF and TIFF come last, as they take longer. A file being made is never stopped halfway. Several photos are estimated from the one that is shown, by their pixels; the strip below chooses it.
- Frames and watermarks are part of an export, since 1 January 2027, never of a photo's edit, a preset or what AI apps see. They are kept in the preferences `export_frame`, `export_mark`, `export_mark_text` and `export_mark_file`. `src/frames.blood` works out the sizes and puts the pixels together after the photo is drawn and before it is encoded; `native/marks.m` only draws the text and reads the picture. With both off that step is left out, and files are the same byte for byte as before.
- The size in the dialog is the file's, with the frame, as a website's limit is about the file. The photo gets what is left: it is never cropped and never made larger. When a fixed shape makes all files alike, several photos share a width, otherwise a long edge as before. The frame's width is a percentage of the photo's shorter side, so it looks the same at every size. A frame's color can be one of five from the photo; each photo then has its own.
- A watermark of which nothing can be seen, such as a text of empty characters, stops the export like a picture that can't be read.
- The watermark lies on the photo, never on the frame, 3% of the shorter side from the edges, and is made smaller when it doesn't fit. Its picture comes from a file that could be anything: only a PNG, JPEG, HEIF, TIFF, WebP or GIF of at most 20 MB, 12,000 pixels a side and 50 megapixels is read, and only its path is saved. If it can't be read, the dialog says why and doesn't export, and a photo is never saved without the watermark that was asked for.
- In a JPEG with a gain map the frame and the watermark stay at normal brightness; only the photo shines.
- Exports are written by encoders of our own, in `codecs/`, since 31 December 2026. Before, ImageIO wrote JPEG and PNG, libwebp and libjxl the others; Blood's own image package can't write JPEG XL, and WebP only without a quality setting.
- HEIF and TIFF exports are written by ImageIO, since 1 January 2027. It is part of macOS, so that adds no dependency; HEIF needs an HEVC encoder, which the Mac has in hardware, and TIFF is for programs that want it, not for speed or size. TIFF is LZW: ImageIO's Deflate came out a quarter to twice as large. Both are 8-bit sRGB without a gain map, like PNG. ImageIO's quality isn't ours: HEIF at 90 can be larger than JPEG at 90.
- Files say when a photo was taken and nothing else, unless the user types a copyright (kept in the preference `export_copyright`) or ticks Include location. That tick is off again each time the dialog opens. The place is the one Photos has, never the one in the file, as the user may have corrected or removed it in Photos. The copyright is written as UTF-8 in the Exif tag, which macOS reads. The preview's files have neither, so sizes can be off by a few hundred bytes.
- Camera, lens and exposure in the info panel are read from the photo's file each time it's selected, after 0.15 seconds without moving on, and aren't saved. Nothing is downloaded for that: a photo that is only in iCloud says so. AI apps don't get them.
- A RAW photo is developed by macOS (`native/raw.m`), with what is brighter than white kept for Exposure and Highlights to bring back. Edits always start from the RAW file; there is no switch to the camera's own picture, as the user saw no use for it.
- PhotoKit gives a JPEG for a RAW photo unless asked for the original version, also when there is no JPEG next to it. Of a photo edited in Photos, Phos uses the picture Photos made, as only that has those edits. Also the JPEG, when its RAW file has another shape. The grid's RAW badge comes from Photos' own list and is on all of these.
- The original of a RAW photo is often only in iCloud, and large. Opening one in Edit downloads it, and so does exporting it, without edits too.
- The grid and the pictures AI apps see come from Photos, so a RAW photo can look a little different there than in Edit.
- HDR: photos with a gain map (phones), in PQ or HLG, and RAW files show what is brighter than white in Edit, on screens that can. Blood draws windows in normal brightness, so `native/hdr.m` lays a layer over the photo that only adds the light above white. The edited picture itself never changes, and settings, presets and looks work on that. The HDR setting, 100 unless changed, says how much is added; presets leave it alone.
- That layer lies over everything in the window, so it is off while cropping, repairing, comparing, choosing a spot, marking what is clipped, or with a dialog or menu open. The grid, Presets and the export preview show normal brightness.
- JPEG exports get a gain map of half the size (`codecs/src/gain.blood`), for ISO 21496-1 and Ultra HDR; other programs show the normal picture. Exports in other formats have none. macOS reads ours back with the brightness put in.
- What a repair takes out takes its light along, judged by how dark the patch is. In RAW photos the models see the bright end as it is shown, and the patch is stretched out again when it is laid on, so a mended burnt-out sky can still be darkened. Repairs of RAW photos made in 0.5.0 or older came from the JPEG in Photos, and their outlines may show now.
- Films (`docs/film.md`): the ones in the app are the files in `films/`, and people can import their own, which join them under Film stocks. The color films' data is CC BY-SA 4.0, which goes for anything made from it, so it stays in files of its own, with its license beside it in the app and its credit under the film's name in Edit. The code stays under the MIT license. Of spektrafilm's films only Portra 800 pushed by one and two stops are left out. They have no settings of their own yet but the amount; Exposure before them works like exposing the film more or less, with the print following.
- Bloom and Halation fall on the photo after its other settings and before the look, as light does before film. A film's own halation stays as it is, and the two add up: the film then also gives the setting's red light its own colors, so on black and white film it is gray. At 0 nothing about a film changes. Light above white counts for more than white, but by half its stops, or a sun in a RAW photo would flood it. The light above white itself doesn't spread on an HDR screen: the glow stays below white there too, and gain maps don't change.
- The glow is spread once for the whole picture, with the photo made 1,024 pixels long whatever is drawn, so parts of an export can't differ. That adds 2 ms to a 2,500-pixel picture and about 4 ms to one of 24 megapixels (M5 Pro). Lights smaller than about a thousandth of the photo glow less than they should.
- Out of scope for now: video, masks that find a person or the sky by themselves, lens corrections, Lightroom catalogs, controls only RAW files have (white balance in kelvin, their own noise reduction).

## Defaults the user can still change

Go ahead with the default if there's no answer, and mention it when it becomes visible.

| Question | Default |
|---|---|
| Start from the photo as edited in Photos, or the untouched original? | As edited in Photos |
| Can Photos albums be changed inside Phos? | No. They are shown as they are; Phos albums are separate and editable |
| Are favorites taken from Photos? | Yes, the first time a photo is seen. Later changes in either app stay separate |
| How large can an export be? | As large as the photo with its frame, never larger, and at most 16,384 pixels long, 16,383 for WebP |
| Where do exports go? | Ask with a save panel; remember the last folder |
| What happens to edits when a photo is deleted from Photos? | Kept, but hidden, in case it comes back |

## Export encoders in Blood (31 December 2026)

Measured with `codecs/bench/run.py` on an 18-core Mac against what the app used before: ImageIO for JPEG and PNG, libwebp, and libjxl at effort 7 (lossless: 4). 26 stock photos; times are for one sheet of them, 17.6 megapixels. Processor time is for a 23-megapixel one.

| | Before | Blood | Size at quality 90 | Size at the same PSNR | Processor time |
|---|---|---|---|---|---|
| JPEG | 62 ms | 4 ms | −25% | −19% | 0.09 → 0.09 s |
| PNG | 572 ms | 52 ms | −15% | | 0.81 → 1.14 s |
| WebP | 841 ms | 38 ms | +4% | −3% | 1.18 → 0.77 s |
| WebP, lossless | 3,060 ms | 114 ms | −14% | | 3.98 → 1.96 s |
| JPEG XL | 467 ms | 45 ms | −1% | −5% | 5.69 → 0.95 s |
| JPEG XL, lossless | 281 ms | 57 ms | −9% | | 5.04 → 1.06 s |

- The stock photos were JPEGs before, which flatters the sizes. On the same photos at half size, which nothing was tuned on, lossless files are 10% (PNG), 7% (WebP) and 4% (JPEG XL) smaller than before. Lossy ones at equal quality, by PSNR, SSIMULACRA 2 and Butteraugli: JPEG 23, 16 and 14%, WebP 4, 9 and 8%, JPEG XL 6, 8 and 8% smaller.
- Much of the speed comes from using all cores. PNG takes more processor time than ImageIO; `TRIES` in `png.blood` trades that for size. Photos are exported one at a time, so the cores are free.
- Weaker: smooth skies with fine grain lose the grain earlier in JPEG at quality 75 and below; JPEG XL at 75 has faint color patches there that only show with much more contrast. Lossless JPEG XL files open more slowly than libjxl's. Artificial smooth gradients are larger in lossless WebP than libwebp's.
- Only 8-bit sRGB without transparency.
- The encoders need more stack than the threads of dispatch queues have, so `native/codecs.m` gives each file a thread of its own.
