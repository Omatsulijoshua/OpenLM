import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../core/constants.dart';
import 'hive_service.dart';
import 'app_log_service.dart';

/// Cloud API service supporting native and OpenAI-compatible providers.
class CloudService extends GetxService {
  final HiveService _hive = Get.find<HiveService>();

  String get _provider =>
      _hive.getSetting(AppConstants.keyCloudProvider, defaultValue: 'openrouter') ??
      'openrouter';

  String get _apiKey {
    switch (_provider) {
      case 'anthropic':
        return _hive.getSetting(AppConstants.keyAnthropicKey) ?? '';
      case 'google':
        return _hive.getSetting(AppConstants.keyGoogleKey) ?? '';
      case 'kimi':
        return _hive.getSetting(AppConstants.keyKimiKey) ?? '';
      case 'stability':
        return _hive.getSetting(AppConstants.keyStabilityKey) ?? '';
      case 'nvidia':
        return _hive.getSetting(AppConstants.keyNvidiaKey) ?? '';
      case 'openrouter':
        return _hive.getSetting(AppConstants.keyOpenRouterKey) ?? '';
      case 'deepseek':
        return _hive.getSetting(AppConstants.keyDeepSeekKey) ?? '';
      case 'huggingface':
        return _hive.getSetting(AppConstants.keyHuggingFaceKey) ?? '';
      case 'replicate':
        return _hive.getSetting(AppConstants.keyReplicateKey) ?? '';
      case 'fal':
        return _hive.getSetting(AppConstants.keyFalKey) ?? '';
      case 'deepgram':
        return _hive.getSetting(AppConstants.keyDeepgramKey) ?? '';
      case 'custom':
        return _hive.getSetting(AppConstants.keyCustomCloudKey) ?? '';
      default:
        return _hive.getSetting(AppConstants.keyOpenaiKey) ?? '';
    }
  }

  String get _model {
    switch (_provider) {
      case 'anthropic':
        return _hive.getSetting(AppConstants.keyAnthropicModel) ??
            'claude-sonnet-4-6';
      case 'google':
        return _hive.getSetting(AppConstants.keyGoogleModel) ??
            'gemini-2.5-flash';
      case 'kimi':
        return _hive.getSetting(AppConstants.keyKimiModel) ?? 'kimi-k2.6';
      case 'stability':
        return _hive.getSetting(AppConstants.keyStabilityModel) ??
            'sd3.5-flash';
      case 'nvidia':
        return _hive.getSetting(AppConstants.keyNvidiaModel) ??
            'meta/llama-3.1-8b-instruct';
      case 'openrouter':
        return _hive.getSetting(AppConstants.keyOpenRouterModel) ??
            'openai/gpt-4o-mini';
      case 'deepseek':
        return _hive.getSetting(AppConstants.keyDeepSeekModel) ??
            'deepseek-v4-flash';
      case 'huggingface':
        return _hive.getSetting(AppConstants.keyHuggingFaceModel) ??
            'facebook/musicgen-small';
      case 'replicate':
        return _hive.getSetting(AppConstants.keyReplicateModel) ??
            'wan-video/wan-2.1-t2v-480p';
      case 'fal':
        return _hive.getSetting(AppConstants.keyFalModel) ?? 'fal-ai/wan-t2v';
      case 'deepgram':
        return _hive.getSetting(AppConstants.keyDeepgramModel) ??
            'aura-2-thalia-en';
      case 'custom':
        return _hive.getSetting(AppConstants.keyCustomCloudModel) ?? '';
      default:
        return _hive.getSetting(AppConstants.keyOpenaiModel) ?? 'gpt-5.2';
    }
  }

  bool get _isOpenAiAudioModel =>
      _provider == 'openai' && _model.toLowerCase().startsWith('tts-');

  bool get _isGoogleVideoModel =>
      _provider == 'google' && _model.toLowerCase().contains('veo');

  bool get isAudioModel {
    final lower = _model.toLowerCase();
    return _isOpenAiAudioModel ||
        _provider == 'deepgram' ||
        _provider == 'huggingface' ||
        lower.startsWith('aura') ||
        lower.contains('musicgen') ||
        lower.contains('stable-audio') ||
        lower.contains('audioldm') ||
        lower.contains('bark');
  }

