# Parity fixture

[`parity-fixture.json`](../Tests/ABAssignmentKitTests/Fixtures/parity-fixture.json) is the behaviour of the Unity package `com.abassignment.unity`, recorded by real Unity, for the iOS port to replay in its tests.
The Unity C# package is the source of truth: a player must get the same group and send the same events on every platform.
The iOS port loads this file as a test resource. The Android port replays a byte copy of it (ab-assignment-android `spec/ios-parity-fixture.json`) and also has its own golden vectors (`spec/golden-vectors`), generated from the same Unity code on the Unity editor's Mono.
The fixture and the Android vectors both come from Unity commit 816b846, the head of ab-assignment-unity PR #10. That commit stays on Unity's `main` because #10 is merged with a merge commit.
Nothing in it is written by hand: every output value comes from the package code running in Unity.

## Files

| Path | What it is |
|---|---|
| `inputs/vectors.json` | Hand-authored inputs of the pure-function sections. |
| `inputs/scenarios.json` | Hand-authored engine sessions in the scenario language below. |
| `../Tests/ABAssignmentKitTests/Fixtures/parity-fixture.json` | Generated: every input echoed next to what Unity returned. Never edit it. It lives in the test target because Swift Package Manager only bundles resources from inside a target folder. |
| `generate.sh` | Regenerates `parity-fixture.json` with Unity in batch mode. |
| `Generator/` | The C# editor code that drives the package. It calls the package's own code for every output and implements no rule itself. |
| `.unity-project/` | Throwaway Unity project, recreated on every run, git-ignored. |

## Regenerating

```sh
ParityFixture/generate.sh ~/Metica/coding/ab-assignment-unity
```

A run takes about 7 seconds once Unity has the Newtonsoft package in its global cache.
The Unity editor defaults to `/Applications/Unity/Hub/Editor/6000.6.3f1/Unity.app/Contents/MacOS/Unity`; set `UNITY_EDITOR` to use another one.
A Unity licence must be active on the machine.

The script fails when the editor is missing, when the checkout has uncommitted changes under `Packages/com.abassignment.unity/Runtime`, when Unity fails, or when no output was written.
It copies the package from the checkout's `HEAD` commit with `git archive` into `.unity-project/PackageSource/`, removes the package's `Tests/` folder, and references that copy with a `file:` dependency.
The copy is needed because Unity refuses two assemblies with the same name, even when one of them is never compiled.
The generator assembly is named `AB.Assignment.Tests.Editor` because the package's `Runtime/AssemblyInfo.cs` makes its internals visible only to an assembly with that name.
Unity receives the input folder, output path, package folder and commit through the environment variables `PARITY_INPUT_DIR`, `PARITY_OUTPUT`, `PARITY_PACKAGE_DIR` and `PARITY_PACKAGE_COMMIT`.

The output is deterministic: two runs on the same commit give a byte-identical file.
The generator runs every scenario twice and fails if the two results differ, so an output that depends on a random value cannot slip in.
It also fails if a string in the output holds a lone UTF-16 surrogate, if a random-looking id is left without a placeholder, or if a scenario step names an unknown op or field.
The file is UTF-8 without BOM, pretty-printed with two spaces, LF line endings, keys in a fixed order.

## Header

| Key | Value |
|---|---|
| `format_version` | `1`. |
| `unity_package_version` | `version` from the package's `package.json`. |
| `unity_package_commit` | `git rev-parse HEAD` of the checkout. |
| `unity_editor_version` | `Application.unityVersion`. |
| `newtonsoft_json_version` | The resolved `com.unity.nuget.newtonsoft-json` package, which writes the request bodies. |

## Input string notation

Every string in the input files may be written as an array of parts instead, to keep long strings short.
A part is a plain string, or `{"repeat": "<text>", "count": <n>}` for `<text>` repeated `n` times.
The output always holds the expanded string, so a replayer never needs this notation.

## Vector sections

Each section is an array of objects.
Every object carries its inputs and the Unity result.

