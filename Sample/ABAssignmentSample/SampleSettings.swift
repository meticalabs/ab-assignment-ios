import Foundation

struct SampleSettings {
    let meticaAppId: String
    let meticaApiKey: String
    let maxSdkKey: String
    let interstitialAdUnitId: String
    let rewardedAdUnitId: String
    let bannerAdUnitId: String
    let meticaAssignment: String

    static func load() throws(SampleError) -> SampleSettings {
        guard let url = Bundle.main.url(forResource: "SampleSettings", withExtension: "json") else {
            throw SampleError(
                description: "SampleSettings.json is not in the app. Copy Sample/SampleSettings.example.json to "
                    + "Sample/SampleSettings.json, fill it in and build again."
            )
        }
        let values: [String: String]
        do {
            values = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        } catch {
            throw SampleError(description: "SampleSettings.json must be a JSON object of strings: \(error)")
        }
        func require(_ field: String) throws(SampleError) -> String {
            guard let value = values[field], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SampleError(description: "SampleSettings.json: set \(field).")
            }
            return value
        }
        return SampleSettings(
            meticaAppId: try require("meticaAppId"),
            meticaApiKey: try require("meticaApiKey"),
            maxSdkKey: try require("maxSdkKey"),
            interstitialAdUnitId: try require("interstitialAdUnitId"),
            rewardedAdUnitId: try require("rewardedAdUnitId"),
            bannerAdUnitId: try require("bannerAdUnitId"),
            meticaAssignment: try require("meticaAssignment")
        )
    }
}

struct SampleError: Error, CustomStringConvertible {
    let description: String
}
