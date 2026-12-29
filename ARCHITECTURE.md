# Arras architecture contract

Arras is a Swift/AppKit menu bar app with SwiftUI Settings. AppKit owns windows;
SwiftUI reads observable state and calls manager methods. Published behavior is
in [FEATURES.md](FEATURES.md); development changes are in
[CHANGELOG.md → Unreleased](CHANGELOG.md#unreleased).

`input/live source → managed media + PhotoItem → PhotoManager → AppKit windows → Core Animation/AVFoundation`

## Subsystem ownership

Source files below live in `Sources/App/`.

| Area | Owners and responsibility |
| --- | --- |
| Application | `PhotoWidgetOSXApp.swift` is the entry point. `AppDelegate.swift` owns the status item (a click opens the Quick Controls popover, a right-click or Control-click attaches the full status menu for that click only), application commands, import panels and one main Arras window. `MenuBarIcon.swift` renders the shared Arras three-tile vector template menu bar icon. |
| Model and storage | `PhotoItem.swift` owns compatible decoding. `FeatureModels.swift` owns backward-compatible Codable models for Googly Eyes, Frame Materials, Hanging Frames, Film Lab and Desktop Decorations. `ImageManager.swift` owns `PhotoManager`, persistence, windows, visibility, rotation and display state. |
| Desktop rendering | `DesktopPhotoWindow.swift` owns photo panels, dragging, media layers and collage rendering. `FrameStyle.swift` and `PhotoAppearanceControls.swift` own frame types and manager mutations. |
| Starter examples | `StarterExamples.swift` uses bundled example photos and a generated animation through the ordinary local model and window paths after a durable save. |
| Import | `PhotoIngest.swift`, `PhotoImport.swift`, `PhotoImportPolicy.swift`, `ImportBatchResult.swift`, `AnimatedImage.swift`, `PDFImport.swift` and `ScreenshotCapture.swift` validate and normalize input. `MediaModel.swift` and `VideoMedia.swift` own rich-media representation. |
| Slideshows | `SpacePlayback.swift`, `SlideshowEditing.swift` and `SlideshowEditor.swift` own playback state and durable local membership editing. |
| Desktop collages | `DesktopCollage.swift`, `CollageManagement.swift`, `CollageDesktopWindow.swift` and `CollageResize.swift` own grouped photo windows, membership, geometry and scale. `CollageSettingsView.swift` and `CollageAppearancePreview.swift` own drafts and Apply/Discard. `CollageLabels.swift`, `CollageLabelWindow.swift`, `CollageLabelControls.swift`, `CollageLabelWizard.swift` and `CollageFontLibrary.swift` own text, placement and local fonts. |
| Linked sources | `LiveFolderSpace.swift` and `PhotosLibraryCollection.swift` reconcile bounded managed snapshots. `PhotosLibraryModels.swift` retains compatible metadata and snapshot policy independently of PhotoKit acquisition and observers. |
| Placement and runtime | `WidgetSelection.swift`, `WidgetInteraction.swift`, `SnapEngine.swift`, `SnapGuideOverlay.swift` and `DisplayManager.swift` own selection, layout and display placement. `RuntimeActivity.swift`, `WindowCoverage.swift` and `PresenceManager.swift` own energy, occlusion and presence policy. |
| Archives and removal | `LayoutArchive.swift`, `LayoutArchiveImportFlow.swift`, `ArchiveMedia.swift`, `ArchiveZip.swift` and `BackupFormat.swift` own manifests, integrity, staging and portable import/export. `RemovalConfirmation.swift` owns removal confirmation. |
| Edition migration | `MigrationOfferPolicy.swift` owns the January 4, 2027 discount cutoff, the offer-code link and migration copy. `EditionMigrationCoordinator.swift` inspects libraries, hands a copy of the direct library folder to the Store app (`handoffCopyURL(for:)`, `NSWorkspace.open(_:withApplicationAt:)`, or on the Store app's first launch through `DirectAppStoreLaunchWatcher`; Store versions before 2.6.0 can't receive it, so Move opens the listing for them), coordinates completion notifications and handles safe Trash removal. `DirectFarewellSheet.swift` (`!ARRAS_APP_STORE`) owns the final direct edition's one-time farewell and post-migration removal sheets. |
| Main window and commands | `MainWindowView.swift` owns the sidebar and shared `SettingsNavigation`. `ContentView.swift` owns the Desktop list and grid; `WorkspaceEditor.swift` edits one widget in place and embeds `FrameInspector` controls (`FrameInspectorEmbed`) rather than presenting them as sheets. `QuickControls.swift` and `DesktopMap.swift` own the menu bar popover and its display map; a map drag moves the real window through the same collage-aware path as a desktop drag. `ReferenceDesk.swift` and `StudyCanvas.swift` own Reference study tools, which never modify library images. `StudyMath` (values in CIE L*, palette clustering, 3 × 3 colour sampling, canvas-to-image mapping, measuring, grid lines) and `DrawingPlanner` are pure and tested; overlays are drawn in image space so they follow zoom and mirroring. Reference views read `PhotoManager.studyImage(for:maxPixel:)`, which shares the thumbnail cache but keeps the photo's own proportions; square `thumbnail(for:)` images are letterboxed and must not feed study tools. The direct edition passes `fullTools: false` with no upgrade action, which hides the Reference-tier tools rather than showing them locked. `PhotoRowView.swift`, `PhotoToolsView.swift`, `PreferencesView.swift` and `PrivacyView.swift` (a Settings topic) compose the remaining views. `HotKeyManager.swift`, `ArrasIntents.swift` and `MenuBarCustomization.swift` expose external commands. |
| Updates (direct only) | `Updater.swift` owns checks, notifications, download validation, installation and rollback for the final direct-download edition. `UpdateStatusView.swift` presents live status. |
| Move counter (direct only) | `MigrationTelemetry.swift` sends anonymous `move_clicked` and `migration_completed` counts (`event`, `source` and `version` only) at most once each per copy, and retries undelivered ones at launch. Excluded from `ArrasAppStore`; [SECURITY.md](SECURITY.md#network-behavior) owns the payload. The 2.5.x telemetry engine was removed in 2.6.0. |

### iPhone and iPad edition (`Sources/Mobile/`, `Sources/MobileWidgets/`)

In App Review and not available yet; it will join the Mac app's App Store listing.
`ArrasMobile` uses the Mac App Store edition's bundle identifier (`.development`
in Debug) so the two form one universal-purchase listing. It shares
`StudyCanvas.swift`, the asset catalog, `AppStore/ArrasTiers.swift`,
`AppStore/ArrasSync.swift`, `AppStore/EarlyBuyerBridge.swift`,
`AppStore/PrintFraming.swift` and `AppStore/ReviewPromptRule.swift` (when
`App/MobileReviewPrompt.swift` may ask for a rating) with the Mac app; it does not
use `PhotoManager`. It declares every iPad orientation in `project.yml` so Split
View and Slide Over stay available beside a drawing app; library images are stored
upright, and `UIImage.studyUpright` guards the study tools, which read `cgImage`.
Each bundle (app and widget) has its own `PrivacyInfo.xcprivacy` (the app's own
defaults, `CA92.1`; the widget's App Group defaults, `1C8F.1`). Archives sign with
automatic provisioning; the development profile can list an Apple-silicon Mac
registered as a device, so no iPhone is needed to archive.

App icons: the Mac targets use the Icon Composer file `Sources/App/AppIcon.icon`
(one flat layer, no glass, shadow or specular; actool also emits the legacy
`.icns` for macOS 14 and 15). iPhone and iPad use
`Mobile/App/MobileAssets.xcassets/MobileIcon.appiconset` (a single opaque
1024-pixel image), because iOS rendered the `.icon` layer inset on a plate.
Both images are the original Arras artwork cropped to full bleed; change the
artwork, not its proportions.

| Area | Owners and responsibility |
| --- | --- |
| Library | `Shared/MobileLibraryStore.swift` owns `MobilePrint` (hand-written decoding, every field after `imageFile` optional), JSON and JPEG storage in the `group.com.yashashwi.arras` App Group (falling back to Application Support when the group is unavailable) and `MobileArtwork`, the one renderer used by the app and widgets. `App/ArrasMobile.swift` owns `MobileLibrary`, which persists every change and reloads widget timelines. |
| Framing | A Mac widget's window takes its photo's shape; iPhone and iPad widgets have fixed shapes, so the frame follows the widget and the photo is cropped. `AppStore/PrintFraming.swift` (Foundation only, unit tested on the Mac) owns `PrintCrop` (visible centre as fractions of the photo plus zoom 1–4× over the cover scale), always re-clamped against the frame being drawn so one stored crop is valid at every size and never leaves an edge empty; `PrintFraming` (one crop per `Shape`: square below a 1.4 width/height ratio, wide at or above it; `syncText` JSON for CloudKit); and `PrintFrameGeometry.frameAspect` for photo-shaped frames. `MobileArtwork` draws `.widget` (fills its space, cropped through `CroppedPhoto`), `.widgetFace` (the frame is the widget: mat to the edges, no shadow or outer corners, the photo window clipped by `ContainerRelativeShape` so its corners are concentric with the widget's) or `.photo` (the photo's own shape, used by the library and Photo Frame). `MobileWidgetFace` is the Home Screen face shared by the extension and the app's true-size `WidgetPreview`/`CropPreview` (which sets `containerShape` to stand in for WidgetKit's), and `MobileWidgetFace.background` makes the widget's container background match the mat so no other colour shows. `fill` off means Show whole photo inside the widget-shaped frame. |
| Widgets | `ArrasWidgets.swift` owns the `ArrasPhoto` AppIntent widget: a chosen photo or a stable hourly shuffle, downsampled to the family's size (times the crop's zoom, at most 2048 pixels; a shuffle timeline covers three hours and decodes each photo once at no more than 1200 pixels) for the extension's roughly 30 MB memory limit, with `FlipPrintIntent` toggling a per-photo flag in the group's defaults (a corner button, shown only for photos with a back note). The gallery preview and placeholder use `SamplePrint`; the widget is configured after it is added. A tap opens `arras-widget://edit?print=<id>&shape=square\|wide` (or `arras-widget://library`), which the app's `onOpenURL` turns into the editor on that crop. The scheme is declared in `Sources/Mobile/App/Info.plist` (generated from `project.yml`) and is distinct from the direct Mac edition's `arras://`. |
| Purchases | `App/MobileStore.swift` owns StoreKit 2 for the three shared products and the paywall. `ArrasTier.access` decides access from verified, unrevoked purchases, the legacy-Pro date rule and the early-buyer marker; on iPad, `ArrasTier.padAccess` makes every Pro feature require Reference. Purchases pass the foreground scene to `purchase(confirmIn:)` where available. Only choosing a Pro look is gated, never rendering one. A Debug-only `ArrasMobileAccess` default (`pro`, `reference`, `legacy-pro` or `early`) overrides purchases for simulator checks. |
| Sync | `App/MobileSync.swift` owns when sync runs (app activation, two seconds after a local edit, Sync Now) and the Settings sheet. `MobileLibrary` is a `SyncLibrary`; edits made here bump `modifiedAt` and notify sync, while changes applied from sync do not. |

