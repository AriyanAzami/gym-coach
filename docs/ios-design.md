# Native iPhone app: design

The native app is a second client for the same Supabase backend and the same
`engine.js`. This file records the design direction, the screens, and the order
they are built in. Every rule in `CLAUDE.md` still applies.

## Direction

The app works in two modes. **At the rack** it shows one load, one set and one
action, readable at arm's length and usable with a chalked thumb. **Away from the
rack** it is a quiet reading room for the plan, trends and the coach's writing.

- **Numbers sit on solid ground.** Loads, reps, targets, charts and coach prose are
  always on opaque surfaces. Liquid Glass is only for chrome: the tab bar and its
  bottom accessory, toolbars, sheets, and transient controls such as the Start
  pill and the stepper's minus and plus buttons. The session pill is glass, but
  its rest clock sits in an opaque chip inside it.
- **The engine owns every number.** Targets, increments, rest, the next target,
  and the deload and check-in banners come from `CoachEngine`, which runs
  `app/js/engine.js` in JavaScriptCore. Swift never holds a coaching constant.
- **Native first: Today and Log.** The session pill lives in the tab bar's bottom
  accessory. Start morphs into the session pill. Rest continues as a Live
  Activity. Sets are written with ids made on the phone through an outbox, so a
  retry never duplicates a set.
- **Big targets.** Every control used during a workout is at least 52 pt.
  Logging a set shows an Undo toast for a few seconds rather than asking for
  confirmation first.
- **Numerals** use the system rounded design with monospaced digits: SF Pro
  Rounded on the iPhone and SF Compact Rounded on the Watch. The hero load is
  56 pt and scales with Dynamic Type.

## Screen map

| Tab | Wave | Native or web |
| --- | --- | --- |
| Today | B | native |
| Log | B | native |
| Block | later | web view inside native navigation |
| Progress (Lifts, Volume, Body, History) | C | native |
| Coach (Coach, Journal) | later | web view |
| Gear: Health, Settings, rules editor | later | web view; the rules editor keeps `rules-check.js` |

There are five tabs: Today, Log, Block, Progress and Coach, so the iPhone never
adds a More tab. The two web tabs (Block and Coach) share one web view, which
moves into whichever web tab is on screen (and stays parked off-tab when Today,
Log or Progress is visible). Injected CSS hides the web app's own bottom tab bar
inside the web tabs without modifying `app/`. Picking a web tab presses that
section's button in the web app's own nav, because the web app has no routes.
Settings is in the ⋯ menu and opens in the Coach tab.

The tab bar shrinks while scrolling on every tab except Log. The ⋯ menu keeps
Plan from Calendar, Health sync, Settings and Reload. In Debug builds it also
has Design gallery.

**Today** has the day name as its large title and the number of exercises and
sets below. Then come the status banners (unfinished workout, deload due,
check-in due, rest window), each with one action. Next is the **plate**: an
opaque hero card for the first lift, showing its name, the load at hero size, a
PER HAND badge when the load is per dumbbell, sets × reps, and last time's
numbers. The remaining lifts follow as rows: name on the left, monospaced load
on the right, last numbers and rest underneath. A line such as "4 of 6 muscles
on target" links to Progress. Before a session, the bottom accessory reads
"Start Upper A".

**Log** has one focused exercise card. Tapping the next set row logs it at the
target and starts rest using `restForSlot`. Tapping another row or long-pressing
opens the inline stepper in that row, where load steps by `incrementFor`, reps
step by one, and a set can be marked partial, with no sheet and no keyboard.
Exercises can be skipped (deleting logged sets after confirmation) and unskipped.
Finished exercises collapse to one line. The Finish sheet matches Apple Watch
workouts from that session's day and asks for confirmation when ambiguous.

## Three moments

1. **Start becomes the session.** The Start pill and the session pill share a
   `glassEffectID` in one `GlassEffectContainer`. Tapping Start writes the
   session rows, the pill morphs into "Bench · resting" in the accessory, and
   the first lift's plate moves into the Log card, with a heavy impact haptic.
   Under Reduce Motion the morph is a crossfade.
2. **Rest follows you.** One `endsAt` drives the in-app clock, the Lock Screen
   Live Activity and the Dynamic Island (`GymCoachWidgets`, sharing
   `RestActivityAttributes` via `GymCoachCore` with no App Group). At zero the
   phone gives a warning haptic and a short chime, delivered as a time-sensitive
   notification. Interactive Lock Screen buttons are omitted while signing on a
   free personal team (no App Group).
3. **"Next time", already.** When the last set of an exercise is logged, the app
   builds a lift state from this session's sets and calls `nextTarget`. The card
   collapses to "Next time 26 × 8 ↑" with a success haptic. The number comes
   from the rules, so it is the same number the web app would show.

## Build order

- **Wave A (done):** this document, the design system, the design gallery, the
  engine host with parity tests, and iOS 26.0 as the minimum.
- **Wave B (done):** native Today and Log, the session pill in the bottom
  accessory, the Start morph, the Undo toast, and the outbox with ids made on
  the phone.
- **Wave C (done):** the rest Live Activity and Dynamic Island (`GymCoachWidgets`);
  native Progress (Lifts with top load and Epley e1RM, weekly hard sets vs rules
  targets, Body with 7-day rolling smoothing + web OLS trend/average toggles);
  read-only Apple Watch workout history (last 90 days) with plain heart-rate
  chart (no invented HR zones) and same-day Gym Coach session link.
- **Wave D:** a Watch app that starts today's session and walks through each
  exercise with its cues, a rest timer and haptics; Siri and an App Intent for
  "start today's session".

## Accessibility

