import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../core/brand.dart';
import '../core/haptics.dart';
import '../core/routes.dart';
import '../core/ui.dart';
import '../services/ad_service.dart';
import '../widgets/brand_mark.dart';

/// Shown on every app launch before Home. Displays an AdMob placement with a
/// 5-second countdown before the user can skip into the Home workspace.
class LaunchAdGateView extends StatefulWidget {
  final int countdownSeconds;

  const LaunchAdGateView({super.key, this.countdownSeconds = 5});

  @override
  State<LaunchAdGateView> createState() => _LaunchAdGateViewState();
}

class _LaunchAdGateViewState extends State<LaunchAdGateView> {
  late int _secondsLeft;
  Timer? _countdownTimer;
  Worker? _consentWorker;
  BannerAd? _bannerAd;
  bool _adLoaded = false;
  bool _adRequested = false;
  bool _adFailed = false;
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _secondsLeft = widget.countdownSeconds.clamp(1, 15);
    _startCountdown();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initAd());
  }

  void _startCountdown() {
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_secondsLeft <= 1) {
        timer.cancel();
        setState(() => _secondsLeft = 0);
      } else {
        setState(() => _secondsLeft--);
      }
    });
  }

  void _initAd() {
    if (!mounted || defaultTargetPlatform != TargetPlatform.android) return;
    if (!Get.isRegistered<AdService>()) return;

    final ads = Get.find<AdService>();
    if (ads.canShowBanner.value) {
      _loadMediumRectangleAd();
      return;
    }

    _consentWorker = ever<bool>(ads.canShowBanner, (allowed) {
      if (allowed && mounted && !_adRequested) {
        _loadMediumRectangleAd();
      }
    });
  }

  Future<void> _loadMediumRectangleAd() async {
    if (_adRequested || !mounted) return;
    _adRequested = true;

    final banner = BannerAd(
      adUnitId: AdService.bannerUnitId,
      request: const AdRequest(),
      size: AdSize.mediumRectangle,
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          if (!mounted) {
            ad.dispose();
            return;
          }
          setState(() {
            _adLoaded = true;
            _adFailed = false;
          });
        },
        onAdFailedToLoad: (ad, error) {
          ad.dispose();
          if (!mounted) return;
          setState(() {
            _bannerAd = null;
            _adLoaded = false;
            _adFailed = true;
          });
        },
      ),
    );
    _bannerAd = banner;

    try {
      await banner.load();
    } catch (_) {
      banner.dispose();
      if (mounted) {
        setState(() {
          _bannerAd = null;
          _adLoaded = false;
          _adFailed = true;
        });
      }
    }
  }

  void _skipToHome() {
    if (_secondsLeft > 0 || _navigated) return;
    _navigated = true;
    Haptics.selectionClick();
    Get.offAllNamed(AppRoutes.home);
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _consentWorker?.dispose();
    _bannerAd?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final total = widget.countdownSeconds.clamp(1, 15);
    final elapsedRatio = ((total - _secondsLeft) / total).clamp(0.0, 1.0);
    final canSkip = _secondsLeft == 0;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && canSkip) {
          _skipToHome();
        }
      },
      child: Scaffold(
        backgroundColor: t.bg,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Top bar with brand + skip pill
                    Row(
                      children: [
                        const BrandMark(size: 32),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                AppBrand.name,
                                style: GoogleFonts.inter(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.4,
                                  color: t.text,
                                ),
                              ),
                              Text(
                                'Private local AI workspace',
                                style: t.small,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Material(
                          color: canSkip ? t.accent : t.surface,
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: canSkip ? _skipToHome : null,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: canSkip ? t.accent : t.hairline,
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!canSkip) ...[
                                    SizedBox(
                                      width: 12,
                                      height: 12,
                                      child: CircularProgressIndicator(
                                        value: elapsedRatio,
                                        strokeWidth: 2,
                                        color: t.accent,
                                        backgroundColor: t.fill,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                  ],
                                  Text(
                                    canSkip
                                        ? 'Skip'
                                        : 'Skip in ${_secondsLeft}s',
                                    style: GoogleFonts.inter(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: canSkip ? Colors.white : t.muted,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                  if (canSkip) ...[
                                    const SizedBox(width: 4),
                                    const Icon(
                                      Icons.arrow_forward_rounded,
                                      size: 15,
                                      color: Colors.white,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),

                    const Spacer(),

                    // Ad placement card
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                      decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: t.hairline, width: 0.8),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: t.fill,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  'ADVERTISEMENT',
                                  style: GoogleFonts.inter(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.8,
                                    color: t.muted,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Supports free OpenLM',
                                  textAlign: TextAlign.right,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.small,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: 300,
                            height: 250,
                            child: Center(
                              child: _adLoaded && _bannerAd != null
                                  ? AdWidget(ad: _bannerAd!)
                                  : _buildFallbackSlot(t),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const Spacer(),

                    // Bottom countdown progress + button
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(end: elapsedRatio),
                        duration: const Duration(milliseconds: 350),
                        builder: (_, value, __) => LinearProgressIndicator(
                          value: value,
                          minHeight: 4,
                          color: t.accent,
                          backgroundColor: t.fill,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    PrimaryButton(
                      label: canSkip
                          ? 'Skip to OpenLM'
                          : 'Continue in ${_secondsLeft}s…',
                      icon: canSkip
                          ? Icons.arrow_forward_rounded
                          : Icons.hourglass_top_rounded,
                      onPressed: canSkip ? _skipToHome : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFallbackSlot(AppTokens t) {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final waitingForAd = isAndroid &&
        Get.isRegistered<AdService>() &&
        !_adFailed &&
        _secondsLeft > 0;
    return Container(
      width: 300,
      height: 250,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: t.isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.black.withValues(alpha: 0.025),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.hairline, width: 0.6),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const BrandMark(size: 56),
          const SizedBox(height: 16),
          Text(
            AppBrand.name,
            style: GoogleFonts.inter(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: t.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            waitingForAd
                ? 'Loading sponsor message…'
                : 'Private offline Chat, Vision, Image, Audio & Video AI.',
            textAlign: TextAlign.center,
            style: t.caption,
          ),
          if (waitingForAd) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: t.accent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
