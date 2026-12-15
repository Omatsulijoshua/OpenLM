import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'dart:isolate';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:sd_flutter_android/sd_flutter_android.dart';
import '../core/constants.dart';
import '../core/ui.dart';
import '../ffi/sd_ffi_bindings.dart';
import 'app_log_service.dart';
import 'hive_service.dart';
import 'sd_isolate_processor.dart';
import 'spectrogram_audio_synthesizer.dart';

enum LocalMediaMode { image, audio, video }

class LocalAudioResult {
  final String wavPath;
  final Uint8List spectrogramPngBytes;
  final int durationMs;

  const LocalAudioResult({
    required this.wavPath,
    required this.spectrogramPngBytes,
    required this.durationMs,
  });
}

class LocalVideoResult {
  final String gifPath;
  final Uint8List gifBytes;
  final int frameCount;
  final int durationMs;

  const LocalVideoResult({
    required this.gifPath,
    required this.gifBytes,
    required this.frameCount,
    required this.durationMs,
  });
}

class LocalImageService extends GetxService {
  final HiveService _hive = Get.find<HiveService>();

  final isModelLoaded = false.obs;
  final isLoadingModel = false.obs;

  /// Name of the model currently being loaded (empty when idle), so the
  /// Models screen can show progress on the right card.
  final loadingModelName = ''.obs;
  final isGenerating = false.obs;
  final progress = 0.0.obs;
  final loadedModelName = ''.obs;
  final activeMediaMode = LocalMediaMode.image.obs;
  final gpuVendor = 'unknown'.obs;
  final isUsingGpu = false.obs;
  final latestLog = ''.obs;
  final currentBackend = Backend.cpu.obs;
  final currentQuantization = QuantizationType.f16.obs;

  SdIsolateProcessor? _processor;

  String? get lastModelPath =>
      _hive.getSetting<String>(AppConstants.keyImageModelPath);
  String? get lastModelName =>
      _hive.getSetting<String>(AppConstants.keyImageModelName);

  static LocalMediaMode detectMediaMode({
    String? modelPath,
    String? modelName,
  }) {
    final probe = '${modelName ?? ''} ${modelPath ?? ''}'.toLowerCase();
    if (probe.contains('riffusion') ||
        probe.contains('musicgen') ||
        probe.contains('audio') ||
        probe.contains('music')) {
      return LocalMediaMode.audio;
    }
    if (probe.contains('_video') ||
        probe.contains('motion') ||
        probe.contains('video')) {
      return LocalMediaMode.video;
    }
    return LocalMediaMode.image;
  }

  /// Pick the best GPU backend for a detected vendor.
  /// Returns null if no GPU backend is suitable.
  List<Backend> _backendPreference(String vendor) {
    switch (vendor) {
      case 'adreno':
        // Adreno: OpenCL is best — Vulkan is blacklisted due to GGML shader compiler crashes
        return [Backend.opencl, Backend.cpu];
      case 'mali':
      // Mali: Vulkan is generally more stable and faster than OpenCL
      case 'xclipse':
        return [Backend.vulkan, Backend.cpu];
      case 'powervr':
      case 'imagination':
        // PowerVR / Imagination: try Vulkan
        return [Backend.vulkan, Backend.cpu];
      case 'nvidia':
        // NVIDIA Tegra: Vulkan preferred, OpenCL fallback
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
      case 'intel':
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
      case 'amd':
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
      default:
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
    }
  }

  List<Backend> _availableBackendsFor(String vendor, bool useGpu) {
    if (!useGpu) return [Backend.cpu];
    final available = <Backend>[];
    for (final backend in _backendPreference(vendor)) {
      if (backend == Backend.cpu || backend.isAvailable) {
        available.add(backend);
      }
    }
    if (!available.contains(Backend.cpu)) available.add(Backend.cpu);
    return available;
  }

  Future<bool> _tryLoadWithBackend({
    required Backend backend,
    required String modelPath,
    required String? taesdPath,
    required double maxVramGb,
  }) async {
    final isGpuBackend = backend != Backend.cpu;
    print(
        '[LocalImageService] Creating SdIsolateProcessor (backend=${backend.displayName}, quant=${currentQuantization.value.displayName})...');
    _processor = SdIsolateProcessor(
      modelPath: modelPath,
      nThreads: 0,
      flashAttn: !isGpuBackend,
      vaeTiling: true,
      taesdPath: taesdPath,
      backend: backend,
      quantizationType: currentQuantization.value,
      offloadParamsToCpu: isGpuBackend,
      enableMmap: true,
      keepVaeOnCpu: isGpuBackend,
      maxVram: maxVramGb,
    );

    _processor!.logStream.listen((log) {
      latestLog.value = log.message;
    });

    final modelLoaded = await _processor!.modelLoaded
        .timeout(const Duration(seconds: 120), onTimeout: () => false);
    if (!modelLoaded) {
      await _processor?.dispose();
      _processor = null;
    }
    return modelLoaded;
  }

