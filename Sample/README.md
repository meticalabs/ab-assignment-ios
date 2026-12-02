# AB Assignment sample for iOS

A one-screen SwiftUI app that runs the integration from the [library README](../README.md) end to end.
It is the iOS twin of the Unity sample `ab-assignment-sample`.
The game has two ad routes: its own AppLovin MAX code (Baseline) and the Metica SDK (Metica).
`ABAssignmentKit` decides which one runs each session.

## Requirements

- Xcode 26 or later (the App Store minimum; the project uses Swift 6 language mode).
- iOS 15.0 or later, iPhone, simulator or device.
- Swift packages, resolved by Xcode on first open:
  - `ABAssignmentKit` from this repository (`..`).
  - `MeticaSDK` 2.6.0 from `https://github.com/meticalabs/metica-ios-sdk-releases`.
  - `AppLovinSDK` 13.6.4 from `https://github.com/AppLovin/AppLovin-MAX-Swift-Package`, the version the Unity sample's MAX plugin pins for iOS.

## Settings

The app reads `Sample/SampleSettings.json`, which is git-ignored and bundled when it exists.
Copy `SampleSettings.example.json` to `SampleSettings.json` and fill in every field:

| Field | Value |
|---|---|
| `meticaAppId` | Metica app id |
| `meticaApiKey` | Metica API key |
| `maxSdkKey` | AppLovin MAX SDK key |
| `interstitialAdUnitId` | MAX interstitial ad unit id |
| `rewardedAdUnitId` | MAX rewarded ad unit id |
| `bannerAdUnitId` | MAX banner ad unit id |
| `meticaAssignment` | Default `metica_assignment` value, for example `{"experiment_id":"metica_sample-20261202-50","metica_percentage":50,"enabled":true}` |

The field names are the same as in the Unity sample, so its values can be copied over.
If the file or a value is missing, the app shows the reason on screen and logs it, and does nothing else.
Never commit `SampleSettings.json`.

## Build and run

Open `Sample/ABAssignmentSample.xcodeproj`, pick the `ABAssignmentSample` scheme and an iPhone simulator, and run.
From the command line:

```bash
xcodebuild build -project Sample/ABAssignmentSample.xcodeproj -scheme ABAssignmentSample \
  -destination 'platform=iOS Simulator,name=iPhone 16' -derivedDataPath .build/dd-sample
```

To read the library log of a running simulator:

```bash
xcrun simctl spawn booted log stream --level info \
  --predicate 'subsystem == "com.metica.abassignment" OR subsystem == "com.metica.abassignment.sample"'
```

Library lines start with `[ABAssignment]` and sample lines with `[Sample]`.

## What happens at launch

1. `ABAssignment.initialize` runs first, then the event listener is added.
2. The simulated remote config is reported with `ABAssignment.reportRemoteConfig` (see below).
3. Nothing reads `ABAssignment.current` until you tap Start ads, so a late remote config value can still apply to this session.

The log panel at the bottom shows every library event and every ad callback, newest first.

## What each route does

Start ads reads `ABAssignment.current` and runs the code from README section 3.3.

- Metica route (`runMetica` is true): `MeticaSdk.initialize` with the library `userId` and the MAX SDK key as mediation info.
  Ads load and show through `MeticaSdk.Ads`.
- Own route (Baseline or unassigned): the game's own MAX init, with `ALSdk.shared().settings.userIdentifier` set to the library `userId`.
  Ads load and show through `MAInterstitialAd`, `MARewardedAd` and `MAAdView`.

Both routes call `ABAssignment.reportAdsInit` when ads start and when the init finishes.
Every placement goes through `ABAssignment.tagPlacement`, so the ad logs show `metica|LevelComplete`, `metica|ExtraLife` and `metica|banner` (or `baseline|...`).
Interstitial and rewarded have Load and Show buttons; the banner has Show and Hide.

## Remote config

There is no Firebase in the sample.
The Remote config section stands in for the game's Firebase fetch of `metica_assignment`.
Pick the fetch result and edit the value, then tap Report now or relaunch.

| Fetch result | What the app reports |
|---|---|
| Value received | `reportRemoteConfig(.success, value:)` with the text in the editor |
| No value on the server | `reportRemoteConfig(.success, value: nil)` |
| Fetch failed | `reportRemoteConfig(.fetchFailed, error: "fetch failed")` |
| Activation failed | `reportRemoteConfig(.activationFailed, error: "activate failed")` |
| Timed out (no answer) | Nothing; the fetch never answers |

The editor starts with `meticaAssignment` from the settings.
The choice and the value are then kept in `UserDefaults` and reported again at every launch.
A value reported after the group is decided applies from the next launch.

## Force each group

Each option applies the next time the group is decided, so relaunch the app after using it.

- Metica group for everyone: set the value to `{"experiment_id":"metica_sample-20261202-100","metica_percentage":100,"enabled":true}`.
- Baseline group for everyone: set the value to `{"experiment_id":"metica_sample-20261202-0","metica_percentage":0,"enabled":true}`.
- Route only, Debug builds: tap Metica or Baseline in the Debug section (`ABAssignment.setDebugOverride`).
  The group label does not change, only the route.
  Clear removes the override.
- Unassigned: reset the stored state, set the fetch result to Timed out, and relaunch.
  The device stays on the own route until a value arrives.
- Kill switch: set `"enabled": false`.
  The Metica route stays off on that device.

A changed `experiment_id` splits all players again.

Reset stored state (Debug builds) removes the library's `metica_assignment_` keys from `UserDefaults` at the next launch, before `initialize`.
That gives a new user id and no cached config, like a fresh install, so the device may land in the other group.
Deleting the app from the simulator does the same.

## Known limits

- With a dev app id and API key the library's events are rejected with HTTP 401 and dropped; the log shows `Metica ingestion rejected ...`.
  The library sends to Metica production only, and a dev key is valid on the dev gateway only.
  The Metica SDK picks the dev gateway by itself, so its own init and ads still work with the same key.
- The MAX banner unit in the Unity sample settings returns no ads (code 204) on the simulator, on both routes.
  Interstitial and rewarded fill with AppLovin test ads.
- The sample does not ask for App Tracking Transparency, like the Unity sample, and bundles no mediation adapters.
