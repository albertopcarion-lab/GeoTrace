# GeoTrace — Project Handoff for Claude

Use this document to continue building **GeoTrace** without losing any requirements, design decisions, or codebase context.

---

## 1. Repository & Latest Build
* **GitHub Repository (Public):** `https://github.com/albertopcarion-lab/GeoTrace` (branch `main`, latest commit `c612c92`)
* **Local Clone Path on User’s Mac:** `~/GeoTrace`
* **Latest Compiled Unsigned IPA (for LiveContainer):** `https://github.com/albertopcarion-lab/GeoTrace/raw/builds/GeoTrace-v2.ipa` (416 KB, built by Actions Run `#51572499781` on `macos-15-intel`)

---

## 2. User Context & Devices
* **Motivation:** Google Maps Timeline turned itself off for the user since 2019. They want a personal travel timeline powered by the **geotags of their iCloud Photo Library (103,900+ geotagged items starting from 2012)**—without downloading full-resolution photos.
* **Devices:**
  * **Primary:** iPhone 18 Pro Max (installs unsigned `.ipa` builds via **LiveContainer**), iPad Pro (pre-M1), iPad mini 6, Mac (signed into & synced with iCloud Photos)
  * **Secondary:** Samsung Galaxy S23 Ultra (Android) — occasionally takes travel photos synced to Google Photos
* **Home Location:** **Macao** (default Home Zone: `22.1987, 113.5439`, 25 km radius, user-adjustable)
* **User Workflow Preferences:**
  * **Never ship half-baked builds**—all visible controls should be wired and working before compiling.
  * **Always deliver the compiled `.ipa` directly after every build** (e.g., via a 1-tap raw download link on the `builds` branch).

---

## 3. Full Product Requirements

### A. Data Sources (Zero Full-Photo Downloads)
1. **Primary Database — iCloud Photo Library (`PhotoKit`):**
   * Batch-reads `PHAsset` (`location`, `creationDate`, `mediaType`, `isFavorite`, `duration`, `localIdentifier`) directly from Apple’s local metadata index (**0 bytes of full photos downloaded**; verified working on user’s real 103,900-item library!).
   * Streams individual thumbnails / video clips **on demand** (`isNetworkAccessAllowed = true`) *only* for the specific trip/stop opened or exported.
   * Default date range must be **All Time (2012+)**, with an optional custom Date Range filter.
2. **Secondary Database — Samsung S23 Ultra + Google Photos:**
   * **Important API Constraint:** Google deprecated/removed full-library read access (`photoslibrary.readonly`) from the Google Photos Library API on March 31, 2025, and Google Photos API never returned GPS coordinates anyway.
   * **Solution:**
     * Tiny **Android companion app** (`GeoTraceAndroidCompanion/`) scans local S23U `MediaStore` + `ExifInterface` / `MediaMetadataRetriever` (ISO-6709) and exports a compact `.geotrace.json` bundle.
     * **Google Takeout `.json` sidecar parser** (`ExternalImportParser.swift`) backfills historical cloud-only Google Photos metadata (`geoData` + `photoTakenTime`).
     * Deduplication merges iCloud + S23U points chronologically (within 3s & 50m, preferring iCloud).

### B. Home Zone Exclusion & Auto Trip Detection
* Set Home location(s) + exclusion radius (km) to ignore everyday photos at home/city.
* Auto-cluster remaining travel photos into **Trips** (split by time gaps, default 48h) and **TripStops** (15 km spatial clusters).
* Reverse-geocode unique **TripStop centroids** (not all 100k+ photos!) into real **City & Country names** with persistent caching so trips show real names (e.g., `Tokyo → Kyoto`) and Country Filter Pills work.

### C. Multi-Map Engine + Mainland China Support
* **Map Providers:**
  * **Google Maps** (primary global default)
  * **Apple Maps** (`MapKit` — built-in, works out of the box)
  * **AMap / 高德地图** (auto-selected when traveling in **Mainland China**)
* **China Coordinate Fix (WGS-84 → GCJ-02):**
  * Raw photo EXIF GPS is WGS-84. Inside Mainland China, AMap requires **GCJ-02** to prevent 100–500m offset.
  * **Hong Kong, Macao, and Taiwan** are explicitly excluded from the Mainland China shift (`ChinaCoordinateConverter.swift`).

