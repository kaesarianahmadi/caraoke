# Caraoke — Architecture & Component Specification

> **Document Purpose:** Technical reference of the Caraoke iOS codebase (App, WidgetKit Extension, Live Activities, CarPlay Widget Stack, and Core Sync Engine).

---

## 1. System Architecture & Cross-Process Topology

Caraoke is a 100% on-device multi-target iOS application (`Caraoke` + `CaraokeWidgets`) with **no backend relay server**. Cross-process state syncs locally via the App Group filesystem container (`group.app.caraoke.ios`) and shared Keychain access group (for Spotify OAuth tokens).

```
┌────────────────────────────────────────────────────────────────────────┐
│                        MAIN APP (Caraoke Target)                       │
│  - SwiftUI UI (HomeView, LyricsPageView, WidgetSettings, Settings,     │
│    PaywallView, OnboardingView, HelpView, DesignMotion)                │
│  - RideModeViewModel + isolated 4 Hz PlaybackClock                     │
│  - RidePlaybackController (NowPlayingCoordinator & SyncEngine)         │
│  - RefreshLyricsIntent (on-device 25 s LiveActivityIntent sync loop)   │
│  - RideAudioKeeper (CXCallObserver + background queue silent audio)    │
│  - AppleMusicSource (MediaPlayer) & SpotifyAuth / SpotifySource        │
│  - FallbackLyricsProvider (LRCLIB word-sync YAML/LRC + YouTube Music)  │
│  - CaraokeActivityController (on-device ActivityKit updates, 0.6 s)    │
└───────────────────────────────┬────────────────────────────────────────┘
                                │
             App Group Container (`group.app.caraoke.ios`)
             + Shared Keychain (Spotify OAuth tokens)
                                │
                                ▼
┌────────────────────────────────────────────────────────────────────────┐
│                   WIDGET EXTENSION (CaraokeWidgets)                    │
│  - CaraokeWidgetBundle                                                 │
│  - LyricsLiveActivity (Lock Screen, Dynamic Island, CarPlay Mirror)    │
│  - CaraokeWidget (Home Screen: Small, Medium Vinyl+Tonearm, Large)     │
│  - CarPlay Stack (Player, Lyrics, Hybrid — systemSmall)                │
│  - CaraokeControlWidget (Control Center Resync button, iOS 18+)        │
│  - Interactive AppIntents + autonomous Spotify WidgetResync            │
└────────────────────────────────────────────────────────────────────────┘
```

---

## 2. Widget, Live Activity & CarPlay Components

* **`iOS/CaraokeWidgetBundle.swift`** — `@main` `WidgetBundle` declaring `LyricsLiveActivity`, `CaraokeWidget`, `CaraokePlayerWidget`, `CaraokeLyricsWidget`, `CaraokeHybridWidget`, and `CaraokeControlWidget`.
* **`iOS/CarPlayWidgets.swift`** — Three `.systemSmall` CarPlay widget-stack tiles (`Player`, `Lyrics`, `Hybrid`) with interactive `AppIntent` transport & tap-to-resync.
* **`iOS/CaraokeWidget.swift`** — Home Screen widgets (`.systemSmall`, `.systemMedium` via `VinylWidgetView`, `.systemLarge` via `LyricTileView`) backed by `WidgetTimelineBuilder` timelines and automatic Spotify self-repair.
* **`iOS/VinylWidgetView.swift`** — Medium 2×4 Home Screen widget with locked 3-tier geometry (`MediumWidgetTiers`), vinyl disc + turntable tonearm (`VinylTonearmView`), interactive transport buttons, and tap-cover resync.
* **`iOS/LyricsLiveActivity.swift`** — `ActivityConfiguration(for: LyricsActivityAttributes.self)` rendering Lock Screen banner (song-adaptive tint wash, bilingual translation, elapsed/remaining progress bar, refresh button), CarPlay `.small` supplemental mirror, and Dynamic Island compact/minimal/expanded regions.
* **`iOS/CompactLyricsView.swift`** — Centered 3-slot vertical lyric view (`previous` / active middle row / `upcoming`) shared by Live Activities and CarPlay Lyrics/Hybrid widgets with `.push(from: .bottom)` transitions and `.identity` status swaps.
* **`iOS/CaraokeControlWidget.swift`** — Control Center quick `Resync Lyrics` button (`ControlWidgetButton` → `ResyncWidgetIntent`).
* **`iOS/WidgetArtworkBackground.swift`** — Song-adaptive overscanned blurred artwork backdrop or matte OLED/Slate/Ivory theme fill, reusing decoded bitmaps from `ArtworkImageCache`.
* **`iOS/SharedWidgetStore.swift`** — Cross-process App Group file store (`payload.json`, `settings.json`, `refresh.json`) + Darwin notification & throttled `WidgetCenter` reloads.
* **`iOS/WidgetResync.swift`** — Standalone Spotify resync inside `CaraokeWidgets` using `FallbackLyricsProvider` (LRCLIB + YouTube Music).

---

## 3. In-App UI & Motion Components (`iOS/`)

