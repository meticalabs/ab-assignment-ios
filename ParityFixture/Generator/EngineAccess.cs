using System;
using System.Reflection;
using System.Threading;
using AB.Assignment;

/// <summary>Reads the engine behind the ABAssignment facade. Reflection only reads state; it never changes a rule.</summary>
internal static class EngineAccess {
    private static readonly FieldInfo EngineField = Required(
        typeof(ABAssignment).GetField("_engine", BindingFlags.NonPublic | BindingFlags.Static), "ABAssignment._engine");
    private static readonly FieldInfo SessionIdField = Required(
        typeof(AssignmentEngine).GetField("_sessionId", BindingFlags.NonPublic | BindingFlags.Instance), "AssignmentEngine._sessionId");

    public static AssignmentEngine Engine => (AssignmentEngine)EngineField.GetValue(null);

    public static string SessionId => (string)SessionIdField.GetValue(Engine);

    /// <summary>
    /// A new process over the given storage, clock, transport, platform and app version, with the main thread
    /// recorded the way the player records it before the first scene loads.
    /// </summary>
    public static void StartProcess(FixtureStore store, FixtureClock clock, FixtureTransport transport, string platform,
        string appVersion) {
        ABAssignment.ResetForTests(store, clock, transport, platform, appVersion);
        Engine.SetMainThread(Thread.CurrentThread.ManagedThreadId);
    }

    private static FieldInfo Required(FieldInfo field, string name) {
        if (field == null) {
            throw new MissingFieldException(name);
        }
        return field;
    }
}
