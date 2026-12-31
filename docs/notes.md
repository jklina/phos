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
- For the user's own Mac. No App Store, accounts, sync or cloud.
- Originals and Photos data are never modified, except that the user can move archived photos, or all photos of an event, to Recently Deleted, and add photos by dropping them on the window or importing them from a camera.
- Albums have a page of covers instead of a line each in the sidebar; the user can pin some there. The preference `pins` keeps the number of a Phos album, and what Photos calls one of its own.
- The Events page has a heading for each month, by the first day of an event. Its right edge follows the page, not the calendar: a year with more events gets more room, so dragging never runs ahead of the photos. On a page of up to 6 windows the plain scroll bar stays. The preview's photos are loaded once the pointer waits for a moment, or passing over the years would ask for all of them.
- "Last import" has what Phos added the last time, from a camera or dropped on the window; the preference `latest` keeps their ids. What Photos itself or iCloud adds isn't in it.
- A camera's photos are copied one at a time to a temporary folder, checked against the size the camera gave, added, and removed from there. A RAW file and its JPEG become one photo. `sl_camera_delete` checks everything again itself: imported in this run, not protected or part of a video, and found in the library that moment. AI apps don't see cameras.
- The export dialog really makes the files it shows. The chosen format is encoded and opened again, then the others are made for their sizes only. For a 22-megapixel photo that took about 5 seconds, 3.5 of them WebP. Several photos are estimated from the first one, by their pixels.
- Blood's own image package can't write JPEG XL, and writes WebP without a quality setting only. In a test with five stock photos its lossless WebP files were 2 to 51% larger than libwebp's, so libwebp does both.
- Out of scope for now: video, masks and local adjustments, lens corrections, Lightroom catalogs, camera RAW controls. A RAW photo can be shown and edited as the rendered image Photos supplies.

## Defaults the user can still change

Go ahead with the default if there's no answer, and mention it when it becomes visible.

| Question | Default |
|---|---|
| Start from the photo as edited in Photos, or the untouched original? | As edited in Photos |
| Can Photos albums be changed inside Phos? | No. They are shown as they are; Phos albums are separate and editable |
| Are favorites taken from Photos? | Yes, the first time a photo is seen. Later changes in either app stay separate |
| How large can an export be? | As large as the photo, never larger, and at most 16,384 pixels long, 16,383 for WebP |
| Where do exports go? | Ask with a save panel; remember the last folder |
| What happens to edits when a photo is deleted from Photos? | Kept, but hidden, in case it comes back |

## Trial: export encoders in Blood (31 December 2026)

`codecs/` has an encoder in Blood for every format the app exports. The app doesn't use them. Measured with `codecs/bench/run.py` on an 18-core Mac against what it does use: ImageIO for JPEG and PNG, libwebp, and libjxl at effort 7 (lossless: 4). 26 stock photos; times are for one sheet of them, 17.6 megapixels.

| | Now | Blood | Size at quality 90 | Size at the same PSNR |
|---|---|---|---|---|
| JPEG | 63 ms | 4 ms | −17% | −14% |
| PNG | 572 ms | 23 ms | −2% | |
| WebP | 839 ms | 67 ms | +1% | −3% |
| WebP, lossless | 3,065 ms | 162 ms | +4% | |
| JPEG XL | 470 ms | 46 ms | −3% | −1% |
| JPEG XL, lossless | 285 ms | 69 ms | −3% | |

- Much of the speed comes from using all cores. In processor time for one 23-megapixel export the gain is 1.2 to 1.6 times for JPEG, PNG and WebP, and 4 to 6 times for JPEG XL.
- The stock photos were JPEGs before, which flatters JPEG here: on photos without such traces it is 2 to 3% smaller, not 14 to 17%.
- Weaker: lossless WebP for smooth skies and dark photos (up to 23% larger, as there is no color cache), lossy JPEG XL for pages of text (about 9% larger at the same PSNR) and for hard, saturated patterns.
- Only 8-bit sRGB without transparency. There is no way to cancel yet, which the app's preview needs.
- Lossless files opened in macOS with every pixel the same. JPEG XL files also open in libjxl's own `djxl`.
