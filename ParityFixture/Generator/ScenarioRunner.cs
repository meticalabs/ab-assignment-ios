using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text.RegularExpressions;
using System.Threading;
using AB.Assignment;
using Group = AB.Assignment.Group;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using UnityEngine;

internal static class ScenarioRunner {
    public static JArray RunAll(JArray scenarios) {
        var names = new HashSet<string>();
        var output = new JArray();
        foreach (JToken scenario in scenarios) {
            string name = (string)scenario["name"];
            if (!names.Add(name)) {
                throw new FormatException("duplicate scenario name " + name);
            }
            try {
                JObject first = new Scenario((JObject)scenario).Run();
                JObject second = new Scenario((JObject)scenario).Run();
                if (!JToken.DeepEquals(first, second)) {
                    throw new InvalidOperationException("two runs differ: the output depends on a random value");
                }
                output.Add(first);
            } catch (Exception e) {
                throw new InvalidOperationException("scenario " + name + " failed: " + e.Message, e);
            }
        }
        return output;
    }
}

internal sealed class Scenario {
    private const string DefaultPlatform = "android";
    private const string DefaultAppVersion = "1.0.36";
    private const string DefaultStartUtc = "2026-10-16T10:00:00Z";
    private const long DefaultAutoRespond = 202;

    private static readonly Regex HexId = new Regex("[0-9a-f]{32}", RegexOptions.CultureInvariant);
    private static readonly Regex Uuid = new Regex(
        "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", RegexOptions.CultureInvariant);
    private static readonly Regex ExceptionDump = new Regex(
        @"^(?<text>.*?)(?<exception>(?:[A-Za-z_][A-Za-z0-9_]*\.)+[A-Za-z_][A-Za-z0-9_]*Exception: [^\n]*?)\r?\n\s+at ",
        RegexOptions.Singleline | RegexOptions.CultureInvariant);

    private static readonly Dictionary<string, string[]> StepKeys = new Dictionary<string, string[]> {
        { "initialize", new[] { "app_id", "api_key", "custom_domain" } },
        { "user_id", new string[0] },
        { "current", new string[0] },
        { "try_get_current", new string[0] },
        { "tag_placement", new[] { "placement" } },
        { "set_consent_status", new[] { "status" } },
        { "add_custom_user_id", new[] { "source", "id" } },
        { "report_custom_id", new[] { "custom_id", "source" } },
        { "set_assignment_mode", new[] { "mode" } },
        { "report_client_assignment", new[] { "group", "provider_user_id", "experiment_id" } },
        { "report_remote_config", new[] { "status", "value", "error" } },
        { "report_ads_init", new[] { "stage", "error", "metica_internal_group", "forced_holdout" } },
        { "set_debug_override", new[] { "group" } },
        { "is_valid_config", new[] { "json" } },
        { "add_listener", new[] { "id" } },
        { "remove_listener", new[] { "id" } },
        { "advance", new[] { "ms" } },
        { "tick", new string[0] },
        { "pause", new string[0] },
        { "resume", new string[0] },
        { "flush", new string[0] },
        { "respond", new[] { "status", "timeout", "error" } },
        { "set_auto_respond", new[] { "status" } },
        { "set_app_version", new[] { "version" } },
        { "relaunch", new string[0] },
        { "snapshot_store", new string[0] },
        { "off_main_thread", new[] { "step" } }
    };

    private static readonly HashSet<string> MainThreadOnlyOps = new HashSet<string> {
        "advance", "respond", "set_auto_respond", "set_app_version", "relaunch", "snapshot_store", "off_main_thread"
    };

    private sealed class StepRecord {
        public readonly JArray Events = new JArray();
        public readonly JArray Requests = new JArray();
        public readonly JArray Logs = new JArray();
        public JObject LastEvent;
    }