### D. Two Separate Export Studios
1. **Mode 1 — Map-First Journey Video & Poster Studio:**
   * Customize trip, date range, countries, aspect ratio (`16:9`, `9:16`, `1:1`), map provider & theme (`Standard`, `Dark`, `Satellite`, `Minimal`).
   * Route animation styles: **Arrow + Line**, **Dashed Path**, **Walking**, **Mini Car**, **Plane Arc**, **Auto (Walk / Car / Plane)**, **Train** + custom route color.
   * Optional **Photo/Video popup showcase** at key stops.
   * Exports **MP4 video** and **high-res PNG poster** (saved to Photos + Share sheet).
2. **Mode 2 — Photo Slideshow + Customizable Animated PiP Mini-Map *(Separate Function)*:**
   * Pick a specific **Trip** → pick **Featured Photos/Clips** to showcase.
   * Main canvas plays the photo/video slideshow (Ken Burns motion); corner **PiP Mini-Map** animates the travel route in sync.
   * **Full PiP Mini-Map customization:**
     * **Drag-to-move** anywhere on the video frame
     * **Shapes:** **Circle**, **Rounded-Corner Square/Rectangle** (adjustable corner radius), **Star**, **Sakura (🌸 5-petal notched shape)**
     * **Resize:** Proportional scaling for all shapes + **Free Resize (Width × Height)** for Rounded Square
     * **Outline:** Toggle on/off + **Color Picker** + **Thickness** slider
     * **PiP Transparency:** Opacity slider (25%–100%)
     * **Inside PiP:** Independent **Timeline Color**, **Timeline Style**, **Map Provider**, and **Map Theme**
   * Shared vector paths (`PiPShapePaths.swift`) ensure live SwiftUI preview and `AVFoundation` MP4 export match pixel-for-pixel.

---

## 4. Codebase Architecture & File Map

### `GeoTraceApple/` — Native SwiftUI App (iOS 17+ / iPadOS / Mac)
* `project.yml` — XcodeGen spec (`com.geotrace.app`, unsigned iOS arm64 config)
* `build_ipa.sh` — One-command macOS script (`xcodegen generate` → `xcodebuild -sdk iphoneos -arch arm64 CODE_SIGNING_ALLOWED=NO` → `GeoTrace.ipa`)
* `Secrets.xcconfig.template` — Placeholder for `GOOGLE_MAPS_API_KEY` and `AMAP_API_KEY`
* **`GeoTraceCore/` (Pure Swift Models & Algorithms):**
  * `Models.swift` — `PhotoPoint`, `HomeZone`, `Trip`, `TripStop`, `MapProvider`, `MapVisualTheme`, `RouteAnimationStyle`, `VideoAspectRatio`, `PiPShape`, `PiPMiniMapConfig`, `RGBAColor`, `ExternalGeoTraceBundle`
  * `ChinaCoordinateConverter.swift` — WGS-84 → GCJ-02 math + Mainland China geofence (excludes HK/Macao/Taiwan)
  * `TripClusterer.swift` — Haversine distance, multi-device deduplicator, Home Zone exclusion, Trip & Stop clustering
  * `ExternalImportParser.swift` — `.geotrace.json` and Google Takeout `.json` sidecar parsers
