import ABAssignmentKit
import AppLovinSDK
import MeticaSDK
import UIKit

enum SampleAdFormat: String, CaseIterable {
    case interstitial = "Interstitial"
    case rewarded = "Rewarded"
    case banner = "Banner"

    var placement: String {
        switch self {
        case .interstitial: return "LevelComplete"
        case .rewarded: return "ExtraLife"
        case .banner: return "banner"
        }
    }
}

enum SampleAdEvent {
    case loaded
    case loadFailed(String)
    case shown
    case showFailed(String)
    case hidden
    case clicked
    case rewarded
    case revenue(format: String, placement: String?, revenue: Double)
}

typealias SampleAdEventHandler = @MainActor (SampleAdFormat, SampleAdEvent) -> Void

@MainActor
protocol SampleAdRoute: AnyObject {
    var name: String { get }
    func load(_ format: SampleAdFormat)
    func show(_ format: SampleAdFormat)
    func createBanner() throws -> UIView
    func destroyBanner()
}

@MainActor
final class MaxAdRoute: SampleAdRoute {
    let name = "max"
    private let settings: SampleSettings
    private let interstitial: MAInterstitialAd
    private let rewarded: MARewardedAd
    private let delegates: [SampleAdFormat: MaxDelegate]
    private var banner: MAAdView?

    init(settings: SampleSettings, onEvent: @escaping SampleAdEventHandler) {
        self.settings = settings
        var delegates: [SampleAdFormat: MaxDelegate] = [:]
        for format in SampleAdFormat.allCases {
            delegates[format] = MaxDelegate(format: format, onEvent: onEvent)
        }
        self.delegates = delegates
        interstitial = MAInterstitialAd(adUnitIdentifier: settings.interstitialAdUnitId)
        interstitial.delegate = delegates[.interstitial]
        interstitial.revenueDelegate = delegates[.interstitial]
        rewarded = MARewardedAd.shared(withAdUnitIdentifier: settings.rewardedAdUnitId)
        rewarded.delegate = delegates[.rewarded]
        rewarded.revenueDelegate = delegates[.rewarded]
    }

    func load(_ format: SampleAdFormat) {
        switch format {
        case .interstitial: interstitial.load()
        case .rewarded: rewarded.load()
        case .banner: preconditionFailure("Banners load in createBanner()")
        }
    }

    func show(_ format: SampleAdFormat) {
        let tagged = ABAssignment.tagPlacement(format.placement)
        switch format {
        case .interstitial: interstitial.show(forPlacement: tagged)
        case .rewarded: rewarded.show(forPlacement: tagged)
        case .banner: preconditionFailure("Banners show in createBanner()")
        }
    }

    func createBanner() throws -> UIView {
        let adView = MAAdView(adUnitIdentifier: settings.bannerAdUnitId)
        adView.delegate = delegates[.banner]
        adView.revenueDelegate = delegates[.banner]
        adView.placement = ABAssignment.tagPlacement(SampleAdFormat.banner.placement)
        adView.loadAd()
        banner = adView
        return adView
    }

    func destroyBanner() {
        banner?.stopAutoRefresh()
        banner?.removeFromSuperview()
        banner = nil
    }
}

@MainActor
private final class MaxDelegate: NSObject, @preconcurrency MARewardedAdDelegate, @preconcurrency MAAdViewAdDelegate,
    @preconcurrency MAAdRevenueDelegate
{
    private let format: SampleAdFormat
    private let onEvent: SampleAdEventHandler

    init(format: SampleAdFormat, onEvent: @escaping SampleAdEventHandler) {
        self.format = format
        self.onEvent = onEvent
    }

    func didLoad(_ ad: MAAd) { onEvent(format, .loaded) }

    func didFailToLoadAd(forAdUnitIdentifier adUnitIdentifier: String, withError error: MAError) {
        onEvent(format, .loadFailed("\(error.message) (code \(error.code.rawValue))"))
    }

    func didDisplay(_ ad: MAAd) { onEvent(format, .shown) }

    func didHide(_ ad: MAAd) { onEvent(format, .hidden) }

    func didClick(_ ad: MAAd) { onEvent(format, .clicked) }

    func didFail(toDisplay ad: MAAd, withError error: MAError) {
        onEvent(format, .showFailed("\(error.message) (code \(error.code.rawValue))"))
    }

    func didRewardUser(for ad: MAAd, with reward: MAReward) { onEvent(format, .rewarded) }

    func didExpand(_ ad: MAAd) {}

    func didCollapse(_ ad: MAAd) {}

    func didPayRevenue(for ad: MAAd) {
        onEvent(format, .revenue(format: ad.format.label, placement: ad.placement, revenue: ad.revenue))
    }
}

