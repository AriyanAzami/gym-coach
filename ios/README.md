# Gym Coach iOS & watchOS

Native iPhone and Apple Watch apps for Gym Coach.

## Layout

- `GymCoach.xcodeproj` — Xcode project with targets `GymCoach` (iOS 26.0, iPhone only, for Liquid Glass), `GymCoachWatch` (watchOS 11.0, embedded in `GymCoach`), `GymCoachWidgets` (iOS 26.0 WidgetKit/ActivityKit extension, embedded in `GymCoach`), and `GymCoachTests`.
- `GymCoach/` — iOS app sources, assets, `Info.plist` (`NSSupportsLiveActivities`), and HealthKit entitlements.
  - `Design/` — colour tokens, numerals, spacing, haptics and the shared components. In Debug builds, ⋯ > Design gallery shows them all.
  - `Engine/` — `CoachEngine`, which runs `app/js/engine.js` in JavaScriptCore. The project references that file from `../app/js` and copies it into the bundle as a resource. Do not copy it into `ios/`.
  - `Progress/` — native Progress, Body weight trend, and Apple Watch workout history views and analytics.
- `../docs/ios-design.md` — the native app's design direction, screen map and build order.
- `GymCoachWatch/` — watchOS app sources, assets, `Info.plist` (`WKBackgroundModes` for `workout-processing`), and HealthKit entitlements.
- `GymCoachWidgets/` — iOS Widget Extension sources and `Info.plist` for the rest timer Live Activity and Dynamic Island.
- `GymCoachTests/` — iOS unit tests hosted by `GymCoach`.
- `GymCoachCore/` — Local Swift package linked into all four targets.
- `Config/` — Shared `Base.xcconfig` and `Local.example.xcconfig`.

## Local Signing Configuration

Simulator builds work out of the box with the placeholder bundle prefix in `Config/Base.xcconfig`. To sign for a physical device:

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` (git-ignored).
2. Set `GYM_BUNDLE_PREFIX` to your reverse-DNS prefix and `DEVELOPMENT_TEAM` to your Apple Developer team ID.

## Build and Test

Run the iOS app and unit tests in the Simulator:

```sh
xcodebuild -project ios/GymCoach.xcodeproj -scheme GymCoach -destination 'platform=iOS Simulator,name=iPhone 17' test
```

Run the `GymCoachCore` Swift package tests:

```sh
cd ios/GymCoachCore && swift test
```