    private readonly JObject _input;
    private readonly string _inputText;
    private readonly object _logLock = new object();
    private readonly Dictionary<string, string> _placeholders = new Dictionary<string, string>();
    private readonly Dictionary<string, int> _placeholderCounts = new Dictionary<string, int>();
    private readonly Dictionary<string, Action<string, IReadOnlyDictionary<string, object>>> _extraListeners =
        new Dictionary<string, Action<string, IReadOnlyDictionary<string, object>>>();

    private FixtureStore _store;
    private FixtureClock _clock;
    private FixtureTransport _transport;
    private string _platform;
    private string _appVersion;
    private StepRecord _step;
    private string _callbackFailure;

    public Scenario(JObject input) {
        _input = input;
        _inputText = input.ToString(Formatting.None);
    }

    public JObject Run() {
        string name = (string)_input["name"];
        string description = (string)_input["description"];
        _platform = DefaultPlatform;
        if (_input.ContainsKey("platform")) {
            _platform = (string)_input["platform"];
        }
        _appVersion = DefaultAppVersion;
        if (_input.ContainsKey("app_version")) {
            _appVersion = Text.Expand(_input["app_version"]);
        }
        JToken appVersionValue = JValue.CreateNull();
        if (_appVersion != null) {
            appVersionValue = _appVersion;
        }
        string startUtc = DefaultStartUtc;
        if (_input.ContainsKey("start_utc")) {
            startUtc = (string)_input["start_utc"];
        }
        long? autoRespond = DefaultAutoRespond;
        if (_input.ContainsKey("auto_respond")) {
            autoRespond = (long?)_input["auto_respond"];
        }
        string failKey = (string)_input["initial_fail_key"];
        bool requiresDebugBuild = (bool?)_input["requires_debug_build"] ?? false;

        var initialStore = new JObject();
        _store = new FixtureStore { FailKey = failKey };
        if (_input["initial_store"] is JObject seeded) {
            foreach (KeyValuePair<string, JToken> pair in seeded) {
                string value = Text.Expand(pair.Value);
                _store.Values[pair.Key] = value;
                initialStore[pair.Key] = value;
            }
        }
        _store.OnSet = OnStoreSet;
        _clock = new FixtureClock(ParseUtc(startUtc));
        _transport = new FixtureTransport { AutoStatus = autoRespond };
        _transport.OnPost = OnPost;

        JArray steps = ExpandSteps((JArray)_input["steps"]);
        bool usesDebugOverride = initialStore.ContainsKey(AssignmentEngine.DebugKey);
        foreach (JToken step in steps) {
            usesDebugOverride |= (string)step["op"] == "set_debug_override";
        }
        if (usesDebugOverride && !requiresDebugBuild) {
            throw new FormatException("uses the debug override but is not marked requires_debug_build");
        }

        AssignmentLog.Handler = OnLog;
        _step = new StepRecord();
        StartProcess();

        var stepOutputs = new JArray();
        foreach (JToken step in steps) {
            _step = new StepRecord();
            JToken result = Execute((JObject)step, true);
            if (_callbackFailure != null) {
                throw new InvalidOperationException(_callbackFailure);
            }
            RegisterSessionId();
            stepOutputs.Add(new JObject {
                ["step"] = step,
                ["result"] = result,
                ["events"] = _step.Events,
                ["requests"] = _step.Requests,
                ["logs"] = _step.Logs
            });
        }

        JToken failKeyValue = JValue.CreateNull();
        if (failKey != null) {
            failKeyValue = failKey;
        }
        JToken autoRespondValue = JValue.CreateNull();
        if (autoRespond.HasValue) {
            autoRespondValue = autoRespond.Value;
        }
        JToken platformValue = JValue.CreateNull();
        if (_platform != null) {
            platformValue = _platform;
        }
        var output = new JObject {
            ["name"] = name,
            ["description"] = description,
            ["requires_debug_build"] = requiresDebugBuild,
            ["platform"] = platformValue,
            ["app_version"] = appVersionValue,
            ["start_utc"] = startUtc,
            ["initial_store"] = initialStore,
            ["initial_fail_key"] = failKeyValue,
            ["auto_respond"] = autoRespondValue,
            ["steps"] = stepOutputs,
            ["final_store"] = StoreSnapshot()
        };
        JToken replaced = ReplaceRandomValues(output);
        CheckNoUnknownIds(replaced, "$");
        return (JObject)replaced;
    }

