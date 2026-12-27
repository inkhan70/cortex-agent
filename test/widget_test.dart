import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';

void main() {
  group('LlmService offline generation', () {
    late LlmService llm;

    setUp(() {
      final mockClient = MockClient((_) async => http.Response('{}', 500));
      llm = LlmService(client: mockClient);
    });

    test('offline mode returns a plan and code without network', () async {
      final response = await llm.generate(
        idea: 'Build a habit tracker app',
        settings: const AppSettings(mode: AgentMode.offline),
      );

      expect(response.plan, isNotEmpty);
      expect(response.code, isNotEmpty);
      expect(response.language, 'dart');
      expect(response.source, 'offline');
    });

    test('offline plan returns response payload for given prompt', () async {
      final response = await llm.generate(
        idea: 'Create a weather app',
        settings: const AppSettings(mode: AgentMode.offline),
      );
      expect(response.plan, contains('weather app'));
    });

    test('online mode without API key throws a clear error', () async {
      await expectLater(
        llm.generate(
          idea: 'Build a chat app',
          settings: const AppSettings(
            mode: AgentMode.online,
            provider: LlmProvider.gemini,
            apiKey: '',
          ),
        ),
        throwsA(isA<LlmUnavailableException>()
            .having((e) => e.message, 'message', contains('Missing Gemini API key'))),
      );
    });
  });
}
