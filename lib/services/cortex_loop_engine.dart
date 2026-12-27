import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/app_settings.dart';
import '../models/offline_model.dart';
import 'device_capability_service.dart';
import 'offline_llm_service.dart';
import 'terminal_command_service.dart';

class LlmUnavailableException implements Exception {
  final String message;
  LlmUnavailableException(this.message);
  @override
  String toString() => message;
}

/// Online (Gemini / GPT / Claude / OpenRouter / DeepSeek) and offline LLM
/// access for the Cortex AI Agent.
///
/// Every cloud branch validates its API key before issuing a request and
/// surfaces the raw HTTP status code plus the provider's error message so
/// failures are debuggable instead of silent.
class LlmService {
  // Model IDs live here: providers retire them, so update in one place.
  static const geminiModel = 'gemini-3.8-flash';
  static const openAiModel = 'gpt-6-luna';
  static const claudeModel = 'claude-sonnet-5-6';
  static const deepSeekModel = 'deepseek-flash';
  static const openRouterModel = 'qwen/qwen-2.5-coder-32b-instruct';
  static const _maxOutputTokens = 8192;
  static const _requestTimeout = Duration(seconds: 120);

  final http.Client _client;
  final Future<bool> Function()? _networkProbe;

  /// Optional probe for the device's RAM profile, wired by AppController.
  /// When set, local models are refused before the native load if their RAM
  /// floor exceeds what the device can safely spare, and the context window
  /// is scaled to total RAM so the KV cache cannot starve the weights.
  DeviceCapabilities? Function()? capabilityProbe;

  /// Largest context window worth allocating for [caps]. The KV cache grows
  /// linearly with the window; on small phones an 8K window can add hundreds
  /// of MB on top of the model weights and push the device into swapping.
  static int _contextCapFor(DeviceCapabilities caps) {
    if (!caps.hasReliableRam) return 32768; // unknown RAM: do not constrain
    if (caps.totalRamMb < 4096) return 2048;
    if (caps.totalRamMb < 6144) return 4096;
    if (caps.totalRamMb < 8192) return 6144;
    return 32768;
  }

  LlmService({
    http.Client? client,
    Future<bool> Function()? networkProbe,
  })  : _client = client ?? http.Client(),
        _networkProbe = networkProbe;