  @override
  void onInit() {
    super.onInit();
    ever<bool>(isLoadingModel, (loading) {
      if (!loading) loadingModelName.value = '';
    });
    // Restore saved backend / quantization preferences
    final savedBackendIndex = _hive.getSetting<int>(
        AppConstants.keyImageGenBackend,
        defaultValue: Backend.cpu.index);
    final savedQuantIndex = _hive.getSetting<int>(
        AppConstants.keyImageGenQuantization,
        defaultValue: QuantizationType.f16.index);
    if (savedBackendIndex != null &&
        savedBackendIndex >= 0 &&
        savedBackendIndex < Backend.values.length) {
      currentBackend.value = Backend.values[savedBackendIndex];
    }
    if (savedQuantIndex != null &&
        savedQuantIndex >= 0 &&
        savedQuantIndex < QuantizationType.values.length) {
      currentQuantization.value = QuantizationType.values[savedQuantIndex];
    }
  }

  Future<String> loadModel(
    String modelPath, {
    String? modelName,
    String? taesdPath,
    LocalMediaMode? mediaMode,
  }) async {
    if (isLoadingModel.value) return 'ERROR: Model is already loading.';
    if (_nativeJobRunning) {
      return 'ERROR: Media is still generating. Wait for it to finish, '
          'then load the model.';
    }

    final resolvedMode =
        mediaMode ?? detectMediaMode(modelPath: modelPath, modelName: modelName);

    try {
      if (isModelLoaded.value) {
        await unloadModel();
      }

      loadingModelName.value = modelName ?? modelPath.split('/').last;
      isLoadingModel.value = true;
      progress.value = 0.0;

      print('[LocalImageService] loadModel called with path: $modelPath');
      if (taesdPath != null) {
        print('[LocalImageService] TAESD path: $taesdPath');
      }

      int modelSizeMb = 0;
      try {
        final file = File(modelPath);
        final exists = await file.exists();
        print('[LocalImageService] File exists: $exists');
        if (exists) {
          final length = await file.length();
          modelSizeMb = (length / (1024 * 1024)).round();
          print('[LocalImageService] File size: $length bytes');
        }
      } catch (e) {
        print('[LocalImageService] File check error: $e');
      }

      if (Platform.isIOS) {
        final isCoreML = modelPath.toLowerCase().endsWith('.mlmodelc') ||
            modelPath.toLowerCase().endsWith('.mlpackage') ||
            modelPath.toLowerCase().endsWith('.coreml');

        if (isCoreML) {
          print('[LocalImageService] Using Apple CoreML backend...');
          const coreMlChannel = MethodChannel('coreml_stable_diffusion');
          final result = await coreMlChannel
              .invokeMethod('initModel', {'path': modelPath});

          if (result is String && result.contains('loaded successfully')) {
            currentBackend.value = Backend.metal; // Show NPU on iOS UI
            isUsingGpu.value = true;
            isModelLoaded.value = true;
            isLoadingModel.value = false;
            loadedModelName.value = modelName ?? modelPath.split('/').last;
            activeMediaMode.value = resolvedMode;
            await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
            await _hive.setSetting(
                AppConstants.keyImageModelName, loadedModelName.value);
            await _hive.setSetting(
                AppConstants.keyMediaGenMode, resolvedMode.name);
            return 'Model loaded successfully.';
          } else {
            isModelLoaded.value = false;
            isLoadingModel.value = false;
            return 'Failed to load CoreML model.';
          }
        } else {
          print('[LocalImageService] Using standard Metal C++ backend...');
          final modelLoaded =
              await SdFlutterAndroid.initModel(modelPath, useGpu: true);
          if (!modelLoaded) {
            isModelLoaded.value = false;
            isLoadingModel.value = false;
            Get.find<AppLogService>().error(
              'Image model load failed on iOS',
              details: 'path=$modelPath',
            );
            return 'Failed to load model on iOS backend.';
          }

          currentBackend.value = Backend.vulkan; // Standard GPU rendering
          isUsingGpu.value = true;
          isModelLoaded.value = true;
          isLoadingModel.value = false;
          loadedModelName.value = modelName ?? modelPath.split('/').last;
          activeMediaMode.value = resolvedMode;
          await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
          await _hive.setSetting(
              AppConstants.keyImageModelName, loadedModelName.value);
          await _hive.setSetting(
              AppConstants.keyMediaGenMode, resolvedMode.name);
          return 'Model loaded successfully.';
        }
      }

      String vendor = 'unknown';
      bool useGpu = true;
      if (Platform.isAndroid) {
        try {
          vendor = await SdFlutterAndroid.detectGpuVendor();
          gpuVendor.value = vendor;
          print('[LocalImageService] GPU vendor detected: $vendor');
        } catch (e) {
          print('[LocalImageService] GPU detection failed: $e');
        }
      }

      final forceCpu = _hive.getSetting<bool>(AppConstants.keyImageGenForceCpu,
              defaultValue: AppConstants.defaultImageGenForceCpu) ??
          AppConstants.defaultImageGenForceCpu;
      if (forceCpu) {
        useGpu = false;
        print('[LocalImageService] User override - forcing CPU');
      }

      final gpuGuardMb = _hive.getSetting<int>(
              AppConstants.keyImageGenGpuGuardMb,
              defaultValue: AppConstants.defaultImageGenGpuGuardMb) ??
          AppConstants.defaultImageGenGpuGuardMb;
      if (useGpu && gpuGuardMb > 0 && modelSizeMb >= gpuGuardMb) {
        useGpu = false;
        print(
            '[LocalImageService] Model ${modelSizeMb}MB exceeds GPU safety ${gpuGuardMb}MB; using CPU for mobile stability');
      }

      final requestedBackend = currentBackend.value;
      if (!useGpu && requestedBackend != Backend.cpu) {
        print(
            '[LocalImageService] Ignoring saved GPU backend ${requestedBackend.displayName} for this model/device');
      }
      final candidateBackends = requestedBackend == Backend.cpu || !useGpu
          ? _availableBackendsFor(vendor, useGpu)
          : <Backend>[requestedBackend, Backend.cpu];
      print(
          '[LocalImageService] Backend candidates for $vendor: ${candidateBackends.map((b) => b.displayName).join(' -> ')}');

      int totalRamMb = 4096;
      if (Platform.isAndroid) {
        try {
          totalRamMb = await SdFlutterAndroid.getDeviceMemory();
          print('[LocalImageService] Device RAM: ${totalRamMb}MB');
        } catch (e) {
          print('[LocalImageService] Memory detection failed: $e');
        }
      }
      final maxVramGb = candidateBackends.first == Backend.cpu
          ? 0.0
          : (totalRamMb / 1024 * 0.22).clamp(0.75, 1.75);
      print(
          '[LocalImageService] Max graph VRAM limit: ${maxVramGb.toStringAsFixed(2)}GB');

      for (final backend in candidateBackends) {
        print('[LocalImageService] Trying backend: ${backend.displayName}');
        final modelLoaded = await _tryLoadWithBackend(
          backend: backend,
          modelPath: modelPath,
          taesdPath: taesdPath,
          maxVramGb: backend == Backend.cpu ? 0.0 : maxVramGb,
        );
        if (!modelLoaded) {
          print(
              '[LocalImageService] Backend failed: ${backend.displayName}; trying fallback');
          continue;
        }

        currentBackend.value = backend;
        isUsingGpu.value = backend != Backend.cpu;
        isModelLoaded.value = true;
        isLoadingModel.value = false;
        loadedModelName.value = modelName ?? modelPath.split('/').last;
        activeMediaMode.value = resolvedMode;
        await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
        await _hive.setSetting(
            AppConstants.keyImageModelName, loadedModelName.value);
        await _hive.setSetting(
            AppConstants.keyMediaGenMode, resolvedMode.name);
        await _hive.setSetting(
            AppConstants.keyImageGenBackend, currentBackend.value.index);
        await _hive.setSetting(AppConstants.keyImageGenQuantization,
            currentQuantization.value.index);
        return 'Model loaded successfully.';
      }

      isModelLoaded.value = false;
      isLoadingModel.value = false;
      Get.find<AppLogService>().error(
        'Image model load failed',
        details:
            'All backend candidates failed. model=${modelName ?? modelPath.split('/').last}, vendor=$vendor, sizeMb=$modelSizeMb',
      );
      return 'Could not load this model. Try CyberRealistic, Realistic Vision, or AbsoluteReality - these work reliably on most devices.\n\nTechnical detail: All backend candidates failed.';
    } catch (e) {
      isModelLoaded.value = false;
      isLoadingModel.value = false;
      Get.find<AppLogService>().error('Image model load exception',
          details: 'model=${modelName ?? modelPath.split('/').last}, error=$e');
      return 'Could not load this model. Try CyberRealistic, Realistic Vision, or AbsoluteReality - these work reliably on most devices.\n\nTechnical detail: $e';
    }
  }

