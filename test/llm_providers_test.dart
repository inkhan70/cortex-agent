import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';

/// Verifies request construction (endpoint, method, headers, payload) and
/// error handling for every cloud provider, using mocked HTTP.
void main() {
  const geminiOk = '{"candidates":[{"content":{"parts":[{"text":'
      '"## Plan\\nDo the thing.\\n## Code\\n```dart\\nvoid main() {}\\n```"}]}}]}';

  String openAiStyleOk(String model) => jsonEncode({
        'model': model,
        'choices': [
          {
            'message': {
              'role': 'assistant',
              'content': '## Plan\nDo the thing.\n## Code\n```dart\nvoid main() {}\n```',
            }
          }
        ],
      });

  group('Gemini provider', () {
    test('posts to the v1 stable endpoint with the model in the path', () async {
      late http.Request req;
      final llm = LlmService(client: MockClient((r) async {
        req = r;
        return http.Response(geminiOk, 200,
            headers: {'content-type': 'application/json'});
      }));

      final res = await llm.generate(
        idea: 'Build a weather app',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.gemini,
            apiKey: 'k-123'),
      );

      expect(req.method, 'POST');
      expect(req.url.host, 'generativelanguage.googleapis.com');
      expect(req.url.path, '/v1beta/models/gemini-3.8-flash:generateContent');
      expect(req.headers['x-goog-api-key'], 'k-123');
      expect(req.url.query, isEmpty);

      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['contents'], isA<List>());
      expect(body['generationConfig'], isA<Map>());
      expect(res.source, 'cloud');
      expect(res.code, contains('void main()'));
    });

    test('empty API key gives an actionable error, no HTTP call', () async {
      var called = false;
      final llm = LlmService(client: MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }));

      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online, provider: LlmProvider.gemini),
        ),
        throwsA(isA<LlmUnavailableException>().having(
            (e) => e.message, 'message', contains('Missing Gemini API key'))),
      );
      expect(called, isFalse);
    });
  });

  group('OpenAI provider', () {
    test('bearer auth + gpt-6-luna payload', () async {
      late http.Request req;
      final llm = LlmService(client: MockClient((r) async {
        req = r;
        return http.Response(openAiStyleOk('gpt-6-luna'), 200,
            headers: {'content-type': 'application/json'});
      }));

      await llm.generate(
        idea: 'Build a notes app',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.openai,
            openAiApiKey: 'sk-test'),
      );

      expect(req.url.toString(), 'https://api.openai.com/v1/chat/completions');
      expect(req.headers['Authorization'], 'Bearer sk-test');
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['model'], 'gpt-6-luna');
      expect((body['messages'] as List).length, 2);
    });

    test('missing key throws instead of an opaque 401', () async {
      final llm = LlmService(client: MockClient(
          (_) async => http.Response('{}', 401)));
      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online, provider: LlmProvider.openai),
        ),
        throwsA(isA<LlmUnavailableException>().having(
            (e) => e.message, 'message', contains('Missing OpenAI API key'))),
      );
    });

    test('does not use Gemini legacy key for OpenAI', () async {
      final llm = LlmService(client: MockClient(
          (_) async => http.Response('{}', 401)));
      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.openai,
            apiKey: 'gemini-key',
          ),
        ),
        throwsA(isA<LlmUnavailableException>().having(
            (e) => e.message, 'message', contains('Missing OpenAI API key'))),
      );
    });
  });

  group('Claude provider', () {
    test('x-api-key + anthropic-version headers and own key field', () async {
      late http.Request req;
      final llm = LlmService(client: MockClient((r) async {
        req = r;
        return http.Response(
          jsonEncode({
            'content': [
              {
                'type': 'text',
                'text': '## Plan\nDo it.\n## Code\n```dart\nvoid main() {}\n```',
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }));

      final res = await llm.generate(
        idea: 'Build a chat app',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.claude,
            claudeApiKey: 'sk-ant-1'),
      );

      expect(req.url.toString(), 'https://api.anthropic.com/v1/messages');
      expect(req.headers['x-api-key'], 'sk-ant-1');
      expect(req.headers['anthropic-version'], '2023-06-01');
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['model'], 'claude-sonnet-5-6');
      expect(body['system'], isNotEmpty);
      expect(res.code, contains('void main()'));
    });

    test('Claude key is read from claudeApiKey, not apiKey', () async {
      final llm = LlmService(client: MockClient(
          (_) async => http.Response('{}', 500)));
      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online,
              provider: LlmProvider.claude,
              apiKey: 'wrong-field'),
        ),
        throwsA(isA<LlmUnavailableException>().having(
            (e) => e.message, 'message', contains('Missing Claude API key'))),
      );
    });
  });

  group('DeepSeek provider', () {
    test('bearer auth + deepseek-flash payload', () async {
      late http.Request req;
      final llm = LlmService(client: MockClient((r) async {
        req = r;
        return http.Response(openAiStyleOk('deepseek-flash'), 200,
            headers: {'content-type': 'application/json'});
      }));

      await llm.generate(
        idea: 'Build a tracker',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.deepseek,
            deepSeekApiKey: 'ds-1'),
      );

      expect(req.url.toString(), 'https://api.deepseek.com/v1/chat/completions');
      expect(req.headers['Authorization'], 'Bearer ds-1');
      expect((jsonDecode(req.body) as Map)['model'], 'deepseek-flash');
    });
  });

  group('OpenRouter provider', () {
    test('bearer auth + coder model payload', () async {
      late http.Request req;
      final llm = LlmService(client: MockClient((r) async {
        req = r;
        return http.Response(openAiStyleOk('qwen/qwen-2.5-coder-32b-instruct'),
            200,
            headers: {'content-type': 'application/json'});
      }));

      await llm.generate(
        idea: 'Build a game',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.openRouter,
            openRouterApiKey: 'or-1'),
      );

      expect(req.url.toString(), 'https://openrouter.ai/api/v1/chat/completions');
      expect(req.headers['Authorization'], 'Bearer or-1');
      expect(
        (jsonDecode(req.body) as Map)['model'],
        'qwen/qwen-2.5-coder-32b-instruct',
      );
    });
  });

  group('Malformed / error responses', () {
    test('non-JSON body produces a clear malformed-response error', () async {
      final llm = LlmService(client: MockClient((_) async => http.Response(
            '<html>gateway error</html>',
            200,
            headers: {'content-type': 'text/html'},
          )));

      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online,
              provider: LlmProvider.gemini,
              apiKey: 'k'),
        ),
        throwsA(isA<LlmUnavailableException>().having((e) => e.message,
            'message', contains('malformed response'))),
      );
    });

    test('JSON array instead of object does not crash with a cast error',
        () async {
      final llm = LlmService(client: MockClient(
          (_) async => http.Response('[1,2,3]', 200)));

      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online,
              provider: LlmProvider.openai,
              openAiApiKey: 'k'),
        ),
        throwsA(isA<LlmUnavailableException>()),
      );
    });

    test('200 with no candidates reports an empty response', () async {
      final llm = LlmService(client: MockClient(
          (_) async => http.Response('{"candidates":[]}', 200)));

      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online,
              provider: LlmProvider.gemini,
              apiKey: 'k'),
        ),
        throwsA(isA<LlmUnavailableException>().having(
            (e) => e.message, 'message', contains('empty response'))),
      );
    });

    test('HTTP failure surfaces the status code and provider message', () async {
      final llm = LlmService(client: MockClient((_) async => http.Response(
            jsonEncode({
              'error': {'message': 'quota exceeded'}
            }),
            429,
          )));

      await expectLater(
        llm.generate(
          idea: 'x',
          settings: const AppSettings(
              mode: AgentMode.online,
              provider: LlmProvider.gemini,
              apiKey: 'k'),
        ),
        throwsA(isA<LlmUnavailableException>().having(
            (e) => e.message, 'message', allOf(contains('429'), contains('quota exceeded')))),
      );
    });
  });

  group('Response parsing', () {
    test('handles CRLF line endings around the code fence', () async {
      final crlf = jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'text':
                      '## Plan\r\nMake it.\r\n\r\n```dart\r\nvoid main() {\r\n}\r\n```\r\n',
                }
              ]
            }
          }
        ]
      });

      final llm = LlmService(client: MockClient((_) async => http.Response(
          crlf, 200, headers: {'content-type': 'application/json'})));

      final res = await llm.generate(
        idea: 'Build it',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.gemini,
            apiKey: 'k'),
      );

      expect(res.code, contains('void main()'));
      expect(res.code, isNot(contains('```')));
      expect(res.language, 'dart');
    });

    test('salvages code from a truncated (unterminated) fence', () async {
      final truncated = jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': '## Plan\nStep one.\n```dart\nvoid main() { print(1); }'}
              ]
            }
          }
        ]
      });

      final llm = LlmService(client: MockClient((_) async => http.Response(
          truncated, 200, headers: {'content-type': 'application/json'})));

      final res = await llm.generate(
        idea: 'Build it',
        settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.gemini,
            apiKey: 'k'),
      );

      expect(res.code, contains('void main()'));
      expect(res.plan, contains('Step one'));
    });
  });

  group('Offline engine', () {
    test('produces a deterministic plan + code without any request', () {
      final res = OfflineEngine.generate('Build a habit tracker');
      expect(res.source, 'offline');
      expect(res.language, 'dart');
      expect(res.plan, contains('Build a habit tracker'));
      expect(res.code, contains('void main()'));
    });
  });

  group('Auto fallback', () {
    test('falls back after transient Gemini saturation', () async {
      var calls = 0;
      final llm = LlmService(client: MockClient((_) async {
        calls++;
        return http.Response(
          jsonEncode({
            'error': {'message': 'temporarily overloaded'}
          }),
          503,
        );
      }), networkProbe: () async => true);

      final res = await llm.generate(
        idea: 'Say hello',
        settings: const AppSettings(
          mode: AgentMode.auto,
          provider: LlmProvider.gemini,
          apiKey: 'gemini-key',
        ),
      );

      expect(calls, 3);
      expect(res.source, 'offline');
      expect(res.plan, contains('Cloud provider unavailable'));
    });
  });
}
