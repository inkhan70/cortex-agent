import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';

void main() {
  group('LlmService Gemini online call (mocked)', () {
    test('hits /v1beta/models/gemini-3.8-flash:generateContent and parses 200',
        () async {
      late http.Request captured;
      final mock = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'text':
                          '## Plan\nBuild a weather app.\n\n## Code\n```dart\nvoid main() {}\n```',
                    }
                  ]
                }
              }
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final llm = LlmService(client: mock);
      final response = await llm.generate(
        idea: 'Build a weather app',
        settings: const AppSettings(
          mode: AgentMode.online,
          provider: LlmProvider.gemini,
          apiKey: 'test-key-123',
        ),
      );

      // Endpoint + model string verification matching LlmService.
      expect(captured.url.host, 'generativelanguage.googleapis.com');
      expect(captured.url.path, '/v1beta/models/gemini-3.8-flash:generateContent');
      expect(captured.headers['x-goog-api-key'], 'test-key-123');

      // Payload structure verification.
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['contents'], isA<List>());
      final parts = (body['contents'] as List).first['parts'] as List;
      expect(parts.first['text'], contains('User request:Build a weather app'));

      // Response parsing verification.
      expect(response.plan, contains('weather'));
      expect(response.code, contains('void main()'));
      expect(response.source, 'cloud');
    });

    test('surfaces a clear error with status code on non-200', () async {
      final mock = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'error': {
              'message': 'models/gemini-3.8-flash is not found',
            }
          }),
          404,
          headers: {'content-type': 'application/json'},
        );
      });

      final llm = LlmService(client: mock);
      await expectLater(
        llm.generate(
          idea: 'Build a chat app',
          settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.gemini,
            apiKey: 'test-key-123',
          ),
        ),
        throwsA(isA<LlmUnavailableException>()
            .having((e) => e.message, 'message', contains('404'))),
      );
    });
  });
}