#### iCloud sync (`AppStore/ArrasSync.swift`, `AppStore/MacSyncInbox.swift`)

Prints travel as `SyncedPrint` records plus a JPEG asset in a custom `Arras`
zone of the person's private CloudKit database (`iCloud.com.yashashwi.arras`).
`SyncPlan.make` is the whole merge policy and is pure: the later `modifiedAt`
wins; an item missing on one side is a deletion only if both sides held it
after the last successful pass (the IDs `SyncEngine` stores per device),
otherwise it is new. A failed pass records nothing, and turning sync off
forgets that history, so turning it back on merges rather than deletes. The
history is trusted only when the account, the zone generation and the local
index all match the last successful pass; otherwise the pass merges, because
every device would empty its library. The generation is an `Entitlement` record
named `zone-generation` in the Arras zone (its `source` field holds a UUID), so
a zone deleted in iCloud settings and recreated by any device is recognized by
all of them. Another iCloud account stops the pass with `.accountChanged` until
the person approves adding this device's photos to it.

`SyncIndexFile` loads each device's index. A damaged index is copied aside and
read item by item (`.rebuilt`, remembered until a pass succeeds, so missing
items merge back), and an unreadable one (`.unreadable`) stops sync before
anything is sent. Local commits write the index before changing memory or
deleting photo files. CloudKit's batch calls return normally when single
records fail (full iCloud storage, conflicts), so every per-record result must
be checked; `SyncConflict` leaves the newer server copy for the next pass. A
pass downloads before it uploads, so full storage stops only what the device
sends. Turning sync off advances an epoch that cancels a running pass.
A print that cannot move in a pass (a new local print whose photo file is
missing, a remote record whose asset is missing, or a local save that fails)
is skipped and left out of the history, so the next pass retries it and never
reads its absence as a deletion. A save only starts a fresh record when the
server reports the record does not exist. Each
pass fetches details without assets and downloads only new photos; details-only
edits do not re-upload photos. On the Mac, `MacSyncInbox` keeps synced prints
in `Synced/` beside `photos.json`, never as widgets, until the person adds one
to the desktop.

