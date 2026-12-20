# iOS 1.0.0 review: fixes for 1.0.1

A code-reading review of `ios/` at release 1.0.0, done on a machine that cannot
build Swift. Every finding below was traced in the code, but none was
reproduced on a device. Confirm each with a failing test before changing it.

Repository rules still apply: read `CLAUDE.md`. Every test uses fabricated
values, no coaching number goes into Swift, and nothing personal is committed.

## Must fix

### 1. The Watch logs the planned weight, not the lifted one

`GymCoachWatch/WatchSessionModel.swift` `completeSet` writes
`weight: slot.targetLoad`. Only the reps can be changed, with the Digital Crown.
A set done at another load is saved as if it hit the target. That number then
feeds `lift_state` and the next targets.

Fix: let the owner adjust the weight before confirming a set. Use a second Crown
mode or a tap on the weight that switches the Crown from reps to weight. Step by
the smallest increment the plan slot or rules already give, never by a constant.
Default to the target and keep the unit from the slot.

Test: a set completed with an edited weight carries that weight and the slot's
unit in the `WatchSessionSummary`.

### 2. A Watch set at an existing set number is dropped silently

In `GymCoach/Training/WatchSync.swift` `enqueueSets`, a completed set whose
`exerciseID|setNo` already exists is skipped with `continue` and counted as
accounted for. If the phone logged set 2 and the Watch also logged set 2, the
Watch's numbers are lost and the summary is marked imported.

Fix: when the existing set has the same id, skip it. That is a true duplicate.
When the id differs, append the Watch set after the highest existing set number
for that exercise. Collect the moved sets in the import result so Log can show
"2 Watch sets added after your phone sets". Never overwrite a phone set.

Tests:
- The same summary received twice inserts each set once.
- A clash with a different id appends the set at the next set number.

### 3. The Watch is acked before the database accepts the sets

`receive` calls `markProcessed` once the sets are queued, the Watch deletes its
copy, and all the sets go out as one `sets` POST. One bad row, such as a
`unique(session_exercise_id, set_no)` clash or a weight with no unit, makes
Postgres reject the whole batch. Everything is then stranded in one failed
outbox item.

Fix, either:
- send one outbox write per set, so a bad set fails alone; or
- keep the batch, and on rejection split it and retry the sets one by one
  before marking any of them failed.

Fix 2 removes the most likely clash. Also make Log show a failed Watch import
with Retry and Discard, the way the outbox already does for other writes.

Test: one set in a batch of three violates the unique constraint, so the other
two land and only that one is failed.

## Should fix

### 4. An unknown 4xx error blocks the queue forever

`classify` in `GymCoachCore/Sources/GymCoachCore/SupabaseREST+Training.swift`
treats any 4xx that carries a code outside `22*`, `23*`, `42501` and
`PGRST1xx/2xx` as retryable. Examples are `42703`, `42P01`, and `P0001` from a
trigger. `drain` stops at the first retryable write, so everything behind it
waits, and `attempts` grows without a cap.

Fix:
- Treat any 4xx other than 401, 408 and 429, and other than the JWT cases
  already handled, as rejected, whatever its code.
- Also turn a write into rejected after some number of attempts. Put that limit
  in the outbox as a plain sync setting, not in the rules: it is not a
  coaching number.

Tests:
- `42703` with status 400 is rejected.
- A write that fails as retryable past the limit becomes failed.
- 503 stays retryable.

### 5. `withdraw` can resurrect an undone write

`Outbox.withdraw` removes the item in memory and then calls `try? save()`. If the
save fails, the file still holds the write and it is sent after a relaunch.

Fix: save first. On failure, put the item back and return false, so the caller
undoes it with a write of its own, as it already does for in-flight items.

Test: with a store whose save throws, `withdraw` returns false and the item
stays queued.

### 6. Weigh-in and availability inserts are not idempotent

`insertBodyMetrics` and `insertAvailability` POST with no client id. If the
response is lost after the row lands, a retry inserts the row twice.

Fix: mint the row id on the client, as the training writes do, and treat a
`23505` on that id as already landed. Check first that the `id` column on
`body_metrics` and `availability` accepts a client value; it is a uuid default.

Test: a second insert with the same id counts as success and adds no row.

### 7. A corrupt Watch pending-summary file wipes every unsent workout

`WatchPendingSummaryStore.load()` returns `[]` when decoding fails, and the next
save overwrites the file.

Fix: on a decode failure, move the file aside (for example
`pending.corrupt-<date>.json`) before starting empty. Also decode it entry by
entry, so one bad summary does not discard the rest.

Test: a file with one valid and one malformed summary loads the valid one.

### 8. Pending Watch summaries are not scoped to an account

`WatchSessionInbox` is shared and imports under `store.currentUserID`. If
another account signs in, a summary could be imported into that account.

Fix: store the owner's user id with each pending summary, as `Outbox` does, and
import only when it matches.

## Keep in step with the web app

These pieces of Swift copy web logic that is not run through `engine.js`. They
are not bugs today, but they drift silently.

- `GymCoachCore/WeighIns.swift` re-implements `newWeighIns` from
  `app/js/engine.js`, including its 0.05 matching tolerance.
  - Call it through `CoachEngine`: add it to `requiredExports`.
  - Or add a parity test that runs both on the same fixtures.
- `GymCoach/Progress/ProgressAnalytics.swift` has its own kg/lb conversion.
  Use `engine.toUnit`, which is already exported.
- `ProgressAnalytics` computes an estimated one-rep max (Epley) that the web
  app does not have.
  - Either move it into `engine.js` as a pure function, with a `node --test`
    test, and use it from both clients.
  - Or label it in the UI as an estimate shown on iPhone only.
- `TodayModel.swift` copies `DELOAD_MARKER` ("Deload week:") and the 7-day job
  window from `app/js/screens-today.js`.
  - If the web text changes, iOS stops seeing a pending deload job.
  - Move both into `engine.js` as exported constants and read them from both
    sides. They are screen constants, not coaching numbers.
- Watch `.workoutFinished` is never sent by the Watch. Remove the receiving
  code, or send it.

## Already right (do not "fix")

- Client-minted row ids, `23505` re-check, and byte-identical retry bodies.
- FIFO order, plus group blocking when a session or exercise insert is rejected.
- A 401 stays retryable and nothing is dropped.
- One outbox file and one snapshot per account.
- Local-date handling, including Watch sessions that cross midnight.
- `engine.js` is bundled from `app/js` and not copied, and the parity tests
  cover it.

## Starting prompt for Claude Code on the Mac

```text
/orchestrate Fix the findings in docs/ios-fixes.md for release 1.0.1.
Work on a branch named ios-1.0.1 and open a PR; do not merge it.
Order: 1, 2, 3 first, then 4 to 8, then the "keep in step" items.
For each: write the failing test first (XCTest or `swift test` in
ios/GymCoachCore), then fix, then run the full GymCoach scheme tests on an
iPhone 17 simulator and `npm test` at the repo root if engine.js changed.
Follow CLAUDE.md: fabricated test values only, no coaching numbers in Swift,
no personal data, no signing files. Bump the version to 1.0.1 and add a
CHANGELOG entry. Report what changed per finding and anything you could not
reproduce.
```
