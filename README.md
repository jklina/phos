<p align="center"><img src="site/img/icon.png" width="128" alt="The Phos icon, an eclipse whose light splits into colors"></p>
<h1 align="center">Phos</h1>
<p align="center">Sort, search, rate and edit your Apple Photos library, all in one Mac app.<br>Crooked horizons welcome.</p>

![The Edit screen, with light rays falling over a mountain lake](site/img/edit.jpg)

Phos opens the Apple Photos library you already have and works like a small Lightroom. Your originals are never changed: edits, ratings, albums and names are kept by Phos. Everything runs on your Mac, with no account and no cloud.

It is written in [Blood](https://blood-lang.org), a pre-alpha language, with a thin layer of Objective-C and Metal for the Mac parts.

**[Download Phos for Mac](https://github.com/jklina/phos/releases/latest/download/Phos.zip)** · [Website](https://jklina.github.io/phos/) · [Documentation](https://jklina.github.io/phos/docs/)

> **Early days.** Phos is a young personal project, and building it needs one exact version of Blood.

## What it does

- **Organize.** Stars, picks and rejects, albums, tags, titles, and an archive for cleaning up.
- **Cameras.** Connect a camera or card to see what’s new on it, and import all of it or what you select. Phos can also import by itself, and delete photos from the camera once they are in your library, after asking.
- **Events.** Photos are grouped by when and where they were taken, and named after the place, the date and what they show. Rename, merge or divide them as you like, or pick photos and make your own.
- **Find.** Search by what is in a photo, such as "coffee". See people, pets, duplicates, similar shots and accidental screenshots together.
- **Edit.** Light, color, curves, color mixer, color grading, detail, grain, crop, straighten and perspective, with undo and before-and-after.
- **Masks.** Change only part of a photo: along a line, in an oval, where you brush, or by distance, color or brightness.
- **RAW files.** Edits start from what the sensor saw, so blown-out highlights can come back. They have a badge in the library.
- **HDR.** Photos from phones and RAW files show what is brighter than white, on screens that can. JPEG exports keep that, and look normal everywhere else.
- **Film.** Put a photo on one of 19 films, such as Portra 400, Velvia 100, Kodachrome 64, Vision3 500T and Tri-X 400, or on [a film of your own](docs/film.md). They aren’t filters: light falls on the film’s layers, they develop, and the negative is printed, with its grain and glow.
- **Edit with depth.** Phos makes a depth map of a photo, an estimate of how far away everything is. With it you can light the foreground and background separately, or add fog, low clouds, light rays or a lamp that fit the scene.
- **Repair.** Brush over something to remove it. *Quick* is for small spots. *Generate* makes up what could be behind larger things.
- **Presets.** 16 are built in, besides the films, and you can import Lightroom `.xmp` presets and `.cube` looks. Your own can be saved as files and shared.
- **Export.** JPEG, PNG, WebP, JPEG XL, HEIF or TIFF, one photo or many, with a copyright and the location if you want them in. Add a frame, also to make every photo square, and a text or logo as a watermark. See the file at 100% next to the photo, with its size, before you save it.
- **AI access.** A local MCP server, off until you turn it on, lets an AI app find, sort and edit photos.

| Library | Presets |
|---|---|
| ![The Library, a grid of photos](site/img/library.jpg) | ![The Presets screen, with a preview of each preset](site/img/presets.jpg) |

| Before | Low clouds at 50 |
|---|---|
| ![A mountain lake at sunrise](site/img/lake.jpg) | ![The same lake with clouds in the valley](site/img/lake-clouds.jpg) |

## Install it

You need a Mac with Apple silicon and macOS 15 or later. Phos isn't approved by Apple, which takes a paid membership, so macOS blocks it the first time:

1. Unzip [the download](https://github.com/jklina/phos/releases/latest/download/Phos.zip), and drag Phos into your Applications folder.
2. Open it. When macOS says it can't check the app, click **Done**.
3. Go to System Settings › Privacy & Security, scroll down to the message about Phos, and click **Open Anyway**.
4. Allow access to your photos when Phos asks.

After that, Phos tells you when there is a new version and updates itself with one click. The download has everything but *Generate* in Repair, which you get by building Phos yourself.

## Build it

You need:

- a Mac with Apple silicon and macOS 15 or later
- Xcode, or its Command Line Tools, 16.3 or later
- Blood 0.0.26
- about 550 MB of downloads for the models, and the source of two image libraries, fetched on the first build

**1. Install Blood** and switch to the version Phos uses. Newer ones may not build it.

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
less install.sh   # have a look before running it
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"
blood toolchain use 0.0.26
```

**2. Get Phos, build it and open it.**

```sh
git clone https://github.com/jklina/phos.git
cd phos
scripts/run.sh
```

The app ends up in `build/Phos.app`. The first time, macOS asks for access to your photos; choose **Allow Full Access**.

**Signing.** The script signs with the first code signing certificate it finds; Xcode makes a free one when you add your Apple Account. Without one, use `PHOS_SIGN_ID=- scripts/run.sh`. macOS may then ask for access to your photos again after every build.

**Generate (optional).** The large model for Repair needs a Mac with 24 GB of memory and one more download of about 8 GB: `scripts/get-fill-model.sh`.

### Try it without your own photos

```sh
scripts/run.sh -- -stock "$PWD/mockups/assets/stock.tsv"
```

### Test it

```sh
blood test --timeout=150
blood check
blood lint
python3 scripts/check-mcp.py   # AI access, with the built app
scripts/package.sh && python3 scripts/check-update.py   # updating itself, with the packaged app
```

## Privacy

- Photos, faces and names stay on your Mac. The models run there too.
- Phos changes your Apple Photos library in three cases only: photos you drop on the window are added, photos you import from a camera are added, and archived photos or whole events you delete go to Recently Deleted, with macOS asking first.
- Phos deletes photos from a camera only if you turn that on, asks each time, and leaves any that aren’t in your library.
- The downloaded app asks GitHub which version is the newest when it opens and once a day. That sends nothing about you or your photos, and you can turn it off under Phos › Check for Updates. A copy you built yourself never asks.
- AI access is off by default. If you connect an AI app that runs in the cloud, the photos it looks at are sent to the company behind it. AI apps can't see faces, or the names of people and pets.

## Finding your way around

| Path | What is there |
|---|---|
| `src/` | The app in Blood: state, screens, edits, storage, and the tests |
| `native/` | Objective-C and Metal: Photos access, the image engine, the models |
| `scripts/` | Building, packaging, fetching models, drawing the icon |
| `docs/` | [Design](docs/design.md), [image pipeline](docs/image-pipeline.md), [imports](docs/import.md), [known gaps and decisions](docs/notes.md), [notes on Blood](docs/blood-notes.md) |
| `site/` | The website |

Bug reports are welcome; please say which Mac and macOS version you have. Before changing code, read [AGENTS.md](AGENTS.md), which has the rules the project keeps. The first one is to never change someone's photo library.

## License

Phos is under the [MIT License](LICENSE). The models and the stock photos aren't part of that; they have their own licenses, listed below.

## Models and credits

| Used for | Model | License |
|---|---|---|
| Depth | Depth Anything V2 Small, converted by Apple | [Apache 2.0](native/depth-model/Depth-LICENSE.txt) |
| Search | MobileCLIP-S2 by Apple, word list from OpenAI's CLIP | [Apple's own terms, and MIT](native/Search-LICENSE.txt) |
| People | AuraFace by fal | [Apache 2.0](native/Face-LICENSE.txt) |
| Pets | DINOv2 Small by Meta, trained further for Phos | [Apache 2.0](native/pet-model/Pet-LICENSE.txt) |
| Films | The color ones, from [spektrafilm](https://github.com/andreavolpato/spektrafilm) by Andrea Volpato, modified | [CC BY-SA 4.0](films/README.md) |
| Places | Lists of towns from [GeoNames](https://www.geonames.org) | [CC BY 4.0](native/places/Places-LICENSE.txt) |
| Event names | Apple's on-device model, part of macOS 27 | |
| Quick repair | LaMa | [Apache 2.0](native/Repair-LICENSE.txt) |
| Generate | FLUX.2 klein 4B by Black Forest Labs | Apache 2.0 |

Exports are written by encoders of Phos's own, in Blood (HEIF and TIFF by macOS), in [`codecs/`](codecs). They contain tables and methods from [libwebp](https://github.com/webmproject/libwebp) and [libjxl](https://github.com/libjxl/libjxl), whose BSD licenses are [with them](codecs/LICENSES.txt) and inside the app.

The photos in the screenshots are stock photos from Unsplash and Pexels, listed in [`credits.json`](mockups/assets/stock/credits.json) and used under those sites' licenses.

Phos is not connected to Apple. Apple Photos and Mac are trademarks of Apple Inc.