    private void StartProcess() {
        _transport.Pending.Clear();
        _extraListeners.Clear();
        EngineAccess.StartProcess(_store, _clock, _transport, _platform, _appVersion);
        ABAssignment.EventLogged += OnRecordedEvent;
    }

    private JToken Execute(JObject step, bool onMainThread) {
        string op = (string)step["op"];
        if (!StepKeys.TryGetValue(op, out string[] allowed)) {
            throw new FormatException("unknown op " + op);
        }
        foreach (KeyValuePair<string, JToken> pair in step) {
            if (pair.Key != "op" && Array.IndexOf(allowed, pair.Key) < 0) {
                throw new FormatException("op " + op + " has unknown field " + pair.Key);
            }
        }
        if (!onMainThread && MainThreadOnlyOps.Contains(op)) {
            throw new FormatException("op " + op + " cannot run inside off_main_thread");
        }
        switch (op) {
            case "initialize":
                var options = new ABAssignmentOptions((string)step["app_id"], (string)step["api_key"]) {
                    CustomDomain = (string)step["custom_domain"]
                };
                try {
                    ABAssignment.Initialize(options);
                    return new JObject { ["threw"] = null };
                } catch (ArgumentException e) {
                    return new JObject { ["threw"] = e.Message };
                }
            case "user_id":
                return ABAssignment.UserId;
            case "current":
                return ResultJson(ABAssignment.Current);
            case "try_get_current":
                bool found = ABAssignment.TryGetCurrent(out AssignmentResult current);
                return new JObject { ["found"] = found, ["current"] = ResultJson(current) };
            case "tag_placement":
                return ABAssignment.TagPlacement((string)step["placement"]);
            case "set_consent_status":
                ABAssignment.SetConsentStatus(ParseConsent((string)step["status"]));
                return null;
            case "add_custom_user_id":
                ABAssignment.AddCustomUserId((string)step["source"], (string)step["id"]);
                return null;
            case "report_custom_id":
                ABAssignment.ReportCustomId((string)step["custom_id"], (string)step["source"]);
                return null;
            case "set_assignment_mode":
                ABAssignment.SetAssignmentMode(ParseMode((string)step["mode"]));
                return null;
            case "report_client_assignment":
                ABAssignment.ReportClientAssignment(ParseGroup((string)step["group"]), (string)step["provider_user_id"],
                    (string)step["experiment_id"]);
                return null;
            case "report_remote_config":
                ABAssignment.ReportRemoteConfig(ParseRemoteStatus((string)step["status"]), (string)step["value"],
                    (string)step["error"]);
                return null;
            case "report_ads_init":
                ABAssignment.ReportAdsInit(ParseStage((string)step["stage"]), (string)step["error"],
                    (string)step["metica_internal_group"], (bool?)step["forced_holdout"]);
                return null;
            case "set_debug_override":
                Group? group = null;
                if (step["group"] != null && step["group"].Type != JTokenType.Null) {
                    group = ParseGroup((string)step["group"]);
                }
                ABAssignment.SetDebugOverride(group);
                return null;
            case "is_valid_config":
                bool valid = ABAssignment.IsValidConfig((string)step["json"], out string error);
                return new JObject { ["valid"] = valid, ["error"] = error };
            case "add_listener":
                string addId = (string)step["id"];
                if (_extraListeners.ContainsKey(addId)) {
                    throw new FormatException("listener " + addId + " was already added");
                }
                Action<string, IReadOnlyDictionary<string, object>> listener = (eventName, payload) => OnExtraListener(addId, eventName);
                _extraListeners[addId] = listener;
                ABAssignment.EventLogged += listener;
                return null;
            case "remove_listener":
                string removeId = (string)step["id"];
                if (_extraListeners.TryGetValue(removeId, out Action<string, IReadOnlyDictionary<string, object>> existing)) {
                    ABAssignment.EventLogged -= existing;
                } else {
                    ABAssignment.EventLogged -= (eventName, payload) => { };
                }
                return null;
            case "advance":
                _clock.Advance((long)step["ms"]);
                return null;
            case "tick":
                ABAssignment.Tick();
                return null;
            case "pause":
                ABAssignment.OnApplicationPaused();
                return null;
            case "resume":
                ABAssignment.OnApplicationResumed();
                return null;
            case "flush":
                ABAssignment.FlushEvents();
                return null;
            case "respond":
                _transport.CompleteOldest(ParseResponse(step));
                return null;
            case "set_auto_respond":
                _transport.AutoStatus = (long?)step["status"];
                return null;
            case "set_app_version":
                _appVersion = (string)step["version"];
                return null;
            case "relaunch":
                StartProcess();
                return null;
            case "snapshot_store":
                return StoreSnapshot();
            case "off_main_thread":
                return RunOffMainThread((JObject)step["step"]);
            default:
                throw new FormatException("unhandled op " + op);
        }
    }