  Future<void> unloadModel() async {
    // Tearing down the isolate while sd.cpp is mid-render leaks the native
    // context (GBs) and can crash, so wait until the job has finished.
    if (_nativeJobRunning) {
      showToast(
        'Image still generating',
        'Wait for the current image to finish, then unload the model.',
        tone: ToastTone.warning,
      );
      return;
    }
    print('[LocalImageService] Unloading model...');
    isModelLoaded.value = false;
    loadedModelName.value = '';
    activeMediaMode.value = LocalMediaMode.image;
    latestLog.value = '';
    if (Platform.isIOS) {
      if (currentBackend.value == Backend.metal) {
        const coreMlChannel = MethodChannel('coreml_stable_diffusion');
        await coreMlChannel.invokeMethod('unloadModel');
      } else {
        await SdFlutterAndroid.unloadModel();
      }
    } else {
      if (_processor != null) {
        await _processor!.dispose();
        _processor = null;
      }
    }
    await _hive.setSetting(AppConstants.keyImageModelPath, '');
    await _hive.setSetting(AppConstants.keyImageModelName, '');
    await _hive.setSetting(AppConstants.keyMediaGenMode, 'image');
    print('[LocalImageService] Model unloaded.');
  }

  /// Change the inference backend (CPU / Vulkan / etc).
  /// The new backend takes effect on the next [loadModel] call.
  void setBackend(Backend backend) {
    currentBackend.value = backend;
    _hive.setSetting(AppConstants.keyImageGenBackend, backend.index);
  }