- Dynamic Type everywhere. Numerals use `@ScaledMetric` from their base size. At
  the largest sizes the plate switches to a stacked layout with `ViewThatFits`,
  and numbers wrap rather than shrink.
- **Reduce Transparency:** every glass surface becomes the raised surface (or a
  solid accent) with a hairline, at the same size (`glassChrome`).
- **Reduce Motion:** morph ids are dropped, so a change becomes a crossfade.
  Digit rolls and bounces are off.
- **VoiceOver:** a set row is one element ("Set 2, 24 kilograms, 9 reps,
  Logged") with a default action that logs the set and an Adjust action that
  opens the stepper. Every icon-only button has a label.
- Colour is never the only cue. Warn and bad banners have their own symbols and
  a title that says what is wrong.

## Tokens

Asset colour sets in `ios/GymCoach/Assets.xcassets`, mirrored from
`app/css/app.css`. The values passed the palette validator for both surfaces;
change the stylesheet and re-run the validator, never adjust them here by eye.

| Token (Swift) | Colour set | CSS | Light | Dark |
| --- | --- | --- | --- | --- |
| `background` | TokenBackground | `--bg` | `#f6f7f9` | `#101214` |
| `surface` | TokenSurface | `--surface` | `#ffffff` | `#181b1e` |
| `surfaceRaised` | TokenSurfaceRaised | `--surface-2` | `#eef1f4` | `#20242a` |
| `line` | TokenLine | `--line` | `#dfe4ea` | `#2c3238` |
| `ink` | TokenInk | `--text` | `#15181b` | `#eef1f4` |
| `muted` | TokenMuted | `--muted` | `#5d6974` | `#98a2ad` |
| `accent` | AccentColor | `--accent` | `#17805c` | `#42ab7f` |
| `accentInk` | TokenAccentInk | `--accent-ink` | `#ffffff` | `#06231a` |
| `warn` | TokenWarn | `--warn` | `#b5820a` | `#b58b28` |
| `warnText` | TokenWarnText | `--warn-text` | `#15181b` | `#b58b28` |
| `bad` | TokenBad | `--bad` | `#99231b` | `#d9625a` |

Accent is used only for the primary action, completed sets and chart marks.

**Numerals** (`NumeralRole`): hero 56, timer 40, title 28, row 22, inline 17,
caption 13. **Spacing** (`Space`): 4, 8, 12, 16, 20, 24, 32. **Radius**: plate
20, card 16, row 12. **Haptics** (`Haptic`): session started is a heavy impact,
set logged is a medium impact, exercise done is success, rest ticks are light
impacts, rest over is a warning, a stepper step is a selection tick, and undo is
a light impact.

## Components (`ios/GymCoach/Design/`)

- `PlateCard`: an opaque card for anything with numbers. `PerHandBadge` goes beside
  per-hand loads.
- `MetricText`: a number with a smaller unit beside it that rolls with
  `.contentTransition(.numericText())`. A missing value shows a dash, and
  VoiceOver reads the unit as a word.
- `GlassPillButton`: a text-only glass action with an optional morph id.
- `SetRow`: tap to log at the target, or long-press for the inline stepper. The
  stepper's arithmetic is in `SetDraft`.
- `StatusBanner`: an opaque warn or bad card with one action.

## Training data (`ios/GymCoach/Training/`, `GymCoachCore`)

Today and Log read the same rows as `loadFromServer` in store.js, over PostgREST
with the session borrowed from the web view. `TrainingStore` holds them, along
with the open session, and is the only thing that writes.

Every write is persisted durably in `Outbox` (a per-user JSON file in
Application Support, stamped with the owner's `userID`) before updating local
rows or offering Undo; multi-row starts are written in one atomic batch. A
per-user cached snapshot of Today and the open session is restored on an offline
cold start before any network call. Ids are made on the phone before anything is
sent. Retrying a write sends the same id, so a reply lost after an insert landed
can't make a second set. A duplicate key on a resend counts as success once the
ids are found on the server. The outbox flushes:

- after each write,
- when the network comes back,
- when the app comes to the foreground.

Errors are classified as `classifyError` does in store.js. A network or token
failure stops the flush so that order is kept; expired tokens refresh natively
(single-flight) and write back to localStorage. A rejected write is marked
failed and stays on the phone, holding dependent writes in the same session
(child writes behind a rejected parent insert or set delete, and Finish behind
any rejected write for that session) until the owner retries or discards it from
the Not saved review sheet. Writes owned by another account are never replayed
or flushed.

Undo takes back a write that has not been sent. Once a write is sent, undo
queues the compensating write: a delete for a new set, or the old values for a
corrected one. Queued writes are laid over freshly loaded rows too, so a set
logged with no signal never disappears from the screen.

Write shapes copy `app/js` key for key:

- `startSession`: a session, then one frozen target per exercise.
- `prescribedRows`: a set.
- Edit sets: a set update.
- `save-finish`: the session finish.

The "Next time" target comes from `nextTarget`, given a `lift_state` row built
from this session's sets the way the `lift_exposures` and `lift_state` views
build it.

## Engine host (`ios/GymCoach/Engine/`)

The project references `../app/js/engine.js` and copies it into the app bundle as
a resource, so there is still one copy of the maths. `CoachEngine` removes the
`export` keywords, wraps the module in a strict-mode function, and refuses any
other module syntax. It checks that every function the wrapper calls is still
exported. Data crosses as JSON: inputs are the database rows, and outputs mirror
what engine.js returns. `today` is always passed in. `CoachEngineParityTests`
repeats cases from `test/engine-*.test.mjs` with the same inputs and expected
outputs.
