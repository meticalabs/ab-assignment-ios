using System;
using System.Globalization;
using System.IO;
using System.Text;
using AB.Assignment;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using UnityEditor;
using UnityEngine;

public static class ParityFixtureGenerator {
    public const int FormatVersion = 1;

    public static void Run() {
        Action<LogType, string> previousHandler = AssignmentLog.Handler;
        try {
            Generate();
            AssignmentLog.Handler = previousHandler;
            EditorApplication.Exit(0);
        } catch (Exception e) {
            AssignmentLog.Handler = previousHandler;
            Debug.LogError("Parity fixture generation failed: " + e);
            EditorApplication.Exit(1);
        }
    }

    private static void Generate() {
        string inputDir = RequiredEnvironment("PARITY_INPUT_DIR");
        string outputPath = RequiredEnvironment("PARITY_OUTPUT");
        string packageDir = RequiredEnvironment("PARITY_PACKAGE_DIR");
        string packageCommit = RequiredEnvironment("PARITY_PACKAGE_COMMIT");

        JObject vectors = (JObject)ReadJson(Path.Combine(inputDir, "vectors.json"));
        JObject scenarios = (JObject)ReadJson(Path.Combine(inputDir, "scenarios.json"));
        JObject packageJson = (JObject)ReadJson(Path.Combine(packageDir, "package.json"));

        var fixture = new JObject {
            ["format_version"] = FormatVersion,
            ["unity_package_version"] = (string)packageJson["version"],
            ["unity_package_commit"] = packageCommit,
            ["unity_editor_version"] = Application.unityVersion,
            ["newtonsoft_json_version"] = NewtonsoftVersion()
        };
        VectorSections.AddAll(fixture, vectors);
        fixture["scenarios"] = ScenarioRunner.RunAll((JArray)scenarios["scenarios"]);

        Text.AssertNoLoneSurrogates(fixture, "$");
        File.WriteAllText(outputPath, Serialize(fixture), new UTF8Encoding(false));
    }

    private static string NewtonsoftVersion() {
        var info = UnityEditor.PackageManager.PackageInfo.FindForAssembly(typeof(JsonConvert).Assembly);
        if (info == null) {
            throw new InvalidOperationException("Newtonsoft.Json does not come from a package");
        }
        return info.version;
    }

    private static string RequiredEnvironment(string name) {
        string value = Environment.GetEnvironmentVariable(name);
        if (string.IsNullOrEmpty(value)) {
            throw new InvalidOperationException("environment variable " + name + " is not set");
        }
        return value;
    }

    private static JToken ReadJson(string path) {
        using (var reader = new JsonTextReader(new StringReader(File.ReadAllText(path, Encoding.UTF8)))) {
            reader.DateParseHandling = DateParseHandling.None;
            reader.FloatParseHandling = FloatParseHandling.Double;
            JToken token = JToken.ReadFrom(reader);
            if (reader.Read()) {
                throw new FormatException(path + ": trailing content");
            }
            return token;
        }
    }

    private static string Serialize(JToken token) {
        var text = new StringWriter(CultureInfo.InvariantCulture) { NewLine = "\n" };
        using (var writer = new JsonTextWriter(text) { Formatting = Formatting.Indented, Indentation = 2 }) {
            token.WriteTo(writer);
        }
        return text.ToString() + "\n";
    }
}