Constructing a `CKContainer` without iCloud entitlements terminates the app,
and ad-hoc local builds cannot carry them. All CloudKit use therefore goes
through `ArrasSyncAvailability`, which is empty unless the build sets
`ARRAS_CLOUD_SYNC`. The flag and the entitlement always travel together: the
Release configurations of `ArrasAppStore` and `ArrasMobile` sign with
`ArrasAppStore.cloud.entitlements` / `ArrasMobile.cloud.entitlements` and
compile the flag in; Debug and `./build.sh --app-store` (ad-hoc) use the plain
entitlements without it. A signed build therefore needs a provisioning profile,
so archives use `-allowProvisioningUpdates` and the building Mac must be a
registered development device. The container is registered for
`com.yashashwi.arras.appstore` and its `.development` ID. The `Print` record
type (12 detail fields plus the `image` asset) and the `Entitlement` record
type (`grantedAt`, `source`) are deployed to production, including the 13th
detail field, `framing` (STRING: JSON of the iPhone/iPad crops, empty when
both are centred; deployed 12 December 2026). Production and development were
read back and match the fields the code writes. Any later field or
record type must be added in the development schema and deployed before a
build that writes it ships, because production never creates schema itself.

### App Store edition subsystems (`Sources/AppStore/`)

Compiled only in the primary `ArrasAppStore` target (`ARRAS_APP_STORE`):

| Area | Owners and responsibility |
| --- | --- |
| Entitlements and StoreKit | `ArrasTiers.swift` owns the product IDs and the access rules shared with iOS: Pro with Reference includes Pro; its upgrade is sold only to Pro owners and grants Reference only while Arras Pro is owned; an Arras Pro transaction whose `originalPurchaseDate` is before `referenceIncludedBefore` (18 December 2026, also `paidAppCutoff`) includes Reference, in production only, so the sandbox and App Review can always buy all three products; early buyers and local builds get both. It also owns the USD fallback prices and their 5 January 2027 rise. `EarlyBuyerBridge.swift` carries Mac early-buyer status to iOS as one `Entitlement` record in the person's private CloudKit database (written by the Mac after a production `AppTransaction` qualifies, read by iOS at most daily until found or on Restore). Mac purchases anchor StoreKit's confirmation to the key or main window via `purchase(confirmIn:)` on macOS 15.2 and later, because recent macOS rejects a window-less purchase with `invalidPresentationContext`. `ArrasProStore.swift`, `ProUpgradeSheet.swift` and `ArrasStoreKit.storekit` own StoreKit 2 non-consumable `Arras Pro` and `Arras Pro with Reference` purchases (`hasProAccess`, `hasReferenceAccess`) (no free trial; the live-preview sheet is the try-before-buy), early-buyer grandfathering via `AppTransaction.shared` (lifetime Pro) and live-preview unlock sheets. `ARRAS_LOCAL_PRO_UNLOCK` is compiled only into `./build.sh --app-store` local validation builds so the developer's ad-hoc copy keeps Pro without persisting a purchase; Debug, tests and `--app-store-archive` never set it. |
| Free items | `ProItem` and `FreeItemsConfig` (`FeatureModels.swift`) name individual Pro items (`decoration.snow`, `frameMaterial.walnut`, or a whole `feature.*`) and their optional half-open `from`/`until` UTC window. `ArrasProStore.hasAccess(to:)` is the only access check for a Pro item: Pro, or the item being on the current free list. `FreeItemsRemote.swift` replaces the bundled `seasonDefault` with the repository's `free-items.json` (kept equal to `seasonDefault` at release by a test) and the store schedules a timer at the next window boundary. Every change bumps `entitlementRevision`, which `AppDelegate` observes to refresh widgets, decorations and menus. Locked settings stay saved and render plainly; nothing is removed when an item stops being free. |
| Googly Eyes | `GooglyEyesEngine.swift` owns on-device Apple Vision face and pet detection (`GooglyEyesFaceDetector`), `CALayer` eye overlays (`GooglyEyesOverlayController`) and an active-only cursor tracker. |
| Pro frames and hanging | `FrameMaterialRenderer.swift` owns bounded-cache procedural rendering and silhouette masks for all 6 frame materials. `HangingFrameOverlay.swift` owns all 5 hanging hardware styles, top clearance, deterministic crooked tilt and damped `CAKeyframeAnimation` release swing. |
| Film Lab | `FilmLabEngine.swift` owns Core Image stock grading, chemical development progression across all 6 stocks and 3 speeds, drag-shake boost detection and an active-only development scheduler. |
| Desktop Decorations | `DesktopDecorationsController.swift` owns per-screen click-through overlay panels for all 12 seasonal/festival decorations, live widget-frame collision/settling and cursor brush-off. Emitter `beginTime` values use the scene layer's own clock (`sceneLocalTime()`), because a paused-then-resumed scene has a shifted local time and a host-time `beginTime` would start the emitter in the future. Monsoon rain streaks use explicit repeating `position` animations rather than `CAEmitterLayer`, whose particles stayed in a thin band beside the emitter line in this overlay. `DesktopDecorationsView.swift` and `DecorationsTabView.swift` own the dedicated Settings tab with per-decoration access and Free badges. |
| Sandbox migration and system bridges | `EditionMigrationSheet.swift` and `SandboxLibraryImport.swift` own security-scoped direct-library import, per-item validation and linked-source reconnection. A direct copy goes only into an empty Store library; for a non-empty one, `EditionMigrationImporter.packageLibraryForMerge` validates the selected folder and writes a temporary `.arras` archive that goes through the normal backup preflight and selection (`LayoutArchiveImportFlow`, which deletes the temporary archive afterwards). `AppStoreUpdates.swift`, `AppStoreReviewPrompt.swift`, `ScreenRegionCapture.swift` and `PrivacyInfo.xcprivacy` own Apple updates, rating prompts, ScreenCaptureKit capture and the **Data Not Collected** privacy manifest. |
| Study Window | `ReferenceStudyWindow.swift` owns one reusable `NSPanel` (floating level, all Spaces, full-screen auxiliary, `hidesOnDeactivate` off, frame autosaved, opacity reset on close) hosting `StudyCanvas`. It is a tool window like Settings: it reads `studyImage` and never creates or owns desktop widgets. The Reference tab opens it only with `hasReferenceAccess`. |
| Reference boards | `ReferenceBoards.swift` owns `ReferenceBoardLibrary` (`reference-boards.json` beside `photos.json`, hand-written decoding, pruned when widgets disappear), `ReferenceBoardController` (create, float, put away; one board out at a time) and `PureRefImport`, which recovers complete PNG and JPEG streams from `.pur` bytes by following PNG chunk lengths and JPEG segments. Boards hold widget IDs, never copies, and are not part of `.arras` backups. Creating and floating boards require `hasReferenceAccess`. |
| Planned later-release UI (not live in 2.6.0) | `CreditsConsentSheet.swift` and `SharedFramesView.swift` hold pre-upload consent and Shared Frames UI/models staged for later App Store releases; both files are compiled only in Debug, nothing in the app opens them, and the store requests only the three products on sale. |

## Persistence and compatibility

- Production storage remains `~/Library/Application Support/PhotoWidget/` with
  bundle identifier `com.yashashwi.tableau`; renaming the app must not move either.
