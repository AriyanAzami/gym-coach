# Gym Coach iOS & watchOS

Native iPhone and Apple Watch clients for the same Supabase backend and `app/js/engine.js` as the web PWA.

Version 1.0.1. See [`CHANGELOG.md`](../CHANGELOG.md) for what it contains.

## What ships today

**Tabs.** Native **Today**, **Log**, and **Progress** (Lifts, weekly volume vs rules, body weight trend, Apple Watch workout history for the last 90 days). **Block** and **Coach** (coach, journal, rules editor) load the GitHub Pages app in a shared `WKWebView`. The web view stays mounted but parked while a native tab is visible; injected CSS hides the web app’s own tab bar on Block and Coach.

**At the rack.** Today shows banners and a plate card from `CoachEngine`. Start in the tab-bar bottom accessory writes session rows through the **outbox**, morphs into the session pill, and opens Log. Log logs sets with haptics, inline steppers, Undo toast, and rest from `restForSlot`. Client UUIDs are minted before send so retries cannot duplicate sets.

**Rest.** One `endsAt` drives the in-app clock, a Lock Screen / Dynamic Island **Live Activity** (`GymCoachWidgets`), a time-sensitive local notification when rest ends, and haptics at zero.

**Bridges (⋯ menu).** **Plan from Calendar** reads EventKit, proposes `availability` windows, and saves confirmed rows over PostgREST. **Health sync** imports new weigh-ins into `body_metrics` and can prefill finish-session fields on the web app via URL parameters. **Settings** opens the web settings screen.

**Auth and data.** Sign in happens in the web view. `SessionBridge` reads the supabase-js session from `localStorage`, refreshes tokens in a single flight, and supplies access tokens to native PostgREST (`GymCoachCore`). `TrainingStore` loads the same shapes as `store.js`, caches a snapshot for offline cold start, and flushes the outbox when online or on foreground.

**Engine.** `CoachEngine` runs `../app/js/engine.js` in JavaScriptCore (bundle resource, not copied under `ios/`). Parity tests mirror `test/engine-*.test.mjs`.

**Apple Watch (`GymCoachWatch`).** Plan push over `WCSession`, guided strength session with real cues only, `HKWorkoutSession` + `HKLiveWorkoutBuilder`, deduplicated set import into the phone outbox or a one-tap confirm card in Log. **Siri / Shortcuts:** `StartTodaySessionIntent` on iPhone (opens Today and starts) and Watch (opens guided session).

## Layout

- `GymCoach.xcodeproj` — targets `GymCoach` (iOS 26.0, iPhone), `GymCoachWatch` (watchOS 11.0, embedded), `GymCoachWidgets` (WidgetKit / ActivityKit extension, embedded), `GymCoachTests`.
- `GymCoach/` — SwiftUI app, design tokens, engine host, training/outbox UI, Progress, Calendar and Health sheets, web shell.
- `GymCoachWatch/` — watch app, guided session, workout recording, intents.
- `GymCoachWidgets/` — rest timer Live Activity only (no home-screen widgets).
- `GymCoachTests/` — XCTest (models, engine parity, bridges); hosted by `GymCoach`.
- `GymCoachCore/` — Swift package (PostgREST client, outbox, calendar proposals, watch messages, `RestActivityAttributes`). Linked from all app targets.
- `Config/` — `Base.xcconfig` and `Local.example.xcconfig`.
- `../docs/ios-app.md` — handoff and backend notes.
- `../docs/ios-design.md` — design direction, screen map, build waves.

## Local signing

Simulator builds use the placeholder bundle prefix in `Config/Base.xcconfig`.

For a physical device:

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` (git-ignored).
2. Set `GYM_BUNDLE_PREFIX` to your reverse-DNS prefix and `DEVELOPMENT_TEAM` to your Apple Developer team ID.

Never commit `Local.xcconfig` or a real team ID.

**Free personal team:** install on your own devices; the provisioning profile expires after about seven days and you must reinstall from Xcode. Developer Mode on the device (Settings → Privacy & Security) and trusting the Mac are required.

**Paid Apple Developer Program:** one-year signing, TestFlight (90-day builds), and entitlements that free teams cannot use:

- Time-sensitive interruption level on rest-end notifications (falls back if unsigned).
- App Groups (needed for interactive Lock Screen / Live Activity action buttons — not shipped yet).
- TestFlight distribution.

HealthKit is enabled in the project; confirm it provisions on your team before relying on sync.

## Build and test

Shared schemes (in the Xcode project):

| Scheme | What it builds |
| --- | --- |
| `GymCoach` | iPhone app, widget extension, embedded Watch app, and `GymCoachTests` |
| `GymCoachWatch` | Watch app alone (pair a Watch simulator with an iPhone simulator) |

Simulator example (adjust the device name to a simulator you have installed):

```sh
xcodebuild -project ios/GymCoach.xcodeproj -scheme GymCoach \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

`GymCoachCore` package tests (no Xcode project required):

```sh
cd ios/GymCoachCore && swift test
```

Open `ios/GymCoach.xcodeproj` in Xcode to run on a device or to exercise the Watch target.

## Known gaps

- **Web-only product areas:** block planning, coach jobs, journal, settings, and the rules editor remain the PWA inside Block / Coach.
- **No native sign-in:** you must sign in through the web UI at least once per install.
- **No home-screen widget** for the next session (only the rest Live Activity).
- **No push for check-in or deload due** (banners on Today only).
- **No interactive Live Activity buttons** (e.g. skip rest from the Lock Screen).
- **Requires network** for first load of rules and training data; offline logging uses the cached snapshot and outbox replay.