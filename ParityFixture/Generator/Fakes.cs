using System;
using System.Collections.Generic;
using AB.Assignment;

internal sealed class FixtureStore : IKeyValueStore {
    public const string FailureMessage = "storage failure";

    public readonly Dictionary<string, string> Values = new Dictionary<string, string>();
    /// <summary>Reading this key throws InvalidOperationException("storage failure").</summary>
    public string FailKey;
    public Action<string, string> OnSet;

    public string GetString(string key) {
        if (key == FailKey) {
            throw new InvalidOperationException(FailureMessage);
        }
        if (Values.TryGetValue(key, out string value)) {
            return value;
        }
        return null;
    }

    public void SetString(string key, string value) {
        Values[key] = value;
        if (OnSet != null) {
            OnSet(key, value);
        }
    }

    public void DeleteKey(string key) {
        Values.Remove(key);
    }

    public void Save() {
    }
}

internal sealed class FixtureClock : IClock {
    public DateTime UtcNow { get; private set; }
    public long ElapsedMilliseconds { get; private set; }

    public FixtureClock(DateTime utcNow) {
        UtcNow = utcNow;
    }

    public void Advance(long milliseconds) {
        UtcNow = UtcNow.AddMilliseconds(milliseconds);
        ElapsedMilliseconds += milliseconds;
    }
}

internal sealed class FixtureTransport : IIngestTransport {
    public sealed class PendingRequest {
        public string Url;
        public Action<IngestResponse> Complete;
    }

    /// <summary>When set, every POST is answered with this status inside Post itself.</summary>
    public long? AutoStatus;
    public readonly List<PendingRequest> Pending = new List<PendingRequest>();
    public Action<string, string, string> OnPost;

    public void Post(string url, string apiKey, string body, Action<IngestResponse> onComplete) {
        if (OnPost != null) {
            OnPost(url, apiKey, body);
        }
        if (AutoStatus.HasValue) {
            onComplete(new IngestResponse { Status = AutoStatus.Value });
            return;
        }
        Pending.Add(new PendingRequest { Url = url, Complete = onComplete });
    }

    public void CompleteOldest(IngestResponse response) {
        if (Pending.Count == 0) {
            throw new InvalidOperationException("respond: no request is pending");
        }
        PendingRequest request = Pending[0];
        Pending.RemoveAt(0);
        request.Complete(response);
    }
}