    private JToken RunOffMainThread(JObject inner) {
        JToken result = null;
        Exception failure = null;
        var worker = new Thread(() => {
            try {
                result = Execute(inner, false);
            } catch (Exception e) {
                failure = e;
            }
        });
        worker.Start();
        worker.Join();
        if (failure != null) {
            throw new InvalidOperationException("off_main_thread step failed: " + failure.Message, failure);
        }
        return result;
    }

    private void OnPost(string url, string apiKey, string body) {
        try {
            // Events are normally registered when the queue is stored; a session whose queue read failed stores
            // nothing, so its events are first seen here.
            foreach (Match match in Uuid.Matches(body)) {
                Register("event", match.Value);
            }
            _step.Requests.Add(new JObject { ["url"] = url, ["api_key"] = apiKey, ["body"] = body });
        } catch (Exception e) {
            _callbackFailure = "transport hook failed: " + e;
        }
    }

    private void OnRecordedEvent(string eventName, IReadOnlyDictionary<string, object> payload) {
        try {
            var typed = new JObject();
            foreach (KeyValuePair<string, object> pair in payload) {
                typed[pair.Key] = TypedValue(pair.Value);
            }
            var recorded = new JObject { ["name"] = eventName, ["payload"] = typed, ["extra_listeners"] = new JArray() };
            _step.Events.Add(recorded);
            _step.LastEvent = recorded;
        } catch (Exception e) {
            _callbackFailure = "event recorder failed: " + e;
        }
    }

    private void OnExtraListener(string id, string eventName) {
        if (_step.LastEvent == null || (string)_step.LastEvent["name"] != eventName) {
            _callbackFailure = "listener " + id + " got " + eventName + " without the recorder getting it first";
            return;
        }
        ((JArray)_step.LastEvent["extra_listeners"]).Add(id);
    }

    private void OnLog(LogType type, string message) {
        string level;
        if (type == LogType.Error) {
            level = "error";
        } else if (type == LogType.Warning) {
            level = "warning";
        } else {
            return;
        }
        var entry = new JObject { ["level"] = level };
        Match dump = ExceptionDump.Match(message);
        if (dump.Success) {
            entry["text"] = dump.Groups["text"].Value;
            entry["exception"] = dump.Groups["exception"].Value;
        } else {
            entry["text"] = message;
            entry["exception"] = null;
        }
        lock (_logLock) {
            _step.Logs.Add(entry);
        }
    }

    private void OnStoreSet(string key, string value) {
        try {
            if (key == AssignmentEngine.UserIdKey) {
                Register("user", value);
            } else if (key == EventQueue.StoreKey) {
                foreach (Match match in Uuid.Matches(value)) {
                    Register("event", match.Value);
                }
            }
        } catch (Exception e) {
            _callbackFailure = "store hook failed: " + e;
        }
    }

