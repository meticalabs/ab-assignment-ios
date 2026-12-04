import ABAssignmentKit
import AppLovinSDK
@preconcurrency import MeticaSDK

enum AdsStartResult {
    case metica(MeticaInitResponse)
    case max(initialized: Bool)
}

@MainActor
func startAds(_ settings: SampleSettings) async -> AdsStartResult {
    let assignment = ABAssignment.current
    if assignment.runMetica {
        return .metica(await startMetica(assignment, settings))
    } else {
        return .max(initialized: await startMax(assignment, settings))
    }
}

@MainActor
private func startMetica(_ assignment: ABAssignment.Assignment, _ settings: SampleSettings) async -> MeticaInitResponse
{
    let config = MeticaInitConfig(apiKey: settings.meticaApiKey, appId: settings.meticaAppId, userId: assignment.userId)
    let mediation = MeticaMediationInfo(mediationType: .max, key: settings.maxSdkKey)

    ABAssignment.reportAdsInit(.started)
    let response = await withCheckedContinuation { continuation in
        MeticaSdk.initialize(
            initConfig: config,
            mediationInfo: mediation,
            callback: MeticaInitContinuation(continuation: continuation)
        )
    }
    ABAssignment.reportAdsInit(
        .succeeded,
        meticaInternalGroup: response.smartFloors?.userGroup.rawValue,
        forcedHoldout: response.smartFloors?.isForcedHoldout
    )
    return response
}

@MainActor
private func startMax(_ assignment: ABAssignment.Assignment, _ settings: SampleSettings) async -> Bool {
    ALSdk.shared().settings.userIdentifier = assignment.userId
    let configuration = ALSdkInitializationConfiguration(sdkKey: settings.maxSdkKey) { builder in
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
        return true
    } else {
        ABAssignment.reportAdsInit(.failed, error: "MAX failed to initialize")
        return false
    }
}

private struct MeticaInitContinuation: MeticaInitCallback {
    let continuation: CheckedContinuation<MeticaInitResponse, Never>

    func onInit(initResponse: MeticaInitResponse) {
        continuation.resume(returning: initResponse)
    }
}
