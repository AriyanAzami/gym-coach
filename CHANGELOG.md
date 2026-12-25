# Changelog

## 1.0.1 (unreleased)

Fixes from the 1.0.0 review (`docs/ios-fixes.md`). The web app changes only
where it now shares two screen constants and the one-rep-max estimate with the
iPhone through `engine.js`.

### Web app
- The Lift Progression card can switch from top load to the estimated one-rep
  max, worked out the same way as on the iPhone.
- A save the server refuses with a client error is now rejected with a message
  instead of being retried forever. No signal, timeouts and server errors are
  still retried.

### Apple Watch
- A set is logged at the weight lifted. Tap the weight to change it with the
  Digital Crown or the buttons, in the plan's own load steps; it never goes
  below zero.
- A file of unsent workouts that cannot be read is set aside instead of
  blocking new ones, and any readable workouts in it are kept.

### iPhone
- A Watch set that lands on a set number already logged on the phone is added
  after the phone's sets instead of being dropped, with a notice saying so.
- Each Watch set is saved as its own write, so one rejected set no longer
  holds back the rest. A failed set is named by exercise and set number.
- A write the server keeps refusing stops after 10 tries and moves to the
  failed list. Other client errors are rejected at once instead of blocking
  the queue. No signal and sign-in errors pause sending without using up
  tries, so a workout logged offline never turns into failed writes.
- Discarding a failed write is saved before it leaves the list.
- Weigh-ins and availability carry their own ids, so a retry after a lost
  reply is recognised instead of saved twice. Calendar windows keep their id
  across Save taps.
- An Apple Watch workout kept for one account is never imported into another,
  even if the account changes in the middle of the import.
- The Finish sheet fills in Watch duration and heart rate only from the
  signed-in account's own workouts.
- Units, the one-rep-max estimate, the deload-request marker and the weigh-in
  matching now come from `engine.js`, the same code the web app runs.
- Removed the unused Watch "workout finished" message.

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