  /// Change the model quantization type.
  /// The new quantization takes effect on the next [loadModel] call.
  void setQuantization(QuantizationType type) {
    currentQuantization.value = type;
    _hive.setSetting(AppConstants.keyImageGenQuantization, type.index);
  }

  // stable-diffusion.cpp can't abort a running job, so a cancelled job keeps
  // rendering natively. Track it so its progress is ignored and a new request
  // gets a clear message instead of a generic failure.
  bool _nativeJobRunning = false;
  int _jobId = 0;

  /// Why the last [generateImage] call returned null, when known.
  String? lastFailureReason;

  void cancelGeneration() {
    _jobId++;
    if (isGenerating.value) {
      print('[LocalImageService] Generation cancelled by user');
      isGenerating.value = false;
    }
  }

  Future<Uint8List?> generateImage({
    required String prompt,
    void Function(int step, int totalSteps)? onProgress,
  }) async {
    lastFailureReason = null;
    if (_nativeJobRunning) {
      lastFailureReason = 'The previous image is still finishing in the '
          'background. Try again in a few seconds.';
      return null;
    }
    final jobId = ++_jobId;
    _nativeJobRunning = true;
    try {
      final bytes = await _generateImage(
        prompt: prompt,
        onProgress: (step, total) {
          if (jobId == _jobId) onProgress?.call(step, total);
        },
      );
      return jobId == _jobId ? bytes : null;
    } finally {
      _nativeJobRunning = false;
    }
  }

