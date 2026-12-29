import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cortex_ai_agent/models/app_info.dart';
import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/models/chat_message.dart';
import 'package:cortex_ai_agent/screens/about_screen.dart';
import 'package:cortex_ai_agent/screens/chat_screen.dart';
import 'package:cortex_ai_agent/screens/settings_screen.dart';
import 'package:cortex_ai_agent/services/app_controller.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';
import 'package:cortex_ai_agent/services/storage_service.dart';
import 'package:cortex_ai_agent/theme/app_theme.dart';
import 'package:cortex_ai_agent/widgets/code_view.dart';
import 'fakes/fake_secure_storage.dart';

/// End-to-end style flows over the real widgets and controller, with the
/// network mocked out. Each test here corresponds to a defect that was found
/// during the end-to-end pass.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<AppController> offlineController() async {
    final controller = AppController(
      storage: StorageService(secureStorage: FakeFlutterSecureStorage()),
      llm: LlmService(client: MockClient((_) async => http.Response('{}', 500))),
    );
    // Skip init(): it performs a real DNS probe, and these flows pin the agent
    // to offline mode so the network is never touched.
    await controller.updateSettings(const AppSettings(mode: AgentMode.offline));
    return controller;
  }

  Widget wrap(AppController controller, Widget child) {
    return ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: MaterialApp(theme: AppTheme.dark(), home: child),
    );
  }

  group('About section', () {
    test('credit constant is byte-for-byte the requested string', () {
      expect(kAboutCredit, 'created by Cluster_Lab');
    });

    testWidgets('About screen shows the exact credit line', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const AboutScreen()));
      await tester.pump();

      expect(
        find.text('created by Cluster_Lab'),
        findsOneWidget,
      );
      expect(find.text('About'), findsOneWidget);
      expect(find.text('Version $kAppVersion (build $kAppBuild)'), findsOneWidget);
    });

    testWidgets('Settings exposes an About entry that opens the screen',
        (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const SettingsScreen()));
      await tester.pump();

      await tester.scrollUntilVisible(
        find.text('About'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      // scrollUntilVisible can stop with the row's tap target still below
      // the fold; ensureVisible scrolls the exact widget fully into view.
      await tester.ensureVisible(find.text('About'));
      await tester.pumpAndSettle();
      expect(find.text('About'), findsOneWidget);

      await tester.tap(find.text('About').first);
      await tester.pumpAndSettle();

      expect(find.byType(AboutScreen), findsOneWidget);
      expect(
        find.text('created by Cluster_Lab'),
        findsOneWidget,
      );
    });
  });

  group('Chat send flow', () {
    testWidgets('a send records exactly one user turn plus the agent reply',
        (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.enterText(find.byType(TextField).first, 'Build a habit tracker');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();

      final userTurns =
          controller.messages.where((m) => m.role == MessageRole.user).toList();
      expect(userTurns.length, 1,
          reason: 'the user turn must not be recorded twice');
      expect(userTurns.single.content, 'Build a habit tracker');

      final replies = controller.messages
          .where((m) => m.role == MessageRole.assistant)
          .toList();
      expect(replies, isNotEmpty);
      expect(replies.first.content, isNotEmpty);
    });

    testWidgets('empty and whitespace-only input is ignored', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.enterText(find.byType(TextField).first, '    ');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();

      expect(controller.messages, isEmpty);
    });

    testWidgets('very long input is accepted without truncation issues',
        (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      final long = 'Build a large app. ' * 500; // ~9.5k chars
      await tester.enterText(find.byType(TextField).first, long);
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();

      final user = controller.messages.firstWhere((m) => m.role == MessageRole.user);
      expect(user.content.length, long.trim().length);
    });

    testWidgets('message ids stay unique so ListView keys never collide',
        (tester) async {
      final controller = await offlineController();
      for (var i = 0; i < 40; i++) {
        await controller.addMessage(ChatMessage(
          id: 'fixed-$i',
          role: MessageRole.user,
          content: 'msg $i',
          timestamp: DateTime.now(),
        ));
      }
      final ids = controller.messages.map((m) => m.id).toSet();
      expect(ids.length, controller.messages.length);
    });
  });

  group('Agent Actions sheet handlers', () {
    testWidgets('every quick action and feature tile is wired', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.add_circle_outline));
      await tester.pumpAndSettle();

      for (final label in <String>[
        'Upload ZIP',
        'Canvas',
        'Deep research',
        'Guided learning',
      ]) {
        expect(find.text(label), findsOneWidget, reason: '$label missing');
      }
    });

    testWidgets('Deep research actually runs the pipeline (regression)',
        (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.add_circle_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deep research'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('topicField')), 'state');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();

      // Regression: the pipeline used to bail out on its own busy flag and
      // produce nothing at all.
      expect(controller.messages, isNotEmpty,
          reason: 'Deep research produced no conversation output');
      final user = controller.messages.firstWhere((m) => m.role == MessageRole.user);
      expect(user.content.toLowerCase(), contains('deep research'));
      expect(controller.isProcessingPrompt, isFalse);
      expect(controller.activeActionStatus, isEmpty);
    });

    testWidgets('Canvas tile runs the pipeline', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.add_circle_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Canvas'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('topicField')), 'state');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();

      final user = controller.messages.firstWhere((m) => m.role == MessageRole.user);
      expect(user.content.toLowerCase(), contains('canvas'));
    });

    testWidgets('Guided learning tile runs the pipeline', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.add_circle_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Guided learning'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('topicField')), 'state');
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();

      final user = controller.messages.firstWhere((m) => m.role == MessageRole.user);
      expect(user.content.toLowerCase(), contains('guided learning'));
    });

    testWidgets('Personal Intelligence toggle flips controller state',
        (tester) async {
      final controller = await offlineController();
      final before = controller.personalIntelligence;

      await tester.pumpWidget(wrap(controller, const ChatScreen()));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.add_circle_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(controller.personalIntelligence, !before);
    });
  });

  group('Code viewer', () {
    testWidgets('copy button writes the snippet to the clipboard',
        (tester) async {
      // Clipboard is a platform channel; without a handler it throws
      // MissingPluginException inside the widget and the copy silently fails.
      final clipboardWrites = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') clipboardWrites.add(call);
          return null;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: CodeView(code: 'void main() {}', language: 'dart'),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('DART'), findsOneWidget);
      expect(find.text('Copy'), findsOneWidget);

      await tester.tap(find.text('Copy'));
      // One pump to flush the awaited clipboard call, one for the setState.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(clipboardWrites, hasLength(1),
          reason: 'copy must reach the clipboard');
      expect(
        (clipboardWrites.single.arguments as Map<dynamic, dynamic>)['text'],
        'void main() {}',
      );
      expect(find.text('Copied'), findsOneWidget);
      expect(find.text('DART snippet copied to clipboard!'), findsOneWidget);
    });

    testWidgets('empty code disables the copy action', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: CodeView(code: '   ')),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Copy'));
      await tester.pump();

      expect(find.text('Copied'), findsNothing);
    });
  });

  group('Settings', () {
    /// Settings is a long list, so targets below the fold must be scrolled into
    /// view before they are built and tappable.
    /// scrollUntilVisible drags in a single direction, but targets in the
    /// settings list can sit below the fold (scroll down) or already above
    /// the viewport after earlier scrolling (scroll up). Try one direction,
    /// then the other, before giving up.
    Future<void> scrollTo(WidgetTester tester, Finder target) async {
      final scrollable = find.byType(Scrollable).first;
      try {
        await tester.scrollUntilVisible(target, 200, scrollable: scrollable);
      } on StateError {
        await tester.scrollUntilVisible(target, -200, scrollable: scrollable);
      }
      await tester.pumpAndSettle();
    }

    testWidgets('provider selection persists to the controller',
        (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const SettingsScreen()));
      await tester.pump();

      await scrollTo(tester, find.text('Claude (Anthropic)'));
      await tester.tap(find.text('Claude (Anthropic)'));
      await tester.pumpAndSettle();
      expect(controller.settings.provider, LlmProvider.claude);

      await scrollTo(tester, find.text('DeepSeek'));
      await tester.tap(find.text('DeepSeek'));
      await tester.pumpAndSettle();
      expect(controller.settings.provider, LlmProvider.deepseek);
    });

    testWidgets('online/offline mode tiles persist', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const SettingsScreen()));
      await tester.pump();

      await scrollTo(tester, find.text('Online'));
      await tester.tap(find.text('Online'));
      await tester.pumpAndSettle();
      expect(controller.settings.mode, AgentMode.online);

      await scrollTo(tester, find.text('Offline'));
      await tester.tap(find.text('Offline'));
      await tester.pumpAndSettle();
      expect(controller.settings.mode, AgentMode.offline);
    });

    testWidgets('theme tiles persist', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const SettingsScreen()));
      await tester.pump();

      await scrollTo(tester, find.text('Light mode'));
      await tester.tap(find.text('Light mode'));
      await tester.pumpAndSettle();
      expect(controller.settings.themeMode, ThemeMode.light);
    });

    testWidgets('save key button persists the entered key', (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const SettingsScreen()));
      await tester.pump();

      await scrollTo(tester, find.text('Save Key'));
      await tester.enterText(find.byType(TextField).first, 'my-key-123');
      await tester.tap(find.text('Save Key'));
      await tester.pumpAndSettle();

      expect(controller.settings.apiKey, 'my-key-123');
    });

    testWidgets('switching providers never reuses another provider key',
        (tester) async {
      final controller = await offlineController();
      await tester.pumpWidget(wrap(controller, const SettingsScreen()));
      await tester.pump();

      await scrollTo(tester, find.text('Save Key'));
      await tester.enterText(find.byType(TextField).first, 'gemini-key');
      await tester.tap(find.text('Save Key'));
      await tester.pumpAndSettle();

      await scrollTo(tester, find.text('DeepSeek'));
      await tester.tap(find.text('DeepSeek'));
      await tester.pumpAndSettle();
      await scrollTo(tester, find.text('Save Key'));

      final keyField = tester.widget<TextField>(find.byType(TextField).first);
      expect(keyField.controller?.text, isEmpty);
      expect(controller.settings.apiKey, 'gemini-key');
      expect(controller.settings.deepSeekApiKey, isEmpty);
    });
  });

  group('Settings persistence', () {
    test('a saved settings blob round-trips through storage', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService(secureStorage: FakeFlutterSecureStorage());
      const settings = AppSettings(
        mode: AgentMode.online,
        provider: LlmProvider.claude,
        apiKey: 'gem',
        openAiApiKey: 'openai',
        openRouterApiKey: 'router',
        deepSeekApiKey: 'deepseek',
        claudeApiKey: 'claude',
        themeMode: ThemeMode.light,
        scoreThreshold: 65,
        onboardingDone: true,
      );

      expect(await storage.saveSettings(settings), isTrue);
      final loaded = await storage.loadSettings();

      expect(loaded.mode, AgentMode.online);
      expect(loaded.provider, LlmProvider.claude);
      expect(loaded.apiKey, 'gem');
      expect(loaded.openAiApiKey, 'openai');
      expect(loaded.openRouterApiKey, 'router');
      expect(loaded.deepSeekApiKey, 'deepseek');
      expect(loaded.claudeApiKey, 'claude');
      expect(loaded.themeMode, ThemeMode.light);
      expect(loaded.scoreThreshold, 65);
      expect(loaded.onboardingDone, isTrue);
    });

    test('corrupt settings JSON falls back to defaults instead of throwing',
        () async {
      SharedPreferences.setMockInitialValues(
          <String, Object>{'cortex_settings': '{not valid json'});
      final loaded = await StorageService(secureStorage: FakeFlutterSecureStorage()).loadSettings();
      expect(loaded.provider, LlmProvider.gemini);
      expect(loaded.mode, AgentMode.auto);
    });
  });
}
