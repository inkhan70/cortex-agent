import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/services/cortex_loop_engine.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';
import 'package:cortex_ai_agent/services/memory_service.dart';

/// Tests for the optional minimemory integration:
///  1. MemoryService never throws on any failure mode (down, slow,
///     malformed, non-200, error payloads).
///  2. The Loop Engine augments prompts with memory context ONLY when
///     enabled and available, and always keeps the user request verbatim.
///  3. A cloud-shaped reply helper so engine runs complete normally.
void main() {
  String richReply() {
    const code = 'class App extends StatelessWidget {\n'
        '  const App({super.key});\n'
        '  @override\n'
        '  Widget build(BuildContext context) {\n'
        '    return const MaterialApp(home: Scaffold());\n'
        '  }\n'
        '}\n';
    return '## Plan\nBuild a rich app with several components.\n\n'
        '## Code\n```dart\n$code```\n';
  }

  String jsonEscape(String s) {
    final escaped = s
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n');
    return '"$escaped"';
  }

  group('MemoryService', () {
    test('health returns true for a healthy service', () async {
      final client = MockClient((req) async => http.Response(
          '{"status":"SUCCESS","service":"cortex-memory-api","ok":true,'
          '"minimemory_version":"0.8.0","domains":{"science":3,"nature":2}}',
          200,
          headers: {'content-type': 'application/json'}));
      final svc = MemoryService(client: client);
      expect(await svc.health(), isTrue);
      final detail = await svc.healthDetail();
      expect(detail.available, isTrue);
      expect(detail.domains['science'], 3);
      expect(detail.totalMemories, 5);
    });

    test('health returns false for non-200, malformed JSON, and errors',
        () async {
      final badCode = MockClient((req) async => http.Response('{}', 503));
      expect(await MemoryService(client: badCode).health(), isFalse);

      final badJson = MockClient((req) async => http.Response('not json', 200));
      expect(await MemoryService(client: badJson).health(), isFalse);

      final throwing = MockClient((req) async => throw Exception('boom'));
      final svc = MemoryService(client: throwing);
      expect(await svc.health(), isFalse);
      expect((await svc.healthDetail()).available, isFalse);
    });

    test('health respects the timeout instead of hanging', () async {
      final slow = MockClient((req) async {
        await Future<void>.delayed(const Duration(seconds: 2));
        return http.Response('{"ok":true}', 200);
      });
      final svc =
          MemoryService(client: slow, timeout: const Duration(milliseconds: 30));
      expect(await svc.health(), isFalse);
    });

    test('recall parses domains and evidence', () async {
      final client = MockClient((req) async {
        expect(req.url.path, '/memory/recall');
        return http.Response(
            '{"status":"SUCCESS","query":"q","domains":["nature","science"],'
            '"results":[{"id":1,"content":"Forests are ecosystems.",'
            '"memory_type":"semantic","source":"book","confidence":0.94,'
            '"importance":0.5,"score":0.8,"domain":"nature"}]}',
            200,
            headers: {'content-type': 'application/json'});
      });
      final recall = await MemoryService(client: client)
          .recall('How do forests work?');
      expect(recall, isNotNull);
      expect(recall!.domains, ['nature', 'science']);
      expect(recall.results, hasLength(1));
      expect(recall.results.first.content, 'Forests are ecosystems.');
      expect(recall.results.first.domain, 'nature');
      expect(recall.results.first.confidence, 0.94);
    });

    test('recall returns null for ERROR status, malformed body and downtime',
        () async {
      final err = MockClient((req) async => http.Response(
          '{"status":"ERROR","error":"bad"}', 400,
          headers: {'content-type': 'application/json'}));
      expect(await MemoryService(client: err).recall('q'), isNull);

      final empty = MockClient((req) async => http.Response(
          '{"status":"EMPTY_MEMORY","query":"q","domains":[],"results":[]}',
          200,
          headers: {'content-type': 'application/json'}));
      final recall = await MemoryService(client: empty).recall('q');
      expect(recall, isNotNull);
      expect(recall!.isEmpty, isTrue);

      final down = MockClient((req) async => throw Exception('refused'));
      expect(await MemoryService(client: down).recall('q'), isNull);
    });

    test('search forwards the optional domain filter', () async {
      String? seenPath;
      String? seenBody;
      final client = MockClient((req) async {
        seenPath = req.url.path;
        seenBody = req.body;
        return http.Response(
            '{"status":"SUCCESS","query":"q","results":[{"id":2,'
            '"content":"Trees absorb carbon dioxide.",'
            '"memory_type":"semantic","source":"book","confidence":0.93,'
            '"importance":0.5,"score":0.7,"domain":"nature"}]}',
            200,
            headers: {'content-type': 'application/json'});
      });
      final items =
          await MemoryService(client: client).search('trees', domain: 'nature');
      expect(seenPath, '/memory/search');
      expect(seenBody, contains('"domain":"nature"'));
      expect(items, hasLength(1));
      expect(items.first.content, contains('carbon dioxide'));
    });

    test('remember returns true only on REMEMBERED', () async {
      final ok = MockClient((req) async {
        expect(req.url.path, '/memory/remember');
        return http.Response(
            '{"status":"REMEMBERED","id":7,"domain":"science","kind":"memory"}',
            200,
            headers: {'content-type': 'application/json'});
      });
      expect(await MemoryService(client: ok).remember('Fact', domain: 'science'),
          isTrue);

      final down = MockClient((req) async => throw Exception('refused'));
      expect(await MemoryService(client: down).remember('Fact'), isFalse);

      expect(await MemoryService(client: ok).remember('   '), isFalse);
    });

    test('rememberQna stores question/answer pairs', () async {
      String? body;
      final client = MockClient((req) async {
        body = req.body;
        return http.Response(
            '{"status":"REMEMBERED","id":1,"domain":"qna","kind":"qna"}',
            200,
            headers: {'content-type': 'application/json'});
      });
      expect(
          await MemoryService(client: client)
              .rememberQna('What is SQLite?', 'Embedded SQL database.'),
          isTrue);
      expect(body, contains('What is SQLite?'));
      expect(body, contains('Embedded SQL database.'));
    });

    test('bundle returns the framed context and forwards limits', () async {
      String? body;
      final client = MockClient((req) async {
        body = req.body;
        return http.Response(
            '{"status":"SUCCESS","query":"q","domains":["environment"],'
            '"memory_context":"[ENVIRONMENT]\\n- Deforestation releases carbon. (source=report, confidence=0.9)",'
            '"evidence_count":1}',
            200,
            headers: {'content-type': 'application/json'});
      });
      final ctx = await MemoryService(client: client)
          .bundle('How do forests affect climate?', maxContextChars: 300);
      expect(body, contains('"max_context_chars":300'));
      expect(ctx, startsWith('[ENVIRONMENT]'));
      expect(ctx, isNot(contains('How do forests affect climate?')));
    });

    test('bundle returns null for EMPTY_MEMORY and for downtime', () async {
      final empty = MockClient((req) async => http.Response(
          '{"status":"EMPTY_MEMORY","query":"q","domains":[],'
          '"memory_context":"","evidence_count":0}',
          200,
          headers: {'content-type': 'application/json'}));
      expect(await MemoryService(client: empty).bundle('q'), isNull);

      final down = MockClient((req) async => throw Exception('refused'));
      expect(await MemoryService(client: down).bundle('q'), isNull);
    });

    test('configure updates the endpoint', () async {
      String? seen;
      final client = MockClient((req) async {
        seen = req.url.toString();
        return http.Response('{"ok":true}', 200);
      });
      final svc = MemoryService(client: client);
      svc.configure(endpoint: 'http://192.168.1.5:9000');
      await svc.health();
      expect(seen, 'http://192.168.1.5:9000/health');
    });
  });

  group('Cortex Loop + memory integration', () {
    LlmService capturingLlm(List<String> capturedIdeas) {
      return LlmService(client: MockClient((req) async {
        capturedIdeas.add(req.body);
        return http.Response(
            '{"candidates":[{"content":{"parts":[{"text":${jsonEscape(richReply())}}]}}]}',
            200,
            headers: {'content-type': 'application/json'});
      }));
    }

    MemoryService memoryReturning(String context) {
      return MemoryService(client: MockClient((req) async {
        expect(req.url.path, '/memory/bundle');
        return http.Response(
            '{"status":"SUCCESS","query":"q","domains":["science"],'
            '"memory_context":"$context","evidence_count":1}',
            200,
            headers: {'content-type': 'application/json'});
      }));
    }

    test('memory context is prepended and the user request kept verbatim',
        () async {
      final ideas = <String>[];
      final engine = CortexLoopEngine(
        llm: capturingLlm(ideas),
        memory: memoryReturning('[SCIENCE]\\n- Photosynthesis converts light. (source=book, confidence=0.95)'),
      );
      engine.settings = const AppSettings(
        mode: AgentMode.online,
        provider: LlmProvider.gemini,
        apiKey: 'k',
        memoryEnabled: true,
      );

      final res = await engine.run('Build a dashboard app');

      expect(res.code, isNotEmpty);
      expect(ideas, isNotEmpty);
      final sent = ideas.first;
      expect(sent, contains('MEMORY CONTEXT:'));
      expect(sent, contains('[SCIENCE]'));
      expect(sent, contains('Photosynthesis converts light.'));
      // The original question is always preserved verbatim.
      expect(sent, contains('USER REQUEST:'));
      expect(sent, contains('Build a dashboard app'));
    });

    test('memory disabled leaves the prompt exactly as before', () async {
      final ideas = <String>[];
      final engine = CortexLoopEngine(
        llm: capturingLlm(ideas),
        memory: memoryReturning('[SCIENCE]\\n- Should not appear'),
      );
      engine.settings = const AppSettings(
        mode: AgentMode.online,
        provider: LlmProvider.gemini,
        apiKey: 'k',
        memoryEnabled: false,
      );

      final res = await engine.run('Build a dashboard app');

      expect(res.code, isNotEmpty);
      expect(ideas.first, isNot(contains('MEMORY CONTEXT:')));
      expect(ideas.first, isNot(contains('Should not appear')));
      expect(ideas.first, contains('Build a dashboard app'));
    });

    test('memory service being down never blocks the loop', () async {
      final ideas = <String>[];
      final dead = MemoryService(
          client: MockClient((req) async => throw Exception('refused')),
          timeout: const Duration(milliseconds: 20));
      final engine = CortexLoopEngine(llm: capturingLlm(ideas), memory: dead);
      engine.settings = const AppSettings(
        mode: AgentMode.online,
        provider: LlmProvider.gemini,
        apiKey: 'k',
        memoryEnabled: true,
      );

      final res = await engine.run('Build a dashboard app');

      // The loop completes normally with the unmodified prompt.
      expect(res.code, isNotEmpty);
      expect(engine.lastError, isNull);
      expect(ideas.first, contains('Build a dashboard app'));
      expect(ideas.first, isNot(contains('MEMORY CONTEXT:')));
    });
  });
}
