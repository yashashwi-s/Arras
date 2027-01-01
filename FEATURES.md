# Arras feature guide

## Mac App Store edition (primary distribution)

[Arras: Photo Widgets](https://apps.apple.com/app/id6824271927?ppid=website-uncropped&pt=129614402&ct=github&mt=12)
(subtitle: *Picture frames for your screen*) is free on the Mac App Store for
macOS 14 Sonoma or later on Apple Silicon and Intel. New builds and ongoing
updates ship through the Mac App Store.

The App Store edition is sandboxed, uses container-local storage, receives
automatic updates from Apple, uses ScreenCaptureKit for region capture, and
declares **Data Not Collected** (Arras usage statistics and the direct updater
are excluded at compile time). Family Sharing is supported for up to six family
members when enabled. See [support and edition details](https://tryarras.tech/support)
and [App Store metadata](docs/APP_STORE_METADATA.md).

**Settings → About → Check for Updates** opens the Updates page in the Mac App
Store.

## Free features and Arras Pro

### Included free

Every core Arras feature is free on the Mac App Store with no account or
subscription:

- Uncropped photo, animated GIF/APNG, Live Photo, and muted local video widgets.
- Editable desktop collages with materials, spacing, captions, and freely placed
  labels using installed or imported fonts.
- Slideshows linked to local images, Finder folders, or Apple Photos albums with
  offline managed snapshots.
- Visual presets, shape masks, mats, borders, shadows, gradients, tilt, opacity,
  hover reveal, and Appearance copy/paste.
- Four desktop depths, snapping, alignment, distribution, arrangement undo/redo,
  Reference Tools, Saved Setups, removal recovery, `.arras` portable backups,
  Privacy/presence controls, and Shortcuts actions.
- **Googly Eyes (classic style):** Detects human faces and pets (cats and dogs)
  on-device with Apple Vision, places googly eyes that track the pointer (close-ups and
  some other animals, such as foxes, often work too), and
  adds subtle drag/drop wobble. Respects Reduce Motion.
- **Flip Over:** Double-click a newly added still photo (or right-click → Flip
  Over) to turn it over with a 3D card flip and see its paper back. Existing
  widgets keep their double-click action; change it per photo under
  Double-click. A flipped sticker cutout keeps its die-cut shape, mirrored as
  seen from behind. Writing on the back is part of Arras Pro.

### Free this season

Some Pro items are free for everyone for a limited time. They carry a green
**Free** badge (with the end date where there is one) in the **Decorations** tab
and in a widget's **Effects** tab, and Pro owners see no badge. For winter 2026:

- **Snow** decoration, through January 7, 2027.
- **Walnut** and **Gallery white** frame materials.
- **Classic Instant** film stock.
- **Washi tape** hanging hardware.

The list can change without an app update. The App Store edition reads a small
public file (`free-items.json` in the Arras repository) at launch, every six
hours and on wake, and keeps the last good copy for offline launches. If the
file cannot be read, the list bundled with the app applies. When an item stops
being free, widgets using it return to their plain look until Pro is unlocked;
their settings are kept.

### Arras Pro (optional one-time unlock)

**Arras Pro** is an optional US$9.99 one-time purchase (local prices may vary).
There is no free trial. Selecting any Pro feature opens a live preview sheet so
you can see it on your own photo before unlocking Pro.

In local validation builds made with `./build.sh --app-store`, Pro is unlocked
on the developer's own Mac and Settings says so. App Store and TestFlight builds
always use StoreKit.

If you paid for Arras on the Mac App Store before it became free, you already
have everything, including Arras Pro with Reference, at no extra cost.
**Settings → Pro** thanks you for the early purchase.

- **Desktop Decorations (12 seasonal and festival sets):**
  - **Snow:** Falls across the desktop, settles along the top edge of visible
    Arras frames, brushes off when the pointer passes over them, and melts
    gradually. Nearby flakes are drawn as six-armed crystals. Settled snow travels with a photo you drag and shakes loose when
    you move it quickly.
  - **String lights:** Draped across frame tops with Warm, Multicolor, Twinkle,
    and Chase modes.
  - **Diwali diyas:** Warm flickering clay lamps along frame ledges.
  - **Holi color dust:** Soft drifting bursts of festival color powder.
  - **Halloween cobwebs:** Corner cobwebs on frames with a swinging spider.
  - **Spring petals:** Drifting blossom petals across the desktop.
  - **Autumn leaves:** Falling maple, oak and aspen leaves that collect along
    the top edges of frames.
  - **Monsoon rain:** Angled rain streaks across the desktop and droplets running
    down each photo’s glass surface.
  - **Fireflies:** Glowing fireflies that wander around your frames and across
    the desktop, pulsing softly.
  - **New Year confetti:** Metallic confetti that tumbles down the desktop, with
    a few pieces resting on the top edge of each frame.
  - **Christmas baubles:** Glass baubles hanging beneath each frame on tied
    ribbons, swaying gently and catching an occasional glint.
  - **Ramadan lanterns:** Lit lanterns, crescent moons and stars hanging beneath
    each frame, glowing softly.
  - With no photos on screen, string lights, diyas, cobwebs, baubles and
    lanterns use the edges of the desktop instead. With Reduce Motion on, every
    decoration is shown still.
  - Decorations have their own **Decorations** tab in the Arras window's sidebar
    with large previews; the status menu's Desktop Decorations item opens it.
  - New festival decorations ship free to Pro owners. Turning Decorations Off
    removes all overlay panels and timers; Reduce Motion renders calm static
    overlays, and presence hiding suppresses them alongside widgets.
- **Film Lab (6 stocks, 3 develop speeds, handwritten chin captions):** Classic
  Instant, Square Instant, Wide Instant, Half-frame pair, Photo-booth strip, and
  Expired film. Choose **Instant**, **About 1 minute** (drag-shaking the
  developing frame speeds up development), or **Tomorrow** (develops at 7:00 AM
  the next morning), and optionally print a short handwritten-style caption on
  the lower film border.
- **Hanging Frames (5 hardware styles):** Nail and string, Washi tape, Pushpin,
  Fridge magnet, and Bulldog clip. Hanging frames swing gently when dragged and
  released (disabled under Reduce Motion) and offer a **Slightly crooked**
  toggle for a deterministic natural angle.
- **Frame Materials (6 procedural materials):** Walnut (a rounded moulding
  around a linen mat with a white-core bevel), Brass (a polished moulding with a
  dark inner liner), Gallery white (a slim white frame around a wide museum
  mat), Film-negative strip, Postage stamp (perforated, with a printed ink
  border), and Torn paper (with a pale fibrous torn edge).
- **Googly Eyes Pro styles:** Sleepy blink, Cross-eyed, Watch each other,
  adjustable eye scale (0.6×–1.8×), and custom iris color.
- **Cutout Stickers & 3D Depth Parallax (on-device Apple Vision):** Lift pets,
  people, or objects out of a photo into floating desktop stickers with an
  optional die-cut outline and silhouette drop shadow, or separate foreground
  and background into subtle pointer-driven 3D depth parallax (disabled under
  Reduce Motion).
- **Back-of-Photo Notes:** Write a date, place, and memory note on the back of
  any frame across four paper styles (Archival paper, Postcard, Lined note, Dark
  slate). Flipping itself is free (crossfade under Reduce Motion), and a note
  stays readable on the back after Pro ends.
- **Smart Setup Switching:** Automatically switch Saved Setups for macOS Light
  and Dark appearance, daytime and evening schedules, or macOS Focus Filters
  configured in System Settings → Focus → Focus Filters → Arras.
- **Universal Purchase (when the iPhone and iPad app is available):** Arras Pro
  will also cover Arras for iPhone and iPad (Pro looks, Photo Frame and iCloud
  sync). The Reference tab on iPad will need Arras Pro with Reference (see
  [iPhone and iPad](#iphone-and-ipad-app-store)).

### Arras Pro with Reference (optional one-time unlock)

**Arras Pro with Reference** is a US$14.99 one-time purchase (US$19.99 from 5
January 2027) that includes everything in Arras Pro. People who bought Arras Pro
on or after 18 December 2026 are offered it as a Reference Upgrade instead:
US$4.99, then US$9.99 from 5 January 2027. Arras Pro bought before 18 December
2026 includes Reference at no cost, and past paid buyers of the Mac app already
have everything. The upgrade works only together with Arras Pro. The Pro sheet
offers Pro with Reference beside Pro, and **Settings → Pro** offers the upgrade
to Pro owners or says that Reference is included. The original study tools
(grid, grayscale, notan, squint, mirror, palette, measuring, fixed-time timed
drawing, crop and notes) stay free in both editions. Pro with Reference adds the
tools below to the App Store edition; the free direct edition does not show
them.

- **Study Window (Mac):** **Study Window** in the Reference tab opens the
  reference in a large, resizable window with every study tool. It floats
  above other apps, follows you to every Space and beside full-screen apps,
  steps through the board with ⌘← and ⌘→, and has an opacity slider (35–100%)
  for seeing the app behind it. Opacity resets when the window closes; its size
  and position are remembered.
- **Value studies:** **Values** splits the photo into two to five flat values
  measured in perceived lightness (CIE L*), with a balance slider that moves
  every boundary together. Two values (notan) stay free; three to five are
  Pro with Reference.
- **Color picker:** the eyedropper reads the color under the pointer (an
  average of 3 × 3 pixels of the original, whichever view is shown) and shows
  its hex code and value from 0 to 100; drag to sample continuously, click the
  readout to copy the hex. Palette swatches also show their value.
- **Proportions:** after measuring a line, **Set as Unit** makes it the unit
  (a head, say); later lines read as multiples of it beside their length in
  pixels and their angle from horizontal (−90° to 90°, as seen on screen).
- **Grids:** **Square Cells** sizes cells from the short side (the number
  chosen runs along it, starting at 4 if no grid is on) and **Diagonals** adds corner-to-corner lines. Grids,
  measurements and the picked point now stay fixed to the photo while zooming
  (up to 800%) and mirroring.
- **Drawing classes:** Timed Drawing adds Warm-up (10 × 30 s, then 5 × 1 min),
  Class (8 × 30 s, 4 × 1 min, 2 × 5 min, 1 × 10 min) and Long study
  (4 × 1 min, 2 × 5 min, 1 × 15 min, 1 × 30 min). With fewer photos than poses,
  photos repeat without the same one twice in a row. The screen stays awake
  during a session. Every session can show
  grayscale or mirrored poses and chime between photos (off by default), and
  fixed-time sessions can stop after 5, 10 or 20 photos. Previous, pause and
  next use ←, Space and →; the clock turns orange in a pose's last five
  seconds, and ending early reports only the poses drawn.
- **Keyboard:** in the Reference tab and Study Window, M mirrors, G steps
  through grids, V through views, R measures, I picks a color, = and − zoom
  and 0 resets the zoom.

- **Reference boards (App Store edition):** The Reference tab has a board
  picker. **New Board…** makes a board from images, a folder of images (two
  levels deep) or a PureRef file, up to 200 pictures. Each picture becomes an
  ordinary reference widget, so it keeps its crop, notes and position.
  **Float Board** floats every reference on the board above other apps and
  puts away the board that was out before; **Put Away** hides them again.
  Right-click a reference thumbnail to add it to another board, remove it from
  the current one, or start a new board with it. Deleting a board keeps its
  references. Boards are saved in `reference-boards.json` beside the library
  and are not part of `.arras` backups.
- **PureRef import:** Arras reads the PNG and JPEG pictures stored inside a
  `.pur` file. PureRef's layout, text notes and drawings are not imported.
  If a file holds no readable pictures, Arras says so and makes no board.
- **Arras on iPad (not available yet):** the Reference tab in the iPad app.

## Moving from the direct edition

Direct-download builds on GitHub Releases are replaced by the free Mac App Store
edition. Version **2.6.0** is the **final direct-download release**:

- Updates the menu bar icon to the Arras three-tile logo template icon.
- Shows a one-time farewell sheet explaining that Arras moved to the Mac App
  Store for free, this version will not receive further updates, and widgets
  move in one click. Through **January 4, 2027 only**, the sheet notes 20% off
  Arras Pro and links to the offer code; from January 5, 2027 onward, that offer
  is removed automatically.
- Adds a permanent **Move to App Store…** item in the menu bar.
- Receives no new desktop features and no further updates. Existing direct
  copies keep working indefinitely and are never locked.

When you move to the Mac App Store edition:

1. **Move to App Store…** hands a temporary copy of your library straight to the
   App Store edition, with no Open panel and nothing copied to Documents. The
   copy is removed once the move finishes. If the App Store
   edition is not installed yet, it opens the
   [Move to App Store page](https://apps.apple.com/app/id6824271927?ppid=move-from-direct&pt=129614402&ct=direct-move&mt=12)
   and hands the library over the first time the new app opens (keep the old
   app running until then).
2. The App Store edition opens on a confirmation step that counts your widgets,
   collages, and slideshows. Nothing is copied until you click
   **Bring them over**, and the previous library is never changed.
3. Every item is validated. Items whose photos are missing or damaged are left
   behind and listed by name; everything else moves. If nothing can be read,
   nothing changes.
4. The App Store edition then lists any linked Finder folders or Photos albums
   that need permission again in the sandbox, each with a **Reconnect** button.
5. The direct edition hides its desktop windows to prevent duplicates and asks
   whether to move the old app (and optionally the old library folder) to the
   Trash. If some items were left behind, it says so and suggests keeping it.
   **Keep it** quits the old app and turns off its Launch at Login.

With a direct edition older than 2.6, open the App Store edition, right-click its
menu bar icon and choose **Bring Over Previous Arras…**, then
**Choose Library Folder…**: the panel opens on the right folder, so click
**Continue**. The menu item appears while the direct edition is installed and the
App Store edition has no widgets yet.

If the App Store edition already has widgets, nothing is replaced. You add the
previous widgets alongside them:

- After **Move to App Store…**, the App Store edition opens on **Add Your
  Previous Arras Widgets**. Click **Choose Widgets…**.
- Or choose **Settings → Backup → Import Existing Arras Library…** in the App
  Store edition, then **Choose Library Folder…**.

Arras packs the previous library as a temporary backup and opens the usual backup
import, where you pick which widgets to add. Saved Setups stay in the previous
app; export them there as `.arras` backups to bring them over. The direct edition
is not told about this kind of import, so it keeps showing its widgets until you
quit it.

## iPhone and iPad (App Store)

**Not available yet:** Arras for iPhone and iPad is waiting for App Review and
cannot be downloaded. This section describes the submitted version, with one
change made in the source since: Arras Pro now covers iPad. The submitted build
(2.6.0, 2219) still asks for Pro with Reference there, so the change needs a new
build.

Arras for iPhone and iPad will ship in the same App Store listing as the Mac App
Store edition (one bundle identifier, so a purchase on any device unlocks the
others with the same Apple Account). It needs iOS or iPadOS 17 or later.

- A photo library saved on the device in an App Group container, with six
  looks (Plain, Gallery, Instant, Dark, Brass, Walnut), mat, border, corners
  and shadow, plus a name, place and note written on the back.
- **Frames follow the widget, not the photo.** A Mac widget is a window that
  takes its photo's shape; iPhone and iPad widgets come in fixed sizes, so the
  frame *is* the widget: the mat or wood runs to the widget's rounded edges,
  the photo window's corners are concentric with them, and the photo is
  cropped to fit inside it. No widget background shows around a frame. The
  editor's **Crop** tab shows the real widget (on a blurred wallpaper) and the
  photo can be dragged to choose what shows and pinched or slid to zoom (up to
  4×). Each print keeps two crops: **Square** (Small and Large widgets,
  StandBy, and the Lock Screen circle and note thumbnail) and **Wide** (Medium
  and Extra Large). **Use for Square/Wide Too** copies one to the other,
  **Reset** re-centres, and **Show whole photo** instead fits the entire photo
  inside the widget-shaped frame. A crop can never leave an edge of the frame
  empty. VoiceOver can zoom with swipe up/down and move the photo with named
  actions. The Widgets tab previews every size at its real proportions and
  opens the crop for the shape being previewed (**Adjust Square/Wide
  Crop…**). The library and the full-screen Photo Frame show each photo whole,
  in its own shape.
- **Add Example Photos** (empty library) adds four prints that each show
  something different, all with hand-picked square and wide crops and a note
  on the back: Biscuit (Instant), Coast road (Plain, full bleed), In bloom
  (Gallery mat) and Courtyard (Walnut, a Pro look a free library keeps).
- The **Arras Photo** widget for Home Screen (small, medium, large, extra
  large), StandBy, and Lock Screen (circle and note). Add it from the widget
  gallery by size alone (the gallery previews a sample print), then touch and
  hold → Edit Widget to choose a photo or shuffle hourly. Tapping a Home
  Screen widget opens that photo in Arras on the crop its size uses; a photo
  with a note shows a small turn-over button in the corner that flips the
  widget in place.
- Arras may ask once for an App Store rating, only after it has been opened on
  three different days and an Arras widget has been placed, at most once per
  version and every 90 days (Apple limits it further), never over an open
  sheet.
- Full-screen **Photo Frame** playback with timing, shuffle and a clock (the screen
  stays awake while it plays), and on
  iPad a **Reference** tab with the same study tools as the Mac (including
  values, color picking, square grids, units and drawing classes), full-screen
  timed drawing, and Split View and Slide Over beside a drawing app.
- **Purchases** through StoreKit with the same products as the Mac. The
  library, widgets, back notes and the Plain, Gallery and Instant looks
  are free; Arras Pro adds the Dark, Brass and Walnut looks, Photo Frame and
  iCloud sync. A print that already uses a Pro look keeps it. The Reference tab
  on iPad needs Arras Pro with Reference (or Arras Pro bought before 18 December
  2026); a later Arras Pro owner is offered the Reference Upgrade.
  **Settings** (gear in Library) shows purchase status,
  why something is included, and Restore Purchases.
- **Past Mac buyers:** someone who paid for Arras on the Mac before it became
  free gets everything on iPhone and iPad too. The Mac app, once it has
  verified that purchase, leaves a small marker in the person's own private
  iCloud database; the iPhone and iPad app finds it when it opens (at most
  once a day until found) and whenever **Restore Purchases** is chosen. Both
  devices need the same iCloud account. Someone who downloaded the paid app
  before 18 December 2026 on any device is also recognized from the App
  Store's own original-purchase date, with no iCloud needed.
- **iCloud sync** of photos, looks, names, notes and crops between iPhone, iPad and
  the Mac, through the person's private CloudKit database. It stays off until
  **Sync with iCloud** is turned on (Settings on iPhone and iPad, the
  **Add → From iPhone & iPad…** inbox on the Mac). Photos from iPhone and iPad
  arrive in that Mac inbox, never straight onto the desktop, and the widget
  editor's Photo tab offers **Send to iPhone & iPad** for still photos (and
  offers to turn sync on first). After signing in to another Apple Account,
  sync pauses and asks before adding this device's photos to the new account's
  iCloud. Removing a synced photo says that it is removed from every device.
  With full iCloud storage, photos from other devices still arrive, nothing is
  removed, and Arras says why its own photos wait. Sync
  is part of Arras Pro. Local ad-hoc and
  simulator builds leave it out (see
  [ARCHITECTURE.md](ARCHITECTURE.md#icloud-sync-appstorearrassyncswift-appstoremacsyncinboxswift)).

Verified without an iPhone or iPad (see CONTRIBUTING): the app, paywall,
widgets and Reference in the iPhone and iPad simulators; real StoreKit
purchases against the StoreKit configuration; the three products loading from
App Store Connect; and the Mac inbox syncing with a second simulated device
through iCloud. Not yet seen on physical hardware: the app itself, Lock Screen
and StandBy widgets, and sync on a real iPhone or iPad.

## Planned for later releases (not yet shipped)

The following features are **not live in 2.6.0** and are planned for later App
Store releases. Apple's guidelines keep unreleased features out of the app and
its store listing, so they are announced only on the website and here.

- **Shared Frames (planned, not yet shipped):** a frame shared between people
  and devices: someone you invite sends a photo, and it appears in your frame
  on the Mac, iPhone or iPad, with approval of each new sender, blocking and
  reporting. It will be **included in Arras Pro** (and therefore in Pro with
  Reference and for past paid buyers) at no extra cost; there is no separate
  subscription. It needs shared CloudKit zones, invitations, moderation and
  new privacy disclosures, so it is a separate release rather than part of
  2.6.

## Support and feedback

The status menu includes **Rate Arras…** (Store) or **Move to App Store…** (final
direct edition) above **Quit**. **Rate Arras…** opens Apple’s review page, and the
Store edition requests an optional native macOS rating after three active days
with saved widgets. **Settings → About** shows the version and **Star on GitHub**;
since Mac App Store 2.6.1 it also has **Rate Arras**.
**Settings → Privacy** links to the website, support and the developer’s
portfolio. The support contact is **yashashwisinghania@gmail.com**.

## Find your next step

This guide describes **Arras 2.6.0**. Start with an example or your own photos,
then use the controls below to make the desktop yours.

Open the Arras window from the menu bar icon (**Open Arras**). Its sidebar has
**Desktop**, **Decorations** (App Store), **Reference**, **Setups** and
**Settings**. In the table, *widget* means clicking a widget in **Desktop**, which
opens its **Style**, **Effects** (App Store), **Position**, **Photo** and
**Behavior** tabs.

| What you want to do | Where to start | What you can do |
| --- | --- | --- |
| Try a finished look | Desktop → Add → Try an Example | Ten editable scenes in the Mac App Store edition (six core scenes plus free Googly Eyes and Pro Instant Film with a Note, Hanging Frame, and Sticker Cutout previews; six core scenes in the final direct edition) with bundled original artwork. Add → Photo Tools → Replace Image swaps in your own picture while keeping its styling. |
| Add Googly Eyes | Widget → Effects → Googly Eyes, the desktop right-click menu, or the status menu's Widgets submenu (App Store) | Turn on Classic Googly Eyes for free on people and pets with live Vision detection status; Pro adds Sleepy blink, Cross-eyed, Watch each other, eye scale, and iris color. |
| Decorate your desktop | Decorations, or status menu → Desktop Decorations (App Store; mostly Pro, some free this season) | Choose one of 12 sets: Snow, String lights, Diwali diyas, Holi color dust, Halloween cobwebs, Spring petals, Autumn leaves, Monsoon rain, Fireflies, New Year confetti, Christmas baubles, or Ramadan lanterns. |
| Develop instant film | Widget → Effects → Film Lab (Pro, App Store) | Pick from 6 film stocks and 3 develop speeds with visual cards; drag-shake a developing 1-minute print to speed it up, or right-click to flip to a Back Note. |
| Hang or frame a photo | Widget → Effects → Hanging Frame, Frame Material or Cutout & 3D Depth (Pro, App Store) | Add 5 hanging hardware styles with release swing and slightly crooked tilt, 6 procedural frame materials, or on-device Sticker Cutout and 3D Depth Parallax. |
| Build a photo collage | Desktop → Add → Create Collage | Group independently editable photos; drag the background to move the group, hover for corner grips to resize, or drag a photo to rearrange or detach it. Adjust background, spacing, border, captions, and freely placed labels with font controls. |
| Reuse your styling | Right-click a widget in Desktop, or Add → Photo Tools | Copy Appearance and paste onto another photo or a selected group. Content, position, and reference edits stay independent. |
| Choose a look visually | Widget → Style, or a collage → Edit Layout & Labels | Photo previews show Thin Frame, Print, Plain, Soft Shadow, Dark Mat, and Warm Paper, with a live preview of your photo. Collage cards show System Glass, White Polaroid, Gallery, Ink, and Transparent; changes preview on the desktop before Apply. |
| Work with a visual reference | Reference → Crop & Notes, or widget → Photo → Crop & Rotate | Non-destructive crop, quarter-turn rotation, flips, grayscale, notes, and source links. Edits apply throughout a slideshow and to animated media. |
| Keep a changing collection | Desktop → Add → More Sources → Photos Collection or Link a Folder | Refresh from a Photos album or a Finder folder. Cancel, Escape, or closing the progress window stops an import without replacing an existing snapshot. Retained local snapshots remain useful offline. |
| Edit a slideshow | Widget → Slideshow → Edit Slideshow | Reorder, add, and remove images. Playback order, interval, and sizing are in the widget's Behavior tab. A slideshow can also belong to a collage. |
| Arrange precisely | Desktop → Select, then pick widgets | Align, distribute, and nudge eligible photos. Undo/redo also covers photo and collage movement, resizing, and group membership changes. Locked or hidden photos stay put. |
| Keep alternate desktops | Setups in the sidebar → All Setups | Save, rename, duplicate, and switch named setups. Smart Setup Switching (Pro, App Store) is under Switch Automatically there and in Settings → Controls. Restore the previous desktop after a switch. Global preferences are not part of a setup. |
| Recover a mistake | Right-click a widget on the desktop → Undo/Redo, the status menu, or Desktop → Restore | Recover the most recent removal even after relaunch. Arrangement undo is session history, not a universal undo for every setting. Cmd+Z works with the Arras window focused or the status menu open. |
| Find a widget | Desktop → Find widgets (magnifying glass or Cmd+F) | Find photos and collages by name, filter the list, and inspect why a widget is hidden. |
| Pin a screenshot, PDF, or clipboard image | Desktop → Add → More Sources | Choose Paste as Widget, Capture Region, or Add PDF Page. Settings → General → Menu bar chooses which of these also appear under Add in the status menu. Screen capture is a one-time screenshot and uses macOS Screen Recording permission. |
| Add motion | Desktop → Add → Photos or Videos | Local GIF/APNG, Live Photo, and muted video widgets alongside still photos. Playback respects system and visibility policies. |

Photos collection refreshes use the edited photo or video when Photos supplies it.
If a replacement cannot download, Arras retains the previous managed snapshot for retry.
If a refresh cannot be saved, its previous snapshot and collection status stay intact.
A completed refresh waits for its collage's move, resize, or appearance edit to finish.
Photos refreshes keep unchanged images in place and preserve resize Undo.
Slideshows keep their current image while you move or resize that photo or its collage.
Linked-folder refreshes preserve the latest slide choice and leave unchanged displayed
media in place, including after a collage resize.

Settings uses rounded sections with visible surfaces in light and dark mode, and
stronger borders when Increase Contrast is enabled. Its topics are:

- **General:** Launch at Login, removal confirmation, and which items the status
  menu shows.
- **Controls:** snapping, the desktop shortcut, and Smart Setup Switching (App
  Store).
- **Backup:** Saved Setups, Export Backup, Import Backup, and Import Existing
  Arras Library (App Store). Saved Setups keeps arrangements on this Mac; Export
  Backup creates a portable file.
- **Privacy:** screen capture, presence and fullscreen hiding, and permissions.
- **Pro** (App Store): purchases, upgrade and Restore Purchases.
- **About:** version and updates.

Switching or restoring a desktop discards unfinished imports from the previous
desktop; start those imports again in the setup where you want the media.
A pending replacement is skipped if its image or selected slideshow slot changes
while the file is being prepared; choose the replacement again for the current image.
Adding photos or merging a backup preserves existing widgets, playback,
unfinished collage edits, and arrangement undo/redo. Overlapping Add operations
can finish independently without discarding each other's photos.
Restoring removed widgets also keeps unrelated widgets, playback, unfinished
appearance edits, and arrangement history running. Recovered collages fit members'
later position and size edits; finish an affected move, resize, or collage appearance
edit before retrying recovery.
Removing widgets preserves unrelated edits too. Finish an affected move, resize,
or collage appearance edit before removing its widgets; a failed or stale removal
does not discard unfinished work.
Nudge, Align, and Distribute preserve unrelated collage drafts. Finish an affected
move, resize, or collage appearance edit before arranging that selection; a failed
save keeps both the selected geometry and other unfinished edits intact.
Paste Appearance also preserves unrelated moves, resizes, and spacing previews.
Finish an affected photo or collage edit before pasting its appearance; hidden
and position-locked photos remain eligible when no interaction is unfinished.
Failed Saved Setup saves and switches also preserve an unfinished move or resize
so you can finish it and retry.

Reference does not provide drawing, an infinite canvas, or collaborative boards.
Its color picker is part of Arras Pro with Reference in the App Store edition. Arras does not provide a general clock/weather/system
widget catalog.

Version-specific changes are recorded in [CHANGELOG.md](CHANGELOG.md) and
[GitHub Releases](https://github.com/yashashwi-s/Arras/releases).

## Product behavior

Arras is a macOS menu bar agent with no Dock or Command-Tab presence, represented
in the menu bar by a template vector version of the Arras three-tile logo. Every
widget is an independent, non-activating AppKit window, so interacting with a
photo does not take focus from the current app. Widgets keep the source image's
aspect ratio instead of using a WidgetKit grid or forced crop.

### Widgets and placement

- Create multiple widgets; move them by dragging and resize from any corner
  while preserving aspect ratio. Corner grips appear on hover or during interaction.
  Resize follows the pointer directly; nearby alignment guides do not lock its scale.
- Rename, duplicate, replace, hide/show, lock, and remove each widget. **Remove
  All** requires confirmation.
- If a name or double-click action cannot be saved, it keeps its previous value.
  A later Saved Setup also retains that saved name.
- Duplication leaves the original unchanged and adds no widget or copied media
  if saving fails. Hidden slideshows can be duplicated from their stored snapshot;
  their per-image positions keep the copy's offset from the original.
- Replacements save media and fitted geometry before changing the desktop.
  Failed saves keep the current media and collage intact. Hidden cropped/rotated
  photos retain the replacement's placement when shown or restored from a setup.
  A replacement finishing during an edit to its photo or collage is skipped with
  a retry message. Unrelated dragging and resizing continue normally.
- Reference crop/rotation also saves and refits the enclosing collage, growing
  or shrinking its backdrop while retaining sibling placement and original media.
  Finish an affected move, resize, or collage preview before applying these edits;
  unrelated photos remain editable. Failed saves keep the whole scene intact.
  Notes and source-link edits keep the current media, geometry, and completed
  arrangement history; applying unchanged settings leaves the widget intact.
- If a Show/Hide change cannot be saved, the widget and any collage keep their
  previous visibility and geometry.
- Width changes made in the Arras window preserve their old geometry if saving
  fails. Resizing a hidden photo also updates the frame used when it is shown or
  a setup is restored.
- Depth, Space pinning, and Bring to Front/Send to Back also retain their previous
  settings and window placement when saving fails.
- Set opacity from 10–100% in the widget's **Position** tab or by scrolling over
  the widget.
  Opacity and hover-reveal changes keep their last saved appearance if saving
  fails, including collage captions.
- Enable **Reveal on hover** per widget. The widget is transparent until the
  pointer enters, then fades to its saved opacity. At **Behind Icons** depth,
  Finder prevents pointer delivery, so the widget remains at its normal opacity.
- Choose four depths: **Behind Icons**, **On Desktop**, **Above Widgets**, and
  **Floating**. Behind Icons locks the widget because it cannot receive pointer
  input. Bring to Front and Send to Back can move through depth levels and
  preserve order among widgets at the same depth. Opening the Arras window
  preserves the selected widget depth, including Floating.
- Collage depth and Space pinning apply to the entire group. Member rows show
  these shared values and link to Edit Collage; each photo keeps its standalone
  depth and Space settings for detaching. Individual appearance, movement, size,
  visibility, and personal locks remain available.
- Use the widget's right-click menu for locking, stack order, and removal; in
  the Mac App Store edition, the right-click menu and menu-bar widget submenu
  also provide direct Appearance/Effects, Googly Eyes, and Back Note flip
  commands. The widget's tabs in the Arras window have the full controls.
- Snap to display edges and centers and other Arras widgets. Snapping to other
  applications' windows is optional. Hold Command to disable snapping
  temporarily; hold Shift to constrain a move to one axis. Solid and dotted
  guides distinguish direct and extended edges.
- A widget remembers its frame on each display. It hides when its assigned
  display disconnects and returns to its saved frame when that display returns.
- By default a widget joins all desktop Spaces. **Pin to this Space** keeps it on
  the Space where it currently sits. macOS does not expose stable public Space
  identifiers, so this is not a binding to a numbered Space.
- Widgets participate in Mission Control and App Exposé.

### Slideshows (“Spaces”)

- Create one Space widget from several images and append more images later.
- Advance on click, every 30 seconds, every five minutes, hourly, daily, or at a
  custom interval. Previous and Next are available in the Arras window, the
  status menu, and Shortcuts.
- On-click advance is handled by a double-click on the widget.
- **Dynamic** sizing remembers an independent position and true-ratio size for
  each image. **Fixed** sizing keeps one frame and crops each image to fill it.
- Image changes crossfade unless Reduce Motion is enabled.
- If the next image cannot be read or its selection cannot be saved, the current
  image and selection stay intact. Failed control saves also preserve playback
  timing, order, and crop mode.
- Replacing the current Space image updates that exact persisted slot, keeps its
  saved dynamic frame, and survives hidden state and relaunch.

### Appearance

- Apply Thin Frame, Print, Plain, Soft Shadow, Dark Mat, or Warm Paper presets.
  Hand-tuning any frame value marks the result as Custom.
- Choose rounded rectangle, circle, squircle, or arch masks.
- Adjust corner radius, photo mat width/color, solid/dashed/dotted border,
  optional two-color gradient stroke, two-layer shadow, edge fade, and tilt from
  −12° to +12°.
- The widget's **Style** tab shows the looks as previews of your photo, with
  shape, corner, shadow, mat, border and advanced controls below them.
- In the Mac App Store edition, the widget's **Effects** tab has visual effect
  choices, live Apple Vision detection status lines, free **Googly Eyes**
  (Classic), and optional **Arras Pro** Frame Materials, Hanging Frames, Film Lab,
  Cutout Stickers & 3D Depth Parallax, Back-of-Photo Notes, and Googly Eyes styles.
- Effects that cannot sensibly combine replace each other instead of stacking,
  and the inspector says which one wins: Film Lab replaces Frame Material and
  Cutout/3D Depth (and choosing either of those replaces Film Lab); a sticker
  cutout replaces Frame Material and hides hanging hardware, which has no
  corners to hold on a die-cut shape. 3D Depth fills the space behind the
  subject with the surrounding background, so no pale halo shows as it moves.
- Googly Eyes follow the visible subject: in a cropped frame or a multi-panel
  film stock (half-frame, photo booth), eyes sit on each visible face inside its
  panel, and eyes cropped out of view are not drawn.

### Media and import

- Add multiple JPEG, PNG, HEIC, TIFF, GIF, BMP, and WebP files through supported
  Finder and drag/drop paths. File decoding is performed by macOS Image I/O and
  AppKit, so malformed or unsupported payloads are skipped.
- Pick up to 20 images at a time from the Photos library. Items stored only in
  iCloud may require a download before Arras can import them.
- Paste an image or copied image files from the clipboard; dropping image files
  on the menu bar icon also imports them.
- Import one PDF page or capture an interactive screen region through optional
  **Add** menu commands.
- Animated GIF and APNG content plays through Core Animation. Arras does not use
  an app-side display loop for playback.
- Imported media is copied into Arras's local Application Support storage (the
  app container for the Mac App Store edition, or
  `~/Library/Application Support/PhotoWidget/` for the direct edition) so
  widgets do not depend on the original files. In the file/data ingest path,
  supported JPEG, PNG, HEIC, TIFF, and GIF sources at or below a 2560-pixel
  longest edge are retained as received. Oversized file/data stills are
  downsampled to that limit; images with alpha are encoded as PNG and opaque
  images as JPEG. Animated sources keep their animated bytes. Image-object
  imports, including rendered PDF pages and screenshots, use alpha-aware
  PNG/JPEG encoding rather than this file passthrough rule.
- Backups contain Arras's stored media, which may be resized or re-encoded. They
  are layout backups rather than archival copies of the originals.
- Import summaries show accepted, skipped, and failed counts, with up to three
  specific problem descriptions. Failures appear before skipped-file details.

### Menu bar, Settings, and automation

- Clicking the menu bar icon opens **Quick Controls**: a map of the current
  display with your widgets on its wallpaper (click one to edit it, drag it to
  move it, pinch on a trackpad to resize it; drags snap to the screen's edges
  and centre and to other widgets, with guide lines, unless Snapping is off or
  you hold Command or Option; VoiceOver offers Move Left, Right, Up and Down),
  a show/hide-all switch, Add, one-tap Saved Setup switching with
  Undo, the active decoration (App Store edition), and a row per widget to
  hide it or step its slideshow. Right-click or Control-click opens the full
  status menu.
- The full status menu groups commands under **Add**, **Widgets**, and
  **Options**, followed by a compact native Undo/Redo icon row and removal
  recovery. Settings and Options follow, with Quit last. Undo/Redo retain
  action-specific accessible names, hover help, and Cmd+Z/Shift+Cmd+Z.
  Optional Add, privacy, and global-visibility commands can be shown or hidden
  in **Settings → General**; Open Arras, Add Photos or Videos, Settings, and Quit
  remain available.
- The Arras window opens at 664 × 510 pt with a sidebar: **Desktop** (every
  widget as a list or grid, with search, filters, multi-select and a drop
  area), **Decorations** (App Store edition), **Reference**, Saved Setups, and
  **Settings** (General, Controls, Backup, Privacy, Pro, About). The sidebar
  collapses to icons in narrow windows. The window moves to the active desktop
  Space when opened.
- Selecting a widget edits it in place. Its look is previewed on the wallpaper
  of the display it sits on, and the controls sit in tabs: **Style** (looks,
  shape, corners, shadow, mat, border, advanced), **Effects** (App Store
  edition), **Position**, **Photo** (crop and rotate, Photo Tools, Show in
  Finder) and **Behavior** (double-click action, playback, slideshow timing).
  Crop and rotate keep an explicit Apply because they rewrite the stored image.
- Launch at Login, status-item hiding, snap options, and a rebindable global
  show/hide shortcut are available. The shortcut does not require Accessibility.
- Seven App Intents add a photo, toggle global visibility, show or hide a named
  widget, change named-widget opacity, and navigate a named Space. Failed
  imports, writes, and slideshow advances return errors to Shortcuts;
  already-satisfied visibility and opacity requests succeed.

### Updates

- **Mac App Store edition (primary):** Updates are delivered and verified by
  Apple through the Mac App Store. **Settings → About → Check for Updates** opens
  the Mac App Store Updates page.
- **Final direct-download edition (2.6.0):** Retains the verified HTTPS
  in-place updater solely to deliver 2.6.0 from earlier direct builds. Version
  2.6.0 is the final direct release and receives no further updates; use
  **Move to App Store…** for ongoing updates.

### Privacy, permissions, and presence

- **Mac App Store edition:** Declares **Data Not Collected**
  (`NSPrivacyTracking: false`, `NSPrivacyCollectedDataTypes: []`). No account,
  no ads, no external crash-reporting service, and no Arras telemetry. Apple
  Vision face/pet detection for Googly Eyes, Film Lab rendering, and Desktop
  Decorations run locally on-device. StoreKit 2 purchases communicate directly
  with Apple.
- **Final direct-download edition:** General usage statistics were removed in
  2.6.0. It counts once when someone chooses to move to the App Store and once
  when the move is finished, with no installation ID, as disclosed in Privacy and
  [SECURITY.md](SECURITY.md#network-behavior). Photos, filenames, paths, layouts
  and personal content are never collected.
- Media and layout state remain in local Application Support unless the user
  exports or copies them.
- Screen-capture exclusion is an optional compatibility request. Modern recorders
  and sharing apps may still capture visible widgets. Hide widgets before sharing
  if they must stay private, and check the sharing preview. AirPlay and HDMI
  mirroring are not covered.
- Optional process-based presence hiding removes widgets (and active Desktop
  Decorations) while Zoom, Microsoft Teams, QuickTime Player, OBS, or Screenshot
  is running. It cannot prove that a share is active and cannot detect browser
  calls.
- Optional fullscreen hiding tears down widget windows, decorations, and
  slideshow timers when the display-frame heuristic detects fullscreen,
  releasing image memory. Auto-hidden menu bars and other display configurations
  can cause false positives or missed detection.
- Photos access is requested only when using the Photos picker or reconnecting a
  Photos album. Screen Recording is needed for interactive region capture on
  current macOS behavior. Accessibility and Full Disk Access are not required.
  Stale macOS application entries whose process has exited do not keep widgets
  hidden; activation also refreshes the presence check.

### Persistence and portability

- Unreadable libraries show a recovery explanation in the **Desktop** tab. Restore
  Backup validates the selected archive and asks before replacing the library,
  preserving its damaged bytes. Ordinary edits remain blocked; failed
  preservation or saving keeps the current library unchanged.
- Widget state is atomically written to `photos.json`. Older schemas decode
  through explicit defaults. If the store cannot be decoded, Arras preserves a
  bounded diagnostic copy and blocks overwriting the unread state.
- A `.arras` archive contains a versioned manifest, referenced stored media,
  portable relative frames, and only the preference groups selected for export.
- Import can merge with or replace a layout. All media is validated and staged
  before a replacement commits; damaged or unsavable input cannot erase the
  working layout. Imported widgets receive fresh identifiers and filenames, and
  machine-specific display bindings are discarded.
- Backup file processing runs in the background. Media is streamed during export
  and staged one file at a time during import. ZIP32 backups must be smaller
  than 4 GiB, with at most 512 MiB per media file; oversized backups return an
  error so you can export fewer widgets. A failed export leaves any existing
  destination backup intact.

### Accessibility and verification

- **Settings → About** and the Arras application menu include a Star on GitHub
  link. About also shows the public star count, fetched when Settings appears
  and cached for an hour, with refresh when the window regains focus. There is
  no separate launch request or polling timer. An unavailable count leaves the
  repository link usable; selecting it opens your browser.
- Settings provides VoiceOver labels, hints, and values for controls including
  icon-only buttons, Pro badges, and sliders. Keyboard navigation reaches the
  Frame inspector, Pro preview sheets, and destructive confirmations.
- Reduce Motion suppresses widget resize, hover-reveal, slideshow crossfade,
  Googly Eyes cursor/wobble motion, Hanging Frames release swing, and continuous
  Desktop Decorations motion.
- Automated coverage includes legacy/current model decoding, persistence and
  archive transactions, media ingest and alpha preservation, display layout,
  StoreKit entitlements, Googly Eyes, Film Lab, Hanging Frames, Frame Materials,
  Desktop Decorations, and edition migration. Multi-display, desktop Space, and
  final visual behavior still require manual testing on macOS.

## Distribution and known limits

- Arras is MIT-licensed open-source software. New builds ship free on the Mac
  App Store (`Arras: Photo Widgets`). Optional one-time purchases: Arras Pro
  (US$9.99), Arras Pro with Reference (US$14.99,
  US$19.99 from 5 January 2027), and the Reference Upgrade from Pro (US$4.99,
  US$9.99 from 5 January 2027). People who paid for the Mac app before it became
  free have everything, including Reference.
- Older direct-download DMG and ZIP releases remain archived on GitHub Releases
  marked as replaced; **2.6.0** is the final direct release. Both the App Store
  edition and the final direct DMG/ZIP contain a universal executable with Apple
  Silicon (`arm64`) and Intel (`x86_64`) slices for macOS 14 or later.
- The final direct app and DMG are Developer ID signed and notarized by Apple,
  with verified app/DMG tickets. Older 2.4.9 artifacts were ad-hoc signed and
  not notarized.
- Appearance, Reference Tools, and Photo Tools fit the parent display, keeping
  footer actions visible and their controls scrollable on short displays.
- The Mac App Store edition is App Sandbox-enabled; the final direct edition is
  intentionally unsandboxed for its in-place updater.
- Arras stores media locally but is not an original-photo archive. Export
  `.arras` backups explicitly for recovery or transfer.
- Per-widget time/weekday visibility schedules are unavailable. Legacy schedule
  values remain readable for compatibility and do not affect visibility.

Release history is recorded in [CHANGELOG.md](CHANGELOG.md).
[SECURITY.md](SECURITY.md) documents App Store privacy, permissions, the final
direct edition's move counter and the retired 2.5.x statistics.
