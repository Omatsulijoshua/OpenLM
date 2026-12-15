import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../core/brand.dart';
import '../core/constants.dart';
import '../core/haptics.dart';
import '../core/routes.dart';
import '../core/ui.dart';
import '../services/hive_service.dart';
import '../widgets/brand_mark.dart';

class _OnboardingSlide {
  final IconData icon;
  final Color accent;
  final String eyebrow;
  final String title;
  final String description;
  final List<String> highlights;

  const _OnboardingSlide({
    required this.icon,
    required this.accent,
    required this.eyebrow,
    required this.title,
    required this.description,
    required this.highlights,
  });
}

const _slides = <_OnboardingSlide>[
  _OnboardingSlide(
    icon: Icons.shield_outlined,
    accent: Color(0xFF0F766E),
    eyebrow: 'PRIVACY-FIRST AI',
    title: 'Run powerful AI models\n100% offline',
    description:
        'Download GGUF and LiteRT models directly onto your device. Your conversations, files, and creations stay completely private — no account required.',
    highlights: [
      'Works without internet',
      'Zero subscriptions',
      'GGUF & LiteRT engines',
    ],
  ),
  _OnboardingSlide(
    icon: Icons.auto_awesome_rounded,
    accent: Color(0xFF8B5CF6),
    eyebrow: 'MULTIMODAL WORKSPACE',
    title: 'Chat, Vision, Image,\nAudio & Video in one app',
    description:
        'Switch seamlessly between text chat, photo understanding, Stable Diffusion images, offline Riffusion music, motion video clips, and cloud media models.',
    highlights: [
      'Offline Riffusion WAV music',
      'Offline motion clips & Veo 2',
      'On-device Stable Diffusion',
    ],
  ),
  _OnboardingSlide(
    icon: Icons.hub_outlined,
    accent: Color(0xFF2563EB),
    eyebrow: 'MULTI-DEVICE CLUSTER',
    title: 'Pool RAM across\nphones & computers',
    description:
        'Have an extra phone or laptop on the same Wi-Fi? Link them together as a cluster to share memory and run bigger models than any single device can hold.',
    highlights: [
      'One-tap QR pairing',
      'Automatic layer splitting',
      'Shared LAN chat history',
    ],
  ),
  _OnboardingSlide(
    icon: Icons.dns_outlined,
    accent: Color(0xFFF97316),
    eyebrow: 'OPEN & EXTENSIBLE',
    title: 'Local API Server\n& Bring-Your-Own Keys',
    description:
        'Expose your on-device model as an OpenAI-compatible local server for other tools, or plug in API keys for OpenAI, Gemini, Deepgram, Hugging Face, Replicate, and fal.ai.',
    highlights: [
      'OpenAI-compatible LAN server',
      'OpenAI, Gemini & Deepgram',
      'Hugging Face, Replicate & fal.ai',
    ],
  ),
];

/// Multi-page onboarding walkthrough explaining OpenLM on first launch
/// (and replayable anytime from Settings → About).
class OnboardingView extends StatefulWidget {
  final bool replayFromSettings;

  const OnboardingView({super.key, this.replayFromSettings = false});

  @override
  State<OnboardingView> createState() => _OnboardingViewState();
}

class _OnboardingViewState extends State<OnboardingView> {
  final _pageController = PageController();
  int _pageIndex = 0;

  bool get _isLastPage => _pageIndex == _slides.length - 1;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _completeOnboarding() async {
    Haptics.selectionClick();
    if (widget.replayFromSettings) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    if (Get.isRegistered<HiveService>()) {
      await Get.find<HiveService>()
          .setSetting(AppConstants.keyOnboardingCompleted, true);
    }
    if (!mounted) return;
    Get.offAllNamed(AppRoutes.launchAd);
  }

  void _nextPage() {
    Haptics.selectionClick();
    if (_isLastPage) {
      _completeOnboarding();
      return;
    }
    _pageController.nextPage(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final activeSlide = _slides[_pageIndex];

    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 14, 8),
                  child: Row(
                    children: [
                      const BrandMark(size: 30),
                      const SizedBox(width: 10),
                      Text(
                        AppBrand.name,
                        style: GoogleFonts.inter(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.5,
                          color: t.text,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: _completeOnboarding,
                        style: TextButton.styleFrom(
                          foregroundColor: t.muted,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                        ),
                        child: Text(
                          widget.replayFromSettings ? 'Close' : 'Skip',
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Slides
                Expanded(
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: _slides.length,
                    onPageChanged: (index) => setState(() => _pageIndex = index),
                    itemBuilder: (_, index) {
                      final slide = _slides[index];
                      return _SlideBody(slide: slide);
                    },
                  ),
                ),

                // Dots + CTA
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 0; i < _slides.length; i++)
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              margin: const EdgeInsets.symmetric(horizontal: 4),
                              width: i == _pageIndex ? 24 : 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: i == _pageIndex
                                    ? activeSlide.accent
                                    : t.faint.withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 22),
                      PrimaryButton(
                        label: _isLastPage
                            ? (widget.replayFromSettings
                                ? 'Done'
                                : 'Get Started')
                            : 'Continue',
                        icon: _isLastPage
                            ? Icons.check_rounded
                            : Icons.arrow_forward_rounded,
                        onPressed: _nextPage,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SlideBody extends StatelessWidget {
  final _OnboardingSlide slide;

  const _SlideBody({required this.slide});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const SizedBox(height: 12),
          Container(
            width: 98,
            height: 98,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: slide.accent.withValues(alpha: t.isDark ? 0.20 : 0.12),
              border: Border.all(
                color: slide.accent.withValues(alpha: 0.35),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: slide.accent.withValues(alpha: t.isDark ? 0.24 : 0.14),
                  blurRadius: 28,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Icon(
              slide.icon,
              size: 44,
              color: t.isDark
                  ? Color.lerp(slide.accent, Colors.white, 0.25)
                  : slide.accent,
            ),
          ),
          const SizedBox(height: 28),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
            decoration: BoxDecoration(
              color: slide.accent.withValues(alpha: t.isDark ? 0.20 : 0.10),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              slide.eyebrow,
              style: GoogleFonts.inter(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.7,
                color: t.isDark
                    ? Color.lerp(slide.accent, Colors.white, 0.25)
                    : slide.accent,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            slide.title,
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              fontSize: 27,
              height: 1.2,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.7,
              color: t.text,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            slide.description,
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              fontSize: 15,
              height: 1.5,
              color: t.muted,
            ),
          ),
          const SizedBox(height: 26),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final chip in slide.highlights)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: t.hairline, width: 0.8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check_circle_rounded,
                          size: 15, color: slide.accent),
                      const SizedBox(width: 6),
                      Text(
                        chip,
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: t.text,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