    private void RegisterSessionId() {
        string sessionId = EngineAccess.SessionId;
        if (!string.IsNullOrEmpty(sessionId)) {
            Register("session", sessionId);
        }
    }

    private void Register(string kind, string value) {
        if (_placeholders.ContainsKey(value)) {
            return;
        }
        bool givenByTheInput = _inputText.Contains(value);
        if (givenByTheInput) {
            return;
        }
        _placeholderCounts.TryGetValue(kind, out int count);
        count++;
        _placeholderCounts[kind] = count;
        _placeholders[value] = "<" + kind + "-" + count + ">";
    }

    private JToken ReplaceRandomValues(JToken token) {
        switch (token) {
            case JObject obj:
                var copy = new JObject();
                foreach (KeyValuePair<string, JToken> pair in obj) {
                    copy[ReplaceIn(pair.Key)] = ReplaceRandomValues(pair.Value);
                }
                return copy;
            case JArray array:
                var items = new JArray();
                foreach (JToken item in array) {
                    items.Add(ReplaceRandomValues(item));
                }
                return items;
            case JValue value when value.Type == JTokenType.String:
                return ReplaceIn((string)value);
            default:
                return token.DeepClone();
        }
    }

    private string ReplaceIn(string text) {
        if (text == null) {
            return null;
        }
        foreach (KeyValuePair<string, string> pair in _placeholders) {
            text = text.Replace(pair.Key, pair.Value);
        }
        return text;
    }

    private void CheckNoUnknownIds(JToken token, string path) {
        switch (token) {
            case JObject obj:
                foreach (KeyValuePair<string, JToken> pair in obj) {
                    CheckText(pair.Key, path);
                    CheckNoUnknownIds(pair.Value, path + "." + pair.Key);
                }
                break;
            case JArray array:
                for (int i = 0; i < array.Count; i++) {
                    CheckNoUnknownIds(array[i], path + "[" + i + "]");
                }
                break;
            case JValue value when value.Type == JTokenType.String:
                CheckText((string)value, path);
                break;
        }
    }

    private void CheckText(string text, string path) {
        if (text == null) {
            return;
        }
        foreach (Regex pattern in new[] { HexId, Uuid }) {
            foreach (Match match in pattern.Matches(text)) {
                if (!_inputText.Contains(match.Value)) {
                    throw new InvalidOperationException("unreplaced random-looking value " + match.Value + " at " + path);
                }
            }
        }
    }

    private JObject StoreSnapshot() {
        var keys = new List<string>(_store.Values.Keys);
        keys.Sort(StringComparer.Ordinal);
        var snapshot = new JObject();
        foreach (string key in keys) {
            snapshot[key] = _store.Values[key];
        }
        return snapshot;
    }

    private static JArray ExpandSteps(JArray steps) {
        var expanded = new JArray();
        foreach (JToken token in steps) {
            var step = (JObject)token;
            if ((string)step["op"] == "repeat") {
                int count = (int)step["count"];
                for (int i = 1; i <= count; i++) {
                    JArray body = (JArray)SubstituteIndex(step["steps"], i.ToString(CultureInfo.InvariantCulture));
                    foreach (JToken inner in ExpandSteps(body)) {
                        expanded.Add(inner);
                    }
                }
                continue;
            }
            expanded.Add(ExpandStepText(step));
        }
        return expanded;
    }

    private static JToken SubstituteIndex(JToken token, string index) {
        switch (token) {
            case JObject obj:
                var copy = new JObject();
                foreach (KeyValuePair<string, JToken> pair in obj) {
                    copy[pair.Key] = SubstituteIndex(pair.Value, index);
                }
                return copy;
            case JArray array:
                var items = new JArray();
                foreach (JToken item in array) {
                    items.Add(SubstituteIndex(item, index));
                }
                return items;
            case JValue value when value.Type == JTokenType.String:
                return ((string)value).Replace("{i}", index);
            default:
                return token.DeepClone();
        }
    }

