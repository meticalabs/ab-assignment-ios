# AB Assignment for iOS: technical reference

Decides on the device whether it is in the **Metica** group (Metica on) or the **Baseline** group (Metica off).
By default (automatic mode) the split comes from one Firebase Remote Config parameter; a game that decides the group itself reports it instead ([client-managed mode](#client-managed-mode)).
The library sends its own events straight to Metica ingestion.
It has no dependency on Firebase, AppLovin MAX or the Metica SDK; the game wires those up.
It has no package dependencies; it uses only Foundation, CryptoKit, UIKit (app lifecycle notifications) and os.
The integration steps are in the [README](README.md).

Built and maintained by Metica.
License: proprietary, source available for reference.
See [LICENSE.md](LICENSE.md).

## Quick start

```swift
import ABAssignmentKit

// Once, first thing at launch (application(_:didFinishLaunchingWithOptions:) or App.init): your Metica app id and API key.
ABAssignment.initialize(ABAssignment.Options(appId: "yourMeticaAppId", apiKey: "yourMeticaApiKey"))
let userId = ABAssignment.userId   // available at once; give it to SDKs at startup (does not decide the group)

// Optional: also forward a copy of each event to your own analytics.
ABAssignment.addEventListener { eventName, payload in
    MyAnalytics.log(eventName, payload.mapValues(\.anyValue))
}

// The player's answer to your own GDPR prompt (not the TCF ad consent); passed on with every event:
ABAssignment.setConsentStatus(.granted)   // or .denied; .unknown until you set it

// When the Remote Config fetch finishes (no Firebase in-app default for metica_assignment):
ABAssignment.reportRemoteConfig(.success, value: value, error: nil)   // only for a value whose source is remote

// Later, when the game needs the group (e.g. at ads init). The first read decides it for the whole session:
let assignment = ABAssignment.current
if assignment.runMetica { /* start Metica ads */ } else { /* start the game's own ad code */ }
```

This is automatic mode.
In [client-managed mode](#client-managed-mode) the game calls `setAssignmentMode` and `reportClientAssignment` instead of `reportRemoteConfig`.

`initialize` is the only setup call, and the app ships no config file.
Swift has no load-time hook, so the session (user id, event queue) starts at the first call to `initialize`, `userId`, `current`, `tagPlacement` on the main thread, `reportRemoteConfig`, `reportAdsInit`, `setConsentStatus`, `addCustomUserId`, `reportCustomId` or `reportClientAssignment`.
`setAssignmentMode`, `setDebugOverride`, `addEventListener`, `removeEventListener`, `currentIfDecided`, `validateConfig`, `tagPlacement` off the main thread, and an `initialize` or `addCustomUserId` call ignored for a blank or empty value do not start it.
Call `initialize` first thing at launch.
`fetch_latency_ms` and the 10 s fetch timeout count from the first time the app is active after the session starts (the start of the session if it is active then); a later resume does not restart them. A fetch result reported before that is measured from the start of the session.
The group is decided the first time the game needs it (reading `current`, `tagPlacement` or `reportAdsInit`).
A repeating main-queue timer then checks the deadlines and the UTC day every 250 ms while the app is active, and sends queued events to Metica.
The day check and a send also run when the app becomes active.
A session that starts in a background launch (a silent push, a background refresh) does not tick until the app is active, so it sends no fetch timeout from the background, and the 10 s fetch window starts when the app becomes active.
Events the game's own code causes in the background are queued and sent as in any session.

Firebase Remote Config mapping (the game owns this; the library has no Firebase dependency):

| Firebase outcome | Call |
|---|---|
| fetch failed | `reportRemoteConfig(.fetchFailed, value: nil, error: message)` |
| fetch succeeded, `activate()` threw | `reportRemoteConfig(.activationFailed, value: nil, error: message)` (`activate()` returning `false` is not a failure) |
| fetch and activation fine | `reportRemoteConfig(.success, value: remoteValue, error: nil)`, where `remoteValue` is `configValue(forKey: "metica_assignment").stringValue` if its `source == .remote`, otherwise `nil` (reported as `missing`) |

## Groups and route

- `ABAssignment.Group`: `.metica`, `.baseline` or `.unassigned`.
  `label` is `metica`, `baseline` or `unassigned`.
- `bucket = uint64_be(SHA256(UTF8(bucketing_experiment_id + ":" + user_id))[0..8]) % 10000`; `group = bucket < metica_percentage × 100 ? .metica : .baseline`.
  The salt is `bucketing_experiment_id`, which is the full `experiment_id` unless the value sets another one, so the group is a pure function of `(user_id, bucketing_experiment_id, metica_percentage)`, and the same inputs give the same group in the Unity, Android and iOS libraries.
- **Percentage change that keeps the buckets (ramp):** a new `experiment_id` whose `bucketing_experiment_id` is the published value's `bucketing_experiment_id`, or the published `experiment_id` on the first ramp, gives every device the bucket it already has.
  A higher percentage then moves only Baseline devices with a bucket between the old and the new share to Metica; no Metica device moves to Baseline.
  A lower percentage moves only Metica devices between the two shares to Baseline.
  Without `bucketing_experiment_id` a new `experiment_id` is an independent draw for every device.
- **When the group is decided:** on first need.
  It uses a valid Firebase value received earlier in this session (`remote_this_session`), otherwise the value cached from an earlier session (`cached_remote`).
  With neither, the session is `.unassigned` (`unassigned_waiting`): the game runs its own ad code, and a value that arrives later is cached and applies from the next session.
  `unassigned_error` means deciding failed.
- After the group is decided it never changes during the session; a later value only updates the cache.
- `runMetica` (the route) = `group == .metica && enabled`.
  The kill switch changes the route only, never the group or the label.
- The user id is a random UUID written as 32 lowercase hex digits without dashes (the .NET `N` format), generated on first run and persisted in `UserDefaults`.
  It is lost when the app is deleted.
- `reportCustomId(_:source:)` sends an `upliftCustomIdMapping` event that maps a game id to the generated id, at any time; see [Custom id mapping](#custom-id-mapping).
  `addCustomUserId(source:id:)` (older, as in Unity) stores game ids and adds them to `upliftAssignment`.
  Neither changes the group or the generated id.
- `setAssignmentMode(.clientManaged)` lets the game decide the group itself; see [Client-managed mode](#client-managed-mode).
- `setDebugOverride(_:)` (Debug builds only) forces the route the next time the group is decided: from the next launch, or in this session if the group is not decided yet.
  The group and the label stay as assigned.
  The kill switch wins: with `"enabled": false` the route stays off even with an override set, and a warning says the override was ignored.
  In a Release build the call only logs a warning.

## Placement tags

`ABAssignment.tagPlacement("MissionComplete")` returns `metica|MissionComplete` (the assigned label).
`nil` or empty gives `<label>|none`; already tagged input is returned unchanged.

## Events

The library always sends its events to Metica ingestion itself (see [Delivery to Metica](#delivery-to-metica)).
Payloads are flat; values are string, bool, 64-bit integer or double (`ABAssignment.EventValue`).
The request adds the user id and a timestamp, so payloads do not repeat the user id, except `assignment_user_id` in `upliftCustomIdMapping` and client-managed `upliftAssignment` (see [Ids](#ids)).
Every event also carries `consent_status` (`unknown`, `granted`, `denied`), the value at send time (see below).

| Event | When | Fields |
|---|---|---|
| `upliftAssignment` | once per session when the group is decided (client-managed: when the game reports it); after that on a new UTC day while in the foreground or when the app becomes active, once per experiment and day; when a custom id is added or changed with `addCustomUserId`; client-managed: when the provider user id becomes known or changes | `experiment_id`, `group`, `metica_route`, `metica_percentage` (always a double, e.g. `50.0`; not when unassigned or client-managed), `bucketing_experiment_id` (the id that salts the bucket: the value's `bucketing_experiment_id`, else `experiment_id`; not when unassigned or client-managed), `bucket` (integer, 0 to 9999; not when unassigned or client-managed), `config_source` (`remote_this_session`, `cached_remote`, `unassigned_waiting`, `unassigned_error`, `client_managed`), `session_id`, `activity_date_utc`, `custom_user_ids` (when any; `source=id` pairs, URL-encoded, sorted, comma separated; only whole pairs that fit in 200 characters, each pair left out logged as an error naming its source), `error` (only when unassigned, never empty), `assignment_user_id` and `provider_user_id` (client-managed only; `provider_user_id` once known) |
| `upliftConfigFetch` | once per cold start when the game reports the fetch, or after 10 s with `timeout`; at most one more if a result arrives after the timeout | `rc_received`, `fetch_status` (`success`, `invalid`, `missing`, `fetch_failed`, `activation_failed`, `timeout`), `fetch_latency_ms`, `session_id`, `activity_date_utc`, `error` (when given or invalid) |
| `upliftAdsInit` | when the game reports a terminal stage; `pending_timeout` 30 s after `.started` without one, then at most one more; after `skipped_low_memory`, one later `.started` plus its outcome (or `pending_timeout`) is sent as a second row, once per session | `session_id`, `experiment_id`, `group`, `network`, `outcome` (`success`, `failed`, `pending_timeout`, `skipped_low_memory`), `elapsed_ms`, `activity_date_utc`, `metica_internal_group` and `forced_holdout` (success only, when given), `error` (failed only) |
| `upliftCustomIdMapping` | when the game calls `reportCustomId`, once per distinct pair per session | `assignment_user_id`, `custom_id`, `custom_id_source` (when given), `session_id`, `activity_date_utc` |

Deadlines are checked by the library's timer every 250 ms, so they fire only while the app is active.

### Ids

| Id | Where | Lifetime |
|---|---|---|
| `ABAssignment.userId` | event `userId` (and URL `userId`) of every event; `assignment_user_id` in `upliftCustomIdMapping` and client-managed `upliftAssignment` | generated on first launch, persisted, lost when the app is deleted; never replaced by any other id |
| `session_id` | payload | new per cold start |
| `eventId` | event | new per event, the same on every retry |
| `experiment_id` | payload | from the Firebase value; client-managed: the game's optional label, else empty |
| `custom_id` | `upliftCustomIdMapping` | as passed to `reportCustomId`; stored only in the queued event, until it leaves the queue |
| `provider_user_id` | client-managed `upliftAssignment` | as passed to `reportClientAssignment`; left out until the game passes one; kept in memory for the session only, and stored in each queued `upliftAssignment` until it leaves the queue |

`assignment_user_id` repeats the event `userId` inside the payload of `upliftCustomIdMapping` and client-managed `upliftAssignment`, next to the game-supplied id.
The queue (`metica_assignment_queue_v1`) stores each unsent event with its `userId` and full payload, so every id an event carries stays on the device until the event leaves the queue: when ingestion accepts it (2xx), when it rejects it (a 4xx other than 408 and 429), or when 100 newer events push it out (see [Delivery to Metica](#delivery-to-metica)).
None of these ids are derived from one another.
Game-supplied ids are sent as given whatever `consent_status` is, so games must not pass personal data such as email addresses; an opaque or hashed id is fine.

### Custom id mapping

`reportCustomId(_ customId: String, source: String? = nil)` queues one `upliftCustomIdMapping` event:

```json
{"eventType":"upliftCustomIdMapping","eventId":"<uuid>","appId":"<appId>","eventTime":1792144800000,
 "userId":"<ABAssignment.userId>","platform":"ios","appVersion":"1.0.36",
 "customPayload":{"assignment_user_id":"<ABAssignment.userId>","custom_id":"player-42","custom_id_source":"login",
  "session_id":"<session>","activity_date_utc":"2026-10-16","consent_status":"unknown"}}
```

- Main actor; any time: before or after `initialize` (queued), before or after the group is decided, in both modes.
  It never decides the group, never stores the id and never changes the generated id.
- `customId`: not blank (whitespace only), at most 200 characters (UTF-16 code units, as in Unity); sent as given, never trimmed or cut.
  `source`: `nil` means none (the field is left out); otherwise the same rules.
  An invalid call, or a session whose generated id could not be loaded, is logged as an error and sends nothing.
- The same `(customId, source)` pair is sent once per session; a different pair sends another event.
  A new session sends it again.
- Automatic mode: ad revenue is matched to the group through the user id MAX holds.
  A game with its own stable id gives that id to the Metica SDK (`MeticaInitConfig`) and to MAX (`ALSdk.shared().settings.userIdentifier`); the match then goes through this mapping, so report exactly that string, on every launch.
  A game without one gives both `ABAssignment.userId` and the match is direct; a mapping is then only a link to another id.
  The `addCustomUserId` pairs in `custom_user_ids` link another id to `ABAssignment.userId`; report the id the SDKs carry with this mapping, not with them.
  In client-managed mode the ad SDK's user id goes in `provider_user_id` through `reportClientAssignment` (see [Client-managed mode](#client-managed-mode)).
- `addCustomUserId` is as in Unity: it persists the pair (`metica_assignment_custom_ids_v1`) and adds all pairs to every `upliftAssignment` in `custom_user_ids`, and sends nothing before the group is decided.
  The two do not share state.

### Client-managed mode

`setAssignmentMode(.clientManaged)` makes the game the owner of the group for the session.
Call it on every launch (not persisted), before `current`, `tagPlacement` or `reportAdsInit` are used; once the group is decided, a change of mode is logged as an error and ignored.

Until the game calls `reportClientAssignment(group:providerUserId:experimentId:)`:

- `current` returns a new unassigned result with `configSource` `.clientManagedPending` each time; it is not stored, so `currentIfDecided` is `nil` and nothing is sent.
  `tagPlacement` gives `unassigned|...`.
- No automatic decision, no cached or Firebase config, no enrolment record, no `upliftConfigFetch` (`reportRemoteConfig` is ignored with a warning; no 10 s timeout), no daily `upliftAssignment`.
- `reportAdsInit(.started)` records the start time; an outcome is logged as an error and ignored.
  The 30 s `pending_timeout` waits until the group is reported.

`reportClientAssignment`:

- `group` must be `.metica` or `.baseline`.
  `providerUserId` is the user id the game's ad stack uses (`MeticaInitResponse.userId` on the Metica route, the id set in `ALSdk.shared().settings.userIdentifier` on the game's own MAX route), or `nil` while it is not known yet.
  `experimentId` is optional.
  A non-nil id follows the `reportCustomId` id rules (not blank, at most 200 characters).
  Otherwise: error, ignored.
- Report the group before starting the ad SDK, with a `nil` provider id if it is not known yet, so that sessions whose init never finishes are still recorded and get `pending_timeout`.
- The library never reads device or advertising ids (IDFA, IDFV); pass the id the ad SDK actually uses.
  On the Metica route, without a user id in `MeticaInitConfig` the Metica SDK generates one and returns it only in `MeticaInitResponse.userId`; with your own user id, report that one before init.
  The game's own MAX route must set `ALSdk.shared().settings.userIdentifier` before `ALSdk.shared().initialize(with:)`, with `ABAssignment.userId` if the game has no id of its own; without it MAX has no user id and that revenue cannot be matched.
  Report the id each ad SDK actually got; never report one route's id for the other.
- The first valid report (it may come before `initialize`; the event is queued) creates the session's `ABAssignment.Assignment` (`group` as reported, `runMetica = group == .metica`, `enabled = true`, `experimentId` = label or empty, `bucket = -1`, `meticaPercentageBasisPoints = 0`, `userId` = the generated id, `configSource = .clientManaged`, `isNewAssignment = false`) and queues one `upliftAssignment`:

```json
{"eventType":"upliftAssignment","eventId":"<uuid>","appId":"<appId>","eventTime":1792144800000,
 "userId":"<ABAssignment.userId>","platform":"ios","appVersion":"1.0.36",
 "customPayload":{"experiment_id":"","group":"metica","metica_route":true,"provider_user_id":"<id the ad stack used>",
  "assignment_user_id":"<ABAssignment.userId>","config_source":"client_managed","session_id":"<session>",
  "activity_date_utc":"2026-10-16","consent_status":"unknown"}}
```

  With a `nil` provider id the same event is sent without `provider_user_id`.
  A session can therefore have several client-managed rows (id reported later, id changed, day change); use the latest non-empty `provider_user_id` per `session_id`.

- Same group, experiment and provider id again, or the same group and experiment with a `nil` provider id: nothing sent (`nil` never clears a known id).
  Same group and experiment with a new provider id: one more `upliftAssignment` with it.
  Another group or experiment: error, ignored; the group stays fixed for the session.
- After the report, the day change, `addCustomUserId`, `reportAdsInit` and `tagPlacement` work as in automatic mode, with the reported group; `upliftAdsInit.network` is `metica` for `.metica`, otherwise `applovin`.
  `setDebugOverride` has no effect.
- Without the `setAssignmentMode(.clientManaged)` call, `reportClientAssignment` is logged as an error and ignored.
  The library never chooses a group in this mode.
- The next launch starts in automatic mode with nothing reported; call `setAssignmentMode` and `reportClientAssignment` again.

Example with both routes (`useMetica` comes from the game's own split; `meticaAppId`, `meticaApiKey`, `maxSdkKey` and `myMaxUserId` are the game's own values):

```swift
import ABAssignmentKit
import AppLovinSDK
@preconcurrency import MeticaSDK

@MainActor
func startAds(useMetica: Bool) async {
    if useMetica {
        await startMetica()
    } else {
        await startMax()
    }
}

@MainActor
func startMetica() async {
    let config = MeticaInitConfig(apiKey: meticaApiKey, appId: meticaAppId, userId: nil)   // no user id: the Metica SDK generates one
    let mediation = MeticaMediationInfo(mediationType: .max, key: maxSdkKey)

    // The generated id is known only after init, so report the group now and the id later.
    ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil)
    ABAssignment.reportAdsInit(.started)
    let response = await withCheckedContinuation { continuation in
        MeticaSdk.initialize(
            initConfig: config,
            mediationInfo: mediation,
            callback: MeticaInitContinuation(continuation: continuation)
        )
    }
    if !response.userId.isEmpty {
        ABAssignment.reportClientAssignment(group: .metica, providerUserId: response.userId)
    }
    ABAssignment.reportAdsInit(
        .succeeded,
        meticaInternalGroup: response.smartFloors?.userGroup.rawValue,
        forcedHoldout: response.smartFloors?.isForcedHoldout
    )
}

@MainActor
func startMax() async {
    ALSdk.shared().settings.userIdentifier = myMaxUserId
    ABAssignment.reportClientAssignment(group: .baseline, providerUserId: myMaxUserId)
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

struct MeticaInitContinuation: MeticaInitCallback {
    let continuation: CheckedContinuation<MeticaInitResponse, Never>

    func onInit(initResponse: MeticaInitResponse) {
        continuation.resume(returning: initResponse)
    }
}
```

`MeticaSdk.initialize` does not throw and has no failure callback; when init fails it calls back with a forced holdout, which is reported as `.succeeded` with `forced_holdout = true`.
`@preconcurrency import MeticaSDK` is needed in Swift 6 language mode: Metica SDK 2.6.0 is built in Swift 5 mode and its types are not marked `Sendable`, so without it the continuation does not compile.
In Swift 5 language mode a plain `import MeticaSDK` is enough.

### Delivery to Metica

The request has the format of a Metica SDK custom event, so the events are stored like the SDK's custom events, with no backend change.
It carries only the fields the uplift analysis needs:

- `POST https://api-global-gateway.prod-eu.metica.com/ingest/v1/events?appId=<appId>&userId=<userId>&platform=ios`, headers `Content-Type: application/json` and `X-API-KEY: <apiKey>`.
- Body `{"events":[...]}`, at most 10 events per request.
  The body is byte for byte the one the Unity library builds for the same events.
- Ingestion answers `202` before it validates the body, so the library applies the SDK's rules before queueing: event name camelCase letters only, flat payload of at most 100 keys, no nested objects or arrays, finite numbers.
  Strings longer than 200 characters are cut to 200, ending in `...[truncated]`; `custom_user_ids` instead leaves out the pairs that do not fit whole.
  An event that breaks a rule is logged as an error and not sent.
- One request at a time, oldest events first.
  An event leaves the persisted queue (`metica_assignment_queue_v1`, at most 100 events, oldest dropped first) only when ingestion answers 2xx, or a 4xx other than 408 and 429; a 401/403 (wrong key) or other 4xx is logged as an error and the batch is dropped, as the SDK does.
  Network errors, timeouts (20 s), 408, 429 and 5xx keep the batch (logged at Info) and retry after `2^n` seconds with 50 to 100 % jitter, at most 5 minutes.
  Retries run from the timer, so only while the app is active.
  The queue is also sent when the app is about to become inactive (it goes to the background or loses focus).
- If the app is killed while a request is in flight, the batch is sent again on the next start with the same `eventId`s.
- If reading the stored queue fails at session start, it is left as it is for a later session; that session's events are sent but not stored, as in Unity.
  `UserDefaults` reads do not fail, so on iOS this only applies to a store that can throw (the tests use one).
- Metica production only: after two sends in a row without an HTTP answer, or one timeout, requests move to `https://relay.prod-eu.metica.com`, as in the SDK.
  A 5xx from the relay counts as no answer.
  A custom domain has no relay (see below).
- Events logged before `initialize` wait in the queue.
  Events are sent from devices and simulators.
  Debug builds log each request at Info level with the host, the number of events and their names; never the URL query, the body or the key, because the query and body carry the user id and custom ids.

#### Custom domain (dedicated clusters)

If your Metica setup runs on a dedicated cluster under your own domain, give the library the same domain you give the Metica SDK:

```swift
let options = try ABAssignment.Options(appId: meticaAppId, apiKey: meticaApiKey, customDomain: "metica.example.com")
ABAssignment.initialize(options)
```

- The value is a host, optionally with a scheme and a port: `metica.example.com`, `https://metica.example.com`, `metica.example.com:8443`.
  Without a scheme, `https` is used.
  Requests then go to `https://metica.example.com/ingest/v1/events?...`.
- The rules are the Metica SDK's: surrounding whitespace and a trailing `/` or `.` are removed and the value is lowercased.
  A path, query, fragment, credentials, whitespace inside, non-ASCII characters, `_` in the host, a scheme other than `https`/`http`, or a port outside 1 to 65535 make it invalid.
- Empty or whitespace only means Metica production, as does the initializer without `customDomain`.
- An invalid value makes the `Options` initializer throw an `ABAssignment.CustomDomainError` whose `description` names the broken rule and the value (never the API key), for example `customDomain must not contain a path, was '/metica': 'https://metica.example.com/metica'`.
  `initialize` is then never reached: nothing is sent and the library stays uninitialised, so you can fix the value and call `initialize`; events logged in the meantime stay queued.
  This is deliberately unlike the Metica SDK, which logs and falls back to Metica production: a cluster on its own domain must not have its events go to Metica production because of a typo.
- With a custom domain there is no relay host; failed sends retry against the same domain.
- `http` works only if App Transport Security allows cleartext traffic to that host, and the library logs a warning.

#### What is sent

Each event has exactly these fields, and nothing else:

| Field | Value |
|---|---|
| `eventType` | The event name |
| `eventId` | Lowercase UUID v4, the same on every retry |
| `appId` | The Metica app id from `ABAssignment.Options` |
| `eventTime` | Unix epoch milliseconds when the event was logged |
| `userId` | `ABAssignment.userId`, a random id generated on first launch |
| `platform` | `ios` |
| `appVersion` | The app's `CFBundleShortVersionString` (not `CFBundleVersion`, the build number); left out when unknown |
| `customPayload` | The event's fields from the table above, plus `consent_status` |

`appVersion` is read once at session start from the main bundle and stored with each queued event (`app_version` in `metica_assignment_queue_v1`), so an event keeps the version of the build that logged it, even when a later build sends it.
It is left out when the key is missing or empty, and cut at 200 UTF-16 code units like a payload string.
The Metica SDK sends the same field on its own events, so its events can be split by build too.
Listeners added with `addEventListener(_:)` do not get it.

No library or SDK version, no build number, no device fields (model, manufacturer, OS version or build, phone/tablet, memory, locale, time zone, country) and no advertising or vendor id (IDFA, IDFV).
Their columns stay null.

### Forwarding to your own analytics

`ABAssignment.addEventListener(_:)` is optional.
Each listener receives the event name and a copy of the payload as `[String: ABAssignment.EventValue]` (with `consent_status`) when the event is logged, on the main actor.
It returns an `ABAssignment.EventListenerToken`; pass it to `removeEventListener(_:)` to stop.
It is additive: the event is already queued for Metica before listeners run, and a listener cannot throw, so it cannot affect Metica delivery or other listeners.
`EventValue.anyValue` gives a `String`, `Bool`, `Int64` or `Double` for analytics SDKs that take `[String: Any]`.

`SetEventSink` and `IAssignmentEventSink`, the obsolete Unity 0.1.0 shims, are not ported.

Every `upliftAssignment` row on its own falls into exactly one of these classes:

| Class | Condition |
|---|---|
| assigned from a value received this session | `config_source = 'remote_this_session'` |
| assigned from a value cached in an earlier session | `config_source = 'cached_remote'` |
| unassigned: no Firebase config yet when the group was needed | `config_source = 'unassigned_waiting'` (`group = 'unassigned'`, `error` set) |
| unassigned: deciding failed | `config_source = 'unassigned_error'` (`group = 'unassigned'`, `error` set) |
| reported by the game (client-managed mode) | `config_source = 'client_managed'` (`assignment_user_id` set; `provider_user_id` once known) |

## Consent status

`setConsentStatus(_:)` records the player's answer to the game's own GDPR prompt (not the TCF/UMP ad consent string).
The library does not gate anything on it: events are always sent and the group is decided as usual.
It only adds `consent_status` to every event, with the value when the event is sent, so the backend can apply consent.

- Default `.unknown` until the game sets a status; it is never assumed given.
- Persisted (`metica_assignment_consent_v1`), so it carries over to later sessions.
  Setting `.unknown` clears it.
- An event queued before the status changed carries the new status when it is sent to Metica.
  Event listeners get the status at the time the event is logged.

## Threading

`initialize`, `addEventListener`, `removeEventListener`, `setConsentStatus`, `addCustomUserId`, `reportCustomId`, `setAssignmentMode`, `reportClientAssignment`, `reportRemoteConfig`, `reportAdsInit`, `setDebugOverride`, `current` and `userId` are `@MainActor`.
The compiler rejects a call from another thread, so there is no runtime thread check (the Unity library checks at runtime, logs an error and ignores the call).
`tagPlacement`, `currentIfDecided` and `validateConfig` are `nonisolated` and safe from any thread, including ad revenue callbacks.
`currentIfDecided` returns the assignment only if it is already decided, and never decides it.
`tagPlacement` on the main thread decides the group if needed; on another thread before the group is decided it logs an error and returns `unassigned|<placement>`, as in Unity.

## Persistence (UserDefaults)

`UserDefaults.standard`, with the same keys as the Unity library's PlayerPrefs:
`metica_assignment_user_id_v1`, `metica_assignment_config_v1` (last valid remote value), `metica_assignment_v1` (first session per experiment, last 8), `metica_assignment_daily_v1`, `metica_assignment_queue_v1` (unsent events, each with its `userId` and payload, game-supplied ids included), `metica_assignment_custom_ids_v1` (`addCustomUserId` pairs), `metica_assignment_debug_v1`, `metica_assignment_consent_v1` (`granted` / `denied`; absent = unknown).

## Test vectors

| experiment_id | user_id | bucket |
|---|---|---|
| `studio_mygame-20261016-50` | `user-0` | 465 |
| `studio_mygame-20261016-50` | `user-1` | 253 |
| `studio_mygame-20261016-50` | `user-2` | 2694 |
| `studio_mygame-20261016-50` | `6c0f2b0e9d6a4f7f8a0c1d2e3f405162` | 4221 |
| `studio_mygame-20261016-12.5` | `user-0` | 5302 |
| `studio_mygame-20261016-12.5` | `user-1` | 4056 |
| `studio_mygame-20261016-12.5` | `6c0f2b0e9d6a4f7f8a0c1d2e3f405162` | 7512 |
| `studio_mygame-20261016-90` | `user-0` | 6572 |
| `studio_mygame-20261016-90` | `user-2` | 9362 |
| `studio_mygame-20261016-90` | `6c0f2b0e9d6a4f7f8a0c1d2e3f405162` | 4386 |

The percentage is the last `-` segment of `experiment_id`.
With `bucketing_experiment_id` set, the bucket is the one in this table for that id.

## Tests

The tests are in `Tests/ABAssignmentKitTests` and use Swift Testing.
Run them on an iOS simulator:

```bash
scripts/test.sh
```

The script runs `xcodebuild test -scheme ab-assignment-ios` on the newest iPhone simulator installed; pass a simulator id to choose another one.
The tests need an iOS 17 or newer simulator, because the test libraries of Xcode 27 do not run on older ones; the library itself deploys to iOS 15.0.
Most tests use an in-memory store, a fake clock and a fake transport, so they are deterministic.
The platform tests use their own `UserDefaults` suite and a stubbed `URLSession`, so no test touches `UserDefaults.standard` or the network.

Parity fixture: `Tests/ABAssignmentKitTests/Fixtures/parity-fixture.json` is one JSON file of inputs and the outputs the Unity C# code produced for them (bucketing, groups, config validation, placement tags, encodings, custom domains, backoff, and scripted engine sessions with their events, request URLs and bodies).
It is generated by Unity in batch mode from the Unity library's code, never by hand; the generator, its inputs and `generate.sh` are in `ParityFixture/`.
The Swift tests replay every case and expect Unity's output, so a player gets the same group, events and request bodies on both platforms.

## Remote Config parameter `metica_assignment`

One parameter, value type **JSON**, in the Remote Config parameter group "Metica".
JSON Schema: [`metica_assignment.schema.json`](https://github.com/meticalabs/ab-assignment-unity/blob/main/Packages/com.abassignment.unity/Tools~/firebase/metica_assignment.schema.json) in the Unity repository.

```json
{
  "experiment_id": "studio_mygame-20261016-50",
  "metica_percentage": 50,
  "enabled": true
}
```

| Field | Type | Rules |
|---|---|---|
| `experiment_id` | string, required | Format `<studio>_<game>-<datestamp>-<metica_percentage>`, e.g. `studio_mygame-20261016-50` at 50 %. Pattern `^[a-z0-9._]{1,64}-([0-9]{8})-(100\|[1-9]?[0-9](?:\.[0-9]?[1-9])?)\z` (at most 79 characters; `\z` means a trailing newline is rejected). The game segment is `<studio>_<game>`, lower case, with no `-` (the pattern also accepts `.`, so package-id style segments stay valid). The datestamp is a real UTC calendar date `YYYYMMDD`. The percentage segment is in canonical form: no leading zeros, no trailing decimal zeros, at most two decimals (`50`, `12.5`, `0.05`, `100`; not `050`, `50.0`, `12.50`). **The percentage segment must equal `metica_percentage`** (compared in basis points). The id is also the hash salt, unless `bucketing_experiment_id` is set. |
| `metica_percentage` | number, required | Share of devices assigned to the Metica group under this `experiment_id`, 0 to 100, at most two decimals. Because it is part of the id, changing it means publishing a new `experiment_id`. |
| `bucketing_experiment_id` | string, optional | The hash salt instead of `experiment_id`: the id of an earlier experiment whose buckets this one keeps. Same format rules as `experiment_id`; its percentage segment is not compared with `metica_percentage`. Leave it out to draw every device again. A chain of percentage changes keeps the id of the first experiment. Builds that do not read the field (Unity library 2.3.0 and earlier, or an Android or iOS build from before 1.0.0) ignore it and draw every device again under the new `experiment_id`. |
| `enabled` | bool, required | Kill switch. `false`: no device routes ads to Metica, from the session in which the value arrives (if it arrives before the group is needed) or else from the next session. The assigned group and the labels do not change. It may change under the same `experiment_id`. |

There is no schema version and no config version.

**What the client does with a value**
- A value that breaks any rule (bad JSON, a required field missing or of the wrong type, an id that does not match the pattern, a percentage segment that does not equal `metica_percentage`) is ignored.
  The device keeps its cached config (or stays unassigned if it has none).
- Unknown extra fields are allowed and ignored.
- A valid value is cached.
  It decides this session's group if the group has not been needed yet; otherwise it applies from the next session.
  Never mid-session.

**Compatibility rules**
- Only additive changes are allowed in `metica_assignment`: new optional fields, each with a default that keeps the current behaviour.
  No field is removed, renamed, or given a new meaning or type.
- A breaking change is published under a new parameter name (`metica_assignment_v2`) next to the old one.
  Both stay published while older builds matter.
- If the parameter is missing, the client uses its cached remote config or, if it has none, stays unassigned.
  This is not an error.
- Do **not** register `metica_assignment` as a Firebase in-app default.
  If it were registered, Firebase would return it after a fetch in which the parameter is missing, and it would look like a remote value.

**No baked default.** The app ships no config.
A device is assigned only from a Firebase value: in the session it arrives (if before the group is needed) or from the next session.
Until then it is unassigned and runs the game's own ad code.
