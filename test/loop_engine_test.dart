import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/models/loop_step.dart';
import 'package:cortex_ai_agent/services/cortex_loop_engine.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';

/// Exercises the Cortex Loop state machine: step progression, self-evaluation
/// scoring, the threshold gate and the automatic correction rounds.
void main() {
  /// A cloud-shaped reply that scores high enough to pass on round 1
  /// (plan + code + `class` + >250 chars + cloud source = 100).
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

  /// A reply that scores 60/100: a plan but no code block at all, which is
  /// exactly the situation the correction loop exists to fix.
  String weakReply() => '## Plan\nJust a sketch, no code yet.';

  LlmService serviceReturning(String text, {int callsBeforeOk = 0}) {
    var calls = 0;
    return LlmService(client: MockClient((_) async {
      calls++;
      final body = calls <= callsBeforeOk ? weakReply() : text;
      return http.Response(
        '{"candidates":[{"content":{"parts":[{"text":${_json(body)}}]}}]}',
        200,
        headers: {'content-type': 'application/json'},
      );
    }));
  }

  group('Cortex Loop', () {
    test('runs every step and passes a high-scoring response', () async {
      final engine = CortexLoopEngine(llm: serviceReturning(richReply()));
      engine.settings = const AppSettings(
          mode: AgentMode.online, provider: LlmProvider.gemini, apiKey: 'k');

      final res = await engine.run('Build a dashboard app');

      expect(res.code, isNotEmpty);
      expect(engine.isRunning, isFalse);
      expect(engine.currentPhase, 'done');
      expect(engine.lastError, isNull);

      // All eight workflow steps must be present and none left pending.
      expect(engine.steps.length, 8);
      for (final step in engine.steps) {
        expect(step.status, isNot(LoopStepStatus.pending),
            reason: 'step ${step.id} never ran');
      }

      expect(engine.evaluation.passed, isTrue);
      expect(engine.evaluation.score, greaterThanOrEqualTo(80));
      expect(engine.correctionRounds, 1);
    });

    test('honours a lowered threshold', () async {
      final engine = CortexLoopEngine(llm: serviceReturning(weakReply()));
      engine.threshold = 50;
      engine.settings = const AppSettings(
          mode: AgentMode.online, provider: LlmProvider.gemini, apiKey: 'k');

      await engine.run('Build a tiny app');

      // Weak reply scores 85 (plan + code + class? no + cloud) -> above 50.
      expect(engine.evaluation.passed, isTrue);
      expect(engine.evaluation.threshold, 50);
    });

    test('enters correction rounds when below threshold and then recovers',
        () async {
      // First call is weak, subsequent calls are rich -> correction succeeds.
      final engine =
          CortexLoopEngine(llm: serviceReturning(richReply(), callsBeforeOk: 1));
      engine.settings = const AppSettings(
          mode: AgentMode.online, provider: LlmProvider.gemini, apiKey: 'k');

      await engine.run('Build a recovery app');

      expect(engine.correctionRounds, greaterThanOrEqualTo(2));
      expect(engine.evaluation.passed, isTrue);
    });

    test('caps the correction loop and reports failure when it cannot pass',
        () async {
      final engine = CortexLoopEngine(llm: serviceReturning(weakReply()));
      engine.threshold = 100; // unreachable for the weak reply
      engine.settings = const AppSettings(
          mode: AgentMode.online, provider: LlmProvider.gemini, apiKey: 'k');

      await engine.run('Build an impossible app');

      expect(engine.correctionRounds, 3);
      expect(engine.evaluation.passed, isFalse);
      final deploy = engine.steps.firstWhere((s) => s.id == 'deploy');
      expect(deploy.status, LoopStepStatus.failed);
    });

    test('offline mode still completes the loop with an offline response',
        () async {
      final engine = LlmService(client: MockClient((_) async {
        throw Exception('network must not be used');
      }));
      final loop = CortexLoopEngine(llm: engine);
      loop.settings = const AppSettings(mode: AgentMode.offline);

      final res = await loop.run('Build an offline app');

      expect(res.source, 'offline');
      expect(loop.currentPhase, 'done');
    });

    test('missing key fails the generate step and records the error', () async {
      final loop = CortexLoopEngine(llm: LlmService(
          client: MockClient((_) async => http.Response('{}', 200))));
      loop.settings = const AppSettings(
          mode: AgentMode.online, provider: LlmProvider.gemini);

      await expectLater(
        loop.run('Build something'),
        throwsA(isA<LlmUnavailableException>()),
      );

      expect(loop.lastError, contains('Missing Gemini API key'));
      expect(loop.currentPhase, 'error');
      expect(loop.isRunning, isFalse);
      final generate = loop.steps.firstWhere((s) => s.id == 'generate');
      expect(generate.status, LoopStepStatus.failed);
    });

    test('flags unbalanced braces in the test step', () async {
      const bad =
          '## Plan\nBroken.\n\n## Code\n```dart\nvoid main() { if (true) { }\n```';
      final body =
          '{"candidates":[{"content":{"parts":[{"text":${_json(bad)}}]}}]}';
      final loop = CortexLoopEngine(llm: LlmService(
          client: MockClient((_) async => http.Response(body, 200))));
      loop.settings = const AppSettings(
          mode: AgentMode.online, provider: LlmProvider.gemini, apiKey: 'k');

      await loop.run('Build something broken');

      final test = loop.steps.firstWhere((s) => s.id == 'test');
      expect(test.status, LoopStepStatus.failed);
    });
  });
}

String _json(String s) {
  final escaped = s
      .replaceAll('\\', '\\\\')
      .replaceAll('"', '\\"')
      .replaceAll('\n', '\\n');
  return '"$escaped"';
}