- `photos.json` is an atomic array of `PhotoItem`. New fields require explicit
  backwards-compatible defaults. Duplicate IDs and corrupt existing data are
  rejected before building dictionaries; failed saves preserve the last valid store.
  An unreadable store publishes a recovery state to Settings. Only explicitly
  confirmed backup recovery may replace it, after preserving its current bytes;
  failed preservation or saving retains the blocked state. A store repaired by
  another writer during recovery is not overwritten.
  Names and double-click actions roll back their model change on failure so later
  setup snapshots and live action dispatch retain the saved behavior.
- Opacity and hover-reveal changes save before altering native appearance or
  caption alpha. Scroll requests use the same manager path as Settings.
  Global Show/Hide commits all affected visibility and fitted
  bounds together, restoring the model on failure and returning actual visibility.
  Parent/member restoration reuses panels already created by collage sync.
- Persist the visible photo frame, excluding shadow/tilt-expanded window geometry.
  Local display bindings stay local; portable archives use relative geometry.
  Settings-width changes calculate the destination first and commit photo,
  active slideshow-frame and collage bounds together. Hidden photos resize their
  stored aspect ratio while preserving their display binding and other display
  profiles. Native window updates follow the successful save.
- Stored filenames are generated identifiers. Slideshows persist ordered files
  and per-image frames; movies own managed video/poster files. Paired Live Photo
  rendering uses PhotoKit collection acquisition with a managed local snapshot.
  Duplication decodes and saves the candidate before creating windows, playback
  caches, timers or source watchers. Failed saves roll back the model and remove
  only newly copied files. Slideshow duplicates share their managed snapshot,
  derive URLs from saved filenames and offset every saved per-image frame.
  Media replacement stages identity, active slideshow-frame metadata, display
  geometry and enclosing bounds in one save before native media/cache changes.
  Failed writes restore the complete model without replacing the decoder/player.
  The manager and window share swap-frame calculation; reference crop/rotation
  contributes to the saved aspect ratio. The committing manager fits the parent
  explicitly, suppressing the swap callback's redundant post-render save.
  Replacement never globally cancels arrangement state. Its conflict check covers
  the affected scene's drags/drop targets, group snapshots, return motion and
  appearance drafts. Conflicting prepared media is discarded with a retry reason;
  unrelated scenes keep their gesture and undo lifecycle.
  Reference image edits use the same affected-scene conflict guard. Their crop/rotation,
  active display/slide placement and enclosing bounds commit together before
  recreating an existing native window; a failed save restores all model changes.
  Hidden photos retain their display binding and other display profiles. Native
  collage synchronization is scoped to the affected parent.
  Notes/source-only changes persist without decoding media or replacing native
  content; unchanged Apply returns without saving. They do not refit geometry or
  invalidate placement history.
  Selection nudge/alignment/distribution uses the same affected-scene guard before
  changing geometry. It never globally cancels drafts or gestures, and synchronizes
  only the selected collages after success or rollback.
  Appearance paste uses that guard for its target photos and parents. Row menus,
  selection actions and Photo Tools share the same eligibility check. A refused
  or failed paste leaves interactions intact; successful paste updates only its
  affected collages, including hidden or position-locked targets.
- Linked sources render managed copies rather than depending on original paths.
  Portable archives strip bookmarks, source paths and Photos identifiers, leaving
  snapshots that require relinking. Generic editing must not change source-owned
  membership, including after asynchronous preparation.
- Additive imports save the combined model once, then activate only the new IDs
  through the same display, presence, collage and media rules as a full load.
  Existing windows, captions, playback caches/timers, source observers/watchers,
  appearance drafts and arrangement history retain their ownership. New photo
  panels enter the saved stack on the active Space without raising old panels
  onto it. Only a full desktop load/replacement resets the desktop generation,
  cancels prior imports and tears down runtime state.
  Creating another backdrop restores foreground caption ordering at its depth
  without refreshing other collages' appearance drafts.
- Desktop collages use media-free parents (`desktopCollage`) and ordinary photo
  children (`collageParentID`). They cannot nest. Manually hidden children retain
  membership and saved geometry but do not contribute to fitting, snapping or
  spacing. Temporary presence/display hiding preserves layout. Membership, proportional resize,
  bulk movement and display restoration preserve one scene; failed saves restore
  models and windows. Archives remap parent IDs; a child imported alone detaches.
  Only referenced fonts from exported widgets enter an archive. Import stages
  fonts before commit and unregisters newly registered fonts on rollback.
  Font-picker imports are permanent reusable library assets. Explicit unused-font
  removal protects saved collages, all open appearance drafts and the current selection.
- Background group dragging translates existing windows without rebuilding their
  local layout or publishing photo-model mutations per event. Release commits the
  accumulated translation once, including slideshow destinations and saved frames;
  failed saves and cancellation restore the original scene. Pointer positions are
  read in screen coordinates, independently of moving window-local event coordinates.
  A settled background drag temporarily attaches visible photos and captions to
  its native panel so AppKit translates them together. Scene coordinates still
  update per proposal. Release, cancellation, menu interruption and placement
  changes detach them before commit or rollback. Independent photo/group resizing
  and an active boundary animation retain explicit panel placement.
  Photo resizing retains the 2.4.9 width-driven geometry. Resize guides do not alter
  scale, and member resizing directly refits the visible boundary in both directions.
  Settings focus never changes a widget's selected depth.
  Borderless photo/background panels override AppKit's titled-window frame
  constraint so floating scenes can cross screen edges without per-panel shifts.
  Geometry updates for a group or resized member share a zero-duration AppKit
  animation context; no implicit animation is added to pointer movement.
  Native server-side dragging is disabled on interactive panels and their views;
  Arras's handlers own move/resize proposals. Placement derives absolute native
  origins from scene geometry instead of compounding an existing native offset.
  Caption panels use position-only updates during translation; text layout changes
  only with appearance or the requested scene size, not rounded native-window sizes.
  An existing visible caption at matching depth/Space behavior follows geometry
  without an active-Space query. Showing or changing its placement retains that
  check so an off-Space collage is never pulled onto the active Space by its label.
- Collage placement overrides member depth and Space behavior at runtime. Member
  rows expose inherited placement as read-only values and route editing to the
  collage, while the saved member values remain intact for detach. Individual
  appearance is editable. Shared stacking actions resolve the effective parent
  depth, including the menu's floating toggle.
- Display visibility is reconciled against connected screens on load. Screen
  geometry changes trigger restoration even when the connected identifiers do
  not change. Grouped children use their parent’s effective depth for actions.
- Collage borders draw entirely outside the group body and scale with the scene;
  the window reserves enough canvas to avoid clipping the stroke. Transparent
  groups retain ordinary membership/move/resize behavior while hiding material,
  paper and group shadows. Older settings default to no outside border.
- Starter examples stage local artwork and the entire parent/child scene before
  one durable save, then use normal manager window creation. Failed saves roll
  back only the new model entries and files. The picker separates previewing a
  demo from adding it and explains the real controls it demonstrates.