  Future<Uint8List?> _generateImage({
    required String prompt,
    void Function(int step, int totalSteps)? onProgress,
  }) async {
    if (!isModelLoaded.value) return null;
    if (!Platform.isIOS && _processor == null) return null;
    if (isGenerating.value) return null;

    isGenerating.value = true;
    StreamSubscription? progressSub;
    StreamSubscription? logSub;

    try {
      final requestedSteps = _hive.getSetting<int>(AppConstants.keyImageSteps,
              defaultValue: AppConstants.defaultImageSteps) ??
          AppConstants.defaultImageSteps;
      final effectiveSteps = currentBackend.value == Backend.cpu
          ? requestedSteps.clamp(1, 20).toInt()
          : requestedSteps.clamp(1, 50).toInt();

      int availableRamMb = 0;
      if (Platform.isAndroid) {
        try {
          availableRamMb = await SdFlutterAndroid.getAvailableMemory();
        } catch (e) {
          print('[LocalImageService] Available memory check failed: $e');
        }
      }

      final selectedImageSize = _hive.getSetting<int>(
              AppConstants.keyImageGenSize,
              defaultValue: AppConstants.defaultImageGenSize) ??
          AppConstants.defaultImageGenSize;
      final autoImageSize = currentBackend.value == Backend.cpu
          ? (availableRamMb > 0 && availableRamMb < 1800 ? 320 : 384)
          : (availableRamMb > 0 && availableRamMb < 1800 ? 256 : 320);
      final imageSize = selectedImageSize == 0
          ? autoImageSize
          : selectedImageSize.clamp(256, 512).toInt();

      print(
          '[LocalImageService] generateImage start: prompt="$prompt", backend=${currentBackend.value.displayName}, size=${imageSize}x$imageSize, steps=$effectiveSteps, availableRam=${availableRamMb}MB, sizeMode=${selectedImageSize == 0 ? "auto" : "fixed"}');

      GenerationResult? result;

      if (Platform.isIOS) {
        if (currentBackend.value == Backend.metal) {
          // CoreML Route
          const coreMlChannel = MethodChannel('coreml_stable_diffusion');
          coreMlChannel.setMethodCallHandler((call) async {
            if (call.method == 'onProgress') {
              final args = call.arguments as Map;
              onProgress?.call((args['step'] as num).toInt(),
                  (args['total'] as num).toInt());
            }
          });

          final bytes =
              await coreMlChannel.invokeMethod<Uint8List>('generateImage', {
            'prompt': prompt,
            'steps': effectiveSteps,
          });

          coreMlChannel.setMethodCallHandler(null);

          if (bytes != null) {
            isGenerating.value = false;
            return bytes; // CoreML returns PNG directly
          } else {
            result = GenerationResult(
                rgbBytes: null,
                width: imageSize,
                height: imageSize,
                error: 'Failed to generate on CoreML');
          }
        } else {
          // Standard C++ Metal Route
          final bytes = await SdFlutterAndroid.generateImage(
            prompt,
            steps: effectiveSteps,
            onProgress: onProgress,
          );
          result = GenerationResult(
            rgbBytes: bytes,
            width: imageSize,
            height: imageSize,
            error: bytes == null ? 'Failed to generate on iOS' : null,
          );
        }
      } else {
        // Subscribe to progress and log streams
        progressSub = _processor!.progressStream.listen((update) {
          print(
              '[LocalImageService] Progress: step ${update.step}/${update.totalSteps}');
          onProgress?.call(update.step, update.totalSteps);
        });
        logSub = _processor!.logStream.listen((log) {
          print('[LocalImageService] Log [L${log.level}]: ${log.message}');
          latestLog.value = log.message;
        });

        result = await _processor!.generate(
          prompt: prompt,
          width: imageSize,
          height: imageSize,
          steps: effectiveSteps,
          // Future: expose width, height, seed, cfg, negativePrompt, sampleMethod from settings
        );

        await progressSub.cancel();
        await logSub.cancel();
      }

      print(
          '[LocalImageService] Generation result: error=${result.error}, bytes=${result.rgbBytes?.length}, ${result.width}x${result.height}');

      if (result.error != null || result.rgbBytes == null) {
        print('[LocalImageService] Generation failed: ${result.error}');
        Get.find<AppLogService>().error(
          'Local image generation failed',
          details:
              'backend=${currentBackend.value.displayName}, model=${loadedModelName.value}, error=${result.error ?? "empty image bytes"}',
        );
        isGenerating.value = false;
        return null;
      }

      // Convert raw RGB to PNG
      // TODO: switch to ui.decodeImageFromPixels for GPU-accelerated decode
      print(
          '[LocalImageService] Encoding ${result.width}x${result.height} RGB to PNG...');

      Uint8List pngBytes;
      if (Platform.isIOS) {
        // iOS wrapper already returns RGB data. Wait, actually `SdIosWrapper.mm` returns raw RGB bytes.
        // We still need to encode it to PNG.
        final image = img.Image.fromBytes(
          width: 512, // iOS wrapper hardcodes 512x512 currently
          height: 512,
          bytes: result.rgbBytes!.buffer,
          numChannels: 3,
        );
        pngBytes = Uint8List.fromList(img.encodePng(image));
      } else {
        final image = img.Image.fromBytes(
          width: result.width,
          height: result.height,
          bytes: result.rgbBytes!.buffer,
          numChannels: 3,
        );
        pngBytes = Uint8List.fromList(img.encodePng(image));
      }

      print('[LocalImageService] PNG encoded: ${pngBytes.length} bytes');

      isGenerating.value = false;
      return pngBytes;
    } catch (e, stack) {
      await progressSub?.cancel();
      await logSub?.cancel();
      isGenerating.value = false;
      print('[LocalImageService] Native Generation Error: $e');
      print('[LocalImageService] Stack: $stack');
      Get.find<AppLogService>().error('Local image generation exception',
          details:
              'backend=${currentBackend.value.displayName}, model=${loadedModelName.value}, error=$e');
      return null;
    }
  }

