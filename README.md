# AB Assignment for iOS

Splits your players into two groups and keeps the split fixed on each device:

- **Metica**: ads are shown through the Metica SDK.
- **Baseline**: ads are shown through your own ad code (for example AppLovin MAX).

You set the split in one Firebase Remote Config parameter.
The library decides the group on the device, tags every ad placement with it, and sends small events to Metica so revenue can be compared by group.
If your game already decides itself which players get Metica, it can report its own groups instead and skip Firebase ([client-managed assignment](#client-managed-assignment)).

The library has no dependency on Firebase, AppLovin MAX or the Metica SDK.
Your game keeps calling those itself; the library only tells it which route to take.

AB Assignment is built and maintained by Metica.
Metica's documentation: [AB Assignment library](https://docs.metica.com/api/ab-assignment-library).
This is the native iOS (Swift) port of [AB Assignment for Unity](https://github.com/meticalabs/ab-assignment-unity), with the same rules, events and stored keys ([Unity API mapping](#unity-api-mapping)).

## Contents

1. [Install](#1-install)
2. [Set up the Firebase parameter](#2-set-up-the-firebase-parameter)
3. [Add the code](#3-add-the-code)
4. [Check that it works](#4-check-that-it-works)
5. [Kill switch and later changes](#5-kill-switch-and-later-changes)
6. [FAQ and troubleshooting](#6-faq-and-troubleshooting)
7. [Optional integrations](#optional-integrations): your own player id, client-managed assignment
8. [What is sent](#what-is-sent)
9. [Unity API mapping](#unity-api-mapping)
10. [Repository layout](#repository-layout)
11. [License](#license)

Requirements: iOS 15.0 or later, Xcode 26 or later (the App Store minimum), a Swift 6 toolchain.
The library has no dependencies.
Your game needs Firebase Remote Config (not with [client-managed assignment](#client-managed-assignment)), the Metica SDK (for the Metica group) and its own ad code (for the Baseline group).

---

## 1. Install

The library is a Swift package.
Install it with Swift Package Manager, or with CocoaPods from 1.0.1.

In Xcode: **File › Add Package Dependencies…**, enter `https://github.com/meticalabs/ab-assignment-ios`, choose the version and add the `ABAssignmentKit` library to your app target.

Or in your own `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/meticalabs/ab-assignment-ios", exact: "1.0.0"),
],
targets: [
    .target(
        name: "MyGame",
        dependencies: [
            .product(name: "ABAssignmentKit", package: "ab-assignment-ios"),
        ]
    ),
]
```

`1.0.0` is a release tag of this repository.
`exact:` pins the version.
To update later, change the version.

**CocoaPods.**
The pod is not on the CocoaPods trunk, so name this repository and a release tag in your `Podfile`:

```ruby
pod 'ABAssignmentKit', :git => 'https://github.com/meticalabs/ab-assignment-ios.git', :tag => '1.0.1'
```

The tag pins the version.
The pod builds the same sources as the Swift package and ships the same privacy manifest bundle.

Notes:

- **Import.**
  Add `import ABAssignmentKit` to the files that call the library.
- **Names.**
  Every type is nested in `ABAssignment` (for example `ABAssignment.Group`), so nothing clashes with SwiftUI's `Group` or with the consent types of other SDKs.

---

## 2. Set up the Firebase parameter

Create one Remote Config parameter called `metica_assignment` with a JSON value like this:

```json
{"experiment_id":"mystudio_mygame-20261021-50","metica_percentage":50,"enabled":true}
```

| Field | What to put |
|---|---|
| `experiment_id` | `<studio>_<game>-<YYYYMMDD>-<percentage>`. Lower case `a-z`, `0-9`, `_` and `.` only, no `-` inside the names. The date is the day you publish; it is only a label. |
| `metica_percentage` | Share of players in the Metica group, 0 to 100, at most two decimals. It must equal the last part of `experiment_id` (`...-50` goes with `50`). |
| `enabled` | `true`. Set it to `false` to stop Metica ads (see [kill switch](#5-kill-switch-and-later-changes)). |
| `bucketing_experiment_id` | Optional; leave it out for a new test. Only for a percentage change that keeps players in their group (see [later changes](#5-kill-switch-and-later-changes)): the id of the earlier experiment whose buckets this one keeps. Same format as `experiment_id`; its last part is not compared with `metica_percentage`. |

A value that breaks a rule is ignored by the device, which keeps its last valid value.
One exception: a malformed `bucketing_experiment_id` is rejected only by builds that read the field (this library from 1.0.0, Unity 2.4.0 or later); Unity 2.3.0 and earlier ignore the field and accept the value.
The tool below checks the value before it publishes.

### Option A: command-line tool

The tool is shared with the Unity library and lives in the Unity repository, in [`tools/`](https://github.com/meticalabs/ab-assignment-unity/tree/main/tools).
It needs Node 18.3 or later.
Your Google account needs the **Firebase Remote Config Admin** role on the project.

```bash
git clone https://github.com/meticalabs/ab-assignment-unity.git
cd ab-assignment-unity/tools
npm ci
gcloud auth application-default login
node ab_assignment.mjs set --project <firebase-project-id> --studio mystudio --game mygame --percentage 50
```

It builds the value, checks it, shows what will change and asks before it publishes.
Other commands: `get` (show and check the published value), `disable` (kill switch) and `enable` (turn it back on under the same experiment id).
Credentials, service accounts and all options: [`tools/README.md`](https://github.com/meticalabs/ab-assignment-unity/blob/main/tools/README.md).

### Option B: Firebase console

1. Open **Remote Config** and click **Add parameter**.
2. Fill in:

   | Setting | Value |
   |---|---|
   | Parameter name | `metica_assignment` |
   | Data type | JSON |
   | Default value | the JSON value above |
   | Use in-app default | unchecked |
   | Conditions | none |

3. Click **Save**, then **Publish changes**.

### Rules

- Do **not** add `metica_assignment` to your Firebase in-app defaults (`setDefaults`).
  The library must only see values that came from the server.
- Stop any Firebase A/B test that decides ads or Metica on/off.
  This parameter must be the only thing that decides it.
- The JSON Schema of the value is in the Unity repository: [`metica_assignment.schema.json`](https://github.com/meticalabs/ab-assignment-unity/blob/main/Packages/com.abassignment.unity/Tools~/firebase/metica_assignment.schema.json).

---

## 3. Add the code

There are five places to change.
The sample app in [`Sample/`](Sample/) runs all five end to end, with both ad routes (the Metica SDK and AppLovin MAX).
It has no Firebase: a screen section stands in for the Remote Config fetch.
How to build and use it: [`Sample/README.md`](Sample/README.md).

| When | Call | Section |
|---|---|---|
| App start | `initialize` with your Metica app id and API key | [3.1](#31-app-start) |
| Firebase fetch finishes | `reportRemoteConfig` | [3.2](#32-firebase-fetch-finishes) |
| Ads start | `current.runMetica` to choose the route, and `reportAdsInit` | [3.3](#33-ads-start) |
| Every ad show, banner, MREC, revenue event | `tagPlacement` | [3.4](#34-tag-placements) |
| Player answers your GDPR prompt | `setConsentStatus` | [3.5](#35-consent) |

**One rule to remember:** `ABAssignment.current` and `tagPlacement` decide the player's group the first time you call them.
Do not call them at app start: Firebase has not answered yet, so the player would be unassigned for the whole session.
`ABAssignment.userId` is safe to read at any time.

In the snippets, `meticaAppId`, `meticaApiKey`, `maxSdkKey` and the ad unit ids are your own values.

### 3.1 App start

The library's session (user id, event queue) starts at the first call to `initialize`, `userId`, `current`, `tagPlacement` (on the main thread), `reportRemoteConfig`, `reportAdsInit`, `setConsentStatus`, `addCustomUserId`, `reportCustomId` or `reportClientAssignment`.
The 10-second timeout for the Firebase fetch counts from the first time the app is active after the session starts: from the start of the session if the app is already active then, otherwise from when it next becomes active.
A later trip to the background does not restart it.
The library's timer runs only while the app is active.
iOS can also launch your app in the background (a silent push, a background refresh).
Your launch code runs then too, so a session starts, but the fetch timeout does not start until the player opens the app.
A fetch result your code reports while the app is still in the background is measured from the start of the session.
Events your own code causes in the background (`reportRemoteConfig`, `reportAdsInit`, reading `current`) are sent as in any session.
Make `initialize` the first thing your app does at launch:

```swift
import ABAssignmentKit
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        ABAssignment.initialize(ABAssignment.Options(appId: meticaAppId, apiKey: meticaApiKey))
        return true
    }
}
```

In a SwiftUI app, make the same call first in your `App`'s `init()`.

That is the only setup call.
From then on the library sends its events to Metica by itself, for every group, without the Metica SDK.
Events logged before `initialize` wait in a queue on the device.

**Custom domain (dedicated clusters).**
If your Metica setup runs on a dedicated cluster under your own domain, set the same domain you give the Metica SDK: `try ABAssignment.Options(appId: meticaAppId, apiKey: meticaApiKey, customDomain: "metica.example.com")`.
Leave it unset otherwise.
An invalid value makes that `Options` initializer throw an `ABAssignment.CustomDomainError`, so `initialize` is never called with a wrong domain.
Without a custom domain nothing throws.
Accepted values are in the [technical reference](REFERENCE.md#custom-domain-dedicated-clusters).

**Which user id to give Metica and MAX.**
Both SDKs must get the same user id, on both routes, and the library must know it.

- **Your game has its own stable player id:** give that id to `MeticaInitConfig` and, on your own MAX route, to `ALSdk.shared().settings.userIdentifier`, and report it with `ABAssignment.reportCustomId` on every launch (see [Link your own player id](#link-your-own-player-id)).
  Stable means: it exists before the first Metica SDK init of every launch, a fresh install included, and it never changes.
- **Your game has no such id:** give both SDKs `ABAssignment.userId`, a random id the library creates once per install.
  If your own id appears later (for example after a login) or can change, keep `ABAssignment.userId` in the SDKs and report your id with `reportCustomId` as a link.
- **Your game is already live and gives the SDKs an id:** keep that id.
  A different id makes your existing players new users for Metica, so do not switch without agreeing it with Metica.

`ABAssignment.userId` is stored in `UserDefaults`.
Deleting the app creates a new id on the next install, and the player can land in the other group.
If your own id survives a reinstall, it can then appear in both groups.

With [client-managed assignment](#client-managed-assignment) you keep your own ids and report them with `reportClientAssignment` instead.

- The Metica SDK takes the user id at its first init of the launch, which can be an init for analytics only, long before ads start.
  Pass the id from that first init, and pass the same id every time if you initialize the Metica SDK more than once.
- On your own MAX route, set `ALSdk.shared().settings.userIdentifier` before `ALSdk.shared().initialize(with:)` and do not set it again later.
  Check that no other SDK or plugin sets it.
- Keep the same id for the life of the install, even when your own player id appears later (for example after a login).
  The Metica SDK keeps its state per user id, so a different id makes the player a new Metica user, and MAX sees two ids for one player.

Never leave the user id out.
Without one, the Metica SDK generates its own and gives it to MAX, and on your own MAX route MAX gets none.
In both cases the ad revenue cannot be matched to the player's group.

**Optional: copies for your own analytics.**
Metica always gets the events.
If you also want them in your own analytics:

```swift
ABAssignment.addEventListener { eventName, payload in
    YourAnalytics.logEvent(eventName, parameters: payload.mapValues(\.anyValue))
}
```

The payload is a `[String: ABAssignment.EventValue]`; `anyValue` gives the plain `String`, `Bool`, `Int64` or `Double` for SDKs that take `[String: Any]`.
Keep the returned token if you want to remove the listener later with `removeEventListener`.
A listener cannot block or change what Metica receives, and it cannot throw.

### 3.2 Firebase fetch finishes

Tell the library how the Remote Config fetch ended.
If your game already fetches Remote Config, add these three calls to that code; do not fetch a second time.

```swift
import ABAssignmentKit
import FirebaseRemoteConfig

@MainActor
func fetchRemoteConfig() async {
    let remoteConfig = RemoteConfig.remoteConfig()
    do {
        let status = try await remoteConfig.fetch(withExpirationDuration: 0)
        guard status == .success else {
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "fetch failed")
            return
        }
    } catch {
        ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "fetch failed")
        return
    }
    do {
        _ = try await remoteConfig.activate()
    } catch {
        ABAssignment.reportRemoteConfig(.activationFailed, value: nil, error: "activate failed")
        return
    }
    let value = remoteConfig.configValue(forKey: "metica_assignment")
    let remoteValue = value.source == .remote ? value.stringValue : nil
    ABAssignment.reportRemoteConfig(.success, value: remoteValue, error: nil)

    // Your other Remote Config handlers go after this line.
}
```

- Pass the value only if it came from the server (`source == .remote`).
- Start the fetch as early as possible.
  The sooner it finishes, the more first sessions get a group.
- `withExpirationDuration: 0` fetches a fresh value on every cold start.
  Firebase throttles an app that fetches too often; a throttled fetch does not return `.success`, so it is reported as `.fetchFailed` and the device keeps its saved value.
  If your game already uses a fetch interval, keep it.
- Report to the library before your other handlers, so an error in them cannot stop it.
- Report on the main thread.
  The function is `@MainActor`, so the compiler does this for you.

### 3.3 Ads start

This is where the group is decided.
Read `ABAssignment.current` once, then start **either** the Metica SDK **or** your own ad code, and report the start and the result with `reportAdsInit`.

The snippets pass `assignment.userId` (the same value as `ABAssignment.userId`) to both SDKs.
If your game has its own stable id, pass that id in both places instead (see [3.1](#31-app-start)).

```swift
import ABAssignmentKit
import AppLovinSDK
@preconcurrency import MeticaSDK

// Call when the game is ready to start ads (after your consent flow), not at app start.
@MainActor
func startAds() async {
    let assignment = ABAssignment.current
    if assignment.runMetica {
        await startMetica(assignment)
    } else {
        // Baseline, unassigned (no Firebase value yet) and kill switch off.
        await startMax(assignment)
    }
}
```

**Metica arm.**
The Metica SDK sets the MAX user id and starts MAX itself, so do not set `ALSdk.shared().settings.userIdentifier` or call `ALSdk.shared().initialize(with:)` on this route.

```swift
@MainActor
func startMetica(_ assignment: ABAssignment.Assignment) async {
    let config = MeticaInitConfig(apiKey: meticaApiKey, appId: meticaAppId, userId: assignment.userId)
    let mediation = MeticaMediationInfo(mediationType: .max, key: maxSdkKey)

    ABAssignment.reportAdsInit(.started)
    let response = await withCheckedContinuation { continuation in
        MeticaSdk.initialize(
            initConfig: config,
            mediationInfo: mediation,
            callback: MeticaInitContinuation(continuation: continuation)
        )
    }
    // Metica's own group (TRIAL/HOLDOUT) and whether init fell back to a forced holdout.
    ABAssignment.reportAdsInit(
        .succeeded,
        meticaInternalGroup: response.smartFloors?.userGroup.rawValue,
        forcedHoldout: response.smartFloors?.isForcedHoldout
    )
}

struct MeticaInitContinuation: MeticaInitCallback {
    let continuation: CheckedContinuation<MeticaInitResponse, Never>

    func onInit(initResponse: MeticaInitResponse) {
        continuation.resume(returning: initResponse)
    }
}
```

`MeticaSdk.initialize` does not throw and has no failure callback.
`@preconcurrency import MeticaSDK` is needed in Swift 6 language mode: Metica SDK 2.6.0 is built in Swift 5 mode and its types are not marked `Sendable`, so without it the continuation does not compile.
In Swift 5 language mode a plain `import MeticaSDK` is enough.
When init fails it calls back with a forced holdout instead, which is reported as `.succeeded` with `forced_holdout = true`, so pass those two values.

**Baseline arm (your MAX code).**
Keep your existing MAX init; add the user id and the two `reportAdsInit` calls.

```swift
@MainActor
func startMax(_ assignment: ABAssignment.Assignment) async {
    ALSdk.shared().settings.userIdentifier = assignment.userId
    let configuration = ALSdkInitializationConfiguration(sdkKey: maxSdkKey) { builder in
        builder.mediationProvider = ALMediationProviderMAX
    }

    ABAssignment.reportAdsInit(.started)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        ALSdk.shared().initialize(with: configuration) { _ in
            continuation.resume()
        }
    }
    if ALSdk.shared().isInitialized {
        ABAssignment.reportAdsInit(.succeeded)
    } else {
        ABAssignment.reportAdsInit(.failed, error: "MAX failed to initialize")
    }
}
```

`ALSdk.shared().isInitialized` is true only when MAX initialized without errors.

Rules for `reportAdsInit`: `.started` just before you start the ad SDK, then exactly one of `.succeeded` or `.failed`.
Main thread only (`@MainActor`).
If no outcome is reported within 30 seconds, the library sends `pending_timeout` itself.
If you report `.skippedLowMemory` and start the ad SDK later anyway, report `.started` plus one outcome then: that second attempt is sent and gets its own 30-second timeout.
Only one such retry is sent per session.

### 3.4 Tag placements

`tagPlacement` puts the group in front of a placement name: `ABAssignment.tagPlacement("LevelComplete")` returns `metica|LevelComplete`, `baseline|LevelComplete` or `unassigned|LevelComplete`.
Use the tagged string everywhere a placement name goes to an ad SDK or a revenue event, so every report can be split by group.
Read `current` once on the main thread before your first ad call: if `tagPlacement` runs on another thread before the group is decided it cannot decide it there, logs an error and returns an `unassigned|` tag, and that tag stays on the placement for the whole session even after the group is decided.

Interstitial and rewarded: tag in your shared show function, after ads have started.

```swift
let tagged = ABAssignment.tagPlacement(placement)
if ABAssignment.current.runMetica {
    try MeticaSdk.Ads.get().showInterstitial(
        adUnitId: interstitialAdUnitId,
        placementId: tagged,
        customData: nil,
        callback: showCallback
    )
} else {
    interstitialAd.show(forPlacement: tagged)
}
```

`interstitialAd` is your `MAInterstitialAd` and `showCallback` your `MeticaAdsShowCallback`.
Rewarded: `MeticaSdk.Ads.get().showRewarded(adUnitId:placementId:customData:callback:)` on the Metica route, `MARewardedAd.show(forPlacement:)` on the MAX route.

Banner and MREC: set the placement right after you create the ad view and before you load it (`loadAd()` on `MAAdView`, `load()` on `MeticaAdView`), and again after every re-create.

```swift
bannerView.placement = ABAssignment.tagPlacement("banner")                     // MAX route, MAAdView
mrecView.placement = ABAssignment.tagPlacement("mrec")                         // MAX route, MAAdView
meticaBannerView.setPlacement(placement: ABAssignment.tagPlacement("banner"))  // Metica route, MeticaAdView
meticaMrecView.setPlacement(placement: ABAssignment.tagPlacement("mrec"))      // Metica route, MeticaAdView
```

Revenue events you send yourself (Firebase, Adjust, Metica analytics): use the tagged placement there too.
In a MAX revenue callback, `MAAd.placement` is the tagged string you passed when showing the ad.

### 3.5 Consent

Only if your game has its own GDPR prompt.
Call this when the player answers, and again if they change it in settings:

```swift
ABAssignment.setConsentStatus(.granted)   // or .denied
```

The library saves the answer on the device and sends it with every event as `consent_status` (`unknown` until you set it).
It does not stop or delay anything; consent is applied on the Metica side.
This is not the TCF/UMP ad consent string; keep passing that to your ad SDKs as you do now.
If your game has no GDPR prompt, skip this step.

---

## 4. Check that it works

Run a **Debug build on a device or simulator**.
Events are sent from both.
Every library log line starts with `[ABAssignment]` and goes to the unified log under the subsystem `com.metica.abassignment`, at Info, Warning or Error level.
Most lines in the table below are Info lines.
The Xcode console shows all levels.
`log stream` shows Info lines only with `--level info`, as in this command for a simulator:

```bash
xcrun simctl spawn booted log stream --level info --predicate 'subsystem == "com.metica.abassignment"'
```

| Check | What you should see |
|---|---|
| `initialize` was called | `Events go to Metica ingestion at https://api-global-gateway.prod-eu.metica.com for app <your app id>.` (your own domain if you set `customDomain`) |
| Firebase value arrived in time | `Remote config "<experiment_id>" received before the group was needed; it applies to this session.` |
| Group decided, fresh install online | `Group metica, route metica, experiment "<experiment_id>", source "remote_this_session", bucket <n>` (or `Group baseline, route own, ...`) |
| Second launch | The same group; `source "cached_remote"`, or `"remote_this_session"` if Firebase answered before ads started |
| Firebase not answered yet when ads start | `Group unassigned, route own, experiment "", source "unassigned_waiting", bucket -1`. The game uses its own ad code this session; the next session gets a group. |
| Events reach Metica | `Sent <n> event(s) to Metica (HTTP 202, route ga).` on both routes (`ga` is the main host, `relay` the fallback; `primary` with a custom domain) |
| Wrong app id or API key | Error: `Metica ingestion rejected <n> event(s) with HTTP 401; they were dropped. Check the app id and API key.` (or 403). Fix the values passed to `initialize`. |
| `initialize` missing | Warning, when the group is decided: `ABAssignment.Initialize has not been called yet; events are queued until it is.` |
| Ads shown | The placement in your ad logs starts with `metica|` or `baseline|` |
| Ad revenue has a user id | In AppLovin's user-level revenue report, rows of both groups have a User ID |
| Client-managed group reported ([client-managed assignment](#client-managed-assignment)) | `Client-managed group metica, experiment ""` (with `, provider user id not known yet` when you passed no provider id) |

The log texts are the same as in the Unity library, including the Unity API names in them.
No line contains `ABAssignment.userId` or an id your game passes, because log lines are public in the device log.
To see an event's fields, use the event listener from [3.1](#31-app-start).

To test a fresh install, delete the app from the device or simulator (on a simulator: `xcrun simctl uninstall booted <your.bundle.id>`).
This also creates a new user id, so the device may land in the other group.

To force a route while testing (Debug builds only), call `ABAssignment.setDebugOverride(.metica)` or `.baseline`.
The override is saved on the device and read when the group is decided, so it applies from the next launch, or in this session if the group is not decided yet (nothing has read `current` or called `tagPlacement` or `reportAdsInit`).
It changes the route only, not the group label.
The kill switch wins over it: when the group is decided from a value with `"enabled": false`, the route stays off even with the override set (a warning says the override was ignored), and the override applies again once the group is decided from a value with `"enabled": true`.
It has no effect while the device is unassigned (no Firebase value saved yet) or in client-managed mode.
`setDebugOverride(nil)` clears it, with the same timing.

### Run the library tests (optional)

The library ships Swift Testing tests.
To run them, clone this repository and run them on an iOS simulator:

```bash
scripts/test.sh
```

The script runs `xcodebuild test -scheme ab-assignment-ios` on the newest iPhone simulator installed on your Mac; pass a simulator id to choose another one.
The tests need an iOS 17 or newer simulator, because the test libraries of Xcode 27 do not run on older ones; the library itself deploys to iOS 15.0.
Most tests use an in-memory store, a fake clock and a fake transport.
The platform tests use their own `UserDefaults` suite and a stubbed `URLSession`, so no test touches `UserDefaults.standard` or the network.

---

## 5. Kill switch and later changes

| You want to | Do this |
|---|---|
| Stop Metica ads for everyone | Publish the same value with `"enabled": false`, or `node ab_assignment.mjs disable --project <id>` |
| Turn Metica ads back on | Publish the same value with `"enabled": true`, or `node ab_assignment.mjs enable --project <id>` |
| Change the percentage and split all players again | Publish a new `experiment_id` with today's date and the new percentage (with the tool: `set ... --new-experiment`). |
| Change the percentage and keep players in their group | Publish a new `experiment_id` with today's date and the new percentage, plus `"bucketing_experiment_id"` set to the published value's `bucketing_experiment_id`, or to the published `experiment_id` if the value has none (first change) (with the tool: `set ... --ramp`). A higher percentage only moves Baseline players to Metica. Players on a build whose library ignores the field (Unity 2.3.0 and earlier, or an Android or iOS build from before 1.0.0) are split again. |

- With `enabled: false` every device runs your own ad code.
  Groups and labels stay the same, so the data stays comparable.
- A new value applies on the device's next launch (or in the current session, if it arrives before ads start).
  Expect a few days until all active players have it.
- Do not delete the parameter to stop the test.
  Devices keep their saved value and carry on.
  Use `"enabled": false`.

---

## 6. FAQ and troubleshooting

**Do I need the Metica SDK for the events?**
No.
The library sends its own events with `URLSession`.
You need the Metica SDK only to show ads on the Metica route.

**Why is my first session unassigned?**
The group is decided the first time you read `current` (or call `tagPlacement` / `reportAdsInit`).
If Firebase has not answered by then, the session is unassigned and runs your own ad code.
Start the Remote Config fetch earlier, or start ads later.
The value is saved, so the next session gets a group.

**Can a player change groups?**
Not during a session.
Between sessions the group only changes when you publish a new `experiment_id`, or after a reinstall (the user id is stored in `UserDefaults` and lost when the app is deleted).

**Does an event listener replace delivery to Metica?**
No.
The event is already queued for Metica before listeners run.

**What happens offline?**
Events stay in a queue on the device while it is offline or Metica cannot be reached, and are sent later with retries.
A queued event keeps its ids (`ABAssignment.userId` and any id your game passed) on the device until it leaves the queue.
The queue holds at most 100 events; beyond that the oldest are dropped.
A 4xx answer other than 408 or 429 (for example a wrong API key) drops the batch with an error log.

**Can I call the API from a background thread?**
`initialize`, `reportRemoteConfig`, `reportAdsInit`, `setConsentStatus`, `addCustomUserId`, `reportCustomId`, `setAssignmentMode`, `reportClientAssignment`, `setDebugOverride`, `addEventListener`, `removeEventListener`, `userId` and `current` are `@MainActor`: the compiler rejects a call from another thread.
`tagPlacement` and `currentIfDecided` can be called from any thread, including ad revenue callbacks.
Once the group is decided, `tagPlacement` returns the group's tag on every thread, and `currentIfDecided` returns the assignment.

**Can I link my own player id?**
Yes: `ABAssignment.reportCustomId(yourPlayerId, source: "login")` (see [Link your own player id](#link-your-own-player-id)).
It never changes the group.
If your id is stable, give it to the Metica SDK and MAX as well (see [3.1](#31-app-start)); otherwise it is a link only.

**Xcode cannot resolve the package.**
Check the URL, `https://github.com/meticalabs/ab-assignment-ios`, and that the version is a release tag of this repository (for example `1.0.0`, without a `v`).

**Can I check a value without publishing it?**
`node ab_assignment.mjs set ... --dry-run`, or in code `try ABAssignment.validateConfig(json)`, which throws an `ABAssignment.ConfigError` with the reason.

The full technical reference (events and fields, delivery and retries, persistence keys, bucketing test vectors) is in [REFERENCE.md](REFERENCE.md).

---

## Optional integrations

Neither of these is needed for the setup above when it gives `ABAssignment.userId` to the Metica SDK and MAX.
When it gives them your own stable id, [Link your own player id](#link-your-own-player-id) is required (see [3.1](#31-app-start)).

### Link your own player id

If your game has its own player id (a login or backend id), report it when it is known:

```swift
ABAssignment.reportCustomId(yourPlayerId, source: "login")   // source is optional
```

It sends one `upliftCustomIdMapping` event that pairs your id with `ABAssignment.userId`.
Call it at any time, before or after `initialize` and after ads have started.
It never changes the group or `ABAssignment.userId`.
Call it on every launch: the library does not store the id and sends it once per session.
The id, and the source if you give one, must not be blank and must be at most 200 characters; otherwise the call is ignored with an error log.
Pass an opaque or hashed id, not an email address or phone number.
Rules and payload: [technical reference](REFERENCE.md#custom-id-mapping).

`addCustomUserId(source:id:)` is the older way, kept as in the Unity library; it adds ids to `upliftAssignment` instead of sending them at once.
If your id is stable, give it to the Metica SDK and MAX as well (see [3.1](#31-app-start)); otherwise it is a link only.
For the id you give the SDKs, use `reportCustomId`, not `addCustomUserId`.

### Client-managed assignment

Use this instead of the Firebase parameter if your game already decides itself which players get Metica.
Skip [section 2](#2-set-up-the-firebase-parameter) and [3.2](#32-firebase-fetch-finishes).
`initialize`, placement tagging ([3.4](#34-tag-placements)) and consent ([3.5](#35-consent)) work as described above.
Keep your existing ad startup and user ids; the calls below are added to it.
The startup code in [3.3](#33-ads-start) is for automatic mode and gives the ad SDKs `ABAssignment.userId`, so do not copy it here.

1. On every launch (the mode is not saved), before anything reads `current` or `tagPlacement` or calls `reportAdsInit`:

   ```swift
   ABAssignment.setAssignmentMode(.clientManaged)
   ABAssignment.initialize(ABAssignment.Options(appId: meticaAppId, apiKey: meticaApiKey))
   ```

2. Before you start ads, report the group your game chose and the user id your ad SDK uses for this player, or `nil` if you do not know it yet:

   ```swift
   if useMetica {   // useMetica comes from your own split
       ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil)            // the Metica SDK id is known only after init
   } else {
       ABAssignment.reportClientAssignment(group: .baseline, providerUserId: myMaxUserId)  // the id you set in ALSdk.shared().settings.userIdentifier
   }
   ```

   Your own MAX route must have a user id: set `ALSdk.shared().settings.userIdentifier` before `ALSdk.shared().initialize(with:)` and report that id here.
   If your game has no id of its own for MAX, use `ABAssignment.userId`.
   Without a MAX user id there is nothing to report, and that player's ad revenue cannot be matched to the group.

3. Call `ABAssignment.reportAdsInit(.started)` just before you start the ad SDK, then `.succeeded` or `.failed` when its init ends.
   On the Metica route, report the id once init returns it:

   ```swift
   if !response.userId.isEmpty {   // response is the MeticaInitResponse
       ABAssignment.reportClientAssignment(group: .metica, providerUserId: response.userId)
   }
   ```

After the report, `current` and `tagPlacement` use your group, and the group stays fixed for the session.
The library never reads device or advertising ids.
Every event keeps `ABAssignment.userId` as its user id; your id is sent separately as `provider_user_id`.

The full client-managed Metica and MAX startup example and the exact behaviour (repeated or invalid reports, ads-init timeout, day change) are in the [technical reference](REFERENCE.md#client-managed-mode).

---

## What is sent

The library sends four events, `upliftAssignment`, `upliftConfigFetch`, `upliftAdsInit` and `upliftCustomIdMapping` (only when your game calls `reportCustomId`), and only to Metica ingestion (`https://api-global-gateway.prod-eu.metica.com`, fallback `https://relay.prod-eu.metica.com`, or your custom domain if you set one), with your Metica API key in the `X-API-KEY` header.
Each event has exactly these fields:

| Field | Value |
|---|---|
| `eventType` | The event name |
| `eventId` | A random UUID per event, the same on every retry |
| `appId` | Your Metica app id |
| `eventTime` | When the event was logged, Unix epoch milliseconds |
| `userId` | The random id the library generates on first launch (`ABAssignment.userId`). It is not derived from any device or advertising id. |
| `platform` | `ios` |
| `appVersion` | Your app's version (`CFBundleShortVersionString`, not the build number). Left out when the app has none. |
| `customPayload` | The event's own fields (experiment id, group, route, config source, fetch and ads-init outcome, session id, UTC date; full list in the [technical reference](REFERENCE.md#events)) and `consent_status`. `custom_user_ids`, `custom_id` and `provider_user_id` hold only ids your game passes to `addCustomUserId`, `reportCustomId` and `reportClientAssignment`. `assignment_user_id` repeats `ABAssignment.userId` in `upliftCustomIdMapping` and in client-managed `upliftAssignment`. |

The request URL repeats `appId`, `userId` and `platform` as query parameters.

Nothing else is sent: no library version, no build number, no device model, manufacturer, OS version, memory, locale, time zone or country, and no advertising or vendor id (IDFA, IDFV).
The library never reads those ids; an id your game passes in is sent as given.
As with any HTTP request, Metica's servers see the device's IP address.

**App Store privacy.**
The library ships a privacy manifest (`PrivacyInfo.xcprivacy`), which Xcode adds to your app's privacy report.
It declares one collected data type: User ID (`NSPrivacyCollectedDataTypeUserID`), linked to the user, not used for tracking, purpose Analytics.
It also declares the library's use of `UserDefaults` (reason `CA92.1`).
Use the same answers for this library in your app's privacy details in App Store Connect.

## Unity API mapping

Every public member of the Unity library and its Swift counterpart.
All Swift types are nested in `ABAssignment`.
A Swift member marked `@MainActor` is checked by the compiler: a call from another thread does not build.
Unity checks the thread at runtime instead, and logs an error and ignores the call.
Swift enums cannot hold a value outside their cases, so the Unity branches that log `Unknown <enum> <value>; call ignored.` do not exist in Swift.

Other deliberate differences:

- **Session start.**
  Unity starts the session before the first scene loads.
  Swift has no load-time hook, so the session starts at the first of the calls listed in [3.1](#31-app-start).
- **Timer.**
  Unity checks deadlines and the UTC day every frame.
  Swift uses a main-queue timer every 250 ms while the app is active, plus the `UIApplication` notifications when the app resigns or becomes active.
  A Unity player does not run in a background launch; a Swift session can start there, but the timer and the 10 s fetch window wait until the app is active.
- **Debug builds.**
  Swift's debug-only behaviour (`setDebugOverride`, a log line per request with the host and event names) is active in `DEBUG` builds; Unity's in the Editor and development builds.
- **Platform.**
  Swift always sends with `platform` `ios`, from devices and simulators.
- **App version.**
  Swift reads `CFBundleShortVersionString` from the main bundle where Unity reads `Application.version`.
  The read cannot fail in Swift, so Unity's `Could not read the app version; events are sent without it` error log does not exist; a missing or empty value is left out the same way.

| Unity | Swift | Difference |
|---|---|---|
| `ABAssignment.Initialize(ABAssignmentOptions)` | `ABAssignment.initialize(_:)` | Never throws: an invalid custom domain already fails in `ABAssignment.Options(appId:apiKey:customDomain:)`, which throws `ABAssignment.CustomDomainError` where Unity's `Initialize` throws `ArgumentException`. `@MainActor`. |
| `ABAssignment.UserId` | `ABAssignment.userId` | `@MainActor`. Unity returns `null` when first read off the main thread. |
| `ABAssignment.Current` | `ABAssignment.current` | `@MainActor`, never nil. Unity also returns a decided result on other threads; in Swift use `currentIfDecided` there. |
| `ABAssignment.TryGetCurrent(out AssignmentResult)` | `ABAssignment.currentIfDecided` | Returns an optional instead of `bool` plus `out`. Any thread. |
| `ABAssignment.EventLogged +=` | `ABAssignment.addEventListener(_:)` | Returns an `ABAssignment.EventListenerToken`. The payload is `[String: ABAssignment.EventValue]`, not `IReadOnlyDictionary<string, object>`. A listener cannot throw. `@MainActor`. |
| `ABAssignment.EventLogged -=` | `ABAssignment.removeEventListener(_:)` | Takes the token. `@MainActor`. |
| `ABAssignment.SetConsentStatus(ConsentStatus)` | `ABAssignment.setConsentStatus(_:)` | `@MainActor`. |
| `ABAssignment.TagPlacement(string)` | `ABAssignment.tagPlacement(_:)` | Takes `String?`. Any thread; off the main thread before the group is decided it logs an error and returns `unassigned\|<placement>`, as Unity does. |
| `ABAssignment.AddCustomUserId(string, string)` | `ABAssignment.addCustomUserId(source:id:)` | `@MainActor`. |
| `ABAssignment.ReportCustomId(string, string = null)` | `ABAssignment.reportCustomId(_:source:)` | `@MainActor`. |
| `ABAssignment.SetAssignmentMode(AssignmentMode)` | `ABAssignment.setAssignmentMode(_:)` | `@MainActor`. |
| `ABAssignment.ReportClientAssignment(Group, string, string = null)` | `ABAssignment.reportClientAssignment(group:providerUserId:experimentId:)` | `@MainActor`. |
| `ABAssignment.ReportRemoteConfig(RemoteConfigStatus, string, string)` | `ABAssignment.reportRemoteConfig(_:value:error:)` | `@MainActor`. |
| `ABAssignment.ReportAdsInit(AdsInitStage, string = null, string = null, bool? = null)` | `ABAssignment.reportAdsInit(_:error:meticaInternalGroup:forcedHoldout:)` | `@MainActor`. |
| `ABAssignment.SetDebugOverride(Group?)` | `ABAssignment.setDebugOverride(_:)` | Active in `DEBUG` builds; Unity: the Editor and development builds. `@MainActor`. |
| `ABAssignment.IsValidConfig(string, out string)` | `ABAssignment.validateConfig(_:) throws` | Throws `ABAssignment.ConfigError` (the reason is its `description`) instead of returning `false` with the reason in `out`. Any thread. |
| `ABAssignment.SetEventSink(IAssignmentEventSink)` | not ported | Obsolete Unity 0.1.0 shim. |
| `IAssignmentEventSink` (`IsReady`, `Send`) | not ported | Obsolete Unity 0.1.0 shim. |
| `Group` | `ABAssignment.Group` | |
| `Group.Unassigned` | `.unassigned` | |
| `Group.Metica` | `.metica` | |
| `Group.Baseline` | `.baseline` | |
| none | `ABAssignment.Group.label` | Swift only. Unity's labels are internal. |
| `AssignmentMode` | `ABAssignment.Mode` | |
| `AssignmentMode.Automatic` | `.automatic` | |
| `AssignmentMode.ClientManaged` | `.clientManaged` | |
| `RemoteConfigStatus` | `ABAssignment.RemoteConfigStatus` | |
| `RemoteConfigStatus.Success` | `.success` | |
| `RemoteConfigStatus.FetchFailed` | `.fetchFailed` | |
| `RemoteConfigStatus.ActivationFailed` | `.activationFailed` | |
| `AdsInitStage` | `ABAssignment.AdsInitStage` | |
| `AdsInitStage.Started` | `.started` | |
| `AdsInitStage.Succeeded` | `.succeeded` | |
| `AdsInitStage.Failed` | `.failed` | |
| `AdsInitStage.SkippedLowMemory` | `.skippedLowMemory` | |
| `ConsentStatus` | `ABAssignment.ConsentStatus` | |
| `ConsentStatus.Unknown` | `.unknown` | |
| `ConsentStatus.Granted` | `.granted` | |
| `ConsentStatus.Denied` | `.denied` | |
| `AssignmentResult` | `ABAssignment.Assignment` | A value type (`struct`, `Equatable`) instead of a class. |
| `AssignmentResult.Group` | `.group` | |
| `AssignmentResult.Label` | `.label` | |
| `AssignmentResult.RunMetica` | `.runMetica` | |
| `AssignmentResult.Enabled` | `.enabled` | |
| `AssignmentResult.ExperimentId` | `.experimentId` | |
| `AssignmentResult.MeticaPercentageBasisPoints` | `.meticaPercentageBasisPoints` | |
| `AssignmentResult.Bucket` | `.bucket` | |
| `AssignmentResult.UserId` | `.userId` | |
| `AssignmentResult.SessionId` | `.sessionId` | |
| `AssignmentResult.ConfigSource` | `.configSource` | An `ABAssignment.ConfigSource` enum instead of a string; its `rawValue` is the Unity string. |
| `AssignmentResult.IsNewAssignment` | `.isNewAssignment` | |
| none | `ABAssignment.ConfigSource` (`.remoteThisSession`, `.cachedRemote`, `.unassignedWaiting`, `.unassignedError`, `.clientManaged`, `.clientManagedPending`) | Swift only. Raw values `remote_this_session`, `cached_remote`, `unassigned_waiting`, `unassigned_error`, `client_managed`, `client_managed_pending`. |
| `ABAssignmentOptions(string appId, string apiKey)` | `ABAssignment.Options(appId:apiKey:)` and `try ABAssignment.Options(appId:apiKey:customDomain:)` | The custom domain is validated in the throwing initializer, not in `initialize`. |
| `ABAssignmentOptions.AppId` | `.appId` | A non-optional `String`. A blank value is still logged as an error and ignored by `initialize`. |
| `ABAssignmentOptions.ApiKey` | `.apiKey` | A non-optional `String`. A blank value is still logged as an error and ignored by `initialize`. |
| `ABAssignmentOptions.CustomDomain` | `.customDomain` | Read-only; set through the initializer. |
| none | `ABAssignment.EventValue` (`.string`, `.bool`, `.integer`, `.double`, `anyValue`) | Swift only. A typed event payload value. |
| none | `ABAssignment.EventListenerToken` | Swift only. Removes a listener. |
| none | `ABAssignment.CustomDomainError` | Swift only. Replaces `ArgumentException`; `description` is the Unity message. |
| none | `ABAssignment.ConfigError` | Swift only. Replaces the `out string error` of `IsValidConfig`; `description` is the Unity message. |

## Repository layout

```
.github/workflows/                    CI: lint, tests, sample app build
ParityFixture/Generator/              Unity batch-mode generator of the parity fixture
ParityFixture/inputs/                 generator inputs
ParityFixture/generate.sh             regenerates the fixture
ParityFixture/README.md               how the fixture is made
Sample/ABAssignmentSample/            sample app sources
Sample/ABAssignmentSample.xcodeproj/  sample app Xcode project
Sample/README.md                      sample app guide
Sample/SampleSettings.example.json    sample app settings template
Sources/ABAssignmentKit/              library
Tests/ABAssignmentKitTests/           tests and the parity fixture they replay (Fixtures/)
scripts/                              lint.sh, test.sh, release.sh
Package.swift                         Swift package manifest
ABAssignmentKit.podspec               CocoaPods manifest
README.md                             this guide
REFERENCE.md                          technical reference
CHANGELOG.md                          release notes
LICENSE.md                            license
.swift-format                         formatter settings
.gitignore
```

## License

Proprietary, source available for reference.
See [LICENSE.md](LICENSE.md).