- The retired Combine Photos model, editor, layout engine and renderer are removed.
  Decode-only migration preserves old media as an ordinary slideshow; retired
  fields are never encoded. Archive import uses that same migration.
- The retired Bubble/Polaroid container renderer, editor and gestures are removed.
  A decode-only marker drops their empty parent records on load/import; child
  photos retain media, geometry and personal appearance as standalone widgets.
  Retired parent/pin fields are never written into new stores or archives.
- Legacy per-photo schedule values remain decodable and do not affect visibility.
  Termination saves synchronously on the main actor; shutdown must not depend on
  a later `Task`. Storage migration never overwrites a destination with a layout.
- The direct edition's move counter keeps only small `migration.counter.*` flags in
  `UserDefaults`; a failure there must never modify or block widget data. A
  leftover 2.5.x `Telemetry/` folder stays out of backups and App Store moves.
- Tests inject `PhotoManager(storageDirectory:)` or `ARRAS_UI_TEST_STORAGE_DIR`.
  `ARRAS_UNIT_TESTING=1` also isolates hosted startup and disables updater,
  hotkey and normal window startup. Test cleanup is limited to scratch storage.
  A `--ui-testing` launch without a nonempty test path gets per-process temporary
  storage rather than opening/migrating the personal library. Explicit directories
  retain priority, and ordinary launch storage remains unchanged.

## Saved desktop setups

`SavedSetups.swift` stores named local model snapshots and the desktop from before
the last setup switch in an atomic `setups.json`. Setups share existing managed
media and font files; garbage collection must check both active and saved references.
Unreadable setup metadata blocks deletion. Switching validates file availability
and stages both versions of the recovery slots in `setups.json`. The active
`photos.json` selects the matching version by SHA-256. An interruption before
the active write leaves the old slots in effect. An interruption after that
write leaves the new slots in effect. Arras consolidates the slots before a
later active write and rebuilds windows after the active model commits.
Saving settles provisional gestures only after the setup write succeeds; switching
leaves cancellation to the desktop installer after the active-model commit. Failed
recovery/setup or active-store writes retain gesture ownership and native geometry.
Global preferences remain separate. Portable `.arras` export is still explicit.

`RemovedWidgets.swift` records removals and consumes recovery through the same
transaction as setup switching. Recovery media and fonts remain protected across
relaunch. Recovery merges missing IDs into the current desktop, preserves later
edits and additions, and rejoins detached children only if they have not moved to
another collage. Its durable addition shares import runtime restoration, preserving
unrelated windows, playback, appearance drafts, import generation and arrangement history. Recovery
fits affected parent bounds from current committed member geometry before saving;
conflicting gestures, return motion or affected appearance previews are left intact
for retry. The same scene-specific interaction guard protects each case; unrelated
drafts remain live and are not written into the recovered model. Failed saves
restore the whole active model without altering native windows or recovery data.
A subsequent successful removal or explicit discard releases
the previous recovery after checking all remaining references. A failed active
write leaves the previous recovery record in effect.
Removal does not globally cancel interactions: missing IDs are a no-op, affected
unfinished scenes wait for retry, and unrelated previews/gestures keep ownership.
After durable removal, only surviving affected parents are synchronized and refit.
Runtime restoration checks the existing Photos permission and installs its one-time
change observer when a loaded setup or recovered widget introduces a live source.

## Dialogs and permission recovery

`AppDialog.swift` owns native alert construction. Actions use descriptive verbs,
explicit cancel/destructive roles and predictable keyboard behavior. Return must
never accept an irreversible action by default. SwiftUI confirmations use native
alerts with the same title and action conventions; keep explanations in message
text rather than long question titles. Collage draft prompts remain window sheets.

Denied Photos access offers **Open Photos Settings**, targeting the Photos privacy
pane, then the general privacy pane and the Settings app as fallbacks. Restricted
access explains the administrator/Screen Time requirement. Background refreshes
never request permission. Library notifications arriving during a download are
coalesced into a follow-up pass instead of overlapping reconciliations.
Downloads resolve the current widget by ID after suspension and retain its latest
appearance and playback choice. Rebuilding the desktop invalidates in-flight
Photos results even when a saved setup restores the same widget IDs. Refresh
must respect manual, parent, display and presence visibility before creating windows.
Completed album downloads wait for an affected collage drag, resize, return
motion or appearance preview before committing. The wait is cancellable and
invalidated by a changed source or desktop; it runs only for pending work.
Unrelated scenes remain editable. Read the latest placement and appearance after
the wait, and recheck the same scene guard at the synchronous commit boundary.
Linked-folder reconciliation uses the same cancellable scene wait, preserves a
slide selected during preparation, and prepares changed files off the main actor.
If the displayed managed filename stays the same, retain its native media and
geometry. Folder-source status changes roll back when persistence fails, including
unavailable, empty and watcher-registration paths.
Photos commits likewise retain the existing native media when its displayed
filename and media representation are unchanged. Metadata and sibling changes
still save normally; a missing visible window can be restored through the usual
visibility guards. An unchanged notification must not refit a completed resize
or invalidate its arrangement history.
Next/Previous slideshow advances use the same affected-scene guard, including
individual drags/resizes, drop targets and return motion. A blocked timer tick
does not change playback or saved geometry; the normal timer continues after
the edit settles. Unrelated slideshows keep advancing.
Resource selection prefers Photos' edited full-size photo/video representation;
unaltered photo/video and alternate-photo resources retain compatibility. Adjustment
data is never treated as media. Cache entries record selected resource-type codes
and source modification dates; older entries revalidate once without discarding
their safe snapshot on failure. Portable archive snapshots omit the cache marker.
Empty/unavailable source-status changes use the same durable-save rule: failure
restores the previous source metadata and retains the existing media snapshot.
The album controller captures a value-only selection in its Sync action before
ending modal tracking; the caller never rereads mutable table selection afterward.

## Windows and collage groups

Capture exclusion retains the legacy `NSWindow.sharingType = .none` request for
compatible capture paths. Apple's current documentation does not support treating
it as guaranteed exclusion from modern recording or sharing. Privacy copy must
state that visible widgets can still be captured and describe manual hiding;
conferencing/fullscreen detection remains a separate heuristic.

- `PhotoManager.windows` is the only desktop-window registry. Panels are
  non-activating and can outlive close while another caller retains them;
  teardown detaches decoded media and players. A collage's `contentView` is its
  only strong surface owner, so a retained closed panel releases its material tree.
  Do not find live widgets by scanning stale retained entries in `NSApp.windows`.
  Hiding a collage cancels its transition and detaches input ownership. Deferred
  desktop double-clicks require the original visible panel/view pair before
  presenting an editor or requesting ordering.
  Native lifetime regressions must drain creation-time autoreleased references as
  well as teardown, or observe after returning to the event loop; a teardown-only
  pool and nested run-loop wait can retain temporary views without a product leak.
- Depth chooses window level; saved stack order chooses order within a depth.
  Behind Icons is locked and cannot receive pointer interactions. At interactive
  depths, position lock prevents movement but retains configured double-click actions.