@MainActor
final class MeticaAdRoute: SampleAdRoute {
    let name = "metica"
    private let settings: SampleSettings
    private let ads: any MeticaAds
    private let callbacks: [SampleAdFormat: MeticaCallbacks]
    private var banner: (any MeticaAdView)?

    init(settings: SampleSettings, onEvent: @escaping SampleAdEventHandler) throws {
        self.settings = settings
        ads = try MeticaSdk.Ads.get()
        var callbacks: [SampleAdFormat: MeticaCallbacks] = [:]
        for format in SampleAdFormat.allCases {
            callbacks[format] = MeticaCallbacks(format: format, onEvent: onEvent)
        }
        self.callbacks = callbacks
    }

    func load(_ format: SampleAdFormat) {
        switch format {
        case .interstitial: ads.loadInterstitial(adUnitId: settings.interstitialAdUnitId, callback: callbacks(format))
        case .rewarded: ads.loadRewarded(adUnitId: settings.rewardedAdUnitId, callback: callbacks(format))
        case .banner: preconditionFailure("Banners load in createBanner()")
        }
    }

    func show(_ format: SampleAdFormat) {
        let tagged = ABAssignment.tagPlacement(format.placement)
        switch format {
        case .interstitial:
            ads.showInterstitial(
                adUnitId: settings.interstitialAdUnitId,
                placementId: tagged,
                customData: nil,
                callback: callbacks(format)
            )
        case .rewarded:
            ads.showRewarded(
                adUnitId: settings.rewardedAdUnitId,
                placementId: tagged,
                customData: nil,
                callback: callbacks(format)
            )
        case .banner: preconditionFailure("Banners show in createBanner()")
        }
    }

    func createBanner() throws -> UIView {
        let adView = ads.createBannerOrMrecAdView(adUnitId: settings.bannerAdUnitId, adFormat: .BANNER)
        guard let view = adView as? UIView else {
            throw SampleError(description: "MeticaAdView \(type(of: adView)) is not a UIView")
        }
        adView.setPlacement(placement: ABAssignment.tagPlacement(SampleAdFormat.banner.placement))
        adView.setListener(callback: callbacks(.banner))
        adView.load()
        banner = adView
        return view
    }

    func destroyBanner() {
        banner?.destroy()
        (banner as? UIView)?.removeFromSuperview()
        banner = nil
    }

    private func callbacks(_ format: SampleAdFormat) -> MeticaCallbacks {
        guard let callback = callbacks[format] else {
            preconditionFailure("No Metica callbacks for \(format)")
        }
        return callback
    }
}

@MainActor
private final class MeticaCallbacks: @preconcurrency MeticaAdsBannerCallback, @preconcurrency MeticaAdsShowCallback {
    private let format: SampleAdFormat
    private let onEvent: SampleAdEventHandler

    init(format: SampleAdFormat, onEvent: @escaping SampleAdEventHandler) {
        self.format = format
        self.onEvent = onEvent
    }

    func onAdLoadSuccess(meticaAd: MeticaAd) { onEvent(format, .loaded) }

    func onAdLoadFailed(meticaAdError: MeticaAdError) { onEvent(format, .loadFailed(describe(meticaAdError))) }

    func onAdShowSuccess(meticaAd: MeticaAd) { onEvent(format, .shown) }

    func onAdShowFailed(meticaAd: MeticaAd, meticaAdError: MeticaAdError) {
        onEvent(format, .showFailed(describe(meticaAdError)))
    }

    func onAdHidden(meticaAd: MeticaAd) { onEvent(format, .hidden) }

    func onAdClicked(meticaAd: MeticaAd) { onEvent(format, .clicked) }

    func onAdRevenuePaid(meticaAd: MeticaAd) {
        onEvent(
            format, .revenue(format: meticaAd.adFormat, placement: meticaAd.placementTag, revenue: meticaAd.revenue))
    }

    func onAdRewarded(meticaAd: MeticaAd) { onEvent(format, .rewarded) }

    private func describe(_ error: MeticaAdError) -> String {
        guard let code = error.code else {
            return error.message
        }
        return "\(error.message) (code \(code))"
    }
}