  Future<bool> hasNetwork() async {
    final probe = _networkProbe;
    if (probe != null) return probe();

    try {
      final result = await InternetAddress.lookup('google.com')
          .timeout(const Duration(seconds: 4));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<CortexResponse> generate({
    required String idea,
    required AppSettings settings,
  }) async {
    final online = settings.mode == AgentMode.online ||
        (settings.mode == AgentMode.auto && await hasNetwork());

    if (online) {
      try {
        CortexResponse response =
            await _tryMultiProviderGeneration(idea, settings);

        if (_isCodingPrompt(idea) && response.code.trim().isEmpty) {
          final webSnippets = await _searchOnlineCodeSnippets(idea);
          if (webSnippets.isNotEmpty) {
            try {
              response = await _fixCodeWithWebSnippets(
                idea: idea,
                snippets: webSnippets,
                settings: settings,
              );
            } on LlmUnavailableException catch (e) {
              // Keep the first answer; the retry is only an improvement.
              _log('Snippet-assisted retry failed: ${e.message}');
            }
          }
        }

        return response;
      } on LlmUnavailableException catch (cloudError) {
        // Auto mode is explicitly documented as cloud-first with offline
        // fallback. A provider outage (such as Gemini's transient 503 shown
        // in the original screenshot) must not strand the whole prompt.
        if (settings.mode != AgentMode.auto ||
            settings.provider == LlmProvider.local) {
          rethrow;
        }

        if (settings.hasOfflineModel) {
          try {
            return await _callLocal(idea, settings);
          } on LlmUnavailableException catch (e) {
            _log('Selected local model unavailable after cloud failure: ${e.message}');
          }
        }

        return CortexResponse(
          plan: 'Cloud provider unavailable, so no AI answer was generated.\n\n'
              'Reason: ${cloudError.message}\n\n'
              'Check the API key and account balance for '
              '${settings.provider.label} in Settings, and your internet '
              'connection.',
          code: '',
          language: 'dart',
          source: 'offline',
        );
      } catch (e) {
        throw LlmUnavailableException(
          'Agent pipeline encountered an error: ${e.toString().split('\n').first}',
        );
      }
    }

    // Offline path. Prefer a real on-device model when the user has selected
    // one, and fall back to the built-in deterministic generator when the model
    // is missing or the device cannot load it, so the agent keeps working.
    //
    // The Local provider is the exception: when it was chosen explicitly the
    // failure is surfaced instead. The user asked for on-device inference, so
    // silently swapping in the built-in template would look like the model ran
    // and would hide the real problem (missing file, not enough RAM, a build
    // without the native runtime).
    if (settings.provider == LlmProvider.local) {
      return await _callLocal(idea, settings);
    }

    // A cloud provider that merely happens to have a model attached (offline
    // mode) still degrades gracefully rather than failing the whole prompt.
    if (settings.hasOfflineModel) {
      try {
        return await _callLocal(idea, settings);
      } on LlmUnavailableException catch (e) {
        _log('Local model unavailable, using built-in offline generator: ${e.message}');
      }
    }

    return _offlineGenerate(idea);
  }

  Future<CortexResponse> _tryMultiProviderGeneration(
    String idea,
    AppSettings settings,
  ) async {
    try {
      return await _dispatch(idea, settings);
    } on TimeoutException {
      throw LlmUnavailableException(
        '${settings.provider.label} did not answer in time.',
      );
    } on SocketException catch (e) {
      throw LlmUnavailableException('Network error: ${e.message}');
    } on http.ClientException catch (e) {
      throw LlmUnavailableException('Network error: ${e.message}');
    }
  }

  Future<CortexResponse> _dispatch(String idea, AppSettings settings) async {
    final provider = settings.provider;

    switch (provider) {
      case LlmProvider.gemini:
        return await _callGemini(idea, settings);
      case LlmProvider.claude:
        return await _callClaude(idea, settings);
      case LlmProvider.openai:
        return await _callOpenAI(idea, settings);
      case LlmProvider.deepseek:
        return await _callDeepSeek(idea, settings);
      case LlmProvider.openRouter:
        return await _callOpenRouter(idea, settings);
      case LlmProvider.local:
        return await _callLocal(idea, settings);
    }
  }

  /// Runs the selected on-device GGUF model.
  ///
  /// Needs no network and no API key, but requires a model to have been
  /// downloaded or imported from the Model Library first. Every failure is
  /// raised as [LlmUnavailableException] carrying the step the user must take,
  /// so the UI never surfaces a bare stack trace.
  Future<CortexResponse> _callLocal(String idea, AppSettings settings) async {
    final engine = OfflineInference.engine;

    if (!engine.isSupported) {
      throw LlmUnavailableException(
        'On-device inference is not available in this build. ${engine.backendInfo}',
      );
    }

    final path = (settings.offlineModelPath ?? '').trim();
    if (path.isEmpty) {
      throw LlmUnavailableException(
        'No offline model is selected. Open Settings, go to the Model Library, '
        'download a model (Qwen2.5-Coder 1.5B suits most phones) and select it '
        'to run without a network.',
      );
    }

    final nCtx = _localContextWindow(settings);

    try {
      _assertModelFitsDeviceRam(settings);
      if (engine.loadedModelPath != path) {
        await engine.loadModel(
          path,
          nCtx: nCtx,
          nThreads: _preferredThreadCount(),
        );
      }

      final buffer = StringBuffer();
      await for (final piece in engine.streamChat(
        systemPrompt: _systemPrompt,
        userMessage: idea,
        temperature: 0.7,
        maxTokens: 1024,
      )) {
        buffer.write(piece);
      }

      final text = buffer.toString().trim();
      if (text.isEmpty) {
        throw LlmUnavailableException(
          'The local model returned an empty response. Try a shorter prompt, or '
          'pick a larger model from the Model Library.',
        );
      }

      final parsed = _parseCloudResponse(text);
      return CortexResponse(
        plan: parsed.plan.isEmpty ? text : parsed.plan,
        code: parsed.code,
        language: parsed.language,
        source: 'local',
        commands: parsed.commands,
      );
    } on OfflineInferenceException catch (e) {
      throw LlmUnavailableException(e.message);
    } finally {
      // Free the resident weights between prompts when the user opted out of
      // keeping the model loaded: on 2-4 GB devices a resident model is the
      // difference between a responsive phone and a wedged one.
      if (!settings.keepModelLoaded) {
        try {
          await engine.unload();
        } catch (_) {
          // Unloading must never mask the original generation result/error.
        }
      }
    }
  }

  /// Throws before the native load when the selected model's RAM floor
  /// exceeds what the device can safely spare. Loading anyway would push the
  /// device into paging and appear as a full hang, which is far worse than a
  /// clear message pointing at a smaller model.
  void _assertModelFitsDeviceRam(AppSettings settings) {
    final caps = capabilityProbe?.call();
    if (caps == null || !caps.hasReliableRam) return;
    final id = settings.offlineModelId;
    if (id == null || id.isEmpty) return;
    final model = OfflineModelRegistry.byId(id);
    if (model == null) return; // imported GGUF: unknown floor, let it try.
    if (model.minRamMb <= caps.ramBudgetMb) return;

    throw LlmUnavailableException(
      '${model.displayName} needs about ${model.minRamLabel} of free RAM, but this '
      'device currently has ${(caps.ramBudgetMb / 1024).toStringAsFixed(1)} GB '
      'usable. Pick a smaller model from the Model Library (Qwen2.5-Coder 1.5B '
      'suits most phones), or close background apps and try again.',
    );
  }

  /// The context window to allocate for the selected local model: the
  /// user's setting, capped by total device RAM so the KV cache cannot eat
  /// memory the weights themselves need.
  int _localContextWindow(AppSettings settings) {
    final caps = capabilityProbe?.call();
    if (caps == null || !caps.hasReliableRam) return settings.offlineModelContext;
    final cap = _contextCapFor(caps);
    return settings.offlineModelContext < cap
        ? settings.offlineModelContext
        : cap;
  }

  /// Streams the local model's reply token by token.
  ///
  /// Exposed so the chat screen can render live output from the Local provider
  /// without waiting for the whole completion.
  Stream<String> streamLocal(AppSettings settings, String idea) async* {
    final engine = OfflineInference.engine;
    if (!engine.isSupported) {
      throw LlmUnavailableException(
        'On-device inference is not available in this build. ${engine.backendInfo}',
      );
    }

    final path = (settings.offlineModelPath ?? '').trim();
    if (path.isEmpty) {
      throw LlmUnavailableException(
        'No offline model is selected. Open the Model Library in Settings to add one.',
      );
    }

    _assertModelFitsDeviceRam(settings);
    if (engine.loadedModelPath != path) {
      await engine.loadModel(
        path,
        nCtx: _localContextWindow(settings),
        nThreads: _preferredThreadCount(),
      );
    }

    try {
      yield* engine.streamChat(
        systemPrompt: _systemPrompt,
        userMessage: idea,
        temperature: 0.7,
        maxTokens: 1024,
      );
    } finally {
      if (!settings.keepModelLoaded) {
        try {
          await engine.unload();
        } catch (_) {
          // Unloading must never mask the original generation result/error.
        }
      }
    }
  }

  /// Leaves headroom for the UI thread on smaller devices: never more than half
  /// the reported cores, and never fewer than two.
  int _preferredThreadCount() {
    final cores = Platform.numberOfProcessors;
    final half = cores ~/ 2;
    if (half < 2) return 2;
    return half > 8 ? 8 : half;
  }

  /// Guards every cloud call: a blank key produces an actionable message
  /// instead of an opaque HTTP 401 from the provider.
  String _requireKey(
    String rawKey,
    String providerLabel,
    AppSettings settings,
  ) {
    final key = rawKey.trim();
    if (key.isEmpty) {
      throw LlmUnavailableException(
        'Missing $providerLabel API key. Open Settings, select '
        '${settings.provider.label} and paste your key to use online mode.',
      );
    }
    return key;
  }

  Future<CortexResponse> _callGemini(String idea, AppSettings settings) async {
    final key = _requireKey(
      settings.apiKeyFor(LlmProvider.gemini),
      LlmProvider.gemini.label,
      settings,
    );

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/'
      '$geminiModel:generateContent',
    );
    final body = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': '$_systemPrompt\n\nUser request:$idea'}
          ]
        }
      ],
      'generationConfig': {'maxOutputTokens': _maxOutputTokens},
    });

    final resp = await _postWithTransientRetry(
      uri,
      // Header, not query string: URLs end up in logs and error messages.
      headers: {'Content-Type': 'application/json', 'x-goog-api-key': key},
      body: body,
    );

    if (resp.statusCode != 200) {
      _logHttpFailure('Gemini', uri, resp);
      throw LlmUnavailableException(
        'Gemini API error ${resp.statusCode}: ${_safeJson(resp.body)}',
      );
    }

    final json = _decodeObjectOrThrow('Gemini', resp.body);
    final text = _extractTextFromCandidate(_asList(json['candidates']));
    if (text.trim().isEmpty) {
      throw LlmUnavailableException(
        'Gemini returned an empty response. The model may be unavailable for '
        'your API key, or the request was blocked.',
      );
    }
    return _parseCloudResponse(text);
  }

  Future<CortexResponse> _callOpenRouter(
      String idea, AppSettings settings) async {
    final key = _requireKey(
      settings.apiKeyFor(LlmProvider.openRouter),
      LlmProvider.openRouter.label,
      settings,
    );
    final uri = Uri.parse('https://openrouter.ai/api/v1/chat/completions');

    final body = jsonEncode({
      'model': openRouterModel,
      'messages': [
        {'role': 'system', 'content': _systemPrompt},
        {'role': 'user', 'content': idea},
      ],
      'temperature': 0.7,
      'max_tokens': _maxOutputTokens,
    });

    final resp = await _client.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
      },
      body: body,
    ).timeout(_requestTimeout);

    if (resp.statusCode != 200) {
      _logHttpFailure('OpenRouter', uri, resp);
      throw LlmUnavailableException(
        'OpenRouter error ${resp.statusCode}: ${_safeJson(resp.body)}',
      );
    }

    final json = _decodeObjectOrThrow('OpenRouter', resp.body);
    final text = _extractTextFromChoices(_asList(json['choices']));
    if (text.trim().isEmpty) {
      throw LlmUnavailableException(
        'OpenRouter returned an empty completion for model $openRouterModel.',
      );
    }
    return _parseCloudResponse(text);
  }

  Future<CortexResponse> _callOpenAI(String idea, AppSettings settings) async {
    final key = _requireKey(
      settings.apiKeyFor(LlmProvider.openai),
      'OpenAI',
      settings,
    );
    final uri = Uri.parse('https://api.openai.com/v1/chat/completions');

    final body = jsonEncode({
      'model': openAiModel,
      'messages': [
        {'role': 'system', 'content': _systemPrompt},
        {'role': 'user', 'content': idea},
      ],
      // Reasoning models reject `max_tokens` and custom temperatures.
      'max_completion_tokens': _maxOutputTokens,
    });

    final resp = await _client.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
      },
      body: body,
    ).timeout(_requestTimeout);

    if (resp.statusCode != 200) {
      _logHttpFailure('OpenAI', uri, resp);
      throw LlmUnavailableException(
        'OpenAI error ${resp.statusCode}: ${_safeJson(resp.body)}',
      );
    }

    final json = _decodeObjectOrThrow('OpenAI', resp.body);
    final text = _extractTextFromChoices(_asList(json['choices']));
    if (text.trim().isEmpty) {
      throw LlmUnavailableException('OpenAI returned an empty completion.');
    }
    return _parseCloudResponse(text);
  }

  Future<CortexResponse> _callClaude(String idea, AppSettings settings) async {
    final key = _requireKey(
      settings.apiKeyFor(LlmProvider.claude),
      'Claude',
      settings,
    );
    final uri = Uri.parse('https://api.anthropic.com/v1/messages');

    final body = jsonEncode({
      'model': claudeModel,
      'max_tokens': _maxOutputTokens,
      'system': _systemPrompt,
      'messages': [
        {'role': 'user', 'content': idea},
      ],
    });

    final resp = await _client.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'x-api-key': key,
        'anthropic-version': '2023-06-01',
      },
      body: body,
    ).timeout(_requestTimeout);

    if (resp.statusCode != 200) {
      _logHttpFailure('Claude', uri, resp);
      throw LlmUnavailableException(
        'Claude error ${resp.statusCode}: ${_safeJson(resp.body)}',
      );
    }

    final json = _decodeObjectOrThrow('Claude', resp.body);
    final blocks = _asList(json['content']);
    final text = blocks
        .whereType<Map<dynamic, dynamic>>()
        .where((b) => b['type'] == 'text')
        .map((b) => b['text']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .join('\n');

    if (text.trim().isEmpty) {
      throw LlmUnavailableException('Claude returned an empty message.');
    }
    return _parseCloudResponse(text);
  }

  Future<CortexResponse> _callDeepSeek(String idea, AppSettings settings) async {
    final key = _requireKey(
      settings.apiKeyFor(LlmProvider.deepseek),
      LlmProvider.deepseek.label,
      settings,
    );
    final uri = Uri.parse('https://api.deepseek.com/v1/chat/completions');

    final body = jsonEncode({
      'model': deepSeekModel,
      'messages': [
        {'role': 'system', 'content': _systemPrompt},
        {'role': 'user', 'content': idea},
      ],
      'temperature': 0.7,
      'max_tokens': _maxOutputTokens,
    });

    final resp = await _client.post(
      uri,
      headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $key',
      },
      body: body,
    ).timeout(_requestTimeout);

    if (resp.statusCode != 200) {
      _logHttpFailure('DeepSeek', uri, resp);
      throw LlmUnavailableException(
        'DeepSeek error ${resp.statusCode}: ${_safeJson(resp.body)}',
      );
    }

    final json = _decodeObjectOrThrow('DeepSeek', resp.body);
    final text = _extractTextFromChoices(_asList(json['choices']));
    if (text.trim().isEmpty) {
      throw LlmUnavailableException('DeepSeek returned an empty completion.');
    }
    return _parseCloudResponse(text);
  }

  /// Retries transient upstream saturation and gateway failures. The backoff
  /// is intentionally short enough for the chat UI, while avoiding an
  /// immediate retry storm when a provider reports 429/5xx.
  Future<http.Response> _postWithTransientRetry(
    Uri uri, {
    required Map<String, String> headers,
    required String body,
  }) async {
    const retryable = {408, 429, 500, 502, 503, 504};
    const maxAttempts = 3;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final response = await _client
          .post(uri, headers: headers, body: body)
          .timeout(_requestTimeout);
      if (!retryable.contains(response.statusCode) || attempt == maxAttempts) {
        return response;
      }
      await Future<void>.delayed(Duration(milliseconds: 350 * attempt));
    }

    // The loop always returns from the final attempt.
    throw StateError('Transient request retry loop did not return.');
  }

  Future<String> _searchOnlineCodeSnippets(String query) async {
    try {
      final searchUri = Uri.parse(
        'https://html.duckduckgo.com/html/?q=${Uri.encodeComponent('$query flutter dart example snippet')}',
      );

      final resp = await _client.get(
        searchUri,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
        },
      ).timeout(const Duration(seconds: 10));

      if (resp.statusCode == 200) {
        final exp =
            RegExp(r'<a class="result__snippet[^>]*>(.*?)<\/a>', dotAll: true);
        final matches = exp.allMatches(resp.body);
        return matches
            .map((m) =>
                m.group(1)?.replaceAll(RegExp(r'<[^>]*>'), '').trim() ?? '')
            .where((s) => s.isNotEmpty)
            .take(3)
            .join('\n\n');
      }
    } catch (e) {
      _log('Web snippet search skipped: $e');
    }
    return '';
  }

  Future<CortexResponse> _fixCodeWithWebSnippets({
    required String idea,
    required String snippets,
    required AppSettings settings,
  }) async {
    final patchPrompt = '''
The initial generation did not yield a valid code block.
Here are reference code snippets searched from the web:
---
$snippets
---
Using these reference snippets, build a complete, runnable code solution for the following request:
"$idea"

Format your response with a "## Plan" section and a "## Code" section inside ```dart ``` blocks.
''';

    return await _tryMultiProviderGeneration(patchPrompt, settings);
  }

  bool _isCodingPrompt(String prompt) {
    final lower = prompt.toLowerCase();
    return lower.contains('build') ||
        lower.contains('create') ||
        lower.contains('code') ||
        lower.contains('flutter') ||
        lower.contains('app') ||
        lower.contains('function') ||
        lower.contains('fix');
  }

  String get _systemPrompt =>
      'You are Cortex, an autonomous dev agent. '
      'If the user asks for code, apps, or features, provide a short plan under "## Plan" '
      'and a complete code frame in fenced blocks (```dart ... ```). '
      'When the request needs executable verification, add a "## Commands" section '
      'with one direct command per line using exactly one of these phases: '
      'resolve, lint, test, build. Example: "test: dart test". '
      'Never use shell operators, pipes, redirects, command substitution, or '
      'destructive commands. '
      'If the request is a simple greeting or general talk, respond conversationally.';

  /// Parses a cloud reply into plan + code.
  ///
  /// Tolerant of CRLF line endings and of replies whose closing fence was cut
  /// off by a token limit — both of which used to make the whole response fall
  /// through to the "no code" path.
  CortexResponse _parseCloudResponse(String text) {
    final normalized =
        text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    String code = '';
    String language = 'dart';
    String plan = normalized;
    final commands = ProcessTerminalCommandExecutor.parse(normalized);

    final closed = RegExp(r'```[ \t]*([A-Za-z0-9_+#.-]*)[ \t]*\n([\s\S]*?)```')
        .firstMatch(normalized);

    if (closed != null) {
      language = _normalizeLanguage(closed.group(1));
      code = (closed.group(2) ?? '').trim();
      plan = normalized.replaceRange(closed.start, closed.end, '');
    } else if (normalized.contains('```')) {
      // Unterminated fence (truncated output): salvage what we have.
      final open =
          RegExp(r'```[ \t]*([A-Za-z0-9_+#.-]*)[ \t]*\n?').firstMatch(normalized);
      if (open != null) {
        language = _normalizeLanguage(open.group(1));
        code = normalized.substring(open.end).trim();
        plan = normalized.substring(0, open.start);
      }
    }

    plan = plan.replaceAll('## Plan', '').trim();
    plan = plan
        .replaceFirst(RegExp(r'##\s*Commands[\s\S]*$', caseSensitive: false), '')
        .trim();

    return CortexResponse(
      plan: plan,
      code: code,
      language: language,
      source: 'cloud',
      commands: commands,
    );
  }

  /// Maps common fence aliases onto languages the highlighter understands,
  /// defaulting to `dart` when the tag is missing or unrecognised.
  String _normalizeLanguage(String? raw) {
    final tag = (raw ?? '').trim().toLowerCase();
    switch (tag) {
      case 'js':
      case 'node':
        return 'javascript';
      case 'ts':
        return 'typescript';
      case 'py':
        return 'python';
      case 'sh':
      case 'shell':
      case 'zsh':
        return 'bash';
      case 'yml':
        return 'yaml';
      case '':
        return 'dart';
      default:
        return tag;
    }
  }

  CortexResponse _offlineGenerate(String idea) {
    return CortexResponse(
      plan: 'Offline generation mode selected for: $idea',
      code: '// Offline code fallback\nvoid main() { print("Hello Cortex"); }',
      language: 'dart',
      source: 'offline',
    );
  }

  /// Decodes a response body into a JSON object, converting malformed payloads
  /// into a clear [LlmUnavailableException] instead of a raw cast error.
  Map<String, dynamic> _decodeObjectOrThrow(String provider, String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      throw const FormatException('root element is not a JSON object');
    } catch (e) {
      throw LlmUnavailableException(
        '$provider returned a malformed response: ${_safeJson(body)}',
      );
    }
  }

  List<dynamic> _asList(Object? value) =>
      value is List ? value : const <dynamic>[];

  /// Pulls the human-readable error out of a provider error payload, falling
  /// back to a truncated raw body.
  String _safeJson(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['error'] is Map) {
        final msg = (j['error'] as Map)['message']?.toString();
        if (msg != null && msg.isNotEmpty) return msg;
      }
      if (j is Map && j['message'] != null) {
        return j['message'].toString();
      }
    } catch (_) {
      // Not JSON — fall through to the raw body.
    }
    final flat = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length > 200 ? '${flat.substring(0, 200)}…' : flat;
  }

  String _extractTextFromCandidate(List<dynamic>? candidates) {
    if (candidates == null || candidates.isEmpty) return '';
    final first = candidates.first;
    if (first is! Map) return '';
    final content = first['content'];
    if (content is! Map) return '';
    final parts = content['parts'];
    if (parts is! List || parts.isEmpty) return '';
    // Thinking models can return several parts; keep every answer part.
    return parts
        .whereType<Map<dynamic, dynamic>>()
        .where((p) => p['thought'] != true)
        .map((p) => p['text']?.toString() ?? '')
        .join();
  }

  String _extractTextFromChoices(List<dynamic>? choices) {
    if (choices == null || choices.isEmpty) return '';
    final first = choices.first;
    if (first is! Map) return '';
    final message = first['message'];
    if (message is! Map) return '';
    return message['content']?.toString() ?? '';
  }

  /// Emits the raw HTTP status and body so a failing provider call can be
  /// diagnosed from the logs. Debug builds only — release stays silent.
  void _logHttpFailure(String provider, Uri uri, http.Response resp) {
    if (!kDebugMode) return;
    debugPrint(
      'LlmService[$provider] HTTP ${resp.statusCode} ${resp.request?.method ?? 'POST'} '
      '${uri.path} → ${_safeJson(resp.body)}',
    );
  }

  void _log(String message) {
    if (kDebugMode) debugPrint('LlmService: $message');
  }
}

class CortexResponse {
  final String plan;
  final String code;
  final String language;
  final String source;
  final List<TerminalCommand> commands;

  const CortexResponse({
    required this.plan,
    required this.code,
    required this.language,
    required this.source,
    this.commands = const <TerminalCommand>[],
  });
}

/// Deterministic local generator used when the agent runs without network or
/// without an API key.
///
/// Kept as a single public entry point so the chat composer and the cloud path
/// produce identical offline output and can be exercised from tests.
class OfflineEngine {
  static CortexResponse generate(String idea) {
    return CortexResponse(
      plan: 'Offline generation mode selected for: $idea',
      code: '// Offline code fallback\n'
          'void main() { print("Hello Cortex"); }',
      language: 'dart',
      source: 'offline',
    );
  }
}