* **`GeoTraceApp/` (SwiftUI App & Services):**
  * `GeoTraceApp.swift` — `@main` entry + `@Observable GeoTraceStore` (PhotoKit sync, All-Time date range, background stop reverse-geocoding)
  * `Services/PhotoKitIndexer.swift` — Zero-download 100k+ `PHAsset` metadata reader + on-demand thumbnail & `AVAsset` video loader
  * `Services/ReverseGeocoderService.swift` — Persistent ~5 km grid-cached `CLGeocoder` for unique `TripStop` centroids (rate-limited at 0.65s/req)
  * `Services/TripVideoExporter.swift` — `AVAssetWriter` + `CoreGraphics` + `MKMapSnapshotter` MP4 & PNG exporter for Mode 1 and Mode 2 + Photos Library saver
  * `Shapes/PiPShapePaths.swift` — Shared SwiftUI `Shape` + `CGPath` for Circle, Rounded Square, Star, and Sakura
  * `Maps/UnifiedMapView.swift` — Native Apple `MapKit` implementation + `#if canImport(GoogleMaps)` / `#if canImport(MAMapKit)` adapters + China GCJ-02 auto-switch
  * `Views/ContentView.swift` — 4-tab layout (`Timeline`, `Map Video`, `PiP Slideshow`, `Home & Sync`) + `.geotrace.json` file importer + Custom Date Range toggle
  * `Views/TimelineView.swift` — Interactive map header, live reverse-geocoding status banner, country filter pills, and trip list
  * `Views/MapVideoStudioView.swift` — Mode 1 live preview, route/map/aspect controls, **Export MP4 Video** & **PNG Poster** buttons + `ShareLink`
  * `Views/PiPSlideshowStudioView.swift` — Mode 2 draggable/resizable PiP preview, on-demand Featured Photos picker, full PiP styling controls, **Export PiP Slideshow (MP4)** + `ShareLink`

### `GeoTraceAndroidCompanion/` — Tiny Kotlin / Jetpack Compose App (Samsung S23 Ultra)
* `settings.gradle.kts`, `build.gradle.kts`, `app/build.gradle.kts`, `app/src/main/AndroidManifest.xml`, `app/src/main/res/xml/file_paths.xml`
* `MediaStoreScanner.kt` — Scans S23U local photos (`ExifInterface`) & videos (`MediaMetadataRetriever` ISO-6709) and writes `s23ultra-geotags.geotrace.json`
* `MainActivity.kt` — Single-screen Jetpack Compose UI to scan and share `.geotrace.json` via Android Share Sheet

### `.github/workflows/build-ipa.yml`
* Runs on `macos-15-intel` (switched from `macos-15` arm64 because GitHub’s arm64 macOS pool had long capacity queues; note `macos-14` is deprecated).
* Installs `xcodegen`, runs `GeoTraceApple/build_ipa.sh`, uploads `GeoTrace-LiveContainer-IPA` artifact.

---

## 5. Current Status

`GeoTrace-v2.ipa` is the last build confirmed on a real iPhone. The v3 work below is newer than that build.
Check the latest **Build GeoTrace** run on GitHub Actions before calling any of it verified.
Tests run in three simulator jobs (exports, camera, screens); each uploads its videos or screenshots as `simulator-*`.
Add `[skip ci]` to a commit to avoid cancelling a run in progress.

### Added in v3
* **Offline index:** `GeotagArchive` saves all geotags on the device. They load at launch, and the app re-syncs quietly if the last sync is over an hour old. Home zones, date filter, and map defaults are saved too.
* **Trip details:** tapping a trip opens `TripDetailView` with its map, stops, on-demand galleries, a full-screen viewer, and shortcuts into both studios.
* **Video clips** in Mode 1 popups and Mode 2 slideshows (`ClipFrameReader`).
* **Home zones:** add, move, resize, and delete any number, by search or by tapping the map.
* **Takeout import:** iPhone accepts `.json` files or an unzipped folder. The Android companion reads Takeout `.zip` files directly.
* **Preview matches export:** both use `JourneyTimeline`, `SlideshowTimeline`, `RouteGeometry`, `MapRegionFitter`, and `PiPMiniMapConfig.pixelSize`. Change those rather than either side alone.
* **CI:** builds the IPA and APK, runs core, exporter, and UI tests, and on `main` publishes both files to the `builds` branch.

### Bugs fixed in v3
* Android bundles use fractional-second dates, which the iPhone importer rejected.
* Takeout photos were skipped when `geoDataExif` was 0,0 but `geoData` was valid.
* Star and sakura shapes were upside down in exported videos.
* Exports reported "Saved to Photos" even when saving or encoding had failed.
* Trips spanning most of the globe produced a map region that MapKit rejects.
* Automatic photo picks could come only from the first part of a trip.
* "Auto (Car / Plane)" alternated by leg number. It now flies legs over 300 km and, since v3.3, walks legs up to 1.5 km (`WalkingFigure`; `FrameRenderer.drawWalker` draws it for both preview and export).
* The Android project had no `gradle.properties`, so AndroidX was not enabled.

