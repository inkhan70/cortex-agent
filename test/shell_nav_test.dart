import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/screens/chat_screen.dart';
import 'package:cortex_ai_agent/screens/home_screen.dart';
import 'package:cortex_ai_agent/screens/loop_screen.dart';
import 'package:cortex_ai_agent/screens/settings_screen.dart';
import 'package:cortex_ai_agent/services/app_controller.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';
import 'package:cortex_ai_agent/services/storage_service.dart';
import 'package:cortex_ai_agent/theme/app_theme.dart';
import 'fakes/fake_secure_storage.dart';

/// Regression tests for the restyled (previous-version visual style) frontend.
/// They assert the bottom-navigation shell is present AND that every enhanced
/// feature added on top of it is still wired up.
void main() {
  // Tests run offline: never let google_fonts attempt a runtime font fetch.
  GoogleFonts.config.allowRuntimeFetching = false;

  AppController makeController() {
    final mock = MockClient((_) async => http.Response('{}', 500));
    return AppController(
      storage: StorageService(secureStorage: FakeFlutterSecureStorage()),
      llm: LlmService(client: mock),
    );
  }

  Widget wrap(AppController controller, Widget child, {bool dark = true}) {
    return ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: child,
      ),
    );
  }

  group('Previous-version visual style: teal theme tokens', () {
    test('design tokens match the previous version palette', () {
      // Exact v2 design tokens: teal accent on a near-black blue base.
      expect(AppTheme.accent, const Color(0xFF00E5C7));
      expect(AppTheme.accentDark, const Color(0xFF00BFA5));
      expect(AppTheme.bgDark, const Color(0xFF0B0F14));
      expect(AppTheme.surfaceDark, const Color(0xFF141A22));
      expect(AppTheme.bgLight, const Color(0xFFF5F7FA));

      // The splash alias still resolves to the dark background.
      expect(AppTheme.darkBackground, AppTheme.bgDark);
    });

    test('dark theme uses the teal seed and dark surface', () {
      final dark = AppTheme.dark();
      expect(dark.brightness, Brightness.dark);
      expect(dark.useMaterial3, isTrue);
      expect(dark.scaffoldBackgroundColor, AppTheme.bgDark);
      expect(dark.colorScheme.surface, AppTheme.surfaceDark);
    });

    test('light theme keeps the same teal accent identity', () {
      final light = AppTheme.light();
      expect(light.brightness, Brightness.light);
      expect(light.scaffoldBackgroundColor, AppTheme.bgLight);
    });
  });

  group('Bottom-navigation shell', () {
    testWidgets('renders Chat / Cortex Loop / Settings destinations',
        (tester) async {
      await tester.pumpWidget(
        wrap(makeController(), const HomeScreen()),
      );
      await tester.pump();

      expect(find.byType(NavigationBar), findsOneWidget);

      final nav = find.byType(NavigationBar);
      expect(
        find.descendant(of: nav, matching: find.text('Chat')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: nav, matching: find.text('Cortex Loop')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: nav, matching: find.text('Settings')),
        findsOneWidget,
      );

      // Chat is the initial tab.
      expect(
        tester.widget<NavigationBar>(nav).selectedIndex,
        0,
      );
    });

    testWidgets('tapping destinations switches the selected index',
        (tester) async {
      await tester.pumpWidget(
        wrap(makeController(), const HomeScreen()),
      );
      await tester.pump();

      final nav = find.byType(NavigationBar);

      await tester.tap(
        find.descendant(of: nav, matching: find.text('Cortex Loop')),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<NavigationBar>(nav).selectedIndex, 1);

      await tester.tap(
        find.descendant(of: nav, matching: find.text('Settings')),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<NavigationBar>(nav).selectedIndex, 2);
    });

    testWidgets('shell builds in light mode too', (tester) async {
      await tester.pumpWidget(
        wrap(makeController(), const HomeScreen(), dark: false),
      );
      await tester.pump();
      expect(find.byType(NavigationBar), findsOneWidget);
    });
  });

  group('Enhanced features still present after the restyle', () {
    testWidgets('Chat empty state keeps the v2 hero + suggestion pills',
        (tester) async {
      await tester.pumpWidget(wrap(makeController(), const ChatScreen()));
      await tester.pump();

      expect(find.text('What should we build?'), findsOneWidget);
      expect(find.text('Build a habit tracker app'), findsOneWidget);
      expect(find.text('Create a weather app with maps'), findsOneWidget);
      expect(find.text('Make a to-do list with dark mode'), findsOneWidget);

      // The 4th suggestion sits below the fold in the lazy ListView.
      await tester.scrollUntilVisible(
        find.text('Build a chat app with login'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Build a chat app with login'), findsOneWidget);

      // Online badge + clear button from the v2 app bar.
      expect(find.text('Online'), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline), findsOneWidget);
    });

    testWidgets('Agent Actions sheet opens from the chat composer',
        (tester) async {
      await tester.pumpWidget(wrap(makeController(), const ChatScreen()));
      await tester.pump();

      // Enhanced entry point in the input bar.
      expect(find.byIcon(Icons.add_circle_outline), findsOneWidget);

      await tester.tap(find.byIcon(Icons.add_circle_outline));
      await tester.pumpAndSettle();

      // Enhanced multimodal + Labs features must still be listed.
      expect(find.text('Images'), findsOneWidget);
      expect(find.text('Music'), findsOneWidget);
      expect(find.text('Canvas'), findsOneWidget);
      expect(find.text('Deep research'), findsOneWidget);
      expect(find.text('Guided learning'), findsOneWidget);
      expect(find.text('Photos'), findsOneWidget);
      expect(find.text('Camera'), findsOneWidget);
      expect(find.text('Avatar'), findsOneWidget);
      expect(find.text('Personal Intelligence'), findsOneWidget);
      expect(find.text('Labs'), findsOneWidget);
    });

    testWidgets('Cortex Loop screen keeps its cards', (tester) async {
      await tester.pumpWidget(wrap(makeController(), const LoopScreen()));
      await tester.pump();

      expect(find.text('Run the Cortex Loop'), findsOneWidget);
      expect(find.text('Start Cortex Loop'), findsOneWidget);
      expect(find.text('Workflow Steps'), findsOneWidget);

      // Self-Evaluation card follows the (tall) workflow-steps card.
      await tester.scrollUntilVisible(
        find.text('Self-Evaluation'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Self-Evaluation'), findsOneWidget);
    });

    testWidgets('Settings keeps all five LLM providers', (tester) async {
      await tester.pumpWidget(wrap(makeController(), const SettingsScreen()));
      await tester.pump();

      expect(find.text('Gemini'), findsOneWidget);
      expect(find.text('GPT (OpenAI)'), findsOneWidget);
      expect(find.text('Claude (Anthropic)'), findsOneWidget);
      expect(find.text('OpenRouter'), findsOneWidget);
      expect(find.text('DeepSeek'), findsOneWidget);

      // Operating modes retained.
      expect(find.text('Auto'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);

      // Self-evaluation threshold slider sits further down the list.
      await tester.scrollUntilVisible(
        find.text('Score threshold'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Score threshold'), findsOneWidget);
    });

    testWidgets('model enum exposes every enhanced provider', (tester) async {
      expect(LlmProvider.values, containsAll(<LlmProvider>[
        LlmProvider.gemini,
        LlmProvider.openai,
        LlmProvider.claude,
        LlmProvider.openRouter,
        LlmProvider.deepseek,
      ]));
    });
  });
}