  /// Generates offline music/audio using a loaded Riffusion SD 1.5 checkpoint
  /// and converts the resulting spectrogram to a playable 16-bit PCM WAV file.
  Future<LocalAudioResult?> generateAudio({
    required String prompt,
    void Function(int step, int totalSteps, String stage)? onProgress,
  }) async {
    lastFailureReason = null;
    if (_nativeJobRunning) {
      lastFailureReason = 'Another media generation job is still finishing. '
          'Try again in a few seconds.';
      return null;
    }
    final jobId = ++_jobId;
    _nativeJobRunning = true;
    try {
      final result = await _generateAudioInternal(
        prompt: prompt,
        jobId: jobId,
        onProgress: (step, total, stage) {
          if (jobId == _jobId) onProgress?.call(step, total, stage);
        },
      );
      return jobId == _jobId ? result : null;
    } finally {
      _nativeJobRunning = false;
    }
  }

  Future<LocalAudioResult?> _generateAudioInternal({
    required String prompt,
    required int jobId,
    void Function(int step, int totalSteps, String stage)? onProgress,
  }) async {
    if (!isModelLoaded.value) return null;
    if (!Platform.isIOS && _processor == null) return null;
    if (isGenerating.value) return null;

    isGenerating.value = true;
    StreamSubscription? progressSub;
    StreamSubscription? logSub;

    try {
      // Riffusion v1 is standard SD 1.5 (non-LCM), so enforce >= 10 steps for
      // coherent harmonic spectrograms even when defaultImageSteps is 1.
      final requestedSteps = _hive.getSetting<int>(AppConstants.keyImageSteps,
              defaultValue: AppConstants.defaultImageSteps) ??
          AppConstants.defaultImageSteps;
      final effectiveSteps = currentBackend.value == Backend.cpu
          ? requestedSteps.clamp(10, 16).toInt()
          : requestedSteps.clamp(12, 24).toInt();

      final selectedSize = _hive.getSetting<int>(AppConstants.keyImageGenSize,
              defaultValue: AppConstants.defaultImageGenSize) ??
          AppConstants.defaultImageGenSize;
      final specSize = selectedSize >= 512 ? 512 : 384;

      GenerationResult result;
      if (Platform.isIOS) {
        final bytes = await SdFlutterAndroid.generateImage(
          prompt,
          steps: effectiveSteps,
          onProgress: (step, total) =>
              onProgress?.call(step, total, 'Composing audio spectrogram…'),
        );
        result = GenerationResult(
          rgbBytes: bytes,
          width: 512,
          height: 512,
          error: bytes == null ? 'Failed to generate spectrogram on iOS' : null,
        );
      } else {
        progressSub = _processor!.progressStream.listen((update) {
          onProgress?.call(
            update.step,
            update.totalSteps,
            'Composing audio spectrogram…',
          );
        });
        logSub = _processor!.logStream.listen((log) {
          latestLog.value = log.message;
        });

        result = await _processor!.generate(
          prompt: prompt,
          width: specSize,
          height: specSize,
          steps: effectiveSteps,
          cfgScale: 7.0,
        );

        await progressSub.cancel();
        await logSub.cancel();
      }

      if (jobId != _jobId) {
        isGenerating.value = false;
        return null;
      }

      if (result.error != null || result.rgbBytes == null) {
        lastFailureReason = result.error ?? 'Spectrogram generation failed.';
        Get.find<AppLogService>().error(
          'Local audio generation failed',
          details: 'model=${loadedModelName.value}, error=${result.error}',
        );
        isGenerating.value = false;
        return null;
      }

      onProgress?.call(
        effectiveSteps,
        effectiveSteps,
        'Synthesizing WAV audio…',
      );

      final rgbBytes = result.rgbBytes!;
      final width = result.width;
      final height = result.height;

      final wavBytes = await SpectrogramAudioSynthesizer.synthesizeWavFromRgb(
        rgbBytes: rgbBytes,
        width: width,
        height: height,
        griffinLimIterations: 12,
      );

      final pngBytes = await _encodeRgbToPngAsync(rgbBytes, width, height);
      final wavPath = await _writeGeneratedMediaFile(
        wavBytes,
        prefix: 'music',
        ext: 'wav',
      );

      final pcmBytes = math.max(0, wavBytes.length - 44);
      final durationMs = ((pcmBytes / 2) /
              SpectrogramAudioSynthesizer.sampleRate *
              1000)
          .round();

      isGenerating.value = false;
      return LocalAudioResult(
        wavPath: wavPath,
        spectrogramPngBytes: pngBytes,
        durationMs: durationMs,
      );
    } catch (e) {
      await progressSub?.cancel();
      await logSub?.cancel();
      isGenerating.value = false;
      lastFailureReason = 'Audio synthesis failed: $e';
      Get.find<AppLogService>().error(
        'Local audio generation exception',
        details: 'model=${loadedModelName.value}, error=$e',
      );
      return null;
    }
  }

