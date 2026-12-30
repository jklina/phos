# Safelight: start here

Safelight is a Mac desktop app that opens the user's Apple Photos library and works like a small Lightroom: browse, rate and organize photos, adjust them, apply presets, export copies. It is written in **Blood**, Anomaly's pre-alpha systems language. "Safelight" is a working name.

The design exists as a working HTML mockup. The app itself has not been started. No Blood code has been written, and Blood has not been installed or tried on this Mac.

## Files

| Path | What it is | Read it |
|---|---|---|
| `docs/build-plan.md` | Milestones, each with a "done when" list | First; work through it in order |
| `docs/blood-notes.md` | What is confirmed about Blood, what isn't, and the native-code approach | Before milestone 1 |
| `docs/product-spec.md` | What every screen does | Before building any screen |
| `docs/design.md` | Colors, sizes, type | Before building any screen |
| `docs/screens/` | A picture of each screen, 1 pixel = 1 point | Next to `design.md` |
| `docs/image-pipeline.md` | Adjustment order and formulas, edit format, presets | Milestone 4 |
| `docs/import.md` | `.cube` and Lightroom `.xmp` rules | Milestone 6 |
| `fixtures/` | Sample files and expected results; see its README | Milestones 4 and 6 |
| `native/search-model/` | The search model, not in git; `scripts/get-search-model.sh` gets it | When building on another Mac |
| `mockups/index.html` | The clickable mockup; opens in Safari, no server needed | Whenever behaviour is unclear |

If two sources disagree: the specs in `docs/` win over the mockup, except for image math, where `mockups/js/engine.js` wins.

## Rules

1. **Never change the Apple Photos library.** No edits, albums, favorites, deletions or metadata writes. One exception, which the user asked for on 29 December 2026: the user can move archived photos to Recently Deleted, through PhotoKit, with macOS asking each time. Nothing else may use it, AI access included. Never run it on the user's library to test it. Never open files inside the `.photoslibrary` package; go through PhotoKit. Safelight's data lives in its own folder.
2. **Do milestone 1 first and stop at its decision point.** Two things are unproven in Blood: reading Apple Photos, and showing a live-edited photo at full speed. Don't build screens before both work.
3. **Ask the user before** installing Blood or anything else, changing language or UI approach, sending any photo data or location off the Mac, or adding a dependency that isn't part of Blood or macOS.
4. **Don't guess Blood syntax or APIs.** It changes almost daily and won't match your training. Use `blood guide`, `blood show`, and the source at the pinned version. If something isn't there, say so.
5. **Pin the Blood version** (0.0.26 was the version researched). Upgrade only as its own step, never mixed with feature work.
6. **Keep native Mac code thin.** Objective-C handles PhotoKit, image decoding, Metal and file encoding behind a small C interface. State, edits, presets, import parsing, storage and screens are Blood.
7. **Treat the mockup as a reference, not source to translate.** It is a web page with fake data; see "What the mockup fakes" in the product spec.
8. **Don't ship `mockups/assets`.** Those are stock photos for the mockup only.
9. **Report honestly.** Say what you ran and what you didn't. Things only a person can do, such as clicking Allow on the Photos prompt, go to the user as a short request.

## Working loop

Blood's own guidance: `blood test` while working; before calling something finished, `blood check`, `blood lint` and `blood build`. Then launch the real app bundle and use the feature. A passing build is not proof that a screen works.

After each milestone, update the status table in `docs/build-plan.md` and tell the user what they can now try.

## Setup

- Needs macOS 15 or later on Apple Silicon, with Xcode or its Command Line Tools 16.3 or later. This Mac had Xcode installed when this was written.
- Installing Blood is part of milestone 0, after asking. Details in `docs/blood-notes.md`.
- This folder is not a git repository yet. Offer to create one before writing code.
