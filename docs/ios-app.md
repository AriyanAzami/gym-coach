# Native iOS app: handoff

A brief for building a personal iPhone app on a Mac, in a fresh Claude Code
session that has none of the history behind this repository. Read this file and
`CLAUDE.md` first. Every rule in `CLAUDE.md` applies to the iOS code too.

## Why a native app

The web app in `app/` already does the job. Three things it cannot do:

1. **Read the calendar.** Exams, travel and work shifts live in the iPhone
   Calendar (a Google account plus a subscribed work calendar). A web page
   cannot read them, so availability windows are typed by hand today.
2. **Read Apple Health.** Weigh-ins and Apple Watch workout data (duration,
   calories, heart rate, the post-workout effort rating) are entered from
   screenshots, an iOS Shortcut or by hand.
3. **Feel native.** Home Screen install, haptics, a rest timer that survives
   the screen locking, and notifications.

Everything else (coaching, rules, history, the coach jobs) already works
through Supabase. The native app is a new client for the same backend, not a
rewrite.

## The system as it is

- **Backend:** Supabase Postgres with row-level security. Every table has
  `user_id uuid default auth.uid()` and policies `user_id = auth.uid()`. There
  is one account, created by hand, signed in with email and password.
- **Public config:** the project URL and anon key are in `app/js/config.js`.
  They are public identifiers; RLS enforces access. The service-role key never
  leaves Supabase and GitHub Secrets, and must never appear in the iOS project.
- **Web app (`app/`):** vanilla JS PWA on GitHub Pages. `app/js/engine.js` is
  the pure coaching maths (targets, double progression, stalls, deload
  triggers, planning rate, body status, check-in due). `app/js/store.js` is
  every Supabase read and write.
- **Coach jobs:** the app never inserts into `ai_jobs`. It POSTs
  `{ kind, instructions, target_block_id }` to the `dispatch-job` edge function
  with the user's access token and the anon key as `apikey`. The function
  inserts the job and fires the GitHub Action, which runs Claude over the data
  and writes the result back. Kinds: `block`, `revise_block`, `checkin`, `ask`.
  The app watches `ai_jobs` over Supabase Realtime.
- **Rules as data:** every coaching number lives in the latest `documents` row
  with `key = 'rules'` (append-only: saving inserts `version + 1`). Its shape is
  `coach/schema/rules.schema.json`. A coaching number hard-coded in Swift is a
  bug, exactly as in JavaScript.

Tables the app touches: `documents`, `exercises`, `blocks`, `block_days`,
`block_slots`, `sessions`, `session_exercises`, `sets`, `body_metrics`,
`availability`, `coach_notes`, `decisions`, `ai_jobs`, `health_runs`,
`health_settings`. Views: `lift_state`, `rotation_next`,
`weekly_muscle_volume`, `training_rate`, `body_trend`, `current_documents`.
Read the migrations in `supabase/migrations/` for columns; do not guess them.

Field notes that are easy to get wrong:

- `sessions.effort_1_10` is the Apple Watch's single post-workout "how did it
  feel" rating for the whole workout, not per-set RPE.
- `availability.sessions_per_week` null means no training in the window; a
  number caps sessions a week (0 to 14). `max_session_min` is 1 to 300 or null.
- `body_metrics` stores `weight` with its own `unit` (`lb` or `kg`).
  `body_trend` converts to kg.
- Dates are local calendar dates (`YYYY-MM-DD`), never UTC timestamps cut down.

## Recommended architecture

**Phase 1: native shell around the web app, plus native bridges.**
A SwiftUI app whose main view is a `WKWebView` loading the GitHub Pages site,
with native code only where the web cannot go:

- **Calendar (EventKit):** read events in a chosen set of calendars for the next
  N weeks, propose availability windows (an exam day means no training, a long
  work week means a lower cap), let the owner confirm or edit each one, and
  insert the confirmed rows into `availability` with the signed-in user's
  token. Never write a window without confirmation.
