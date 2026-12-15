import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'app_log_service.dart';

class AdService extends GetxService {
  static const _appBannerUnitId = 'ca-app-pub-3049300561479903/9833101795';
  static const _testBannerUnitId = 'ca-app-pub-3940256099942544/9214589741';
  static const _appInterstitialUnitId = 'ca-app-pub-3049300561479903/6869182050';
  static const _testInterstitialUnitId = 'ca-app-pub-3940256099942544/1033173712';

  static String get bannerUnitId =>
      kDebugMode ? _testBannerUnitId : _appBannerUnitId;
  static String get interstitialUnitId =>
      kDebugMode ? _testInterstitialUnitId : _appInterstitialUnitId;

  final canShowBanner = false.obs;
  final bannerDismissed = false.obs;
  final privacyOptionsRequired = false.obs;

  bool _adsSdkInitialized = false;
  InterstitialAd? _launchInterstitial;
  bool _loadingInterstitial = false;

  Future<AdService> init() async {
    if (!Platform.isAndroid) return this;

    // On repeat launches UMP caches consent, so warm up MobileAds immediately
    // if ads are already permitted — this lets the launch ad load fast inside
    // the 5-second launch gate.
    unawaited(_initializeAdsIfAllowed());

    ConsentInformation.instance.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () => unawaited(_finishConsentFlow()),
      (error) {
        _log('Ad consent information could not be refreshed', error);
        unawaited(_refreshConsentState());
      },
    );
    return this;
  }

  Future<void> _finishConsentFlow() async {
    try {
      await ConsentForm.loadAndShowConsentFormIfRequired((error) {
        if (error != null) _log('Ad consent form failed', error);
      });
    } catch (error) {
      _log('Ad consent form could not be shown', error);
    }
    await _refreshConsentState();
  }

  Future<void> _refreshConsentState() async {
    try {
      final required = await ConsentInformation.instance
              .getPrivacyOptionsRequirementStatus() ==
          PrivacyOptionsRequirementStatus.required;
      privacyOptionsRequired.value = required;
      await _initializeAdsIfAllowed();
    } catch (error) {
      _log('Ad consent state could not be read', error);
    }
  }

  Future<void> _initializeAdsIfAllowed() async {
    try {
      final allowed = await ConsentInformation.instance.canRequestAds();
      if (!allowed) {
        canShowBanner.value = false;
        return;
      }
      if (!_adsSdkInitialized) {
        await MobileAds.instance.initialize();
        _adsSdkInitialized = true;
      }
      canShowBanner.value = true;
      preloadInterstitial();
    } catch (error) {
      _log('Mobile ads could not be initialized', error);
    }
  }

  void preloadInterstitial() {
    if (!Platform.isAndroid ||
        !canShowBanner.value ||
        _launchInterstitial != null ||
        _loadingInterstitial) {
      return;
    }
    _loadingInterstitial = true;
    InterstitialAd.load(
      adUnitId: interstitialUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _loadingInterstitial = false;
          _launchInterstitial = ad;
        },
        onAdFailedToLoad: (error) {
          _loadingInterstitial = false;
          _log('Interstitial ad failed to load', error);
        },
      ),
    );
  }

  Future<void> showInterstitialIfReady() async {
    final ad = _launchInterstitial;
    if (ad == null) return;
    _launchInterstitial = null;
    final completer = Completer<void>();
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        if (!completer.isCompleted) completer.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        ad.dispose();
        _log('Interstitial ad failed to show', error);
        if (!completer.isCompleted) completer.complete();
      },
    );
    try {
      await ad.show();
      await completer.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () {},
      );
    } catch (error) {
      ad.dispose();
      _log('Interstitial show threw', error);
    }
  }

  @override
  void onClose() {
    _launchInterstitial?.dispose();
    _launchInterstitial = null;
    super.onClose();
  }

  Future<void> showPrivacyOptions() async {
    canShowBanner.value = false;
    try {
      await ConsentForm.showPrivacyOptionsForm((error) {
        if (error != null) _log('Ad privacy options failed', error);
      });
    } catch (error) {
      _log('Ad privacy options could not be shown', error);
    }
    await _refreshConsentState();
  }

  void dismissBanner() => bannerDismissed.value = true;

  void _log(String message, Object error) {
    if (Get.isRegistered<AppLogService>()) {
      Get.find<AppLogService>().warning(message, details: error);
    }
  }
}