- Desktop photo/backdrop and collage-label panels suppress AppKit's inferred
  ordering animations. Their layers share explicit scene placement and transitions
  rather than independent window transforms when shown or hidden.
- Hover reveal derives effective alpha from saved opacity, pointer state and
  depth. It must not overwrite configured opacity; reused panels reset pointer state.
- Settings stays normal-level, managed and primary, moves to the active Space,
  disallows tabbing and fullscreen, and is reused by `AppDelegate`. Widgets retain
  their selected depth while Settings is active; activation and Space changes
  restore group order. Closing Settings keeps Arras alive.
- Unbound widgets join all Spaces. Space pinning changes collection behavior;
  public APIs do not provide durable numbered-Space identifiers.
- Desktop collage drafts preview on the actual desktop without altering JSON.
  Close, Cancel and Escape prompt when edits remain. Apply saves typography,
  appearance, depth and Space binding together; failures preserve the saved scene.
  The collage editor is single-use: close clears focus and its hosted view before
  notifying the owner, releasing the observed model even if AppKit retains the
  closed window. The reusable main Arras window keeps its own content.
  Empty-area events under a photo shadow forward to one captured collage target.
  Collage callbacks are wired on every eligible photo window. Bulk movement
  respects inherited locks/depth and translates all slideshow per-image frames.
  Collage menus use a screen-coordinate popup without an owning view, so AppKit
  menu presentation cannot raise the backdrop over photos. Match AppKit's contextual
  placement just beyond the pointer, leaving the opening point outside the menu
  so another click dismisses it. Opening a menu cancels an unfinished background
  drag before tracking. Ordering is repaired
  at menu open/close, without queued tracking-loop work.

## Rendering and resource use

- GIF/APNG uses render-server `CAKeyframeAnimation`; muted video uses
  `AVPlayerLayer`. Hanging Frames release swing uses a damped
  `CAKeyframeAnimation` and disables swing under Reduce Motion. Do not introduce
  a perpetual app-side frame timer or display link when no interactive effect is
  active.
- Googly Eyes pointer tracking, 3D Depth Parallax, and Film Lab development all
  enroll in `RuntimeActivityPolicy` and `WindowCoverageMonitor`. They use the
  window's `effectsActivityDecision`: fully occluded, at least 85% hidden by app
  windows (`WindowCoveragePolicy.mostlyHiddenFraction`),
  `.serious`/`.critical` thermal pressure, sleep, or Reduce Motion pause the
  pointer observer, blink scheduler, and film ticks immediately. Low Power Mode
  and unplugged battery at 20% or below pause film ticks but not Googly Eyes or
  3D Depth (`allowsInteractiveEffects`): they only work while the pointer moves,
  and frozen eyes were reported as a bug in 2.6.0. A partly visible widget keeps
  its interactive effects, because the pointer can still reach the visible part.
  Sleepy blink uses a single shared tolerant timer firing one-shot blinks (no
  infinite Core Animation loops). Film Lab ticks only for visible, unpaused
  prints (`0 < progress < 1`) and renders one catch-up frame on resume.
- Window coverage ignores the system screenshot overlay (`screencapture`,
  `screencaptureui`, Screenshot): a display-sized window above the screen-saver
  level from those owners is a capture UI, not an app covering the desktop, and
  counting it froze Googly Eyes and 3D Depth during every screenshot.
- Desktop Decorations use one click-through panel per display. String lights,
  diyas, Holi dust, cobwebs and rain streaks animate on the render server with
  no app-side frame loop; snow, petals, leaves and rain droplets step pooled
  layers from one `CADisplayLink` (20–30 fps under Low Power Mode, low battery or
  `.serious` thermal pressure). Motion pauses only when every panel is fully
  occluded, the screen sleeps or locks, Reduce Motion is on, thermal pressure is
  `.critical`, or presence hiding applies; partial photo coverage never pauses
  them. Off, or a decoration this Mac cannot use (not Pro and not on the free
  list), tears down all panels, links and pointer taps.
- `PhotoManager.syncDesktopDecorationTargets` sends `DecorationTarget`s keyed by
  photo ID, with the rendered tilt, corner radius and cutout-sticker state, on
  every `onPhotoFrameChanged`, including each live drag step. Settled snow is
  never keyed by position. Drifts move with their photo at once; shedding is
  judged once per rendered frame from the motion accumulated in that frame, so
  mouse event rate does not change how much falls. Anchored decorations
  translate their per-photo layer groups and rebuild only when the photo set,
  a size, tilt or corner radius changes. `onVisualGeometryChanged` belongs to
  collage management.
- Procedural visual caches (`SubjectCutoutEngine` 96 MB + 24 MB masks,
  `FrameMaterialRenderer` 64 MB, `FilmLabEngine` 32 MB, `PhotoBackNoteRenderer`
  24 MB, `HangingFrameOverlay` 16 MB) are byte-bounded `NSCache`s evicted on
  macOS memory pressure (`DispatchSource.makeMemoryPressureSource`), downsampled
  to display backing scale, and deferred during live drag resize (`mouseUp`
  re-render).
- Occlusion, sleep, thermal pressure, Low Power Mode and unplugged battery at
  20% or below feed one playback policy. Partial coverage uses one shared metadata
  sample every half second, only while eligible visible dynamic widgets exist.
  Known caption and alignment panels are excluded from covering-window
  candidates, including brief ordered-out metadata lag, because their transparent
  canvases span the media they annotate.
  Display-sized Dock-level surfaces are also excluded only after their owner PID
  matches the running `com.apple.dock` application and their bounds span a Quartz
  display rectangle. Ordinary app panels, unknown owners and the actual Dock strip
  remain covering candidates; AppKit's full-occlusion signal remains independent.
  Other overlapping windows continue to pause decorative playback (GIFs, videos,
  Space rotation). The same sample also measures the hidden share on an 8×8 grid
  for interactive effects.
- Hidden/presence-suppressed widgets release windows and rotation timers. Fullscreen
  exit restoration waits for a stable observation; its transition guard is separate
  from the optional fullscreen-hiding preference, which defaults off.
- Desktop photos keep their own windows and shape masks. Frame,
  border, mat, shadow and tilt geometry use the same authoritative visible footprint.
  Snap/align/distribute use that footprint, not shadow margins; bulk layout stays
  on one display and rejects newly introduced overlap.
- Slideshow membership changes save before repaint or unreferenced-file deletion
  and keep at least one image. Saved rotation intervals remain compatible.
  Playback order, interval and sizing commit before changing timers or cropping.
  Next/Previous decode the destination and save selection/history before swapping
  media; decode/write failure preserves the current image and selection.
  Native timers use integral seconds so very large custom values cannot overflow
  a floating-point nanosecond conversion; the five-second minimum is unchanged.
  An out-of-range saved slideshow selection resolves to its first image before
  Settings or playback uses it; valid selections and all media remain unchanged.