| Section | Package code | Object |
|---|---|---|
| `bucketing` | `Bucketing.Bucket` | `experiment_id` (the salt, which is a value's `bucketing_experiment_id` when it sets one), `user_id`, `bucket`. The first 10 entries are the package README test vectors. |
| `group_for` | `Bucketing.GroupFor` | `bucket`, `basis_points`, `group` (`metica` or `baseline`). |
| `config` | `AssignmentConfig.TryParse` (also `ABAssignment.IsValidConfig`) | `raw` (null allowed), `valid`, then `experiment_id`, `bucketing_experiment_id` (`experiment_id` when the value has none), `metica_percentage_basis_points`, `enabled` when valid, else `error` with the exact text. Absent values are null. |
| `tag_placement` | `ABAssignment.TagPlacement` on an engine decided to `label` | `label`, `placement` (null allowed), `result`. |
| `custom_ids_encoding` | `AssignmentEngine.EncodeCustomIds` | `pairs` (`[source, id]` in insertion order), `encoded` (at most 200 characters of whole pairs), `omitted_sources` (sources of the pairs left out, in encoding order). |
| `query_encoding` | `MeticaIngestEventSender.Encode` | `input` (null allowed), `encoded`. |
| `cap` | `EventValidation.Cap` | `input`, `input_utf16_length`, `output` (null when it holds a lone surrogate), `output_utf16` (array of UTF-16 code units), `output_utf8_hex` (lowercase hex of .NET `Encoding.UTF8.GetBytes`, where a lone surrogate becomes `efbfbd`). |
| `id_check` | `ABAssignment.ReportCustomId(input)` on a fresh engine | `input`, `input_utf16_length`, `accepted` (an `upliftCustomIdMapping` event was queued), `error_log` (first error line or null). |
| `event_type` | `EventValidation.TryValidate(name, empty payload, 0)` | `name` (null allowed), `valid`, `error`. |
| `custom_domain` | `CustomDomainValidator.Normalize`, or `ResolveBaseUrl` with `default_base_url` | `function` (`normalize` or `resolve_base_url`), `raw`, `result`, `error` (the `ArgumentException` message, which `Initialize` throws). |
| `backoff` | `MeticaIngestEventSender.BackoffMs` | `failed_sends`, `jitter`, `ms`. |
| `permanent_failure` | `MeticaIngestEventSender.IsPermanentFailure` | `status`, `permanent`. |
| `json_roundtrip` | `Json.TryParse`, then `Json.Write` | `text`, `ok`, `written` (null when not ok), `error` (null when ok). |
| `request_body` | `MeticaIngestEventSender.BuildBody` for one event | See below. |

`request_body` objects hold `name`, `event_id`, `event_time_ms`, `user_id`, `app_id`, `platform`, `app_version`, `consent_status` and `fields`.
`app_version` is the event's app version; null leaves `appVersion` out of the body.
The input file gives one `app_version` for the section, and a payload may override it with its own.
`fields` is the payload in insertion order: `{"key", "type", "value"}` with `type` one of `string`, `bool`, `long`, `double`, `null`.
For `long` and `double` the value is given as text and parsed with .NET `long.Parse` and `double.Parse`, so its exact value does not depend on a JSON reader.
`body` is `BuildBody` on the payload as given.
`stored_queue` is what `EventQueue` persists after `Enqueue` (written by the package's own `Json.Write`).
`body_after_queue` is `BuildBody` on the event read back from that queue, which is what is really sent.

`tag_placement` decides `metica` with `{"experiment_id":"g-20261016-100","metica_percentage":100,"enabled":true}`, `baseline` with the same at 0, and `unassigned` with no value; the user id is `user-0`.

## Scenarios

`scenarios` is an array of engine sessions.
Each one runs against a fresh engine over a fake store, a fake clock and a fake transport, and records everything observable after every step.

### Scenario object

| Key | Meaning |
|---|---|
| `name` | Unique name. |
| `description` | What the scenario shows. |
| `requires_debug_build` | `true` when the scenario stores or sets the debug override. Unity generates with `UNITY_EDITOR` defined, so the override is active; replay these only in a debug build. |
| `platform` | `"android"`, `"ios"` or null; passed to the engine. Null means events are logged and discarded instead of sent. |
| `app_version` | The app version the first process reads (Unity `Application.version`, iOS `CFBundleShortVersionString`, Android `versionName`), or null. Null or empty means unknown, so `appVersion` is left out of the events. |
| `start_utc` | Initial UTC wall clock, `yyyy-MM-ddTHH:mm:ssZ`. The monotonic clock starts at 0. |
| `initial_store` | Key to string value, written to the store before the first engine starts. |
| `initial_fail_key` | A store key whose read throws, or null. See storage failure below. |
| `auto_respond` | An HTTP status every request is answered with, or null to leave requests pending until a `respond` step. |
| `steps` | The recorded steps, in order. |
| `final_store` | The whole store after the last step, keys in ordinal order. |

The input file may leave out `platform` (default `"android"`), `app_version` (default `"1.0.36"`), `start_utc` (default `2026-10-16T10:00:00Z`), `initial_store` (empty), `initial_fail_key` (null), `auto_respond` (default `202`) and `requires_debug_build` (false).
The output always states every value.

### Fakes

The store is a dictionary of strings.
When `initial_fail_key` is set, reading that key throws a .NET `InvalidOperationException` with the message `storage failure`; writes and deletes always work.
The clock has a UTC wall clock and a monotonic millisecond counter; only `advance` moves them, both by the same amount.
The transport records each POST (URL, API key, body).
With `auto_respond` set it answers synchronously, inside the post call, before the call returns, which makes the sender send the next batch at once.
Otherwise the request stays pending; pending requests are answered oldest first by `respond`.
Backoff jitter is fixed at 1.0.

A process is the package's `ABAssignment.ResetForTests(store, clock, transport, platform, appVersion)`, followed by recording the current thread as the main thread, as the player does before the first scene loads.
The generator then subscribes its own recorder to `EventLogged` (it is always the first listener).
The session itself starts at the first call that starts it in the Unity code (for example `user_id`, `current`, `report_remote_config`, a valid `initialize`), not at process start.
`fetch_latency_ms` and the 10 s fetch timeout count from that moment.
The iOS and Android ports start the 10 s window again at the first `resume` (a Unity session always starts in the foreground); every scenario calls `resume` only after the fetch is reported or at the moment the session starts, so the recorded results hold for them too.

### Step record

Each entry of `steps` is:

| Key | Meaning |
|---|---|
| `step` | The op as run: `op` plus its fields, strings expanded, repeats unrolled. |
| `result` | What the op returned (see the op table), else null. |
| `events` | Events delivered to listeners during the step, in order: `name`, `payload`, `extra_listeners`. |
| `requests` | Requests the transport received during the step, in order: `url`, `api_key`, `body` (exact text). |
| `logs` | Warning and error lines during the step, in order: `level` (`warning` or `error`), `text`, `exception`. |

`payload` is the listener copy, consent status included, with each value typed: `{"type": "string" | "bool" | "long" | "double" | "null", "value": ...}`.
The key order of the listener payload is the Unity insertion order, but only the request body key order is part of the contract.
`extra_listeners` lists the ids of the listeners added with `add_listener` that also received the event, in call order.
Info lines are left out of `logs`, because they are diagnostic text only.
When a log line embeds a .NET exception, `text` is the line up to the exception, and `exception` is the first line of the exception's `ToString()` (for example `System.InvalidOperationException: storage failure`), without the stack trace; otherwise `exception` is null.
A port should match `text` exactly and may describe its own error in place of `exception`.

### Ops

Fields not given are null.

| Op | Fields | Calls | `result` |
|---|---|---|---|
| `initialize` | `app_id`, `api_key`, `custom_domain` | `ABAssignment.Initialize(new ABAssignmentOptions(app_id, api_key) { CustomDomain = custom_domain })` | `{"threw": null}` or `{"threw": "<ArgumentException message>"}` |
| `user_id` | | `ABAssignment.UserId` | string or null |
| `current` | | `ABAssignment.Current` | assignment object or null |
| `try_get_current` | | `ABAssignment.TryGetCurrent` | `{"found": bool, "current": assignment object or null}` |
| `tag_placement` | `placement` | `ABAssignment.TagPlacement(placement)` | string |
| `set_consent_status` | `status`: `unknown`, `granted`, `denied` | `ABAssignment.SetConsentStatus` | null |
| `add_custom_user_id` | `source`, `id` | `ABAssignment.AddCustomUserId(source, id)` | null |
| `report_custom_id` | `custom_id`, `source` | `ABAssignment.ReportCustomId(custom_id, source)` | null |
| `set_assignment_mode` | `mode`: `automatic`, `client_managed` | `ABAssignment.SetAssignmentMode` | null |
| `report_client_assignment` | `group`: `metica`, `baseline`, `unassigned`; `provider_user_id`; `experiment_id` | `ABAssignment.ReportClientAssignment` | null |
| `report_remote_config` | `status`: `success`, `fetch_failed`, `activation_failed`; `value`; `error` | `ABAssignment.ReportRemoteConfig(status, value, error)` | null |
| `report_ads_init` | `stage`: `started`, `succeeded`, `failed`, `skipped_low_memory`; `error`; `metica_internal_group`; `forced_holdout` (bool or null) | `ABAssignment.ReportAdsInit` | null |
| `set_debug_override` | `group`: label or null | `ABAssignment.SetDebugOverride` | null |
| `is_valid_config` | `json` | `ABAssignment.IsValidConfig(json, out error)` | `{"valid": bool, "error": string or null}` |
| `add_listener` | `id` | subscribes a new listener named `id` to `EventLogged` | null |
| `remove_listener` | `id` | unsubscribes that listener; an unknown id unsubscribes a listener that was never added | null |
| `advance` | `ms` | moves the UTC clock and the monotonic clock by `ms` | null |
| `tick` | | `ABAssignment.Tick()`, the per-frame driver hook | null |
| `pause` | | `ABAssignment.OnApplicationPaused()` | null |
| `resume` | | `ABAssignment.OnApplicationResumed()` | null |
| `flush` | | `ABAssignment.FlushEvents()` | null |
| `respond` | exactly one of `status` (HTTP status), `timeout: true`, `error` (network error text) | completes the oldest pending request | null |
| `set_auto_respond` | `status` or null | changes `auto_respond` from now on | null |
| `set_app_version` | `version` (string or null) | changes the app version that the next process reads, as an app update does; the running process keeps the one it read | null |
| `relaunch` | | process death and the next cold start: a new process over the same store and clock, reading the current app version; pending requests are dropped and never answered; added listeners are gone | null |
| `snapshot_store` | | reads the store | the whole store, keys in ordinal order |
| `off_main_thread` | `step`: one op object | runs the inner op on a new thread and joins it; `advance`, `respond`, `set_auto_respond`, `set_app_version`, `relaunch`, `snapshot_store` and `off_main_thread` are not allowed inside | the inner op's result |

The assignment object holds every public `AssignmentResult` field: `group`, `label`, `run_metica`, `enabled`, `experiment_id`, `metica_percentage_basis_points`, `bucket`, `user_id`, `session_id`, `config_source`, `is_new_assignment`.

In the input file only, `{"op": "repeat", "count": n, "steps": [...]}` repeats its steps `n` times, with `{i}` in any string replaced by 1 to `n`.
The output holds the unrolled steps.

### Placeholders

Values the package draws at random are replaced with stable placeholders, numbered per scenario in order of first appearance, everywhere they occur (results, payloads, URLs, bodies, store values):

| Placeholder | Random value |
|---|---|
| `<user-N>` | A generated user id (`Guid.ToString("N")`), seen when the package writes `metica_assignment_user_id_v1`. |
| `<session-N>` | A session id (`Guid.ToString("N")`), one per process that started a session. |
| `<event-N>` | An event id (`Guid.ToString("D")`), in the order the events were stored in the queue, or first sent when the queue is not stored. |

Values given in the input, such as a seeded user id or a stored event id, are never replaced.
A replayer maps each placeholder to the first real value it meets in the same position and then requires every later occurrence to be the same value, and different placeholders to be different values.
Scenarios that check buckets and groups seed the user id in `initial_store`, so no random value reaches a bucket.

### Replaying

1. Start from an empty fake store with `initial_store` written to it and reads of `initial_fail_key` failing.
2. Start the clock at `start_utc` with the monotonic counter at 0, and the transport with `auto_respond`.
3. Start a process (the port's equivalent of `ResetForTests` with this store, clock, transport, `platform` and `app_version`, jitter 1.0) and subscribe a recording listener.
4. Run each step, then compare `result`, `events`, `requests` and `logs`, resolving placeholders as above.
5. After the last step, compare the store with `final_store`.

A port whose API is bound to the main thread at compile time (for example Swift `@MainActor`) cannot make most `off_main_thread` calls; it replays the inner ops it can call from another thread (on iOS `tagPlacement`, `currentIfDecided` and `validateConfig`) and skips the others, saying so in its test.

## Parity traps this fixture pins down

These are results that surprised a reader of the C# code; a port must reproduce them.

- `metica_percentage` goes through .NET `decimal`, which keeps at most 28 to 29 significant digits: `1e-29`, `1e-400` and `50.00000000000000000000000000001` are accepted (rounded to 0 and 50), while `1e-28` and `50.0000000000000000000000001` have more than two decimals; `1E28` is "not between 0 and 100" but `1E29` is "out of range".
- The checks run in a fixed order: types and the percentage first, then `enabled`, then the experiment id pattern, then the id against the percentage, then `bucketing_experiment_id`.
- `bucketing_experiment_id` follows the experiment id rules except that its percentage segment is not compared with `metica_percentage`; its errors name `bucketing_experiment_id` in place of `experiment_id` (`bucketing_experiment_id "..." does not match ...`, `bucketing_experiment_id datestamp "..." is not a real calendar date`).
- .NET whitespace (`IsNullOrWhiteSpace`, `Trim`) includes U+0085, U+00A0, U+1680, U+2000 to U+200A, U+2028, U+2029, U+202F, U+205F and U+3000, but not U+200B, U+180E, U+2060 or U+FEFF.
- `EncodeCustomIds` sorts sources by UTF-16 code unit, so an emoji source sorts before U+E000 and U+FFFF; Unicode scalar order would differ.
- `Uri.EscapeDataString` (custom ids) leaves `~` alone and escapes `*`, `!`, `'`, `(` and `)`; the query `Encode` escapes `~` and leaves `*`.
- `Cap` cuts at UTF-16 code unit 186 and can split a surrogate pair; the lone half becomes `EF BF BD` on the wire.
- Error texts are cut to 256 UTF-16 units first and then capped to 200 with `...[truncated]` when queued.
- Two different JSON writers are in play: the store uses the package's `Json.Write` (`\u0008`, `\u000c`, U+2028 raw), the request body uses Newtonsoft (`\b`, `\f`, `\u0085`, ` `, ` ` escaped).
- Doubles are written with .NET round-trip formatting: `50.0`, `1E+21`, `1E-07`, `1E+15`, and negative zero is written as `0.0`.
- `CustomDomainValidator` relies on Mono's `System.Uri`: for example `.api.customer.com`, `api..customer.com` and `api.customer.com:65536` fail as "not a valid host", and `api.customer.com:00080` becomes port 80.
- An invalid custom domain throws even after a successful `Initialize`, because it is validated before the "already initialised" check.
- A storage failure puts `InvalidOperationException: storage failure` (type name and message) into the `error` field, and events are sent with an empty user id.
- Log texts print C# enum names, for example `SetAssignmentMode(ClientManaged)`.
- Setting the mode that is already set is silent, even after the group is decided.
- The debug override is read when the group is decided, so it also applies in the current session if the group is not decided yet.
- The debug override changes only `run_metica` and `metica_route`; `group` and `label` keep the bucket result, so a baseline user forced to Metica reports `baseline` with `run_metica` true.
- `UserId` read off the main thread after the session started returns the id without an error.

## Not covered

- Real networking: headers, the 20 s request timeout, URL session or UnityWebRequest error mapping.
- Driver timing: the per-frame `Update` in Unity, the timer and lifecycle notifications on iOS; scenarios call `tick`, `pause` and `resume` directly.
- When the session starts relative to app launch; scenarios start it with the first call that starts it.
- Random backoff jitter; it is fixed at 1.0.
- A monotonic clock that restarts with the process, and a wall clock that moves without the monotonic clock (or backwards).
- Storage write failures; only reads can fail.
- Info log lines, including the debug-build request body log.
- Release-build behaviour of `SetDebugOverride`; the fixture is generated with `UNITY_EDITOR` defined.
- A listener that throws, `Initialize(null)`, and enum values outside the declared cases.
- `SetEventSink`, queues stored by Unity 0.1.0 (entries without id, time and user) and the Unity 1.0.0 `env` field, which the ports do not have.
- Concurrent calls; off-main-thread ops run one at a time and are joined.
- The IL2CPP class library: the fixture runs the package in the editor's Mono runtime, and players built with IL2CPP are assumed to give the same results.