    private static JObject ExpandStepText(JObject step) {
        var expanded = new JObject();
        foreach (KeyValuePair<string, JToken> pair in step) {
            if (pair.Value is JArray) {
                expanded[pair.Key] = Text.ExpandedValue(pair.Value);
            } else if (pair.Value is JObject inner) {
                expanded[pair.Key] = ExpandStepText(inner);
            } else {
                expanded[pair.Key] = pair.Value.DeepClone();
            }
        }
        return expanded;
    }

    private static JToken ResultJson(AssignmentResult result) {
        if (result == null) {
            return JValue.CreateNull();
        }
        return new JObject {
            ["group"] = Labels.For(result.Group),
            ["label"] = result.Label,
            ["run_metica"] = result.RunMetica,
            ["enabled"] = result.Enabled,
            ["experiment_id"] = result.ExperimentId,
            ["metica_percentage_basis_points"] = result.MeticaPercentageBasisPoints,
            ["bucket"] = result.Bucket,
            ["user_id"] = result.UserId,
            ["session_id"] = result.SessionId,
            ["config_source"] = result.ConfigSource,
            ["is_new_assignment"] = result.IsNewAssignment
        };
    }

    private static JObject TypedValue(object value) {
        switch (value) {
            case null:
                return new JObject { ["type"] = "null", ["value"] = null };
            case string s:
                return new JObject { ["type"] = "string", ["value"] = s };
            case bool b:
                return new JObject { ["type"] = "bool", ["value"] = b };
            case long l:
                return new JObject { ["type"] = "long", ["value"] = l };
            case double d:
                return new JObject { ["type"] = "double", ["value"] = d };
            default:
                throw new InvalidOperationException("listener payload has a value of type " + value.GetType());
        }
    }

    private static IngestResponse ParseResponse(JObject step) {
        int given = 0;
        var response = new IngestResponse();
        if (step["status"] != null) {
            response.Status = (long)step["status"];
            given++;
        }
        if (step["timeout"] != null) {
            if (!(bool)step["timeout"]) {
                throw new FormatException("respond: timeout must be true when given");
            }
            response.TimedOut = true;
            response.Error = "Request timeout";
            given++;
        }
        if (step["error"] != null) {
            response.Error = (string)step["error"];
            given++;
        }
        if (given != 1) {
            throw new FormatException("respond needs exactly one of status, timeout, error");
        }
        return response;
    }

    private static DateTime ParseUtc(string text) {
        return DateTime.ParseExact(text, "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal);
    }

    private static ConsentStatus ParseConsent(string text) {
        switch (text) {
            case "unknown": return ConsentStatus.Unknown;
            case "granted": return ConsentStatus.Granted;
            case "denied": return ConsentStatus.Denied;
            default: throw new FormatException("unknown consent status " + text);
        }
    }

    private static AssignmentMode ParseMode(string text) {
        switch (text) {
            case "automatic": return AssignmentMode.Automatic;
            case "client_managed": return AssignmentMode.ClientManaged;
            default: throw new FormatException("unknown mode " + text);
        }
    }

    private static Group ParseGroup(string text) {
        switch (text) {
            case "metica": return Group.Metica;
            case "baseline": return Group.Baseline;
            case "unassigned": return Group.Unassigned;
            default: throw new FormatException("unknown group " + text);
        }
    }

    private static RemoteConfigStatus ParseRemoteStatus(string text) {
        switch (text) {
            case "success": return RemoteConfigStatus.Success;
            case "fetch_failed": return RemoteConfigStatus.FetchFailed;
            case "activation_failed": return RemoteConfigStatus.ActivationFailed;
            default: throw new FormatException("unknown remote config status " + text);
        }
    }

    private static AdsInitStage ParseStage(string text) {
        switch (text) {
            case "started": return AdsInitStage.Started;
            case "succeeded": return AdsInitStage.Succeeded;
            case "failed": return AdsInitStage.Failed;
            case "skipped_low_memory": return AdsInitStage.SkippedLowMemory;
            default: throw new FormatException("unknown ads init stage " + text);
        }
    }
}