  bool get isVideoModel {
    final lower = _model.toLowerCase();
    return _isGoogleVideoModel ||
        lower.contains('t2v') ||
        lower.contains('video') ||
        lower.contains('kling') ||
        lower.contains('ltx-video');
  }

  bool get isConfigured {
    if (_provider == 'custom') {
      final baseUrl =
          _hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '';
      return _apiKey.isNotEmpty && _model.isNotEmpty && baseUrl.isNotEmpty;
    }
    return _apiKey.isNotEmpty;
  }

  http.Client? _activeStreamClient;
  bool _cancelled = false;

  // Without timeouts a stalled connection (captive Wi-Fi, a hung custom
  // endpoint) leaves the chat loading forever.
  static const _connectTimeout = Duration(seconds: 30);
  static const _responseTimeout = Duration(seconds: 120);
  /// Max gap between streamed chunks. Not const so tests can shorten it.
  static Duration streamIdleTimeout = const Duration(seconds: 60);

  Future<http.Response> _post(Uri url,
          {Map<String, String>? headers, Object? body}) =>
      http.post(url, headers: headers, body: body).timeout(_responseTimeout);

  /// Aborts the streaming response or long-running media poll in progress.
  void cancel() {
    _cancelled = true;
    final client = _activeStreamClient;
    _activeStreamClient = null;
    client?.close();
  }

  /// Send a message to the cloud API. Returns the response text.
  /// [messages] is a list of {role, content} maps forming the conversation.
  /// [imageBase64] is optional for multimodal requests.
  Future<String> sendMessage({
    required List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
    void Function(String token)? onToken,
  }) async {
    _cancelled = false;
    if (!isConfigured) {
      return 'ERROR: No API key configured for $_providerLabel. Go to Models → Cloud to add your key.';
    }

    try {
      if (_isOpenAiAudioModel) {
        return await _sendOpenAiSpeech(messages);
      }
      if (_isGoogleVideoModel) {
        return await _sendGoogleVeo(messages);
      }

      if (onToken != null && _supportsStreaming) {
        return await _streamOpenAICompatible(
          endpoint: _openAICompatibleEndpoint,
          providerLabel: _providerLabel,
          messages: messages,
          imageBase64: imageBase64,
          temperature: temperature,
          maxTokens: maxTokens,
          extraHeaders: _openAICompatibleExtraHeaders,
          onToken: onToken,
        );
      }

      switch (_provider) {
        case 'anthropic':
          return await _sendAnthropic(
              messages, imageBase64, temperature, maxTokens);
        case 'google':
          return await _sendGoogle(
              messages, imageBase64, temperature, maxTokens);
        case 'kimi':
          return await _sendKimi(messages, imageBase64, temperature, maxTokens);
        case 'stability':
          return await _sendStability(messages);
        case 'nvidia':
          return await _sendNvidia(
              messages, imageBase64, temperature, maxTokens);
        case 'openrouter':
          return await _sendOpenRouter(
              messages, imageBase64, temperature, maxTokens);
        case 'deepseek':
          return await _sendDeepSeek(
              messages, imageBase64, temperature, maxTokens);
        case 'huggingface':
          return await _sendHuggingFace(messages);
        case 'replicate':
          return await _sendReplicate(messages);
        case 'fal':
          return await _sendFal(messages);
        case 'deepgram':
          return await _sendDeepgram(messages);
        case 'custom':
          return await _sendCustomOpenAICompatible(
              messages, imageBase64, temperature, maxTokens);
        default:
          return await _sendOpenAI(
              messages, imageBase64, temperature, maxTokens);
      }
    } on TimeoutException {
      Get.find<AppLogService>().warning('Cloud API request timed out');
      return "ERROR: $_providerLabel didn't respond in time. Check your "
          'connection and try again.';
    } catch (e) {
      Get.find<AppLogService>().error('Cloud API request failed', details: e);
      return 'ERROR: Cloud API request failed — $e';
    }
  }

  bool get _supportsStreaming =>
      !_isOpenAiAudioModel &&
      (_provider == 'openai' ||
          _provider == 'nvidia' ||
          _provider == 'openrouter' ||
          _provider == 'deepseek' ||
          _provider == 'custom' ||
          _provider == 'kimi');

