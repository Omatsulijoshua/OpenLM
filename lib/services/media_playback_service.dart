import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:share_plus/share_plus.dart';

/// Lightweight cross-platform audio & video playback service.
///
/// Uses Android's built-in `MediaPlayer` via MethodChannel (zero extra native
/// libraries) for crisp inline WAV/MP3 playback, and opens MP4 videos via
/// Android FileProvider / desktop system players.
class MediaPlaybackService extends GetxService {
  static const _channel = MethodChannel('com.aichat.ai_chat/media_player');

  final activePath = ''.obs;
  final isPlaying = false.obs;
  final positionMs = 0.obs;
  final durationMs = 0.obs;

  Timer? _pollTimer;

  @override
  void onInit() {
    super.onInit();
    if (!kIsWeb && Platform.isAndroid) {
      _channel.setMethodCallHandler(_handleNativeCallback);
    }
  }

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    if (call.method == 'onAudioComplete') {
      isPlaying.value = false;
      positionMs.value = durationMs.value;
      _pollTimer?.cancel();
    }
  }

  Future<void> toggleAudio(String filePath) async {
    if (filePath.isEmpty || !await File(filePath).exists()) return;

    if (!kIsWeb && Platform.isAndroid) {
      try {
        if (activePath.value == filePath && isPlaying.value) {
          await _channel.invokeMethod('pauseAudio');
          isPlaying.value = false;
          _pollTimer?.cancel();
          return;
        }
        if (activePath.value == filePath &&
            !isPlaying.value &&
            durationMs.value > 0 &&
            positionMs.value < durationMs.value) {
          await _channel.invokeMethod('resumeAudio');
          isPlaying.value = true;
          _startPolling();
          return;
        }
        final info = await _channel.invokeMapMethod<String, dynamic>(
          'playAudio',
          {'path': filePath},
        );
        activePath.value = filePath;
        isPlaying.value = true;
        positionMs.value = 0;
        durationMs.value = (info?['durationMs'] as num?)?.toInt() ?? 0;
        _startPolling();
      } catch (e) {
        isPlaying.value = false;
        _pollTimer?.cancel();
      }
      return;
    }

    // Desktop fallback: open in the OS default player.
    await openMediaExternally(filePath, mimeType: 'audio/*');
  }

  Future<void> seekAudio(int targetMs) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('seekAudio', {'positionMs': targetMs});
      positionMs.value = targetMs;
    } catch (_) {}
  }

  Future<void> stopAudio() async {
    _pollTimer?.cancel();
    isPlaying.value = false;
    positionMs.value = 0;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('stopAudio');
      } catch (_) {}
    }
  }

  Future<void> openMediaExternally(String filePath,
      {String mimeType = 'video/mp4'}) async {
    if (filePath.isEmpty || !await File(filePath).exists()) return;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _channel.invokeMethod('openMediaFile', {
          'path': filePath,
          'mimeType': mimeType,
        });
        return;
      } catch (_) {}
    }
    if (!kIsWeb && Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', filePath],
          runInShell: true);
      return;
    }
    if (!kIsWeb && Platform.isMacOS) {
      await Process.start('open', [filePath]);
      return;
    }
    if (!kIsWeb && Platform.isLinux) {
      await Process.start('xdg-open', [filePath]);
      return;
    }
    await Share.shareXFiles([XFile(filePath)]);
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) async {
      if (!isPlaying.value || kIsWeb || !Platform.isAndroid) {
        _pollTimer?.cancel();
        return;
      }
      try {
        final state = await _channel
            .invokeMapMethod<String, dynamic>('getAudioState');
        if (state == null) return;
        positionMs.value = (state['positionMs'] as num?)?.toInt() ?? 0;
        final dur = (state['durationMs'] as num?)?.toInt() ?? 0;
        if (dur > 0) durationMs.value = dur;
        final playing = state['isPlaying'] == true;
        if (!playing && isPlaying.value) {
          isPlaying.value = false;
          _pollTimer?.cancel();
        }
      } catch (_) {}
    });
  }

  @override
  void onClose() {
    _pollTimer?.cancel();
    unawaited(stopAudio());
    super.onClose();
  }
}