  /// Generates an offline looping animated video clip (GIF) by rendering
  /// sequential SD keyframes with progressive motion cues and smooth
  /// crossfade interpolation.
  Future<LocalVideoResult?> generateVideoClip({
    required String prompt,
    int keyFrames = 4,
    void Function(int step, int totalSteps, String stage)? onProgress,
  }) async {
    lastFailureReason = null;
    if (_nativeJobRunning) {
      lastFailureReason = 'Another media generation job is still finishing. '
          'Try again in a few seconds.';
      return null;
    }
    final jobId = ++_jobId;
    _nativeJobRunning = true;
    try {
      final result = await _generateVideoClipInternal(
        prompt: prompt,
        keyFrames: keyFrames.clamp(3, 6),
        jobId: jobId,
        onProgress: (step, total, stage) {
          if (jobId == _jobId) onProgress?.call(step, total, stage);
        },
      );
      return jobId == _jobId ? result : null;
    } finally {
      _nativeJobRunning = false;
    }
  }

  Future<LocalVideoResult?> _generateVideoClipInternal({
    required String prompt,
    required int keyFrames,
    required int jobId,
    void Function(int step, int totalSteps, String stage)? onProgress,
  }) async {
    if (!isModelLoaded.value) return null;
    if (!Platform.isIOS && _processor == null) return null;
    if (isGenerating.value) return null;

    isGenerating.value = true;
    StreamSubscription? progressSub;
    StreamSubscription? logSub;

    try {
      final requestedSteps = _hive.getSetting<int>(AppConstants.keyImageSteps,
              defaultValue: AppConstants.defaultImageSteps) ??
          AppConstants.defaultImageSteps;
      final stepsPerFrame = requestedSteps.clamp(2, 6).toInt();
      final totalSteps = keyFrames * stepsPerFrame;

      int availableRamMb = 0;
      if (Platform.isAndroid) {
        try {
          availableRamMb = await SdFlutterAndroid.getAvailableMemory();
        } catch (_) {}
      }
      final frameSize =
          (currentBackend.value == Backend.cpu || (availableRamMb > 0 && availableRamMb < 2200))
              ? 256
              : 320;

      final baseSeed = math.Random().nextInt(1 << 24) + 1;
      const motionCues = [
        'opening shot, crisp focus, cinematic lighting',
        'smooth forward camera motion, cinematic lighting',
        'dynamic mid-action movement, cinematic lighting',
        'flowing motion continuation, cinematic lighting',
        'sweeping parallax motion, cinematic lighting',
        'closing shot, cohesive lighting',
      ];

      final rawFrames = <Uint8List>[];
      int frameWidth = frameSize;
      int frameHeight = frameSize;

      for (var i = 0; i < keyFrames; i++) {
        if (jobId != _jobId) {
          isGenerating.value = false;
          return null;
        }
        final cue = motionCues[i % motionCues.length];
        final framePrompt = '$prompt, $cue';
        final stageLabel = 'Rendering frame ${i + 1}/$keyFrames…';
        onProgress?.call(i * stepsPerFrame, totalSteps, stageLabel);

        GenerationResult result;
        if (Platform.isIOS) {
          final bytes = await SdFlutterAndroid.generateImage(
            framePrompt,
            steps: stepsPerFrame,
            onProgress: (step, _) => onProgress?.call(
              i * stepsPerFrame + step,
              totalSteps,
              stageLabel,
            ),
          );
          result = GenerationResult(
            rgbBytes: bytes,
            width: 512,
            height: 512,
            error: bytes == null ? 'Frame generation failed on iOS' : null,
          );
        } else {
          await progressSub?.cancel();
          await logSub?.cancel();
          progressSub = _processor!.progressStream.listen((update) {
            onProgress?.call(
              i * stepsPerFrame + update.step,
              totalSteps,
              stageLabel,
            );
          });
          logSub = _processor!.logStream.listen((log) {
            latestLog.value = log.message;
          });

          result = await _processor!.generate(
            prompt: framePrompt,
            width: frameSize,
            height: frameSize,
            steps: stepsPerFrame,
            seed: baseSeed + i,
            cfgScale: 2.0,
          );
        }

        if (result.error != null || result.rgbBytes == null) {
          lastFailureReason = result.error ?? 'Failed rendering frame ${i + 1}.';
          await progressSub?.cancel();
          await logSub?.cancel();
          isGenerating.value = false;
          return null;
        }

        frameWidth = result.width;
        frameHeight = result.height;
        rawFrames.add(Uint8List.fromList(result.rgbBytes!));
      }

      await progressSub?.cancel();
      await logSub?.cancel();

      if (jobId != _jobId || rawFrames.isEmpty) {
        isGenerating.value = false;
        return null;
      }

      onProgress?.call(totalSteps, totalSteps, 'Encoding motion clip…');

      final encoded = await _encodeBlendedGifAsync(
        rawFrames: rawFrames,
        width: frameWidth,
        height: frameHeight,
        subSteps: 2,
        frameDelayCs: 16,
      );

      final gifPath = await _writeGeneratedMediaFile(
        encoded.bytes,
        prefix: 'clip',
        ext: 'gif',
      );

      isGenerating.value = false;
      return LocalVideoResult(
        gifPath: gifPath,
        gifBytes: encoded.bytes,
        frameCount: encoded.frameCount,
        durationMs: encoded.frameCount * 160,
      );
    } catch (e) {
      await progressSub?.cancel();
      await logSub?.cancel();
      isGenerating.value = false;
      lastFailureReason = 'Video clip generation failed: $e';
      Get.find<AppLogService>().error(
        'Local video generation exception',
        details: 'model=${loadedModelName.value}, error=$e',
      );
      return null;
    }
  }

