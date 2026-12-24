# GeoTrace

Personal travel timeline, trip map video studio, and Photo Slideshow + PiP Mini-Map studio powered by your **iCloud Photo Library geotags** (with zero full-photo downloads) and an **Android S23 Ultra companion app**.

## Structure
- `GeoTraceApple/` — Native **SwiftUI** app for **iPhone, iPad, and Mac**
  - `GeoTraceCore/` — Models, Mainland China **WGS-84 → GCJ-02** converter (excluding HK/Macao/Taiwan), Home-Zone filter & Trip Clusterer, and `.geotrace.json` / Google Takeout importer
  - `GeoTraceApp/` — Zero-download `PhotoKitIndexer`, `UnifiedMapView` (Apple Maps + Google Maps + AMap), `MapVideoStudioView` (Mode 1), `PiPSlideshowStudioView` (Mode 2 with Circle / Rounded Square [proportional + free resize] / Star / Sakura PiP), and `TripVideoExporter` (`AVFoundation`)
- `GeoTraceAndroidCompanion/` — Tiny **Kotlin / Jetpack Compose** companion for **Samsung S23 Ultra** to scan local album EXIF geotags and export `.geotrace.json`

## Quick Start on Mac (Xcode)
```bash
cd GeoTraceApple
cp Secrets.xcconfig.template Secrets.xcconfig
brew install xcodegen   # if not installed
xcodegen generate
open GeoTrace.xcodeproj
```
Apple Maps works immediately with no API key. Add your Google Maps / AMap SDK keys in `Secrets.xcconfig` when ready.

## Quick Start for Android Companion (Android Studio)
Open `GeoTraceAndroidCompanion/` in Android Studio and run on your Samsung S23 Ultra. Tap **Scan Local Albums**, optionally **Choose Zips** to add Google Takeout, then **Export .geotrace.json** and share to your iPhone/Mac.