  String get _openAICompatibleEndpoint {
    switch (_provider) {
      case 'nvidia':
        return '${AppConstants.nvidiaEndpoint}/chat/completions';
      case 'openrouter':
        return '${AppConstants.openRouterEndpoint}/chat/completions';
      case 'deepseek':
        return '${AppConstants.deepSeekEndpoint}/chat/completions';
      case 'custom':
        final baseUrl =
            (_hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '')
                .toString()
                .replaceAll(RegExp(r'/+$'), '');
        return '$baseUrl/chat/completions';
      case 'kimi':
        return AppConstants.kimiEndpoint;
      default:
        return AppConstants.openaiEndpoint;
    }
  }

  String get _providerLabel {
    switch (_provider) {
      case 'nvidia':
        return 'NVIDIA NIM';
      case 'openrouter':
        return 'OpenRouter';
      case 'deepseek':
        return 'DeepSeek';
      case 'google':
        return 'Google Gemini';
      case 'anthropic':
        return 'Anthropic';
      case 'stability':
        return 'Stability AI';
      case 'huggingface':
        return 'Hugging Face';
      case 'replicate':
        return 'Replicate';
      case 'fal':
        return 'fal.ai';
      case 'deepgram':
        return 'Deepgram';
      case 'custom':
        return _hive.getSetting(AppConstants.keyCustomCloudName) ??
            'Custom API';
      case 'kimi':
        return 'Kimi';
      default:
        return 'OpenAI';
    }
  }

  Map<String, String> get _openAICompatibleExtraHeaders {
    if (_provider == 'openrouter') {
      return const {
        'HTTP-Referer': 'https://ai-chat.local',
        'X-Title': 'AI Chat',
      };
    }
    return const {};
  }

  // ─── OpenAI ─────────────────────────────────────

