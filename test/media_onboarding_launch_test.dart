import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:openlm/core/constants.dart';
import 'package:openlm/core/routes.dart';
import 'package:openlm/models/ai_model.dart';
import 'package:openlm/models/chat_message.dart';
import 'package:openlm/services/local_image_service.dart';
import 'package:openlm/services/spectrogram_audio_synthesizer.dart';
import 'package:openlm/views/launch_ad_gate_view.dart';
import 'package:openlm/views/onboarding_view.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  tearDown(() {
    Get.reset();
  });

  group('Audio & Video catalog and models', () {
    test('catalog contains local and cloud audio & video models', () {
      final models =
          AppConstants.availableModels.map(AiModel.fromMap).toList();

      final audioModels = models.where((m) => m.isAudioCategory).toList();
      final videoModels = models.where((m) => m.isVideoCategory).toList();

      expect(audioModels.length, greaterThanOrEqualTo(4));
      expect(videoModels.length, greaterThanOrEqualTo(4));

      final localAudio =
          audioModels.where((m) => !m.isCloudCatalogModel).toList();
      final cloudAudio =
          audioModels.where((m) => m.isCloudCatalogModel).toList();
      expect(localAudio, isNotEmpty);
      expect(cloudAudio, isNotEmpty);

      final localVideo =
          videoModels.where((m) => !m.isCloudCatalogModel).toList();
      final cloudVideo =
          videoModels.where((m) => m.isCloudCatalogModel).toList();
      expect(localVideo, isNotEmpty);
      expect(cloudVideo, isNotEmpty);

      expect(
        LocalImageService.detectMediaMode(
          modelName: localAudio.first.filename,
        ),
        LocalMediaMode.audio,
      );
      expect(
        LocalImageService.detectMediaMode(
          modelName: localVideo.first.filename,
        ),
        LocalMediaMode.video,
      );
    });

    test('ChatMessage persists audio/video metadata in toMap/fromMap', () {
      final audioMsg = ChatMessage(
        id: 'm1',
        chatId: 'c1',
        role: 'assistant',
        content: 'Generated audio track',
        audioPath: '/tmp/music_123.wav',
        mediaType: 'audio',
      );
      final restoredAudio = ChatMessage.fromMap(audioMsg.toMap());
      expect(restoredAudio.hasGeneratedAudio, isTrue);
      expect(restoredAudio.hasGeneratedVideo, isFalse);
      expect(restoredAudio.audioPath, '/tmp/music_123.wav');
      expect(restoredAudio.mediaType, 'audio');

      final videoMsg = ChatMessage(
        id: 'm2',
        chatId: 'c1',
        role: 'assistant',
        content: 'Generated clip',
        videoPath: '/tmp/clip_123.gif',
        mediaType: 'video_gif',
      );
      final restoredVideo = ChatMessage.fromMap(videoMsg.toMap());
      expect(restoredVideo.hasGeneratedVideo, isTrue);
      expect(restoredVideo.hasGeneratedAudio, isFalse);
      expect(restoredVideo.videoPath, '/tmp/clip_123.gif');
      expect(restoredVideo.mediaType, 'video_gif');
    });
  });

  group('SpectrogramAudioSynthesizer', () {
    test('synthesizes a valid 16-bit PCM WAV from RGB spectrogram', () async {
      const w = 64;
      const h = 64;
      final rgb = Uint8List(w * h * 3);
      // Paint a dark horizontal harmonic band across the middle frequencies
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final isBand = (y >= 24 && y <= 34);
          final val = isBand ? 30 : 245;
          final idx = (y * w + x) * 3;
          rgb[idx] = val;
          rgb[idx + 1] = val;
          rgb[idx + 2] = val;
        }
      }

      final wav = await SpectrogramAudioSynthesizer.synthesizeWavFromRgb(
        rgbBytes: rgb,
        width: w,
        height: h,
        griffinLimIterations: 4,
      );

      expect(wav.length, greaterThan(44 + 1000));
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(wav.sublist(12, 16)), 'fmt ');
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');

      // Verify non-silent PCM payload
      final bd = ByteData.sublistView(wav, 44);
      var nonZero = 0;
      for (var i = 0; i < bd.lengthInBytes; i += 2) {
        if (bd.getInt16(i, Endian.little) != 0) nonZero++;
      }
      expect(nonZero, greaterThan(100));
    });
  });

  group('OnboardingView & LaunchAdGateView', () {
    testWidgets('LaunchAdGateView counts down 5 seconds before unlocking Skip',
        (tester) async {
      var reachedHome = false;
      await tester.pumpWidget(
        GetMaterialApp(
          initialRoute: AppRoutes.launchAd,
          getPages: [
            GetPage(
              name: AppRoutes.launchAd,
              page: () => const LaunchAdGateView(countdownSeconds: 5),
            ),
            GetPage(
              name: AppRoutes.home,
              page: () {
                reachedHome = true;
                return const Scaffold(body: Text('HOME_READY'));
              },
            ),
          ],
        ),
      );
      await tester.pump();

      expect(find.text('Skip in 5s'), findsOneWidget);
      expect(find.text('Continue in 5s…'), findsOneWidget);

      // Tapping before countdown ends should NOT leave the gate
      await tester.tap(find.text('Skip in 5s'));
      await tester.pump();
      expect(reachedHome, isFalse);

      // Advance 5 seconds
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(find.text('Skip'), findsOneWidget);
      expect(find.text('Skip to OpenLM'), findsOneWidget);

      await tester.tap(find.text('Skip to OpenLM'));
      await tester.pumpAndSettle();
      expect(reachedHome, isTrue);
      expect(find.text('HOME_READY'), findsOneWidget);
    });

    testWidgets('OnboardingView walks through 4 slides and opens LaunchAd',
        (tester) async {
      await tester.pumpWidget(
        GetMaterialApp(
          initialRoute: AppRoutes.onboarding,
          getPages: [
            GetPage(
              name: AppRoutes.onboarding,
              page: () => const OnboardingView(),
            ),
            GetPage(
              name: AppRoutes.launchAd,
              page: () => const Scaffold(body: Text('LAUNCH_AD_GATE')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('100% offline'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);

      // Advance through pages 1 -> 2 -> 3 -> 4
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
      }

      expect(find.text('Get Started'), findsOneWidget);
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();

      expect(find.text('LAUNCH_AD_GATE'), findsOneWidget);
    });
  });
}
