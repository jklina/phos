# Phos: start here

Phos is a Mac desktop app that opens the user's Apple Photos library and works like a small Lightroom: browse, rate and organize photos, adjust them, apply presets, export copies. It is written in **Blood**, Anomaly's pre-alpha systems language. It was called Safelight until 31 December 2026. `settle_in` in `src/main.blood` moves what an old copy left in `~/Library/Application Support/Safelight` to `Phos` there; the user's edits are in it.

The app is built and in use. What it does is in the code and its tests; progress is in the git history. There is no plan or product spec to keep up to date.

## Files

| Path | What it is | Read it |
|---|---|---|
| `README.md`, `site/` | For people who find the project on GitHub, and the website, a plain page that `.github/workflows/pages.yml` puts on GitHub Pages. Their pictures show stock photos only | When a feature people see changes |
| `docs/notes.md` | Known gaps, decisions and defaults | First |
| `docs/blood-notes.md` | Installing Blood, its limits met so far, and the native-code approach | Before writing Blood or native code |
| `docs/design.md` | Colors, sizes, type | Before building any screen |
| `docs/screens/` | A picture of each screen, 1 pixel = 1 point | Next to `design.md` |
| `docs/image-pipeline.md` | Adjustment order and formulas, edit format, presets | Before changing the image engine |
| `docs/import.md` | `.cube` and Lightroom `.xmp` rules | Before changing imports |
| `fixtures/` | Sample files and expected results; see its README | With either of those |
| `native/search-model/` | The search model, not in git; `scripts/get-search-model.sh` gets it | When building on another Mac |
| `native/repair-model/` | The small model of the Repair tool (Quick), not in git; `scripts/get-repair-model.sh` gets it | When building on another Mac |
| `native/face-model/` | The model that tells people apart, not in git; `scripts/get-face-model.sh` gets it | When building on another Mac |
| `native/pet-model/`, `scripts/pet-model/` | The model that tells pets apart, in git, and how it was made: `get_cats.py`, `get_dogs.py`, `crop.m`, `train.py`, `convert.py`; `Pet-LICENSE.txt` has the sources | When changing how pets work |
| `native/places/`, `scripts/make-places.py` | The list of towns that events are named after, in git, and how it was made | When changing how places are named |
| `native/title/`, `scripts/build-title.sh` | A small Swift library that asks Apple's model on this Mac what an event's photos show; needs the macOS 27 SDK | When changing how events are named |
| `native/fill/`, `scripts/build-fill.sh`, `scripts/get-fill-model.sh` | `phos-fill`, a Swift program that runs the Repair tool's large model (Generate) with MLX. `run.sh` builds it; its 7.9 GB model goes to Phos's folder in Application Support with the last script, run once | When changing how Generate works, or building on another Mac |
| `native/ios/`, `src/ios.blood`, `src/touch.blood`, `src/touch_view.blood`, `scripts/run-ios.sh` | The iPhone and iPad app, begun 31 December 2026: the same code behind touch screens. The app around it and fingers are in `host.m`, what iOS lacks in `phos_ios.m`, the loop in `ios.blood`. It only reads the Photos library: what adds or deletes isn't compiled in. The script runs it in a simulator of its own named Phos; `-play` in `host.m` plays finger movements. `docs/notes.md` has what it leaves out | When working on the iOS app, and run it after changing `src/main.blood`, `src/app.blood` or `native/` |
| `codecs/` | The encoders of every export (JPEG, PNG, WebP, JPEG XL), in Blood, a package of their own. `src/encoding.blood` and `native/codecs.m` connect them to the app. `bench/check.py` opens odd pictures with macOS; `bench/run.py` compares with ImageIO, libwebp and libjxl, which the app used before and `bench/build-libraries.sh` builds (not in git). `docs/notes.md` has the results | When working on exports' speed, size or quality |
| `native/depth-model/` | The model behind depth light, fog, lamp and light rays, in git | When changing how depth works |
| `scripts/package.sh`, `native/share-note.txt`, `native/whats-new.txt` | Makes the three files of a release on GitHub, without Generate and not notarized; the note in it; and what the Updates dialog says is new | When making a release: add 1 to the last number of the version unless the user says otherwise (0.5.1, 0.5.2 …), and 1 to the build; raise both in `native/Info.plist` and the ones in `package.blood` and `src/helper.blood`, write `whats-new.txt`, tag it `v` and the version |
| `scripts/check-update.py` | Checks that the packaged app updates itself, and refuses what isn't ours | Before a release, and after changing `native/update.m` or `src/update.blood` |
| `scripts/check-mcp.py` | Checks AI access with the built app and stock photos; its first lines say how | After changing `src/ai.blood`, `src/link.blood` or `src/helper.blood` |
| `mockups/js/` | What is left of the clickable mockup the app was made from: its image math and its file import. The page itself is in the git history before 30 December 2026 | With `image-pipeline.md` or `import.md` |
| `mockups/assets/` | Stock photos, for trying things without the user's own, and `stock.tsv`, which lists them | When running with `-stock` |

If two sources disagree: the app and `docs/` win, except for image math, where `mockups/js/engine.js` wins.

## Rules

1. **Never change the Apple Photos library.** No edits, albums, favorites, deletions or metadata writes. Four exceptions, which the user asked for. On 29 December 2026: the user can move archived photos to Recently Deleted, through PhotoKit, with macOS asking each time. On 30 December 2026: photos the user drops on the window are added, through PhotoKit, as copies. On 31 December 2026: photos the user imports from a camera or card are added the same way, by themselves only for a camera they turned that on for. The same day: the user can delete an event with all its photos, archived or not, after a dialog that counts them; they move to Recently Deleted, through PhotoKit, with macOS asking each time. Nothing else may use these, AI access included. Never run them on the user's library to test them; with `-stock`, dropped and imported photos only join the stock ones, and deleted ones only leave them. **Photos on a camera** are deleted only when the user turned that on for it and says yes each time, and only those that were just imported and that PhotoKit finds in the library. Test with the pretend camera, `-stock … -camera 1`. Never open files inside the `.photoslibrary` package; go through PhotoKit. Phos's data lives in its own folder.
2. **Ask the user before** installing Blood or anything else, changing language or UI approach, sending any photo data or location off the Mac, or adding a dependency that isn't part of Blood or macOS.
3. **Don't guess Blood syntax or APIs.** It changes almost daily and won't match your training. Use `blood guide`, `blood show`, and the source at the pinned version. If something isn't there, say so.
4. **Pin the Blood version** (0.0.26 was the version researched). Upgrade only as its own step, never mixed with feature work.
5. **Keep native Mac code thin.** Objective-C handles PhotoKit, image decoding, Metal and file encoding behind a small C interface. State, edits, presets, import parsing, storage and screens are Blood.
6. **Treat `mockups/js/` as a reference, not source to translate.**
7. **Don't ship `mockups/assets`.** Those are stock photos for development only.
8. **Report honestly.** Say what you ran and what you didn't. Things only a person can do, such as clicking Allow on the Photos prompt, go to the user as a short request.

## Working loop

Blood's own guidance: `blood test` while working; before calling something finished, `blood check`, `blood lint` and `blood build`. Then launch the real app bundle and use the feature. A passing build is not proof that a screen works.

When a feature is finished, commit it and tell the user what they can now try.

## Setup

- Needs macOS 15 or later on Apple Silicon, with Xcode or its Command Line Tools 16.3 or later.
- Installing Blood: ask first. Details in `docs/blood-notes.md`.
- Commit locally. Nothing is pushed unless the user asks.