  Future<String> _sendOpenAI(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': msg['content']},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64'}
            },
          ],
        });
      } else {
        apiMessages.add({'role': msg['role'], 'content': msg['content']});
      }
    }

    final response = await _post(
      Uri.parse(AppConstants.openaiEndpoint),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': _model,
        'messages': apiMessages,
        'temperature': temperature ?? AppConstants.defaultTemperature,
        'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      }),
    );

    if (response.statusCode != 200) {
      return 'ERROR: OpenAI returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    return data['choices'][0]['message']['content'] ?? '';
  }

  // ─── Anthropic ──────────────────────────────────

  Future<String> _sendAnthropic(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    // Extract system message
    String? systemMsg;
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'system') {
        systemMsg = msg['content'];
        continue;
      }

      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/jpeg',
                'data': imageBase64,
              }
            },
            {'type': 'text', 'text': msg['content']},
          ],
        });
      } else {
        apiMessages.add({
          'role': msg['role'],
          'content': msg['content'],
        });
      }
    }

    final body = <String, dynamic>{
      'model': _model,
      'messages': apiMessages,
      'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      'temperature': temperature ?? AppConstants.defaultTemperature,
    };
    if (systemMsg != null) body['system'] = systemMsg;

    final response = await _post(
      Uri.parse(AppConstants.anthropicEndpoint),
      headers: {
        'x-api-key': _apiKey,
        'anthropic-version': '2023-06-01',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(body),
    );

    if (response.statusCode != 200) {
      return 'ERROR: Anthropic returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    final content = data['content'] as List;
    return content.isNotEmpty ? content[0]['text'] ?? '' : '';
  }

  // ─── Google Gemini ──────────────────────────────

  Future<String> _sendGoogle(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    final parts = <Map<String, dynamic>>[];

    // Combine all messages into parts
    for (final msg in messages) {
      parts.add({'text': '${msg['role']}: ${msg['content']}'});
    }

    // Add image if present
    if (imageBase64 != null) {
      parts.add({
        'inline_data': {
          'mime_type': 'image/jpeg',
          'data': imageBase64,
        }
      });
    }

    // Key goes in a header, not the URL, so it can't leak via exception
    // messages (http's ClientException includes the full URI).
    final url = '${AppConstants.googleEndpoint}/$_model:generateContent';

    final response = await _post(
      Uri.parse(url),
      headers: {
        'Content-Type': 'application/json',
        'x-goog-api-key': _apiKey,
      },
      body: jsonEncode({
        'contents': [
          {'parts': parts}
        ],
        'generationConfig': {
          'temperature': temperature ?? AppConstants.defaultTemperature,
          'maxOutputTokens': maxTokens ?? AppConstants.defaultMaxTokens,
        },
      }),
    );

    if (response.statusCode != 200) {
      return 'ERROR: Google returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    final candidates = data['candidates'] as List?;
    if (candidates != null && candidates.isNotEmpty) {
      final contentParts = candidates[0]['content']['parts'] as List;
      return contentParts.map((p) => p['text'] ?? '').join('');
    }
    return '';
  }

  // ─── Kimi (Moonshot AI — OpenAI-compatible) ─────

  Future<String> _sendKimi(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      apiMessages.add({'role': msg['role'], 'content': msg['content']});
    }

    final response = await _post(
      Uri.parse(AppConstants.kimiEndpoint),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': _model,
        'messages': apiMessages,
        'temperature': temperature ?? AppConstants.defaultTemperature,
        'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      }),
    );

    if (response.statusCode != 200) {
      return 'ERROR: Kimi returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    return data['choices'][0]['message']['content'] ?? '';
  }

  Future<String> _sendNvidia(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': msg['content']},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64'}
            },
          ],
        });
      } else {
        apiMessages.add({'role': msg['role'], 'content': msg['content']});
      }
    }

    final response = await _post(
      Uri.parse('${AppConstants.nvidiaEndpoint}/chat/completions'),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': _model,
        'messages': apiMessages,
        'temperature': temperature ?? AppConstants.defaultTemperature,
        'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      }),
    );

    if (response.statusCode != 200) {
      return 'ERROR: NVIDIA NIM returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    return data['choices'][0]['message']['content'] ?? '';
  }

  Future<String> _sendOpenRouter(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.openRouterEndpoint}/chat/completions',
      providerLabel: 'OpenRouter',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      extraHeaders: const {
        'HTTP-Referer': 'https://ai-chat.local',
        'X-Title': 'AI Chat',
      },
    );
  }

  Future<String> _sendDeepSeek(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.deepSeekEndpoint}/chat/completions',
      providerLabel: 'DeepSeek',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
    );
  }

  Future<String> _sendCustomOpenAICompatible(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
  ) async {
    final baseUrl = (_hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '')
        .toString()
        .replaceAll(RegExp(r'/+$'), '');
    return _sendOpenAICompatible(
      endpoint: '$baseUrl/chat/completions',
      providerLabel:
          _hive.getSetting(AppConstants.keyCustomCloudName) ?? 'Custom API',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
    );
  }

  Future<String> _sendOpenAICompatible({
    required String endpoint,
    required String providerLabel,
    required List<Map<String, String>> messages,
    required String? imageBase64,
    required double? temperature,
    required int? maxTokens,
    Map<String, String> extraHeaders = const {},
  }) async {
    final apiMessages = <Map<String, dynamic>>[];

    apiMessages.addAll(_buildOpenAICompatibleMessages(messages, imageBase64));

    final response = await _post(
      Uri.parse(endpoint),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
        ...extraHeaders,
      },
      body: jsonEncode({
        'model': _model,
        'messages': apiMessages,
        'temperature': temperature ?? AppConstants.defaultTemperature,
        'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      }),
    );

    if (response.statusCode != 200) {
      return 'ERROR: $providerLabel returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    return data['choices'][0]['message']['content'] ?? '';
  }

  Future<String> _streamOpenAICompatible({
    required String endpoint,
    required String providerLabel,
    required List<Map<String, String>> messages,
    required String? imageBase64,
    required double? temperature,
    required int? maxTokens,
    required void Function(String token) onToken,
    Map<String, String> extraHeaders = const {},
  }) async {
    final request = http.Request('POST', Uri.parse(endpoint));
    request.headers.addAll({
      'Authorization': 'Bearer $_apiKey',
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      ...extraHeaders,
    });
    request.body = jsonEncode({
      'model': _model,
      'messages': _buildOpenAICompatibleMessages(messages, imageBase64),
      'temperature': temperature ?? AppConstants.defaultTemperature,
      'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      'stream': true,
    });

    final client = http.Client();
    _activeStreamClient = client;
    try {
      final response = await client.send(request).timeout(_connectTimeout);
      if (response.statusCode != 200) {
        final body = await response.stream.bytesToString();
        return 'ERROR: $providerLabel returned ${response.statusCode} — $body';
      }

      final buffer = StringBuffer();
      final lines = response.stream
          .timeout(streamIdleTimeout)
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      // Providers can fail after the 200 (rate limits, moderation, upstream
      // errors) by sending an error event, or just drop the connection. Track
      // both so they aren't shown as a normal, complete reply.
      var finished = false;
      String? streamError;

      await for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || !trimmed.startsWith('data:')) continue;

        final payload = trimmed.substring(5).trim();
        if (payload == '[DONE]') {
          finished = true;
          break;
        }

        Map? data;
        try {
          final decoded = jsonDecode(payload);
          if (decoded is Map) data = decoded;
        } catch (_) {
          continue; // Malformed keep-alive chunk.
        }
        if (data == null) continue;

        final error = data['error'];
        if (error != null) {
          streamError = error is Map
              ? '${error['message'] ?? error['code'] ?? error}'
              : '$error';
          break;
        }

        final choices = data['choices'];
        final choice =
            choices is List && choices.isNotEmpty ? choices.first : null;
        if (choice is! Map) continue;
        if (choice['finish_reason'] != null) finished = true;
        final delta = choice['delta'];
        final token = delta is Map ? delta['content']?.toString() : null;
        if (token != null && token.isNotEmpty) {
          buffer.write(token);
          onToken(token);
        }
      }

      final text = buffer.toString();
      if (streamError != null) {
        return text.isEmpty
            ? 'ERROR: $providerLabel returned an error — $streamError'
            : '$text\n\n⚠️ $providerLabel stopped with an error: $streamError';
      }
      if (text.isEmpty) {
        return 'ERROR: $providerLabel returned an empty response.';
      }
      if (!finished) {
        return '$text\n\n⚠️ The response was cut off before it finished.';
      }
      return text;
    } finally {
      if (identical(_activeStreamClient, client)) _activeStreamClient = null;
      client.close();
    }
  }

  List<Map<String, dynamic>> _buildOpenAICompatibleMessages(
    List<Map<String, String>> messages,
    String? imageBase64,
  ) {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': msg['content']},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64'}
            },
          ],
        });
      } else {
        apiMessages.add({'role': msg['role'], 'content': msg['content']});
      }
    }

    return apiMessages;
  }

  // ─── Stability AI (Image Generation) ────────────

  Future<String> _sendStability(
    List<Map<String, String>> messages,
  ) async {
    // Extract the latest user prompt for the image generation
    final userMessages = messages.where((m) => m['role'] == 'user').toList();
    if (userMessages.isEmpty) {
      return 'ERROR: No user prompt found for image generation.';
    }

    final prompt = userMessages.last['content'] ?? '';

    // Create a multipart request since stability AI v2beta uses multipart/form-data
    var request = http.MultipartRequest(
        'POST', Uri.parse(AppConstants.stabilityEndpoint));
    request.headers.addAll({
      'Authorization': 'Bearer $_apiKey',
      'Accept': 'application/json',
    });

    request.fields['prompt'] = prompt;
    request.fields['model'] = _model;
    request.fields['output_format'] = 'jpeg';

    final response = await request.send().timeout(_responseTimeout);
    final responseBody =
        await response.stream.bytesToString().timeout(_responseTimeout);

    if (response.statusCode != 200) {
      return 'ERROR: Stability AI returned ${response.statusCode} — $responseBody';
    }

    final data = jsonDecode(responseBody);
    final base64Image = data['image'];
    if (base64Image != null) {
      return '[IMAGE_BASE64]$base64Image';
    }

    return 'ERROR: No image generated.';
  }

  // ─── Cloud Audio & Video Generation ─────────────

  String _latestUserPrompt(List<Map<String, String>> messages) {
    final userMessages = messages.where((m) => m['role'] == 'user').toList();
    return userMessages.isEmpty ? '' : (userMessages.last['content'] ?? '').trim();
  }

  Future<String> _saveGeneratedMedia(
    Uint8List bytes, {
    required String prefix,
    required String ext,
  }) async {
    final docsDir = await getApplicationDocumentsDirectory();
    final mediaDir = Directory('${docsDir.path}/generated_media');
    if (!await mediaDir.exists()) {
      await mediaDir.create(recursive: true);
    }
    final path =
        '${mediaDir.path}/${prefix}_${DateTime.now().millisecondsSinceEpoch}.$ext';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  Future<String> _sendOpenAiSpeech(List<Map<String, String>> messages) async {
    final prompt = _latestUserPrompt(messages);
    if (prompt.isEmpty) {
      return 'ERROR: Enter text to synthesize into speech.';
    }

    final response = await _post(
      Uri.parse('https://api.openai.com/v1/audio/speech'),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': _model,
        'input': prompt,
        'voice': 'alloy',
        'response_format': 'mp3',
      }),
    );

    if (response.statusCode != 200) {
      return 'ERROR: OpenAI Speech returned ${response.statusCode} — ${response.body}';
    }

    final path = await _saveGeneratedMedia(
      response.bodyBytes,
      prefix: 'speech',
      ext: 'mp3',
    );
    return '[AUDIO_FILE]$path';
  }

  Future<String> _sendDeepgram(List<Map<String, String>> messages) async {
    final prompt = _latestUserPrompt(messages);
    if (prompt.isEmpty) {
      return 'ERROR: Enter text to synthesize with Deepgram Aura.';
    }

    final voiceModel = _model.trim().isEmpty ? 'aura-2-thalia-en' : _model.trim();
    final uri = Uri.parse(AppConstants.deepgramSpeakEndpoint)
        .replace(queryParameters: {'model': voiceModel});

    final response = await _post(
      uri,
      headers: {
        'Authorization': 'Token $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'text': prompt}),
    );

    if (response.statusCode != 200) {
      return 'ERROR: Deepgram returned ${response.statusCode} — ${response.body}';
    }

    final path = await _saveGeneratedMedia(
      response.bodyBytes,
      prefix: 'deepgram_audio',
      ext: 'mp3',
    );
    return '[AUDIO_FILE]$path';
  }

  Future<String> _sendHuggingFace(List<Map<String, String>> messages) async {
    final prompt = _latestUserPrompt(messages);
    if (prompt.isEmpty) {
      return 'ERROR: Enter a prompt for Hugging Face generation.';
    }

    final url = Uri.parse('${AppConstants.huggingFaceEndpoint}/$_model');
    http.Response response = await _post(
      url,
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'inputs': prompt}),
    );

    // Cold serverless models often respond 503 with estimated_time — retry once.
    if (response.statusCode == 503 && !_cancelled) {
      await Future.delayed(const Duration(seconds: 6));
      if (_cancelled) return 'Generation stopped.';
      response = await _post(
        url,
        headers: {
          'Authorization': 'Bearer $_apiKey',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'inputs': prompt}),
      );
    }

    if (response.statusCode != 200) {
      return 'ERROR: Hugging Face returned ${response.statusCode} — ${response.body}';
    }

    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.contains('video')) {
      final path = await _saveGeneratedMedia(
        response.bodyBytes,
        prefix: 'hf_video',
        ext: 'mp4',
      );
      return '[VIDEO_FILE]$path';
    }

    final ext = contentType.contains('mpeg') || contentType.contains('mp3')
        ? 'mp3'
        : contentType.contains('wav')
            ? 'wav'
            : contentType.contains('ogg')
                ? 'ogg'
                : 'flac';
    final path = await _saveGeneratedMedia(
      response.bodyBytes,
      prefix: 'hf_audio',
      ext: ext,
    );
    return '[AUDIO_FILE]$path';
  }

  Map<String, dynamic>? _asMap(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : null;

  Future<String> _sendGoogleVeo(List<Map<String, String>> messages) async {
    final prompt = _latestUserPrompt(messages);
    if (prompt.isEmpty) {
      return 'ERROR: Enter a video prompt for Google Veo.';
    }

    final startUrl = Uri.parse(
        '${AppConstants.googleEndpoint}/$_model:predictLongRunning');
    final startResp = await _post(
      startUrl,
      headers: {
        'Content-Type': 'application/json',
        'x-goog-api-key': _apiKey,
      },
      body: jsonEncode({
        'instances': [
          {'prompt': prompt},
        ],
        'parameters': {
          'aspectRatio': '16:9',
          'personGeneration': 'allow_adult',
        },
      }),
    );

    if (startResp.statusCode != 200) {
      return 'ERROR: Google Veo returned ${startResp.statusCode} — ${startResp.body}';
    }

    final startData = jsonDecode(startResp.body);
    final opName = startData['name']?.toString();
    if (opName == null || opName.isEmpty) {
      return 'ERROR: Google Veo did not return an operation ID.';
    }

    final pollUrl = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/$opName');

    for (var attempt = 0; attempt < 48; attempt++) {
      if (_cancelled) return 'Generation stopped.';
      await Future.delayed(const Duration(seconds: 5));
      if (_cancelled) return 'Generation stopped.';

      final pollResp = await http.get(
        pollUrl,
        headers: {'x-goog-api-key': _apiKey},
      ).timeout(_connectTimeout);
      if (pollResp.statusCode != 200) {
        return 'ERROR: Google Veo polling failed (${pollResp.statusCode}) — ${pollResp.body}';
      }
      final pollData = jsonDecode(pollResp.body);
      if (pollData['done'] == true) {
        if (pollData['error'] != null) {
          return 'ERROR: Google Veo failed — ${pollData['error']}';
        }
        final responseMap = _asMap(pollData['response']);
        final genVideoResp = _asMap(responseMap?['generateVideoResponse']);
        final samples = genVideoResp?['generatedSamples'] as List?;
        final firstSample =
            samples != null && samples.isNotEmpty ? _asMap(samples.first) : null;
        final videoMap = _asMap(firstSample?['video']);
        final uriStr = videoMap?['uri']?.toString();
        if (uriStr == null || uriStr.isEmpty) {
          return 'ERROR: Google Veo finished without a video URL.';
        }
        final videoResp = await http.get(
          Uri.parse(uriStr),
          headers: {'x-goog-api-key': _apiKey},
        ).timeout(_responseTimeout);
        if (videoResp.statusCode != 200) {
          return 'ERROR: Failed to download Veo video (${videoResp.statusCode}).';
        }
        final path = await _saveGeneratedMedia(
          videoResp.bodyBytes,
          prefix: 'veo_video',
          ext: 'mp4',
        );
        return '[VIDEO_FILE]$path';
      }
    }

    return 'ERROR: Google Veo video generation timed out after 4 minutes.';
  }

  Future<String> _sendReplicate(List<Map<String, String>> messages) async {
    final prompt = _latestUserPrompt(messages);
    if (prompt.isEmpty) {
      return 'ERROR: Enter a prompt for Replicate.';
    }

    final url =
        Uri.parse('${AppConstants.replicateEndpoint}/models/$_model/predictions');
    final startResp = await _post(
      url,
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
        'Prefer': 'wait=60',
      },
      body: jsonEncode({
        'input': {'prompt': prompt},
      }),
    );

    if (startResp.statusCode != 200 && startResp.statusCode != 201) {
      return 'ERROR: Replicate returned ${startResp.statusCode} — ${startResp.body}';
    }

    var prediction = jsonDecode(startResp.body) as Map<String, dynamic>;
    var status = prediction['status']?.toString() ?? '';
    final pollUrlStr = _asMap(prediction['urls'])?['get']?.toString();

    for (var attempt = 0;
        attempt < 48 && status != 'succeeded' && status != 'failed' && status != 'canceled';
        attempt++) {
      if (_cancelled) return 'Generation stopped.';
      if (pollUrlStr == null || pollUrlStr.isEmpty) break;
      await Future.delayed(const Duration(seconds: 4));
      if (_cancelled) return 'Generation stopped.';
      final pollResp = await http.get(
        Uri.parse(pollUrlStr),
        headers: {'Authorization': 'Bearer $_apiKey'},
      ).timeout(_connectTimeout);
      if (pollResp.statusCode != 200) break;
      prediction = jsonDecode(pollResp.body) as Map<String, dynamic>;
      status = prediction['status']?.toString() ?? '';
    }

    if (status != 'succeeded') {
      final err = prediction['error'] ?? status;
      return 'ERROR: Replicate generation did not succeed ($err).';
    }

    final output = prediction['output'];
    String? outputUrl;
    if (output is String) {
      outputUrl = output;
    } else if (output is List && output.isNotEmpty) {
      outputUrl = output.first?.toString();
    }
    if (outputUrl == null || outputUrl.isEmpty) {
      return 'ERROR: Replicate returned no downloadable output URL.';
    }

    return _downloadCloudMediaUrl(outputUrl, defaultVideo: isVideoModel);
  }

  Future<String> _sendFal(List<Map<String, String>> messages) async {
    final prompt = _latestUserPrompt(messages);
    if (prompt.isEmpty) {
      return 'ERROR: Enter a prompt for fal.ai.';
    }

    final submitResp = await _post(
      Uri.parse('${AppConstants.falQueueEndpoint}/$_model'),
      headers: {
        'Authorization': 'Key $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'prompt': prompt}),
    );

    if (submitResp.statusCode != 200 && submitResp.statusCode != 201) {
      return 'ERROR: fal.ai returned ${submitResp.statusCode} — ${submitResp.body}';
    }

    final submitData = jsonDecode(submitResp.body) as Map<String, dynamic>;
    final statusUrl = submitData['status_url']?.toString();
    final responseUrl = submitData['response_url']?.toString();

    if (statusUrl != null && statusUrl.isNotEmpty) {
      for (var attempt = 0; attempt < 60; attempt++) {
        if (_cancelled) return 'Generation stopped.';
        await Future.delayed(const Duration(seconds: 4));
        if (_cancelled) return 'Generation stopped.';
        final statusResp = await http.get(
          Uri.parse(statusUrl),
          headers: {'Authorization': 'Key $_apiKey'},
        ).timeout(_connectTimeout);
        if (statusResp.statusCode != 200) continue;
        final statusJson = jsonDecode(statusResp.body);
        final status = statusJson['status']?.toString() ?? '';
        if (status == 'COMPLETED') break;
        if (status == 'FAILED') {
          return 'ERROR: fal.ai job failed — ${statusResp.body}';
        }
      }
    }

    Map<String, dynamic> finalJson = submitData;
    if (responseUrl != null && responseUrl.isNotEmpty) {
      final resResp = await http.get(
        Uri.parse(responseUrl),
        headers: {'Authorization': 'Key $_apiKey'},
      ).timeout(_responseTimeout);
      if (resResp.statusCode != 200) {
        return 'ERROR: fal.ai result fetch failed (${resResp.statusCode}) — ${resResp.body}';
      }
      finalJson = jsonDecode(resResp.body) as Map<String, dynamic>;
    }

    final videoUrl = _asMap(finalJson['video'])?['url']?.toString();
    if (videoUrl != null && videoUrl.isNotEmpty) {
      return _downloadCloudMediaUrl(videoUrl, defaultVideo: true);
    }
    final audioUrl = _asMap(finalJson['audio_file'])?['url']?.toString() ??
        _asMap(finalJson['audio'])?['url']?.toString();
    if (audioUrl != null && audioUrl.isNotEmpty) {
      return _downloadCloudMediaUrl(audioUrl, defaultVideo: false);
    }

    return 'ERROR: fal.ai finished without a video or audio URL.';
  }

  Future<String> _downloadCloudMediaUrl(
    String url, {
    required bool defaultVideo,
  }) async {
    final resp = await http.get(Uri.parse(url)).timeout(_responseTimeout);
    if (resp.statusCode != 200) {
      return 'ERROR: Failed to download generated media (${resp.statusCode}).';
    }
    final lowerUrl = url.toLowerCase();
    final contentType = (resp.headers['content-type'] ?? '').toLowerCase();
    final isVideo = contentType.contains('video') ||
        lowerUrl.contains('.mp4') ||
        lowerUrl.contains('.webm') ||
        (defaultVideo && !contentType.contains('audio'));
    if (isVideo) {
      final path = await _saveGeneratedMedia(
        resp.bodyBytes,
        prefix: 'cloud_video',
        ext: 'mp4',
      );
      return '[VIDEO_FILE]$path';
    }
    final ext = lowerUrl.contains('.mp3') || contentType.contains('mpeg')
        ? 'mp3'
        : lowerUrl.contains('.flac')
            ? 'flac'
            : lowerUrl.contains('.ogg')
                ? 'ogg'
                : 'wav';
    final path = await _saveGeneratedMedia(
      resp.bodyBytes,
      prefix: 'cloud_audio',
      ext: ext,
    );
    return '[AUDIO_FILE]$path';
  }
}
