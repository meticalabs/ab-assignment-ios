using System;
using System.Collections.Generic;
using System.Globalization;
using AB.Assignment;
using Newtonsoft.Json.Linq;
using UnityEngine;

/// <summary>Pure-function sections: each entry echoes its input next to what the package code returned.</summary>
internal static class VectorSections {
    private static readonly DateTime VectorClockStart = new DateTime(2026, 10, 16, 10, 0, 0, DateTimeKind.Utc);
    private const string VectorUserId = "user-0";
    private const string VectorAppVersion = "1.0.36";

    public static void AddAll(JObject fixture, JObject input) {
        fixture["bucketing"] = BucketingSection((JObject)input["bucketing"]);
        fixture["group_for"] = GroupForSection((JObject)input["group_for"]);
        fixture["config"] = ConfigSection((JArray)input["config"]);
        fixture["tag_placement"] = TagPlacementSection((JObject)input["tag_placement"]);
        fixture["custom_ids_encoding"] = CustomIdsEncodingSection((JArray)input["custom_ids_encoding"]);
        fixture["query_encoding"] = QueryEncodingSection((JArray)input["query_encoding"]);
        fixture["cap"] = CapSection((JArray)input["cap"]);
        fixture["id_check"] = IdCheckSection((JArray)input["id_check"]);
        fixture["event_type"] = EventTypeSection((JArray)input["event_type"]);
        fixture["custom_domain"] = CustomDomainSection((JArray)input["custom_domain"]);
        fixture["backoff"] = BackoffSection((JObject)input["backoff"]);
        fixture["permanent_failure"] = PermanentFailureSection((JArray)input["permanent_failure"]);
        fixture["json_roundtrip"] = JsonRoundtripSection((JArray)input["json_roundtrip"]);
        fixture["request_body"] = RequestBodySection((JObject)input["request_body"]);
    }

    private static JArray BucketingSection(JObject input) {
        var pairs = new List<(string, string)>();
        foreach (JToken c in (JArray)input["cases"]) {
            pairs.Add((Text.Expand(c["experiment_id"]), Text.Expand(c["user_id"])));
        }
        JObject cross = (JObject)input["cross"];
        foreach (JToken experimentId in (JArray)cross["experiment_ids"]) {
            foreach (JToken userId in (JArray)cross["user_ids"]) {
                pairs.Add((Text.Expand(experimentId), Text.Expand(userId)));
            }
        }
        var output = new JArray();
        foreach ((string experimentId, string userId) in pairs) {
            output.Add(new JObject {
                ["experiment_id"] = experimentId,
                ["user_id"] = userId,
                ["bucket"] = Bucketing.Bucket(experimentId, userId)
            });
        }
        return output;
    }

    private static JArray GroupForSection(JObject input) {
        var output = new JArray();
        foreach (JToken bucket in (JArray)input["buckets"]) {
            foreach (JToken basisPoints in (JArray)input["basis_points"]) {
                output.Add(new JObject {
                    ["bucket"] = (int)bucket,
                    ["basis_points"] = (int)basisPoints,
                    ["group"] = Labels.For(Bucketing.GroupFor((int)bucket, (int)basisPoints))
                });
            }
        }
        return output;
    }

    private static JArray ConfigSection(JArray input) {
        var output = new JArray();
        foreach (JToken raw in input) {
            string json = Text.Expand(raw);
            bool valid = AssignmentConfig.TryParse(json, out AssignmentConfig config, out string error);
            var entry = new JObject { ["raw"] = Text.ExpandedValue(raw), ["valid"] = valid };
            if (valid) {
                entry["experiment_id"] = config.ExperimentId;
                entry["bucketing_experiment_id"] = config.BucketingExperimentId;
                entry["metica_percentage_basis_points"] = config.MeticaPercentageBasisPoints;
                entry["enabled"] = config.Enabled;
                entry["error"] = null;
            } else {
                entry["experiment_id"] = null;
                entry["bucketing_experiment_id"] = null;
                entry["metica_percentage_basis_points"] = null;
                entry["enabled"] = null;
                entry["error"] = error;
            }
            output.Add(entry);
        }
        return output;
    }

    private static JArray TagPlacementSection(JObject input) {
        var configs = new Dictionary<string, string> {
            { Labels.Metica, "{\"experiment_id\":\"g-20261016-100\",\"metica_percentage\":100,\"enabled\":true}" },
            { Labels.Baseline, "{\"experiment_id\":\"g-20261016-0\",\"metica_percentage\":0,\"enabled\":true}" },
            { Labels.Unassigned, null }
        };
        var output = new JArray();
        foreach (JToken labelToken in (JArray)input["labels"]) {
            string label = (string)labelToken;
            StartVectorProcess();
            if (configs[label] != null) {
                ABAssignment.ReportRemoteConfig(RemoteConfigStatus.Success, configs[label], null);
            }
            foreach (JToken placement in (JArray)input["placements"]) {
                string result = ABAssignment.TagPlacement(Text.Expand(placement));
                if (ABAssignment.Current.Label != label) {
                    throw new InvalidOperationException("tag_placement: engine is " + ABAssignment.Current.Label + ", wanted " + label);
                }
                output.Add(new JObject {
                    ["label"] = label,
                    ["placement"] = Text.ExpandedValue(placement),
                    ["result"] = result
                });
            }
        }
        return output;
    }

