# Changelog

## 1.0.0 (2026-12-19)

First release of the native iPhone and Apple Watch app. The web app is
unchanged and keeps working on its own.

### iPhone
- Native Today and Log screens with Liquid Glass navigation: one-tap set
  logging, long-press stepper, Undo, rest countdown and "Next time" targets.
- Progression from the repository's own `engine.js`, run in JavaScriptCore.
- Persistent outbox with ids made on the phone and scoped to the signed-in
  account; a workout survives an offline restart.
- Rest Live Activity on the Lock Screen and in the Dynamic Island.
- Progress: per-lift charts, weekly sets per muscle, body-weight trend and
  Apple Watch workout history with heart-rate charts.
- Calendar availability proposals, Health weigh-in import and workout prefill.
- Web app inside a native shell for the screens that are not native yet.

### Apple Watch
- Today's plan synced from the phone and kept for offline use.
- Guided session: one exercise per page, targets, do and don't cues, Digital
  Crown reps, rest countdown with haptics.
- Workout session with heart rate and calories, saved to Health.
- Completed sets sent to the phone and imported without duplicates.
- "Start today's session" App Shortcut for Siri.

### Known limits
- Built for personal installs with a free Apple developer account: profiles
  expire after 7 days, and Lock Screen buttons and time-sensitive alerts need a
  paid account.
- See `ios/README.md` for the full list of known gaps.
