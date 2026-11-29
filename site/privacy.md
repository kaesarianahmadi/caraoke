# Privacy Policy — Caraoke

Effective date: pending publication review. Contact: support@caraoke.app

## Overview

Caraoke has no user accounts and does not run a backend lyrics relay server. Playback state, lyrics synchronization, Live Activities, and CarPlay / Home Screen widgets run **on-device**. Caraoke connects directly from your device to the third-party services listed below only when needed for lyrics lookup, optional Spotify playback control, crash diagnostics, privacy-focused usage signals, and App Store purchases.

## What the app processes, and where it goes

| Data | Where it lives / goes | Purpose |
|---|---|---|
| Apple Music playback metadata | On-device via Apple `MediaPlayer` | Detect the playing song and synchronize lyrics locally |
| Spotify OAuth tokens and optional custom Client ID | Device shared Keychain (`app.caraoke.ios`); token and playback requests go directly to Spotify | Read currently-playing track/playback state and send transport commands (play, pause, skip) |
| Track title, artist, album, duration | On-device; title and artist sent directly to LRCLIB and YouTube Music (duration also sent to LRCLIB) | Match synchronized lyrics to the playing track |
| Live Activity & Widget state | On-device App Group container (`group.app.caraoke.ios`) | Synchronize lyrics across Dynamic Island, Lock Screen, Home Screen widgets, and CarPlay locally |
| Cached lyrics | Device Caches folder | Offline playback and fewer provider requests |
| Crash reports and diagnostics | Sentry (`NSSetUncaughtExceptionHandler` + Apple `MetricKit`) | Diagnose crashes, watchdog terminations, and non-fatal errors |
| Usage signals | TelemetryDeck | Aggregate, non-identifying feature counts: `paywall_viewed`, `purchase_completed` (product ID), `playback_source` (source type), `ride_started` |
| Purchase and subscription records | Apple StoreKit 2 and RevenueCat | Entitlements, purchase verification, and restore |

## Third parties

- **LRCLIB (`lrclib.net`) and YouTube Music (InnerTube):** Caraoke queries these services directly from your device to match synchronized lyrics using the playing track's title and artist (and duration for LRCLIB). No Caraoke account or user identifier is sent. Their own terms and privacy policies apply.
- **Sentry:** Receives crash reports, MetricKit crash diagnostics, watchdog terminations, and non-fatal error stack traces with basic device/app metadata so we can fix crashes.
- **TelemetryDeck:** Receives the aggregate usage signals listed above without advertising identifiers or personal profiles.
- **RevenueCat & Apple StoreKit:** Manage in-app purchase entitlements and restoration. Apple processes all payments.
- **Spotify (optional):** If you connect Spotify, Caraoke requests `user-read-currently-playing`, `user-read-playback-state`, and `user-modify-playback-state` directly from Spotify. Disconnecting removes stored tokens from your device Keychain; revoke the authorization grant separately in your Spotify account settings.
- **Apple MediaPlayer:** Used locally on-device to read Apple Music playback state when authorized.

## Retention and deletion

- Cached lyrics stay in the app's local Caches folder until cleared by iOS or when you uninstall Caraoke.
- Disconnecting Spotify removes tokens and any custom Client ID from the device Keychain immediately.
- Uninstalling Caraoke deletes all local app, App Group, and cache data on your device. Diagnostic and subscription records held by Sentry, TelemetryDeck, RevenueCat, or Apple are governed by their respective retention policies. Contact support@caraoke.app for deletion inquiries.

## What we do not do

- No user accounts, no advertising, and no sale or tracking of personal data (`NSPrivacyTracking = false`)
- No Caraoke backend server storing your listening history, push tokens, or lyric schedules

## Children

Caraoke is not directed to children under 13 and offers no accounts. If you believe a child's information was submitted, contact support@caraoke.app.

Changes to this policy will be posted on this page.
