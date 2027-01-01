# Arras

**Photo widgets for your Mac desktop: uncropped photos, desktop photo collages, slideshows and floating reference images.**

[Get Arras Free on the Mac App Store](https://apps.apple.com/app/id6824271927?ppid=website-uncropped&pt=129614402&ct=github&mt=12) · [Website](https://tryarras.tech/) · [Guides](https://tryarras.tech/guides) · [FAQ](https://tryarras.tech/faq) · [Security & Privacy](https://tryarras.tech/security)

[![Download on the Mac App Store](assets/mac-app-store-badge.svg)](https://apps.apple.com/app/id6824271927?ppid=website-uncropped&pt=129614402&ct=github&mt=12)

Arras is a free, MIT-licensed macOS app (Swift & AppKit) for putting uncropped
photos, animated GIFs, Live Photos, muted local videos, slideshows, and editable
collages directly on your Mac desktop. Keep each photo’s natural aspect ratio,
style it with frames and mats, add Googly Eyes, or float a visual reference
above your apps.

[![Biscuit, a puppy sticker with Googly Eyes, watching the pointer on a Mac desktop](assets/launch-2.6-poster.jpg)](https://tryarras.tech/puremac/arras/2.6/launch.mp4)

**[Watch the 47-second film](https://tryarras.tech/puremac/arras/2.6/launch.mp4)**. Music: “Big Rock” by Kevin MacLeod (incompetech.com), edited, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

![macOS](https://img.shields.io/badge/macOS-14.0+-black?style=flat-square&logo=apple) ![Swift](https://img.shields.io/badge/Swift-5.9-orange?style=flat-square) ![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square) [![Latest release](https://img.shields.io/github/v/release/yashashwi-s/Arras?style=flat-square)](https://github.com/yashashwi-s/Arras/releases/latest)

## Get Arras (Mac App Store — Free)

New builds of Arras come from the **Mac App Store** as
**[Arras: Photo Widgets](https://apps.apple.com/app/id6824271927?ppid=website-uncropped&pt=129614402&ct=github&mt=12)**
(free on macOS 14 Sonoma or later, universal Apple Silicon and Intel). Apple
handles signing, sandboxing, and automatic updates, and the App Store edition
collects no data (**Data Not Collected**).

- **Free forever:** All photo, GIF, Live Photo, and muted video widgets, editable
  collages, slideshows, linked Finder folders and Photos albums, visual frames,
  layers, snapping, Reference Tools, Saved Setups, `.arras` backups, and new
  **Googly Eyes** (classic style for people and pets, detected on-device).
- **Arras Pro (optional, US$9.99 once):** Adds 12 seasonal Desktop Decorations
  (snow that settles on frames, string lights, Diwali diyas, Holi color dust,
  cobwebs, spring petals, autumn leaves, monsoon rain,
  fireflies, New Year confetti, Christmas baubles, Ramadan lanterns),
  Film Lab (6 stocks, 3 develop speeds, drag-shake to develop), Hanging Frames
  (5 hardware styles with swing), 6 Frame Materials, extra Googly Eyes styles,
  cutout stickers, 3D depth, back-of-photo notes and Smart Setup Switching.
  A few Pro items are free for everyone each season (this winter: Snow, two
  frames, instant film and washi tape).
- **Arras Pro with Reference (optional, US$14.99 once, US$19.99 from 5 January
  2027):** Everything in Arras Pro, plus tools for artists and
  designers: a floating Study Window, value studies, a color picker, proportion
  measuring, drawing classes, Reference boards and picture import from PureRef
  (`.pur`) files. Arras Pro owners can add it with the Reference Upgrade: US$4.99
  once, US$6.99 from 5 January 2027.
- **Paid for Arras before it became free?** You already have everything,
  including Reference, at no extra cost.
- **Moving from the direct edition?** Install the free Mac App Store edition
  from the **[Move to App Store page](https://apps.apple.com/app/id6824271927?ppid=move-from-direct&pt=129614402&ct=direct-move&mt=12)**
  or choose **Move to App Store…** in the menu bar. Your widgets, collages, and
  slideshows come with you in one click; your old library is left as it was.

## Open Source and Direct Releases

The source code stays open in this repository under the MIT license.

Direct-download builds on [GitHub Releases](https://github.com/yashashwi-s/Arras/releases)
are **replaced by the free Mac App Store edition**. Version **2.6.0** is the
final direct release: it receives no further updates, keeps working indefinitely
without locks, and includes a one-click path to move your library to the Mac App
Store edition. Earlier direct releases remain archived on GitHub Releases. The
final direct app and DMG are universal (Apple Silicon and Intel), **Developer ID
signed and notarized by Apple**, with stapled tickets. Read
[Security & Privacy](https://tryarras.tech/security) and [SECURITY.md](SECURITY.md)
for permissions, signing, and data details.

## What Arras Does

- **Uncropped widgets and collages.** Put single photos, GIFs, Live Photos, or
  muted videos anywhere on your desktop, or group photos into live editable
  collages with materials, spacing, captions, and text labels.
- **Slideshows and linked collections.** Rotate local images, a Finder folder,
  or an Apple Photos album with offline snapshots.
- **Layers and precision layout.** Place widgets Behind Icons, On Desktop, Above
  Widgets, or Floating. Snap, align, distribute, undo arrangement changes, save
  named desktop setups, and export portable `.arras` backups.
- **Googly Eyes and frames.** Add on-device Googly Eyes (free classic style) or
  style photos with presets, masks, mats, borders, shadows, tilt, and Reference
  Tools. Arras Pro adds seasonal Desktop Decorations, Film Lab, Hanging Frames,
  and procedural Frame Materials.

- **References for drawing and design.** Float pictures above Photoshop, Figma or
  any other app. The grid, two-value notan, palette and timed drawing are free.
  [See Reference](https://tryarras.tech/reference).

[![An editable collage of four photos on a MacBook desktop](assets/collage-2.6.webp)](https://tryarras.tech/#details)

[![A reference photo floating beside a half-painted macaw on a MacBook](assets/reference-2.6.webp)](https://tryarras.tech/reference)

## Arras vs Apple’s Built-in Photos Widget

| Capability | Arras (macOS 14+) | Apple Photos Widget |
| --- | --- | --- |
| Aspect ratio & sizing | True aspect ratio, free corner resize | Fixed square/rectangle grid, auto-cropped |
| Single photo from Finder | Drag & drop or paste directly | Requires creating an Apple Photos album |
| Editable desktop collages | Live groups with independent photos & labels | Not supported |
| Floating above app windows | Behind Icons, On Desktop, Above Widgets, Floating | Desktop layer only |
| Linked Finder folders & GIFs/Video | Finder folders, Photos albums, GIF/APNG, muted video | Photos library stills only |
| Full color in monochrome widget mode | Always keeps full photo color | Tints to monochrome when desktop widgets dim |

See [full comparisons](https://tryarras.tech/vs/apple-photos-widget),
[FEATURES.md](FEATURES.md), and [CHANGELOG.md](CHANGELOG.md) for details.

## Start Here

1. Click the Arras logo in the menu bar and choose **Open Arras**. Use **Add →
   Try an Example** for an editable collage, moodboard, or slideshow, or add
   your own photos.
2. Drag a photo to move it; drag a corner to resize. Drag a collage’s background
   to move the whole group while each photo stays independently editable.
3. Click a widget in the Arras window to edit its style, effects, position,
   and photo in place. Save a setup before experimenting with another layout.
4. Click the menu bar icon for **Quick Controls** (show, hide, switch setups);
   right-click it for the full menu. In the Arras window, use **Decorations**
   for seasonal effects and **Settings** for app behavior, backups, and
   **Privacy** capture and presence controls. Capture exclusion is a
   compatibility request; hide widgets manually before sharing if they must stay
   private.

Arras has no Dock icon and does not appear in Command-Tab. Previously named
Photo Widget OSX and Tableau.

## FAQ

- **Is Arras free?** Yes. The Mac app is free, with no account or subscription.
  Arras Pro and Arras Pro with Reference are optional one-time purchases.
- **Is there an iPhone or iPad app?** Not yet. Both are waiting for App Review.
- **Does Arras open PureRef files?** It imports the PNG and JPEG pictures stored
  in a `.pur` file, but not the layout, notes or drawings. This needs Arras Pro
  with Reference.

## Build from Source

Arras uses Apple frameworks only, with zero third-party runtime dependencies.
Install XcodeGen and Xcode with the macOS 27 SDK (deployment target macOS 14):

```sh
brew install xcodegen
./build.sh --app-store
```

`./build.sh --app-store` builds and validates a local ad-hoc universal sandbox
build under `build/app-store`. See [CONTRIBUTING.md](CONTRIBUTING.md#build-and-test)
for Xcode targets and testing guidelines. Tests must use isolated storage and
never touch a personal library.

## Project Documents

- [FEATURES.md](FEATURES.md): user-facing behavior, free vs Pro features, and planned work.
- [docs/APP_STORE_METADATA.md](docs/APP_STORE_METADATA.md): App Store copy, custom product pages, and privacy details.
- [ARCHITECTURE.md](ARCHITECTURE.md): subsystem ownership and compatibility contracts.
- [SECURITY.md](SECURITY.md): signing, sandboxing, permissions, and network activity.
- [CONTRIBUTING.md](CONTRIBUTING.md): build, verification, and contribution guidance.
- [CHANGELOG.md](CHANGELOG.md): release history.

Found a problem? [Open an issue](https://github.com/yashashwi-s/Arras/issues/new/choose).
If Arras makes your desktop better, [star the repository](https://github.com/yashashwi-s/Arras)
or [rate it on the Mac App Store](https://apps.apple.com/app/id6824271927?action=write-review).
