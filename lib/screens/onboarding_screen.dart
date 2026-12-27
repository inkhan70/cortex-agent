import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/app_controller.dart';
import '../theme/app_theme.dart';

/// Welcome / onboarding screen explaining Cortex capabilities.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _controller = PageController();
  int _page = 0;

  static const _pages = [
    _OnboardingData(
      icon: Icons.psychology_alt,
      title: 'Autonomous AI Developer',
      subtitle:
          'Cortex is a self-evaluating AI software development agent. Describe '
          'an app idea and it plans, generates, and refines code for you.',
    ),
    _OnboardingData(
      icon: Icons.sync_alt,
      title: 'The Cortex Loop',
      subtitle:
          'Every task runs the full workflow: Init → Generate → Resolve '
          'Dependencies → Lint → Test → Build → Evaluate → Review & Deploy.',
    ),
    _OnboardingData(
      icon: Icons.offline_bolt,
      title: 'Online & Offline',
      subtitle:
          'Uses cloud LLMs (Gemini / GPT / Claude) when online. Falls back to '
          'a local engine when offline — Cortex always keeps working.',
    ),
    _OnboardingData(
      icon: Icons.insights,
      title: 'Self-Evaluation',
      subtitle:
          'Cortex scores its own output from 0–100 against an 80-point '
          'threshold and runs a correction loop until it passes.',
    ),
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Marks onboarding complete.
  ///
  /// The root [MaterialApp] watches the controller and swaps in HomeScreen, so
  /// pushing a route here too would stack a second HomeScreen on top of it —
  /// we only collapse back to the initial route.
  Future<void> _finish() async {
    final controller = context.read<AppController>();
    await controller.updateSettings(
      controller.settings.copyWith(onboardingDone: true),
    );
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: _pages.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) => _OnboardingPage(data: _pages[i]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(
                      _pages.length,
                      (i) => AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        width: i == _page ? 24 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: i == _page
                              ? AppTheme.accent
                              : Colors.grey.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _page == _pages.length - 1
                          ? _finish
                          : () => _controller.nextPage(
                              duration: const Duration(milliseconds: 300),
                              curve: Curves.easeOut,
                            ),
                      child: Text(
                        _page == _pages.length - 1
                            ? 'Enter Cortex'
                            : 'Next',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OnboardingPage extends StatelessWidget {
  final _OnboardingData data;
  const _OnboardingPage({required this.data});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: AppTheme.accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(32),
              border: Border.all(
                color: AppTheme.accent.withValues(alpha: 0.4),
              ),
            ),
            child: Icon(data.icon, size: 60, color: AppTheme.accent),
          ),
          const SizedBox(height: 40),
          Text(
            data.title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 16),
          Text(
            data.subtitle,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.7),
                  height: 1.5,
                ),
          ),
        ],
      ),
    );
  }
}

class _OnboardingData {
  final IconData icon;
  final String title;
  final String subtitle;

  const _OnboardingData({
    required this.icon,
    required this.title,
    required this.subtitle,
  });
}