- No memory-pressure-specific collage eviction or near-zero idle guarantee is
  established. Native materials, large libraries and sustained media playback
  require hardware measurement and visual review.

## Import, archive and UI boundaries

- UI backup export captures model, preferences and display geometry on the main
  actor, then hashes and streams managed files on a cancellable worker. ZIP32
  arithmetic is checked before writes; same-volume replacement preserves an
  existing backup on failure. Trailing data descriptors retain compatibility with
  2.5's central-directory reader. Import reads a bounded directory and one payload
  at a time through a retained file handle, so truncation fails without mapping a
  mutable source. Media files are capped at 512 MiB, total ZIP/staging bytes at
  UInt32.max, manifests/directories at 16 MiB and fonts at 20 MB. Preflight I/O and
  decoding run in a worker; display adaptation and the durable model commit stay
  on the manager's actor. Finder-opened archives retain sequential confirmations.

- Prepare media off the main actor, then validate/stage all resources before one
  durable merge/replace. Reject malformed, empty or unsavable replacement input
  without erasing a working layout; rebuild windows and clean old media only afterward.
- Each resource records its own fidelity: unchanged video bytes and a generated
  poster have different provenance. Archival export preserves managed bytes,
  not originals lost before ingest. Standalone videos are capped at 512 MiB;
  linked folders at 200 images / 256 MiB, with a current-image retention exception.
- Import gives fresh IDs/filenames, validates managed paths and archive versions,
  and restores geometry onto visible displays. Optional preferences require an
  explicit choice separate from widget import.
- A row click expands details; its checkbox changes selection. Global controls
  belong in Preferences, presence controls in Privacy, and detailed appearance
  in Frame. Icon-only controls need accessible labels, hints and values.
- Selected removal is transactional. Settings may remember confirmation opt-out
  and Preferences can restore it; menu removal always confirms. Menus rebuild
  lazily from the authoritative model when opened.

## Updates and release ownership

`AppDelegate.current` is a weak reference registered by the actual SwiftUI adaptor
at startup. SwiftUI owns `NSApp.delegate`; updater activity, Settings actions and
App Intents use the registered Arras owner rather than casting that wrapper or
creating a second manager. Automatic installation waits if the owner is not ready.
The SwiftUI scene replaces its Settings command with the adaptor's existing
window action; it must not open the placeholder Settings scene or compete with
AppDelegate's single-window ownership.

The adaptor owns its in-memory tab/navigation state. Update actions select
Preferences and request one scroll to Updates; ordinary reopening preserves the
selected tab. Notification default actions route update/failure banners there
without another check or installation. Dismissal is inert; announcement links
retain their explicit-click route.

`project.yml` owns configuration; XcodeGen regenerates `Arras.xcodeproj`.
The deployment target is macOS 14 and current Settings appearance needs the macOS
27 SDK. **`ArrasAppStore` is the primary free distribution** (`com.yashashwi.arras.appstore`,
with optional `Arras Pro` one-time IAP); `Arras` (`com.yashashwi.tableau`) ships
version 2.6.0 as its final unsandboxed direct-download release with no further
updates. `ArrasAppStore` shares `Sources/App` while excluding `Updater`,
`DownloadTask`, `InstallLocation`, `StorageMigration` and `MigrationTelemetry`
from its source membership. Its `ARRAS_APP_STORE` condition
selects the Store lifecycle, Pro entitlements, Googly Eyes/Pro rendering,
Preferences and privacy disclosure. Store-only code and resources live in
`Sources/AppStore`; Store-specific tests live in `Tests/AppStore`.
Debug adds `.development` and uses a separate visible app name. Both schemes
retain the `Arras` Swift module.

The Store library is container-local. `SandboxLibraryImport` and
`EditionMigrationSheet` stage referenced media and fonts from the direct library
(`~/Library/Application Support/PhotoWidget`) once it has been handed over:
either the direct edition opens a copy of that folder with the Store app, and
`application(_:open:)` receives it with a Launch Services sandbox extension, or
the person selects it in an Open panel. The copy
(`~/Library/Application Support/Arras Move to App Store/PhotoWidget`, an APFS
clone) is required: macOS rewrites a delivered home-folder path to the receiving
app's own container when the same relative path exists there, and the Store app
always has its own `Library/Application Support/PhotoWidget`, so the original
folder would arrive as the Store library itself. The direct edition removes the
copy when the move finishes, or at its next launch while the Store app is closed. The sheet opens on a confirmation step;
nothing is copied before the person confirms. Validation is per item: unreadable
items (and members of an unreadable collage) are excluded everywhere they appear
and listed, the rest commit atomically, and the completion broadcast carries
both counts and the source folder (`totalItems=N;skipped=M;source=/path`, path
last). A direct edition acts only when `source` is its own library folder or the
copy it handed over, and
never offers to trash that folder while skipped items remain in it.
`MigrationModalPresenter` sizes its sheets and panels from the SwiftUI content's
reported size *after* layout (`sizingOptions = []`); `.preferredContentSize`
resized the window inside the layout pass and AppKit aborted the app with a
constraints-pass loop. A library with nothing readable leaves the destination
untouched. Old folder grants are stripped and linked folders and Photos albums
are listed for sandbox reconnection. `ArrasAppStore` never reads the direct
library without a handoff or selection, and never copies telemetry state.
Photo/PDF reads balance security-scoped access; persistent folder grants are read-only.
Store region capture uses ScreenCaptureKit after transient selection overlays close.
`AppStoreUpdates` opens Apple's Updates page; no executable download helper is linked.
In 2.6.0, `PrivacyInfo.xcprivacy` declares `NSPrivacyTracking: false` and
`NSPrivacyCollectedDataTypes: []` because Vision detection runs on-device and
StoreKit talks directly to Apple.

CI (`.github/workflows/ci.yml`) is streamlined for the App Store distribution: a
fast `documentation` job runs product-metadata, release-notes and Python script
tests, and one focused macOS `app-store` job generates `Arras.xcodeproj`, runs
`ArrasAppStoreTests` and validates `./build.sh --app-store`. Obsolete
GitHub-release-only workflows (`build-intel.yml`, `release-audit.yml`) and heavy
direct/XCUITest CI legs are removed.

Build provenance binds the selected target and distribution as well as source inputs.
The bundle validator defaults to direct distribution, so the existing GitHub
packager/notarizer rejects Store bundles. Store validation additionally checks both
sandbox slices, API-reason privacy declarations, disabled telemetry and absence of
Debug exceptions. Store builds/archives stay in `build/app-store`; never upload
Store apps or archives to GitHub Releases. TestFlight is tested before App Review,
submission uses manual release, and `tryarras.tech`'s main button links to the
free Mac App Store website custom product page.