- **Health (HealthKit):** read body mass and write new weigh-ins into
  `body_metrics`, skipping dates that already have one (see `newWeighIns` in
  `engine.js` for the rule). Read the latest strength workout's duration,
  active and total energy, average and peak heart rate, heart-rate zones and
  the workout effort score, and prefill the finish-session form. The web app
  already accepts these as URL parameters (see `consumeWatchUrlParams` in
  `app/js/app.js`: `duration_min`, `calories`, `avg_hr`, `peak_hr`,
  `effort_1_10`, `hr_zones`), so the bridge can hand them over with a URL.
- **Auth:** sign in natively with `supabase-swift`, then share the session
  with the web view, or keep the web view's own sign-in and have native code
  sign in separately. Pick one and write down why.

This reuses all of the coaching logic as it is, so there is still one
implementation of the maths.

**Phase 2 (optional): native screens.** Rebuild Today and the workout logger
in SwiftUI for speed and haptics. Do not port `engine.js` to Swift: two copies
of the maths will drift, which is the bug `CLAUDE.md` warns about. Run the
real file in JavaScriptCore and call its exported functions, or keep those
screens web.

**Later:** a local notification when a check-in or deload is due, a Lock
Screen widget for the next session, a rest timer that survives the screen
locking.

## Repository layout and rules

- Put the Xcode project in `ios/` in this repository. The repo is public.
- Never commit: personal data, health numbers, signing certificates, provisioning
  profiles, `.p12` files, App Store Connect keys, or a personal team ID.
  Add `xcuserdata/`, `*.xcuserstate`, `DerivedData/` and `build/` to
  `.gitignore`.
- The bundle identifier and team go in a git-ignored
  `ios/Config/Local.xcconfig`; commit `ios/Config/Local.example.xcconfig` with
  placeholder values.
- Commit messages: one short imperative line, no body, no trailers (see
  `CLAUDE.md`).
- Do not touch `app/`, `coach/`, `supabase/` or the workflows unless the iOS
  work needs a backend change. If it does, make it a separate commit with
  tests, and add any migration under `supabase/migrations/`.

## Signing and installing

- **Free Apple ID (personal team):** the app runs on your own iPhone, but the
  signature expires after 7 days and the app has to be reinstalled from Xcode.
  Some capabilities are not available on a free team. Check HealthKit in
  Signing & Capabilities before building around it.
- **Apple Developer Program ($99 a year):** one-year signing, every capability,
  and TestFlight builds that last 90 days.
- Developer Mode must be on for the iPhone (Settings > Privacy & Security), and
  the phone must be trusted by the Mac.

## Toolchain to check first

- Xcode (latest), its command line tools, and an iOS simulator runtime.
- `xcodebuild -list` works inside `ios/`.
- Swift Package Manager for `supabase-swift`.
- For `/orchestrate`: `cursor-agent` and `agy` installed and signed in on the
  Mac. Workers may read the `ios/` folder and this repository, never a
  `.env`, keychain export or signing file.

## How to verify

- Unit tests with XCTest for every bridge: calendar events to proposed
  windows, HealthKit samples to `body_metrics` rows, workout to prefill
  parameters. Use fabricated values only.
- Build and run in the simulator (`xcodebuild test -scheme ... -destination
  'platform=iOS Simulator,name=...'`).
- On the real iPhone: grant Calendar and Health access, confirm a proposed
  window appears on the web app's Coach > Schedule, confirm a weigh-in appears
  once and only once.
- `npm test` must still pass if anything outside `ios/` changed.

## Starting prompt for the Mac

Paste this into Claude Code on the Mac, in the cloned repository:

```text
/orchestrate Read docs/ios-app.md and CLAUDE.md. Build Phase 1 of the native
iOS app in ios/: a SwiftUI shell around the web app with an EventKit bridge
that proposes availability windows and a HealthKit bridge for weigh-ins and
workout prefill. Check the toolchain first, plan the work, and keep personal
data and signing files out of the repository. Commit to a branch and open a PR;
do not merge it.
```