    private static JArray CustomIdsEncodingSection(JArray input) {
        var output = new JArray();
        foreach (JToken pairsToken in input) {
            var ids = new Dictionary<string, string>();
            var pairs = new JArray();
            foreach (JToken pair in (JArray)pairsToken) {
                string source = Text.Expand(pair[0]);
                string id = Text.Expand(pair[1]);
                ids.Add(source, id);
                pairs.Add(new JArray(source, id));
            }
            var omittedSources = new List<string>();
            string encoded = AssignmentEngine.EncodeCustomIds(ids, omittedSources);
            output.Add(new JObject {
                ["pairs"] = pairs, ["encoded"] = encoded, ["omitted_sources"] = new JArray(omittedSources)
            });
        }
        return output;
    }

    private static JArray QueryEncodingSection(JArray input) {
        var output = new JArray();
        foreach (JToken value in input) {
            output.Add(new JObject {
                ["input"] = Text.ExpandedValue(value),
                ["encoded"] = MeticaIngestEventSender.Encode(Text.Expand(value))
            });
        }
        return output;
    }

    private static JArray CapSection(JArray input) {
        var output = new JArray();
        foreach (JToken value in input) {
            string text = Text.Expand(value);
            string capped = EventValidation.Cap(text);
            JToken cappedText = capped;
            if (Text.HasLoneSurrogate(capped)) {
                cappedText = JValue.CreateNull();
            }
            output.Add(new JObject {
                ["input"] = text,
                ["input_utf16_length"] = text.Length,
                ["output"] = cappedText,
                ["output_utf16"] = Text.Utf16Units(capped),
                ["output_utf8_hex"] = Text.Utf8Hex(capped)
            });
        }
        return output;
    }

    private static JArray IdCheckSection(JArray input) {
        var output = new JArray();
        foreach (JToken value in input) {
            string customId = Text.Expand(value);
            List<string> errors = StartVectorProcess();
            int events = 0;
            ABAssignment.EventLogged += (name, payload) => events++;
            ABAssignment.ReportCustomId(customId);
            JToken error = JValue.CreateNull();
            if (errors.Count > 0) {
                error = errors[0];
            }
            output.Add(new JObject {
                ["input"] = customId,
                ["input_utf16_length"] = customId.Length,
                ["accepted"] = events == 1,
                ["error_log"] = error
            });
        }
        return output;
    }

    private static JArray EventTypeSection(JArray input) {
        var output = new JArray();
        foreach (JToken value in input) {
            string name = Text.Expand(value);
            bool valid = EventValidation.TryValidate(name, new Dictionary<string, object>(), 0, out string error);
            output.Add(new JObject { ["name"] = Text.ExpandedValue(value), ["valid"] = valid, ["error"] = error });
        }
        return output;
    }

    private static JArray CustomDomainSection(JArray input) {
        const string defaultBaseUrl = "https://default";
        var output = new JArray();
        foreach (JToken c in input) {
            string function = (string)c["function"];
            string raw = Text.Expand(c["raw"]);
            JToken result = JValue.CreateNull();
            JToken error = JValue.CreateNull();
            try {
                if (function == "normalize") {
                    result = CustomDomainValidator.Normalize(raw);
                } else if (function == "resolve_base_url") {
                    result = CustomDomainValidator.ResolveBaseUrl(raw, defaultBaseUrl);
                } else {
                    throw new FormatException("custom_domain: unknown function " + function);
                }
            } catch (ArgumentException e) {
                error = e.Message;
            }
            var entry = new JObject { ["function"] = function, ["raw"] = Text.ExpandedValue(c["raw"]) };
            if (function == "resolve_base_url") {
                entry["default_base_url"] = defaultBaseUrl;
            }
            entry["result"] = result;
            entry["error"] = error;
            output.Add(entry);
        }
        return output;
    }

    private static JArray BackoffSection(JObject input) {
        var output = new JArray();
        for (int failedSends = (int)input["failed_sends_from"]; failedSends <= (int)input["failed_sends_to"]; failedSends++) {
            foreach (JToken jitter in (JArray)input["jitters"]) {
                output.Add(new JObject {
                    ["failed_sends"] = failedSends,
                    ["jitter"] = (double)jitter,
                    ["ms"] = MeticaIngestEventSender.BackoffMs(failedSends, (double)jitter)
                });
            }
        }
        return output;
    }