### Added in v3.2 (from testing on the user's iPhone)
* **Photo picker** (`MediaPickerView`): full-screen grid by day with filters, range select, and any number of slides. Choices are kept per trip.
* **Transitions** (`SlideTransition`): ten styles plus Mix. `FrameRenderer.drawSlides` draws both the preview and the export.
* **No slide limit:** `SlideLoader` loads slides just before they appear, so exports don't hold every photo in memory.
* **Follow camera** (`MapZoom`, `CameraPath`, `JourneyPlan`): Whole Trip, Auto, Country, Region, City, Street, plus single-day videos. Close zooms split stops to trace the walk. `MapStage` stitches map images for the export.
* **Photo popups** (`PhotoPopupStyle`): seven shapes, size, and number of stops.
* **Place name language** (`PlaceLanguage`), including each country's own. Coordinates are never shown as names.
* **Bad connections:** `SnapshotRequest` ends a map request at its own time limit, because `MKMapSnapshotter.cancel()` can leave it hanging. After three failed images the export stops with a message instead of producing a video without a map.
* **Map credit:** Apple's logo is cropped from the map images and redrawn once by `FrameRenderer.drawCredit`. Keep it: Apple requires it.

### Added in v3.4 and v4.0
* **Trip list** (`TripListViews`, `TripEdits`): cover photos, names like "Japan · Tokyo, Kyoto, Osaka", years, search, rename, merge, split, hide. Edits are tied to dates and photo ids, not trip ids, so they survive a new sync.
* **Smarter trips** (`TripClusterer`): up to 7 quiet days far from home stay one trip, unless a photo was taken at home in between.
* **Cards and captions** (`VideoExtras`, `VideoOverlays`, `OverlayRenderer`): shared by preview and export. `VideoScript` maps video time to the main timeline.
* **Music** (`MusicLibrary`, `BeatTracker`, `BeatGrid`, `SoundMixer`): songs come from Files. Slide cuts land on beats. Sound is added to the finished video without re-encoding the picture. Clip sound is optional.
* **Make a Video for Me** (`SmartPicker`, `PhotoScorer`): scores thumbnails with Apple's Vision on iOS 18, and by sharpness on iOS 17.
* **Year in review** (`Trip(year:)`, `WorldMapArt`): a year is a `Trip` made of all its trips. `Resources/countries.json` is Natural Earth 1:50m (public domain), converted from the `world-atlas` package.
* **Interrupted exports (v4.0.2):** iOS can restart its video system mid-export ("Cannot Complete Action"). `writeVideo` writes 10-second parts, redoes a broken one up to four times, shows clips as photos from the second failure on, and joins the parts without re-encoding. Anything called from `prepare` or `render` must cope with going back to the start of a part.
* **Photos on the map (v4.1):** `JourneyPlan.popups` lists what appears and when, any number per stop. `GeoTraceStore.mapPicks` holds the user's own choice per trip; without one, `ShowcasePlan` chooses. `PopupLoader` loads them just in time for the export.

### Added in v4.2
* **Roads and paths** (`RoadFinder`, `RoadPaths`): legs up to 300 km (1500 km by car or train) follow Apple Maps directions, an estimate since photos only mark stops. Answers are cached in `Caches/roads.plist`, "no road" included. Unknown legs stay straight, so everything works offline. Exports wait up to 90 s for missing roads. `GeoTraceStore.followsRoads` switches it off. Coordinates are the displayed ones (GCJ-02 in Mainland China). Progress along a leg is by distance.
* **Trim clips** (`ClipTrim`, `ClipTrimView`): `GeoTraceStore.clipTrims` holds the chosen part by photo id, for both studios. `Trip.trimmed(by:)` copies it onto `PhotoPoint.trim`, which every player, exporter and duration rule reads.
* **Clips play in the map preview**, through `SlidePreviewLoader` like in the slideshow.

### Next steps
1. **Google Maps and AMap SDKs:** need API keys from the user. Until then every provider draws with Apple Maps.
2. **Mode 1 filters:** section 3.D asks for date range and country choices inside the studio. Trip and single-day choices exist there.
3. **APK signing:** CI signs with a throwaway debug key, so uninstall the old companion before installing a new one.
