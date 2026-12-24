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
   * Route animation styles: **Arrow + Line**, **Dashed Path**, **Mini Car**, **Plane Arc**, **Auto (Car / Plane)**, **Train** + custom route color.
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

## 5. Current Status: What Works vs. What’s Next

### Already Working & Verified in `GeoTrace-v2.ipa`
* Compiles cleanly to unsigned arm64 `.ipa` for LiveContainer (`416 KB`).
* Verified on user’s real iPhone: indexed **103,900 iCloud geotagged items** with zero full-photo downloads.
* All-Time history (2012+) enabled by default + optional Custom Date Range filter.
* Cached `CLGeocoder` stop reverse-geocoding for city & country names + country filter pills.
* Mode 1: `MKMapSnapshotter` + `AVFoundation` MP4 video export & PNG poster export + Photos save + Share sheet.
* Mode 2: On-demand iCloud Featured Photos picker, live slideshow preview, draggable/resizable PiP (Circle / Rounded Square [proportional + free W×H + corner radius] / Star / Sakura), outline, transparency, and MP4 export.

### Planned / Not Yet Wired (Good Next Steps for Claude)
1. **Google Maps SDK & AMap (高德地图) SDK Live Integration:**
   * `UnifiedMapView.swift` currently falls back to Apple MapKit (with GCJ-02 shift when AMap is selected) because the Google Maps & AMap CocoaPods/SPM packages and API keys haven’t been added to `project.yml` yet.
   * Add SPM dependencies + `GoogleMapsBridgeView` (`GMSMapView`) and `AMapBridgeView` (`MAMapView`) + user’s API keys.
2. **Stop Detail Media Showcase & Video Clips in Slideshows:**
   * In `TimelineView`, tapping a trip currently focuses the map; add a dedicated `TripDetailView` sheet showing all stops and on-demand photo/video galleries per stop.
   * Extend `TripVideoExporter` to also composite short **video clips** (`AVAsset`) alongside still photos in Mode 1 popups and Mode 2 slideshows (currently exports still photos).
3. **Custom Home Zone Location Picker & Multiple Homes:**
   * Allow searching/dropping a pin on the map to add/edit Home Zones (currently defaults to Macao with editable radius & toggle).
4. **Offline Persistence of Indexed Geotags:**
   * Persist the indexed `allPoints` array locally (e.g., binary/SQLite/SwiftData) so the user doesn’t have to re-tap Sync iCloud on every app relaunch.
5. **Android Companion Polish:**
   * Add an in-app Google Takeout `.zip`/folder selector directly in `GeoTraceAndroidCompanion` and build a signed/debug `.apk` via GitHub Actions.
6. **CI Speedup:**
   * Add `HOMEBREW_NO_AUTO_UPDATE=1` (or download prebuilt `xcodegen` release binary) in `.github/workflows/build-ipa.yml` to cut build time from ~7 min down to ~1.5 min, and optionally auto-push `GeoTrace.ipa` to the `builds` branch right inside the workflow.