* **`iOS/CaraokeApp.swift`** — `@main` app entry point; starts `CrashReporter` (Sentry + MetricKit) & `Analytics` (TelemetryDeck), applies appearance mode, mirrors bundled Spotify Client ID, and re-ensures Live Activity on foreground.
* **`iOS/DesignMotion.swift`** — Native iOS 26 motion & craft primitives: `Haptics`, `TactileButtonStyle`, `AnimatedSegmentedBar`, `AnyTransition.blurCrossfade`, GPU `ArtworkMeshBackdrop` (`MeshGradient`), `MarqueeLyricText`, `TextShimmer`, `RollingTimeText`, `SonnerToastBanner`, `InlineMorphOffsetControl`, and `ProgressiveEdgeBlur`.
* **`iOS/AppTheme.swift`** — OLED Black / Ivory White / Stage Amber tokens (`onAccent`, `rim`), `ArtworkPalette` (3-color luminance-clamped contrast extractor), `ArtworkImageCache`, `ArtworkProcessor` (shared static `CIContext`), `CoverArtworkView`, `VinylRecordView`, `VinylTonearmView`, and angle-preserving `SmoothVinylSpin`.
* **`iOS/HomeView.swift`** — Unboxed 3-anchor Home screen (32pt SF Pro Display header, Live Lyrics showcase across `Island`/`Lock`/`CarPlay`/`Widget`, compact Stage launcher, tappable floating `DockedPlayerBar` with isolated `DockedProgressHairline`).
* **`iOS/LyricsPageView.swift`** — Full-screen portrait lyrics stage with GPU `MeshGradient` cover backdrop, 1:1 interactive downward drag-to-dismiss, progressive distance blur, `matchedGeometryEffect` active bar, `InlineMorphOffsetControl` + 1-tap `Undo` toast, and isolated `LyricsTimelineFooter`.
* **`iOS/WidgetSettingsView.swift`** — Surface Studio with live blurred artwork swatch, Light/Dark adaptive preview well, turntable preview, and `44×44pt` Bluetooth/CarPlay timing offset stepper.
* **`iOS/SettingsView.swift`** — Grouped Music Sources, Display & Surfaces, entitlement-aware Caraoke Plus status, and Guidance & About.
* **`iOS/PaywallView.swift` & `iOS/PurchaseManager.swift`** — Stage Amber paywall with 3-column horizontal plan grid (`ViewThatFits`), dynamic storefront savings %, animated trial-clarity strip, loading shimmer, and StoreKit 2 + RevenueCat purchase/restore handling.
* **`iOS/OnboardingView.swift`, `iOS/HelpView.swift`, `iOS/SpotifySetupView.swift`** — Visual onboarding, segmented setup guide, and 1-tap / BYO-Client-ID Spotify OAuth flow.

---

## 4. Playback, On-Device Sync & Core Engine (`iOS/` & `Sources/CaraokeCore/`)

* **`iOS/RideModeViewModel.swift`** — Main ViewModel with isolated `PlaybackClock` (4 Hz), deduplicated `@Published` properties, and off-main-thread artwork decode + palette extraction.
* **`iOS/RidePlaybackController.swift`** — Orchestrates `AppleMusicSource` / `SpotifySource` → `NowPlayingCoordinator` → `SyncEngine` → `FallbackLyricsProvider` → `CaraokeActivityController` + `SharedWidgetStore` (with >3 s seek widget re-anchoring and 15 s drift self-heal).
* **`iOS/RefreshLyricsIntent.swift` & `CaraokeCore/LiveRefreshSession.swift`** — On-device 25-second `ContinuousClock` `LiveActivityIntent` continuation loop (`IntentResultContainer<String, Never, Never, Never>`) driving local `Activity.update()` and lyric-boundary CarPlay widget reloads without APNs caps.
* **`iOS/LyricsActivityController.swift`** — On-device ActivityKit lifecycle manager (`0.6 s` line throttle, immediate critical track/play-state updates, bounded `staleDate`).
* **`iOS/RideAudioKeeper.swift`** — Background audio session keeper with `CXCallObserver` and bounded serial-queue recovery.
* **`iOS/CrashReporter.swift`** — Sentry SDK + `NSSetUncaughtExceptionHandler` + `MetricKit` crash reporter.
* **`iOS/AppleMusicSource.swift`** — `MediaPlayer` observer with track-keyed artwork JPEG caching.
* **`CaraokeCore/LRCLIBLyricsProvider.swift`, `LyricsFileParser.swift`, `LRCParser.swift`, `YouTubeMusicLyricsProvider.swift`, `FallbackLyricsProvider.swift`** — Word-timed YAML (`hasWordSync` + `lyricsfile`) and Enhanced LRC `<mm:ss.xx>` parsing, 4-word `compactDisplayLines`, credit-line filtering, disk caching, and LRCLIB + YouTube Music concurrent race.
* **`CaraokeCore/SyncEngine.swift`, `WidgetShared.swift`, `WidgetStateFiles.swift`, `LyricType.swift`, `LyricSegmenter.swift`, `EntitlementModel.swift`, `FeatureFlags.swift`** — Platform-neutral timing, timeline baking, layout budgets, App Group file persistence, and entitlement models.

---

## 5. Configuration, Privacy & CI

* **`CaraokePOC/project.yml`** — XcodeGen project specification (`Caraoke`, `CaraokeWidgets`, `CaraokeCoreTests`; iOS 26.0, Swift 5.9).
* **`CaraokePOC/iOS/PrivacyInfo.xcprivacy`** — First-party privacy manifest bundled into both `Caraoke` and `CaraokeWidgets` (`NSPrivacyTracking = false`, `UserDefaults` `CA92.1`/`1C8F.1`, `FileTimestamp` `C617.1`, `CrashData`).
* **`.github/workflows/ci.yml`** — Runs `core-suite`, `spm-tests`, and `ios-app-compile` as prerequisites before archiving and uploading `testflight` on authorized `main` pushes.