    private static JArray PermanentFailureSection(JArray input) {
        var output = new JArray();
        foreach (JToken status in input) {
            output.Add(new JObject {
                ["status"] = (long)status,
                ["permanent"] = MeticaIngestEventSender.IsPermanentFailure((long)status)
            });
        }
        return output;
    }

    private static JArray JsonRoundtripSection(JArray input) {
        var output = new JArray();
        foreach (JToken value in input) {
            string text = Text.Expand(value);
            bool ok = Json.TryParse(text, out object parsed, out string error);
            JToken written = JValue.CreateNull();
            if (ok) {
                written = Json.Write(parsed);
            }
            output.Add(new JObject { ["text"] = text, ["ok"] = ok, ["written"] = written, ["error"] = error });
        }
        return output;
    }

    private static JArray RequestBodySection(JObject input) {
        string eventId = (string)input["event_id"];
        long eventTimeMs = (long)input["event_time_ms"];
        string userId = (string)input["user_id"];
        string appId = (string)input["app_id"];
        string platform = (string)input["platform"];
        string consentStatus = (string)input["consent_status"];
        var output = new JArray();
        foreach (JObject payloadToken in (JArray)input["payloads"]) {
            string name = (string)payloadToken["name"];
            JToken appVersionToken = input["app_version"];
            if (payloadToken.ContainsKey("app_version")) {
                appVersionToken = payloadToken["app_version"];
            }
            string appVersion = Text.Expand(appVersionToken);
            var fields = new JArray();
            var direct = new QueuedEvent {
                Name = name, EventId = eventId, EventTimeMs = eventTimeMs, UserId = userId, AppVersion = appVersion,
                Payload = new Dictionary<string, object>()
            };
            var queued = new QueuedEvent {
                Name = name, EventId = eventId, EventTimeMs = eventTimeMs, UserId = userId, AppVersion = appVersion,
                Payload = new Dictionary<string, object>()
            };
            foreach (JToken field in (JArray)payloadToken["fields"]) {
                string key = Text.Expand(field["key"]);
                string type = (string)field["type"];
                object typed = TypedValue(type, field["value"]);
                direct.Payload.Add(key, typed);
                queued.Payload.Add(key, typed);
                fields.Add(new JObject { ["key"] = key, ["type"] = type, ["value"] = ValueEcho(type, field["value"]) });
            }
            string body = MeticaIngestEventSender.BuildBody(new List<QueuedEvent> { direct }, appId, platform, consentStatus);

            var store = new FixtureStore();
            var queue = new EventQueue(store);
            queue.Enqueue(queued);
            string afterQueue = MeticaIngestEventSender.BuildBody(queue.PeekBatch(MeticaIngestEventSender.MaxBatchSize),
                appId, platform, consentStatus);

            output.Add(new JObject {
                ["name"] = name,
                ["event_id"] = eventId,
                ["event_time_ms"] = eventTimeMs,
                ["user_id"] = userId,
                ["app_id"] = appId,
                ["platform"] = platform,
                ["app_version"] = Text.ExpandedValue(appVersionToken),
                ["consent_status"] = consentStatus,
                ["fields"] = fields,
                ["body"] = body,
                ["stored_queue"] = store.Values[EventQueue.StoreKey],
                ["body_after_queue"] = afterQueue
            });
        }
        return output;
    }

    /// <summary>Doubles and longs are given as text in the input so their exact value does not depend on a JSON reader.</summary>
    private static object TypedValue(string type, JToken value) {
        switch (type) {
            case "string":
                return Text.Expand(value);
            case "bool":
                return (bool)value;
            case "long":
                return long.Parse((string)value, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture);
            case "double":
                return double.Parse((string)value, NumberStyles.Float, CultureInfo.InvariantCulture);
            case "null":
                return null;
            default:
                throw new FormatException("request_body: unknown type " + type);
        }
    }

    private static JToken ValueEcho(string type, JToken value) {
        if (type == "string") {
            return Text.ExpandedValue(value);
        }
        return value.DeepClone();
    }

    /// <summary>A fresh process with a seeded user id; returns the list that collects its error log lines.</summary>
    private static List<string> StartVectorProcess() {
        var errors = new List<string>();
        AssignmentLog.Handler = (type, message) => {
            if (type == LogType.Error) {
                errors.Add(message);
            }
        };
        var store = new FixtureStore();
        store.Values[AssignmentEngine.UserIdKey] = VectorUserId;
        EngineAccess.StartProcess(store, new FixtureClock(VectorClockStart), new FixtureTransport { AutoStatus = 202 }, "android",
            VectorAppVersion);
        return errors;
    }
}
