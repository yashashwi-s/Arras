# Arras security and trust

Arras is free, MIT-licensed open-source software published by
[Yashashwi Singhania](https://yashashwi.me/). This document records verifiable
properties of the current distribution and explains how to report a
vulnerability. The user-facing companion is the official
[Security & Privacy page](https://tryarras.tech/security).

## Obtain and verify Arras

New builds of Arras come from the **Mac App Store** as
[Arras: Photo Widgets](https://apps.apple.com/app/id6824271927?ppid=website-uncropped&pt=129614402&ct=github&mt=12)
(free on macOS 14 Sonoma or later, with optional Arras Pro in-app purchase).
Apple signs, notarizes, sandboxes, and delivers updates for the Mac App Store
edition (`com.yashashwi.arras.appstore`, Apple ID `6824271927`).

Older direct-download builds and the final **2.6.0** direct release remain
archived on [GitHub Releases](https://github.com/yashashwi-s/Arras/releases)
marked as replaced by the Mac App Store edition. The `yashashwi-s/tap` Homebrew
cask installs that same 2.6.0 disk image and gets no later versions.

The final direct-download app (2.6.0):

- requires macOS 14 or later;
- uses bundle identifier `com.yashashwi.tableau` for upgrade compatibility;
- contains a universal executable for Apple Silicon (`arm64`) and Intel (`x86_64`);
- is signed with a Developer ID Application certificate, team `K28DKAV937`;
- is notarized by Apple, with validated app and DMG tickets; and
- receives no further updates, while continuing to work indefinitely without
  locks and offering a one-click `Move to App Store…` migration path.

Open the official DMG and drag Arras to **Applications**, then open it. macOS may
ask to confirm opening an app downloaded from the internet. Historical versions
through 2.4.9 were ad-hoc signed and unnotarized; their verification warning and
**Open Anyway** workaround do not describe the 2.5.0–2.6.0 direct distributions.

The release asset digest and the SHA-256 in [appcast.json](appcast.json) let you
confirm your download matches the published file. Both values come from the
same GitHub publication infrastructure; the updater refuses a ZIP whose SHA-256
does not match its feed. The source also requires the extracted app to carry
the official Developer ID Application signature for team `K28DKAV937` and
bundle identifier `com.yashashwi.tableau` before installation.

New local builds record a digest of application/build inputs before signing.
Packaging verifies this against the current checkout and compares extracted ZIP
and mounted DMG contents with the validated app. This records build provenance;
it does not change the ad-hoc signing or notarization status. Private test builds
display their build number and cannot install public updates.

The separate Developer ID distribution postprocessor signs a copy of a verified
build, checks the certificate team and both architectures, and uses a Keychain
profile for Apple uploads. It preserves submission IDs while Apple is processing.
Only accepted results for the uploaded archive hashes, valid stapled app/DMG
tickets, platform policy checks and exact packaged app copies permit local output
promotion. Its receipt records the postprocessor digest alongside the unchanged
compilation digest. A pending submission is not a notarized release.

The final direct release, 2.6.0, passed that workflow: Apple accepted the app and
DMG with no reported issues, stapled tickets validate, macOS recognizes Notarized
Developer ID, and the exact ZIP/mounted-DMG app copies match the signed build. The receipt is
`dist/notarized/Arras.notarization.json`. Publication uses these exact
verified files; its updater digest is checked against GitHub’s uploaded asset.

The source is public in this repository. `project.yml` defines the build identity
and entitlements. See [release guidance](CONTRIBUTING.md#build-and-test) for the
automated workflow and the verified local publication path.

## Local data and permissions

Arras has no account, advertising SDK, or external crash-reporting service.
The primary **App Store edition** (Mac, with iPhone and iPad waiting for App
Review) collects no data
(**Data Not Collected**) and excludes the direct edition's migration counter
and updater from compilation. Arras 2.6.0 removed the historical 2.5.x weekly
usage and configuration telemetry engine (`Telemetry.swift`,
`TelemetryRuntime.swift`, and `https://tryarras.tech/api/telemetry/v1`).
Direct-download copies of 2.5.0–2.5.3 still contain it and keep sending weekly
statistics until they are updated to 2.6.0. Version 2.6.0 of the direct download
sends only anonymous move counts (`MigrationTelemetry.swift` →
`https://tryarras.tech/api/migration/v1`, no installation ID or user data) when
moving to the Mac App Store; unit and UI test launches suppress it. Photos and
layout data stay local on your Mac (inside the App Store app container, or under
`~/Library/Application Support/PhotoWidget/` in the direct edition). Imported
media is copied there and may be downsampled or re-encoded; exported `.arras`
files contain those stored copies. The iPhone and iPad edition keeps its
library on the device, in an App Group container (`group.com.yashashwi.arras`)
shared only with its own widgets. Its network use is the App Store (StoreKit
purchases) and, in the cases below, the person's own private iCloud container
(`iCloud.com.yashashwi.arras`).

Opt-in iCloud Sync between iPhone, iPad and the Mac is compiled only into signed
App Store builds (`ARRAS_CLOUD_SYNC`) and stays off until the person turns it
on. When it is on, an Arras Pro owner's photos, looks, names, notes and crops
are stored in that person's own private CloudKit database
(`iCloud.com.yashashwi.arras`, `Arras` zone) and count against their iCloud
storage. The developer cannot read private databases, and Arras runs no server
of its own for sync. After the person signs in to another Apple Account, sync
stops until they agree to copy this device's photos to it. One small
`Entitlement` record (`zone-generation`) with a random ID marks the current copy
of that iCloud data, so devices can tell when it was deleted and started again.

Separately, `EarlyBuyerBridge` carries prior paid Mac purchases to iPhone and
iPad: when the Mac App Store edition verifies (through Apple's signed
`AppTransaction`) that someone bought Arras before it became free, it saves
one `Entitlement` record (`early-buyer`, containing a `grantedAt` timestamp and
`source = "Mac"`) in that person's private CloudKit database
(`iCloud.com.yashashwi.arras`), and the iPhone and iPad app checks for it at
most once every 24 hours until found or on Restore Purchases. It contains no
library data and runs whether or not iCloud Sync is on. Only apps signed by the
developer's team can write to the container.

Neither is collected by the developer, so the App Store **Data Not Collected**
privacy answers still apply: Apple's definition excludes data that stays in a
person's own iCloud and is not accessible to the developer.

The app requests or uses system capabilities only for the feature that needs
them:

- **Photos:** the system Photos picker imports selected assets. iCloud-backed
  selections may be downloaded by Photos.
- **Screen Recording:** interactive region capture runs macOS
  `/usr/sbin/screencapture`. Arras remains usable without it.
- **Notifications:** requested only when an update/announcement banner needs to
  be posted.
- **Launch at Login:** configured through `SMAppService` when enabled.
- **Accessibility:** not required for moving widgets, snapping, the global
  shortcut, or other shipped controls.
- **Full Disk Access:** not required.

The optional screen-capture setting retains a compatibility request for older
capture tools. [Apple describes the underlying window-sharing flag as
legacy](https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none).
Modern recording and sharing apps may still capture visible widgets. Hide widgets
before starting a share if they must stay private, and check the sharing preview.
AirPlay and HDMI mirroring are not covered. Optional conferencing hiding watches
for selected running applications, not for actual capture, and cannot detect
browser calls.

The final direct-download `Arras` target (2.6.0) is deliberately not App
Sandbox-enabled so earlier direct copies can update to 2.6.0 in place. It uses
the hardened runtime. The migration counter and updater details below describe
only that final direct distribution; the 2.5.x weekly telemetry reference later
in this document applies to 2.5.0–2.5.3 direct copies that have not been updated.

### Mac App Store edition (primary distribution, live in 2.6.0)

`ArrasAppStore` is the primary free distribution (`Arras: Photo Widgets`,
bundle identifier `com.yashashwi.arras.appstore`). It runs inside the macOS App
Sandbox, stores photos and layouts in its own container, and uses Apple-managed
updates.

- **On-device processing in 2.6.0:** Photo rendering, Apple Vision face and pet
  detection for Googly Eyes, Core Image Film Lab processing, procedural Frame
  Materials, Hanging Frames, and Desktop Decorations all run locally on-device.
  No photos or widget metadata are uploaded in 2.6.0.
- **Privacy manifests and App Privacy label:** `Sources/AppStore/PrivacyInfo.xcprivacy`
  (Mac) declares `NSPrivacyTracking: false`, `NSPrivacyCollectedDataTypes: []`,
  and required API reasons for UserDefaults (`CA92.1`) and file timestamps
  (`C617.1`, `3B52.1`). `Sources/Mobile/App/PrivacyInfo.xcprivacy`
  (iPhone/iPad app) declares `CA92.1`, and
  `Sources/MobileWidgets/PrivacyInfo.xcprivacy` (iOS/iPadOS widget extension)
  declares `1C8F.1` (App Group `UserDefaults`), both with
  `NSPrivacyTracking: false` and `NSPrivacyCollectedDataTypes: []`. The App
  Store Connect privacy label is **Data Not Collected**. The direct migration
  counter (`MigrationTelemetry.swift`), direct updater (`Updater.swift`,
  `DownloadTask.swift`, `InstallLocation.swift`), and automatic legacy storage
  migration (`StorageMigration.swift`) are excluded from `ArrasAppStore`
  compilation.
- **In-app purchases:** Optional **Arras Pro**
  (`com.yashashwi.arras.pro.lifetime`), **Arras Pro with Reference**
  (`com.yashashwi.arras.pro.reference`), **Reference Upgrade**
  (`com.yashashwi.arras.pro.reference.upgrade`), and prior-buyer verification
  (`AppTransaction.shared`) use StoreKit 2 directly with Apple.
- **Migration from the direct edition:** The Store edition reads
  `~/Library/Application Support/PhotoWidget` only when it is handed to it: either
  the direct edition's **Move to App Store…** opens a temporary copy of it, kept
  beside it in Application Support until the move finishes, with the Store app
  (Launch Services grants that running app read access to that copy), or the
  person selects it in an Open panel. Either way the Store edition copies only
  after the person confirms, and never modifies the previous library. No backup
  is written to Documents. Migration validates every item, skips and lists
  unreadable ones, never copies telemetry state or old
  sandbox-incompatible folder grants, prompts the user to reconnect linked
  Finder folders and Photos albums, and signals the direct edition via local
  macOS distributed notifications only after the import commits, with the moved
  and skipped counts and the imported folder's path (so only the direct edition
  whose library it is reacts), and no other data. Removing the
  old direct app (and optionally its old library folder) always requires
  explicit confirmation.
- **Permissions and capture:** Selected file reads and persistent folder
  bookmarks use security-scoped access. Photos access requires macOS
  authorization. Interactive region capture uses ScreenCaptureKit after its
  selection overlay closes. Release entitlements reject temporary filesystem and
  Debug/runtime exceptions.
- **Planned later-release features (not live in 2.6.0):** Shared Frames (opt-in server-relayed shared frames with sender approval,
  reporting, and blocking) are **not live in 2.6.0**. Before it ships in a
  later release, App Store Connect privacy responses, `PrivacyInfo.xcprivacy`,
  and this document will be updated to disclose the exact data flow.

## Network behavior

Normal widget display, editing, Googly Eyes, Film Lab, Hanging Frames, Frame
Materials, Desktop Decorations, backups, and local imports require no Arras
server.

In the **App Store edition** (live on Mac as 2.6.0; the iPhone and iPad app is in
App Review and not available yet):

- Updates and StoreKit 2 purchases (`Arras Pro`, `Arras Pro with Reference`,
  `Reference Upgrade`, restore purchases, and prior-buyer `AppTransaction`
  verification) communicate directly with Apple.
- **Opt-in iCloud Sync (`iCloud.com.yashashwi.arras`):** Off by default and
  compiled only into signed App Store builds (`ARRAS_CLOUD_SYNC`). When turned
  on by the user, Arras syncs photos, looks, names, notes, and crops directly
  through Apple's CloudKit service in the user's private `Arras` zone. Arras
  operates no sync server and the developer cannot read private CloudKit data.
- **`EarlyBuyerBridge` (private CloudKit `Entitlement`):** In signed App Store
  builds, once the Mac confirms a prior paid download via `AppTransaction`, it
  saves one `Entitlement` record (`early-buyer`, storing a timestamp and
  `"Mac"`, with no library data) to the user's private CloudKit database
  (`iCloud.com.yashashwi.arras`), and iPhone/iPad checks for that record at most
  once every 24 hours until found or on Restore Purchases — even when iCloud
  Sync is turned off.
- Photos library picks and linked Photos albums may fetch iCloud assets through
  Apple's Photos framework.
- Opening Settings on Mac can read the public repository star count from
  `https://api.github.com/repos/yashashwi-s/Arras` (cached in memory for an hour,
  no cookies, credentials, disk cache, or installation UUID; redirects refused,
  64 KiB cap, 3 s / 5 s timeouts).
- **`FreeItemsRemote` (`free-items.json`):** On Mac, the list of Pro items that
  are free for a limited time is read from
  `https://raw.githubusercontent.com/yashashwi-s/Arras/main/free-items.json` at
  launch, every six hours and on wake (ephemeral session: no cookies,
  credentials, URL cache or identifiers; redirects refused, 32 KiB cap, 5 s /
  8 s timeouts). The request carries no user or device data. Only version 1
  files with at most 200 entries are accepted, unknown item names are ignored,
  and the file can only open items to everyone, never lock or charge for
  anything. The last valid copy is kept in preferences; without it the list
  bundled with the app applies.
- No Arras telemetry, migration counter, or direct updater requests exist in any
  App Store binary.

In the **final direct-download edition (2.6.0)** only:

- **Anonymous move counter (`MigrationTelemetry.swift`):** General usage and
  configuration telemetry was removed in 2.6.0. To see how many people move to
  the App Store, the final direct build sends HTTPS POST counts to
  `https://tryarras.tech/api/migration/v1` (`ArrasMigrationCounterURL` in
  `project.yml`; excluded from `ArrasAppStore` at compile time and suppressed in
  unit and UI tests). Each payload holds only `event`, `source` and `version`
  (`"2.6.0"`):
  - `move_clicked`, with `source` `farewell`, `banner` or `menu`, the first time
    someone chooses to move; and
  - `migration_completed`, with `source` `handoff`, when the App Store edition
    confirms that the library arrived.

  Each copy of Arras counts at most once for each event. A count that could not
  be delivered is kept as a small local flag and tried again at the next launch,
  up to 20 times. No installation ID, OS or hardware details, photos, filenames,
  paths or layouts are sent. The client uses an ephemeral `URLSession` (no
  cookies or cache, redirects refused, 5 s timeouts). The server rejects
  unexpected fields or versions, limits requests per IP address with a hash that
  expires after two minutes, keeps daily counts for 400 days and running totals
  without expiry, and can be switched off.
- **Direct updater (`appcast.json`):** Update checks fetch:

`https://raw.githubusercontent.com/yashashwi-s/Arras/main/appcast.json`

Update downloads use the HTTPS GitHub release URL in that feed and GitHub's
download infrastructure. The release URL carries product/version query values;
immediately before each download Arras adds a fresh random `request` UUID. It
is request-scoped measurement data, not a persisted installation or device
identifier. Arras sends no photo, filename, layout, account, or hardware
identifier with an update request.

The updater validates HTTPS, a SemVer version, minimum macOS version, SHA-256,
the extracted app's Developer ID signature and bundle identifier, its embedded
version, and forward-only version precedence before swap. A helper retains the
previous bundle until the expected version at the installation path acknowledges
local startup. A failed launch or health timeout triggers rollback if the same
replacement still occupies the installation path. If it moved, the helper
preserves the previous copy without reopening it. Announcement links open only
HTTPS URLs with a host and no embedded credentials. The installer
stages and validates the downloaded bundle before replacing the running app; it
also removes the staged bundle's quarantine attribute as part of that verified
update flow.

The Arras website is a separate service and may use Vercel Analytics and Speed
Insights. Those website measurements are not embedded in the Arras app.

## Supported versions

Security fixes are published through the **Mac App Store edition**
(`Arras: Photo Widgets`). Version 2.6.0 is the final direct-download
release and will receive no further updates. Before reporting an issue in an
older build, reproduce it on the latest Mac App Store release when it is safe
to do so.

## Report a vulnerability

Do not open a public issue for a suspected vulnerability. Use
[GitHub Private Vulnerability Reporting](https://github.com/yashashwi-s/Arras/security/advisories/new)
and include:

- affected version and macOS version;
- impact and the conditions required to reproduce it;
- minimal reproduction steps or a proof of concept;
- relevant logs with personal data removed; and
- any suggested mitigation.

Reports are investigated as maintainer availability allows. Confirmed issues
will be prioritized according to impact and exploitability. Credit is offered
when desired and appropriate; no fixed response or release deadline is
promised.

## Limited statistics — 2.5.0

> **2.5.0–2.5.3 direct downloads only:** These copies still send the weekly
> statistics described below until they are updated to 2.6.0. They have no
> opt-out setting; updating to 2.6.0 or moving to the App Store edition and
> removing the old app stops the reports. Arras 2.6.0 removed this telemetry
> (`Telemetry.swift`, `TelemetryRuntime.swift` and
> `https://tryarras.tech/api/telemetry/v1`) and has only the anonymous move
> counter documented under [Network behavior](#network-behavior). The App Store
> edition has never included it.

**Arras 2.5.0–2.5.3 enabled limited statistics, with weekly configuration reports.**
The endpoint is `https://tryarras.tech/api/telemetry/v1`. The former
`https://arras.yashashwi.me/api/telemetry/v1` remains a direct compatible API
route, without a redirect, for existing clients.
DEBUG defaults to local payload inspection and supports explicit loopback testing;
there is no third-party analytics fallback.

When enabled, reports contain random installation/event UUIDs, numeric app/build
and macOS major/minor, binary architecture, UTC day, first-use/version milestones
and weekly widget-count buckets in public 2.5.0. The installation UUID links reports within one
installation and survives upgrades while its local file remains. It is not a
hardware fingerprint or an unlinked aggregate. No photos, media, filenames,
paths, EXIF, user text, layouts, desktop/clipboard content, accounts or hardware
identifiers are collected.

Identity/queue files are private, separate from photos and excluded from backups.
Invalid state fails closed. Bounded delivery/retries and a server/Redis kill
switch prevent telemetry failures from affecting widget data. The route rejects
unknown/oversized fields and atomically deduplicates and rate-limits ingestion.
Raw validated events/UUIDs expire 30 days after their UTC day ends; separate
aggregate counts expire after 400 days. Hosting still sees transport headers/IPs;
Vercel runtime logs use the current one-hour retention. Upstash backups are
separate from active-record expiry, as disclosed in the telemetry reference. Website traffic
and GitHub download counts remain separate from app IDs.

[The protocol below](#telemetry-protocol-and-activation) owns the exact payload, exclusions,
limits and storage. Accurate disclosures, retention/deletion
responsibilities and emergency controls must be validated before enabling it.
The direct-distribution version intentionally has no opt-out toggle;
consent/withdrawal controls are not a blocker for that release. Re-evaluate
controls, disclosures and App Store privacy requirements before any Mac App Store
submission. The 2.5.0 Developer ID distribution is described above. Direct distribution remains unsandboxed.

## Telemetry protocol and activation

> **2.5.0–2.5.3 direct downloads only:** `Telemetry.swift` and
> `TelemetryRuntime.swift` were deleted in Arras 2.6.0. This section documents
> the protocol that installed 2.5.0–2.5.3 direct copies still use until they are
> updated. For 2.6.0 direct-only migration
> counting (`MigrationTelemetry.swift` → `https://tryarras.tech/api/migration/v1`),
> see [Network behavior](#network-behavior).

When enabled, Arras sends limited usage and configuration statistics to understand
which features are used and improve the app. It does not collect your photos,
filenames, paths or personal content. No account is required and there is no
advertising. The first version intentionally has no telemetry opt-out toggle.

The random installation ID links reports from one Arras installation. In
technical privacy terminology this is a pseudonymous identifier, not an
unlinked aggregate or an assertion that an installation can never be correlated.
Never advertise this as “no tracking.”

### Architecture and ownership

`PhotoManager successful save → typed broad counts → TelemetryRuntime → TelemetryEngine actor → private local state → first-party HTTPS route → Redis`

`TelemetryRuntime.swift` is the only adapter from widget models. It copies broad
integer counts, never `PhotoItem`, `PhotoMedia`, filenames, URLs, image objects,
bookmarks or user text. Facts are emitted only after a successful durable save
and only if type counts changed. Changes to position, opacity, rotation and
appearance do not enqueue a report. The telemetry actor performs disk and network
work off the main actor; there is no launch wait or termination flush. A single
hourly timer with five-minute tolerance and a wake notification check whether a
reporting period or a retry is due. Initial delivery waits 30 seconds asynchronously.

The current reporting-period snapshot is coalesced while it is still queued, so a first import
can be reflected in the first batch. Once a request begins, its event IDs and
snapshot are frozen and that freeze is persisted across retries and relaunches. Configurations changed after successful delivery appear in
the following week's snapshot in public 2.5.0. This is deliberate coarse sampling.

### Exact schema version 1

Batch keys are exactly `schema_version` (1), `environment` (`production` or
`development`), `install_id` (random v4 UUID), and `events` (1–32 events).

Every event has `event_id` (random v4 UUID for retry deduplication), `event`,
`day` (integer UTC days since 1970-01-01), `app_version`, `build`, `os_version`
(macOS major.minor only), and `architecture` (`arm64` or `x86_64`, the running
binary architecture; Rosetta therefore reports x86_64).

| Event | Additional fields | Frequency / meaning |
| --- | --- | --- |
| `first_run` | `existing_configuration`: Boolean | First launch of telemetry, once locally; existing installs are distinguishable from a new install funnel. |
| `app_updated` | `previous_version`: numeric version string | Once per running marketing-version transition, including downgrades. A same-version build change appears in the next configuration report. |
| `first_widget_created` | None | First successful configured-widget addition after an empty first-run baseline. Importing a backup also counts as configuration. |
| `first_collage_created` | None | First configured collage/container after a baseline without one. |
| `first_feature_used` | `widget_type`: fixed enum below | Once locally per broad widget type first added after the baseline. |
| `daily_configuration` | `configuration`: fixed snapshot below | Public 2.5.0: at most one successful report per installation and Wednesday–Tuesday UTC week. The compatible server additionally rejects duplicate daily snapshots. |

The snapshot has exactly `widget_count`, `collage_count`, and `counts_by_type`.
Each count is one of `0`, `1`, `2-4`, `5-9`, `10-19`, `20+`. The type map has
exactly nine keys: `photo`, `animated_image`, `video`, `slideshow`, `collage`,
`container`, `linked_folder`, `photos_collection`, `live_photo`.

Counts describe configured widgets, including hidden ones and grouped child
photos. Only desktop collage parents use `collage`; migrated combined-photo records use
`slideshow`.
The retired Bubble/Polaroid workflow emits no counts; `container` stays in schema 1
for protocol compatibility and is zero in current builds. Collage adoption is
inferred from a nonzero bucket. There are no widget IDs, per-collage image counts, membership graphs or layout details.

All metadata strings are bounded numeric versions or fixed enums. The server
rejects unexpected keys anywhere, invalid UUIDs/enums/dates/buckets, mismatched
environments, empty/oversized event arrays and bodies exceeding 16 KiB. It does
not truncate and retain arbitrary submitted JSON. The client validates its own
persisted queue again before using it.

### Explicit exclusions

No photos, image bytes or media; filenames, file paths, directory names or source
URLs; EXIF/image metadata; widget contents; user-entered text; layouts, coordinates,
sizes, z-order or membership; desktop or clipboard contents; accounts, email,
names, Apple IDs; serial numbers, hardware UUIDs, MAC addresses, display names or
identifiers, persistent OS/device fingerprints; precise location; IP-derived
profiling; screen contents; click streams, drag paths, resize ticks, session
lengths or playback history. No third-party analytics SDK is added to Arras.

### Identity, local storage and failure isolation

UUIDs come only from `UUID()`, never hardware/macOS identifiers. The installation
UUID is stored as UTF-8 in
`~/Library/Application Support/PhotoWidget/Telemetry/install-id` (0600).
Deduplication flags, version state, retry state and the typed queue live in the
same directory's atomic `state.json` (0600), including attempted event IDs; the directory is created with 0700.
These files are separate from `photos.json` and excluded from `.arras` backups.

The ID survives app upgrades and reinstalls while its file remains. Deleting the
ID file regenerates it; deleting the directory resets both identity and first-use
state. Invalid/unreadable existing identity or state disables that telemetry
engine instead of silently resetting it or overwriting the damaged file. Local
telemetry write failures stop sending and cannot change the photo store.
Decoded scheduling dates and retry counters are checked before use, including
arithmetic bounds; damaged values disable telemetry without rewriting the file.

The queue is limited to 32 events and seven days of history. Successful delivery
is limited to one batch per configured UTC period: a week in public 2.5.0 and a
day in compatible daily-mode pilots. Failures have at most three attempts per UTC
day and at least six hours between attempts. Repeated failures increase the delay
to 12, 24, 48 and 96 hours, then seven days; successful delivery resets it.
Persisted attempt state prevents a relaunch retry storm. Each request has a ten-second timeout and a fifteen-second
resource limit. The actual transport uses an ephemeral session without cookies,
credentials or caches; redirects are refused and response bodies stop at 4 KiB.
A single in-flight guard coalesces concurrent flush calls. Permanent schema/body
rejections discard that batch; offline, timeout, rate limits and server failures
retain it until bounded expiry. There is no promise of complete event delivery.

### Endpoints and emergency switches

Primary URL: `https://tryarras.tech/api/telemetry/v1`.

- `GET`: identifier-free, uncached control response
  `{"schema_version":1,"enabled":true|false}`. Any failure/malformed response
  prevents POST. Disabled collection discards the queue and checks again no
  sooner than 24 hours later.
- `POST`: a validated schema-1 batch. 204 acknowledges acceptance (including
  deduplicated retries). 400/413/415/422 are permanent rejection; 429/5xx are
  bounded retry; 410 disables collection and discards the queue.

App: `ArrasTelemetryEnabled=true` for 2.5.0 and `ArrasTelemetryURL` in `project.yml`.
Release builds create no telemetry engine while disabled. DEBUG defaults to
local-only payload logging. DEBUG can send only to an explicit loopback
`ARRAS_TELEMETRY_LOCAL_URL=http://127.0.0.1:13000/api/telemetry/v1`; it always
labels these batches `development`. Unit/UI test launch paths do not start the
runtime. Release builds ignore that development override.

Server: `ARRAS_TELEMETRY_ENABLED` defaults off; `ARRAS_TELEMETRY_ENVIRONMENT`
explicitly separates production/development Redis namespaces. Redis uses
`ARRAS_TELEMETRY_REDIS_URL`, then `ARRAS_TELEMETRY_KV_URL`, then the website's
existing `REDIS_URL`. Production requires certificate-validated TLS with
`ARRAS_TELEMETRY_REDIS_REQUIRE_TLS=1`. No database URL
or service credential is embedded in the app. Redis calls have two-second
connection/command timeouts, no offline queue and no connection retry loop.

A database switch and the server enable flag can each turn collection off.
Neither requires an app update. No public admin or statistics-reading route was
introduced.

### Server retention, aggregation and abuse protection

The website's `app/api/telemetry/v1/route.js` uses the existing Next route-handler
structure and ioredis dependency. The 2.5.0 server requires
Redis 8+ `HSETEX` and `HEXPIREAT`; unsupported commands fail closed rather than
using a less safe storage path. A provider test database supports both, and the
production database reports them as available. Expiry was tested on isolated test
databases, not separately on production.

Each `day:<UTC-day>` hash owns validated raw events, installation/day snapshot
claims, `_schema`, and the anonymous `_aggregate` JSON object. One `HSETEX` commits
new events, deduplication and updated counters together, with an absolute raw-data
expiry 30 days after that UTC day ends. Only `_aggregate` and `_schema` are then
extended to 400 days. If that extension fails, the committed data still has a
safe expiry; a retry repairs anonymous retention without recounting. A batch can
commit some days before failing, and its stable event IDs make replay safe.

The old Lua sequence was atomic with respect to concurrent requests but did not
roll back command errors. Local Redis and an expiring Upstash test database both
reproduced missing totals after retry, and raw/aggregate writes without expiry.
The new candidate passes every tested command boundary, concurrent retries and
multi-day partial commits. These are controlled runtime errors, not proof of the
provider's actual monthly-quota enforcement timing.

Legacy raw/aggregate hashes remain untouched. On first ingestion for a legacy
day, the server reconstructs counters and snapshot claims from its retained event
ledger. This also repairs an orphaned claim or raw event left by the old partial
write. An aggregate exceeding its available raw evidence raises a reconciliation
error instead of erasing history. The new `_aggregate` contains only marginal
counts for events, baseline, version transitions, feature adoption, version/build,
OS, architecture and broad configuration buckets; it contains no installation or
event IDs and no joined layout. Absolute deadlines are never extended by retries.

Budgets are six POST attempts per installation per UTC day and 10,000 accepted
POST requests per environment/day, plus a global 1,000 route requests/minute
ceiling. Short-lived abuse counters expire within two days. Rotating anonymous
IDs cannot evade the global budget. These limits bound ingestion; they do not
authenticate an installation or guarantee protection against a large denial of
service or poisoned metrics. Configure appropriate hosting edge abuse controls
before enabling production.

The handler never reads/stores IP, referrer, user-agent or cookies and never logs
request bodies or exception details. HTTP hosting still sees IP addresses and
transport headers. Hosting/CDN logs, Redis backups, access permissions and
retention must be audited before production; application TTLs do not delete a
provider backup. Do not use infrastructure logs to profile users.

An authorized maintainer reads only `_aggregate`/`_schema` from each new day hash,
or historical `aggregate:<UTC-day>` hashes, for product totals. Never request the
complete new day hash for a dashboard: it also contains installation-linked data. Website traffic/referrers and GitHub asset-download totals
remain separate from app UUIDs. Compare aggregate first-run → first-widget →
configured reporting-period activity; never transmit an attribution token, website cookie,
referrer or fingerprint into the app. Existing installs, reinstallations,
download retries, missing telemetry and delayed/offline delivery mean this is a
coarse funnel estimate, not person-level attribution.

### Service operation

Public 2.5.0–2.5.3 copies send at most one configuration report per
Wednesday–Tuesday UTC week, starting with the first launch. A copy that was
closed reports at its next eligible launch or wake.

If the service reaches its hosting limits, collection stops and the photo library
is not affected. When collection is switched off on the server, clients clear
their queued reports and wait at least 24 hours before checking again.

The route does not log request bodies or read IP or user-agent headers, and there
are no scheduled exports. Reported totals are accepted reports, not verified
people, installations or active Macs. Raw records must not be published. Provider
logs and backups have their own retention, separate from the expiry times above.

The website's own request and download counters keep short referrer and UTM labels
without IP addresses, full referring URLs, raw user agents, cookies or visitor
IDs. They expire after 90 days and are never joined to an app installation ID.
