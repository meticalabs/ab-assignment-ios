# Changelog

## [1.0.0] - 2026-12-16

First public release: a Swift port of AB Assignment for Unity, with behaviour parity with ab-assignment-unity 2.4.0 (the
changes since Unity 2.3.0 are listed below). Same Firebase parameter, bucketing, decision rules, events, delivery,
retries, host fallback, custom domain rules and stored keys. Checked against a parity fixture generated from the Unity
C# code at commit 816b846, the head of ab-assignment-unity PR #10 (follow-ups for 2.4.0 on top of PR #8 and PR #9)
(`ParityFixture/`).

Install with Swift Package Manager: `.package(url: "https://github.com/meticalabs/ab-assignment-ios", exact: "1.0.0")`,
product `ABAssignmentKit`. Requires iOS 15.0 or later.

- Every event carries the app version (`CFBundleShortVersionString`) in the top-level `appVersion` field, as in
  Unity 2.3.0.
- `PrivacyInfo.xcprivacy` declares the collected user id: linked to the user, not used for tracking, purpose Analytics.

Fixes ported from [ab-assignment-unity PR #9](https://github.com/meticalabs/ab-assignment-unity/pull/9) (merged; part
of Unity 2.4.0), with the same log texts:

- The library's log lines do not contain the generated user id, the provider user id or ids the game passes, in any
  build. `DEBUG` builds log each request with its host, the number of events and their names.
- `custom_user_ids` never cuts an id: pairs that do not fit in 200 characters are left out whole, with one error per
  source.
- If reading the stored event queue throws at session start, the session does not write the queue, so the stored
  events are kept for a later session. This session's events are still sent.

Differences that come from the platform (details in the README, [Unity API mapping](README.md#unity-api-mapping)):

- The session starts at the first call to the library (Unity: before the first scene loads).
- A main-queue timer every 250 ms, running only while the app is active, replaces Unity's per-frame `Update`. A session
  can start in a background launch; its timer and the 10 s fetch window wait until the app is active, so opening the
  app later does not send an immediate fetch timeout. A Unity player starts only in the foreground, and the Android
  library also starts the window at the first foreground.
- The debug override and the per-request log line work in `DEBUG` builds (Unity: the Editor and development builds).
- Main-thread APIs are `@MainActor`, so a call from another thread does not compile (Unity checks at runtime).
- The obsolete `SetEventSink` / `IAssignmentEventSink` API is not ported.

Keep each device's bucket across a percentage change (ramp), as in ab-assignment-unity
[PR #8](https://github.com/meticalabs/ab-assignment-unity/pull/8) (Unity 2.4.0):

- The optional `bucketing_experiment_id` field of `metica_assignment` salts the bucket in place of `experiment_id`, so
  a new `experiment_id` with a new percentage keeps every device's bucket and only devices between the old and the new
  share change group. Absent means the salt is `experiment_id`. A value whose field is not a string or does not follow
  the `experiment_id` format is rejected, with the same error texts as Unity.
- `upliftAssignment` carries `bucketing_experiment_id` (string) and `bucket` (integer, 0 to 9999) after
  `metica_percentage`, for assigned sessions that are not client-managed.
- Unity 2.3.0 and earlier ignore the field and split every device again under the new `experiment_id`.

Parity follow-ups, the same in Unity 2.4.0
([PR #10](https://github.com/meticalabs/ab-assignment-unity/pull/10)) and the Android library 1.0.0:

- A stored event with a number nested in an object or array, or a number outside the double range, is dropped with a
  warning and removed from storage at once. Before, an out-of-range number made the stored queue fail to load on every
  start. Only edited or damaged storage has such an event.
- JSON keys that differ only in lone surrogates are different keys, as in Unity. Before, both became U+FFFD and the
  config was rejected as having a duplicate key.
- A custom domain whose labels all have at most 63 characters is not limited to 256 characters, as in Unity; that limit
  applies only to hosts with a longer label. As in Unity, a domain of 65,520 characters or more, counting `https://`, is
  rejected.
- The error for a malformed id names the format `<studio>_<game>-<YYYYMMDD>-<metica_percentage>`, as the Firebase tool
  does.
- The fixture also records unusual hosts, percentages with more than 28 digits, `\u` escapes padded with NUL, keys with
  lone surrogates, out-of-range numbers and a 70,000-character custom id.