Every app build snapshots application/build inputs before compilation and verifies
that snapshot before stamping the signed bundle. `build.sh` anchors itself to its
own checkout, regenerates the project, builds both CPU architectures and rejects
source mismatches. ZIP and mounted-DMG verification compare all app bytes and
symlinks to the validated build. `--pilot BUILD` explicitly enables telemetry in
that private artifact and disables public updates. The 2.5.0 Release configuration
enables limited statistics too, while retaining the normal updater. User-facing
release names use the marketing version.

Developer ID distribution is a post-build operation. `notarize_distribution.py`
validates the original build, signs a separate copy without restamping source
metadata, and records its startup script digest in the distribution receipt.
Changing that script during a run stops further work and promotion; saved request
IDs can be resumed with the revised script. Its
durable state binds the original bundle inventory, certificate/team configuration,
frozen upload hashes and Apple request IDs. Pending requests resume rather than
uploading again; an OS process lock serializes a work directory and unknown upload
outcomes require inspection. Successful app and DMG results must match their
uploaded bytes. Tickets, both signatures and platform
policies are checked before atomic promotion of a new output directory. A
completed directory move interrupted before state save is revalidated; unrelated
existing output remains intact. This receipt supplements the compilation digest.

Both update installation modes honor the selected cadence (Daily by default,
including Never). Wake/activation and a tolerant timer check elapsed due time.
Failures have a persisted 15-minute retry floor; successful checks alone update
last-checked status. Manual checks remain available and notification permission
is requested only when needed. Notification eligibility is checked before and
after status lookup and permission requests; cadence or automatic-mode changes
suppress stale scheduled alerts without acknowledging them. Only accepted submissions persist their
deduplication marker. Manual and automatic installs share HTTPS,
checksum, ZIP, version, pinned Developer ID identity, quarantine handling and
rollback validation. Turning automatic installation off mid-download prevents
installation. The helper keeps the prior app until the expected version at
the destination writes a health marker after local startup yields to the main
queue.
Automatic replacement also waits for all active media-import scopes, including
Photos downloads, ordinary files, replacements and linked-folder reconciliation.
The main-actor count is balanced with `defer`, so overlapping imports cannot clear
one another's protection; UI status text is not the import-lifetime authority.
It also checks the manager's live arrangement state: photo/member drags, group
move/resize snapshots, return motion and appearance drafts. The same guard runs
before download and after asynchronous download/verification; explicit manual
installation retains its existing behavior.
`ContentView` observes the toolbar/empty-state Photos selection at one common
ancestor. Its download scope starts with the selection and captures the desktop
generation before the async transfer; results cannot enter a newly restored setup.

Every release has reviewed `release-notes/<version>.json`. CI rejects missing,
mismatched or placeholder copy. The release runner normally builds, notarizes and
uploads artifacts, then writes the published ZIP's URL/checksum and reviewed
notes into `appcast.json`. An explicitly authorized publication of preverified
local notarized output must first match GitHub's uploaded asset digests against
the distribution receipt. The feed always describes those exact published bytes.
Published assets are immutable; fixes receive a new version rather than replacing
files already downloaded or referenced by a checksum.

| Document | Maintained responsibility |
| --- | --- |
| README.md | Concise overview, Mac App Store download, open-source/final-direct status and starting points |
| FEATURES.md | Task-based guide for the checkout's version, with planned work clearly labeled |
| docs/APP_STORE_METADATA.md | App Store copy, purchases and App Privacy details; release operations stay private |
| ARCHITECTURE.md | Ownership and engineering contracts |
| SECURITY.md | Distribution trust, sandboxing, local data, networking and disclosure policy |
| CONTRIBUTING.md / CLAUDE.md | Contributor/agent guidance and verification |
| CHANGELOG.md / release-notes/ | Unreleased plans and truthful published history |
| product-metadata.json | Stable machine-readable product facts |

GitHub Releases/appcast own release-specific artifacts and digests. The website
consumes the main product contract with a generated fallback cache; it must not
advertise this branch's unfinished work as published. Keep signing/first-launch
facts aligned across app and website. Verification, manual release checks and
latest dated results belong in [CONTRIBUTING.md](CONTRIBUTING.md#release-verification).

## Reference edits

`PhotoReference.swift` owns optional, backward-compatible `PhotoItem.reference`
settings and a shared Core Image renderer. Crop coordinates refer to the original
image before quarter-turn rotation and flips. Sources are never rewritten;
archives carry original managed bytes plus edits, notes and a source link.
`ReferenceInspector.swift` previews a bounded-resolution still and applies a
normalized draft only after a durable model write. A stale reference draft or
failed save leaves the prior edits intact. Preview zoom is not persisted.
Desktop stills, GIF frames, video compositions and thumbnails use the same
transform order. Movies retain source render resolution rather than using their
smaller poster dimensions. Copy Appearance excludes content-specific edits;
duplicate and archive import retain them. Notes and links never enter telemetry.

## Photos download lifecycle

`PhotosResourceTransfer.swift` bridges PhotoKit’s arbitrary callback queue into
async code. A lock serializes chunks, byte limits, cancellation and exactly one
continuation result; cancellation handlers execute outside that lock. Cancellation
before request registration is remembered and forwarded once the request exists.
Collection sync discards staged files on cancellation and retains its previous
snapshot. Download progress is scoped to the active request and desktop generation.
Restoring a desktop advances that generation even when saved widget IDs match.
File, clipboard, slideshow, replacement and linked-folder work checks its captured
generation after preparation; stale results are discarded before any model commit.
Replacements also compare the requested media and slideshow slot after suspension;
they cannot overwrite a later replacement or a newly selected slide. Name and
appearance changes are read from the current model and remain compatible.
The progress panel's Cancel button, Escape key and window close action cancel the
sync task; normal completion clears that handler without cancelling the operation.
Cancelled imports do not present a completion summary.

## Feature discovery

`PhotoToolsView.swift` provides an always-available entry from the Photos header.
It opens the existing appearance and reference editors, exposes copy/paste for a
chosen photo (including collage members), and links to saved setups. Arrangement
instructions describe the actual selection requirements. It does not create
sample widgets or change a desktop merely by opening the guide. Selection actions
occupy a separate row to keep header controls usable at the minimum window width.

## Arrangement history

`ArrangementHistory.swift` keeps up to 50 entries for alignment, distribution,
keyboard nudges, photo moves/resizes, whole-collage moves/resizes, and membership
changes from dragging or Remove from Collage. It includes affected collage parents, children,
per-image frames and display profiles. Undo/redo checks current geometry and group
membership against its expected state, then persists before repainting. It never
restores old media, visibility or names, and failed saves leave both
history and windows unchanged. Desktop replacement clears history. Collage resize
entries also store the dimensions they scale (composition scale, corner radius,
mat and border widths, shadow blur), checking these before restoration. Other
appearance values remain untouched. Active gestures and photo spacing animations
disable undo; controls refresh when photo motion ends. Canceled gestures and failed
commits add no entry. Membership restoration includes affected group bounds and
stacking order, resets independent window behavior on detach, and reapplies parent
visibility and depth on attach. This is not general document undo.