  Future<String> _writeGeneratedMediaFile(
    Uint8List bytes, {
    required String prefix,
    required String ext,
  }) async {
    final docsDir = await getApplicationDocumentsDirectory();
    final mediaDir = Directory('${docsDir.path}/generated_media');
    if (!await mediaDir.exists()) {
      await mediaDir.create(recursive: true);
    }
    final filename =
        '${prefix}_${DateTime.now().millisecondsSinceEpoch}.$ext';
    final file = File('${mediaDir.path}/$filename');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  static Future<Uint8List> _encodeRgbToPngAsync(
    Uint8List rgbBytes,
    int width,
    int height,
  ) {
    final copy = Uint8List.fromList(rgbBytes);
    return Isolate.run(() {
      final image = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: copy.buffer,
        numChannels: 3,
      );
      return Uint8List.fromList(img.encodePng(image));
    });
  }

  static Future<({Uint8List bytes, int frameCount})> _encodeBlendedGifAsync({
    required List<Uint8List> rawFrames,
    required int width,
    required int height,
    required int subSteps,
    required int frameDelayCs,
  }) {
    final copies = rawFrames.map((f) => Uint8List.fromList(f)).toList();
    return Isolate.run(() {
      final encoder = img.GifEncoder(repeat: 0, samplingFactor: 15);
      int count = 0;

      img.Image blendRgb(Uint8List a, Uint8List b, double alpha) {
        final len = a.length;
        final out = Uint8List(len);
        final inv = 1.0 - alpha;
        for (var i = 0; i < len; i++) {
          out[i] = (a[i] * inv + b[i] * alpha).round().clamp(0, 255);
        }
        return img.Image.fromBytes(
          width: width,
          height: height,
          bytes: out.buffer,
          numChannels: 3,
        );
      }

      for (var i = 0; i < copies.length; i++) {
        final current = copies[i];
        final next = copies[(i + 1) % copies.length];
        encoder.addFrame(
          img.Image.fromBytes(
            width: width,
            height: height,
            bytes: current.buffer,
            numChannels: 3,
          ),
          duration: frameDelayCs,
        );
        count++;

        for (var s = 1; s <= subSteps; s++) {
          final alpha = s / (subSteps + 1);
          encoder.addFrame(
            blendRgb(current, next, alpha),
            duration: frameDelayCs,
          );
          count++;
        }
      }

      final gifBytes = encoder.finish() ?? Uint8List(0);
      return (bytes: gifBytes, frameCount: count);
    });
  }
}
