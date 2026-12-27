import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/loop_step.dart';
import '../services/app_controller.dart';
import '../services/llm_service.dart';
import '../theme/app_theme.dart';
import '../widgets/code_view.dart';

/// Cortex Loop status screen: shows the workflow steps with live progress
/// indicators and the self-evaluation score.
///
/// Enhanced build: retains the correction-round tracking and result card
/// while matching the previous-version card/typography style.
class LoopScreen extends StatefulWidget {
  const LoopScreen({super.key});

  @override
  State<LoopScreen> createState() => _LoopScreenState();
}

class _LoopScreenState extends State<LoopScreen> {
  final _ideaController = TextEditingController();
  bool _showResult = false;

  @override
  void dispose() {
    _ideaController.dispose();
    super.dispose();
  }

  Future<void> _runLoop() async {
    final idea = _ideaController.text.trim();
    if (idea.isEmpty) return;
    final controller = context.read<AppController>();
    controller.loop.settings = controller.settings;
    setState(() => _showResult = true);
    try {
      await controller.loop.run(idea);
    } on LlmUnavailableException {
      // Error is surfaced via loop.lastError.
    } catch (_) {
      // Ignore; state is reflected in the UI.
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final loop = controller.loop;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cortex Loop',
            style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          if (loop.isRunning)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      color: AppTheme.accent, strokeWidth: 2),
                ),
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _IdeaInput(
            controller: _ideaController,
            running: loop.isRunning,
            onRun: _runLoop,
          ),
          const SizedBox(height: 16),
          if (loop.lastError != null) _ErrorBanner(message: loop.lastError!),
          if (loop.lastError != null) const SizedBox(height: 16),
          _LoopProgress(steps: loop.steps),
          const SizedBox(height: 16),
          _EvaluationCard(
            evaluation: loop.evaluation,
            correctionRounds: loop.correctionRounds,
            running: loop.isRunning,
          ),
          if (_showResult && loop.lastResponse != null) ...[
            const SizedBox(height: 16),
            _ResultCard(response: loop.lastResponse!),
          ],
        ],
      ),
    );
  }
}

class _IdeaInput extends StatelessWidget {
  final TextEditingController controller;
  final bool running;
  final VoidCallback onRun;
  const _IdeaInput({
    required this.controller,
    required this.running,
    required this.onRun,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Run the Cortex Loop',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              'Describe an app idea to execute the full autonomous workflow.',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: Colors.grey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'e.g. Build a fitness tracker with offline support',
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: running ? null : onRun,
                icon: const Icon(Icons.play_arrow),
                label: Text(running ? 'Running\u2026' : 'Start Cortex Loop'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: Colors.red, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoopProgress extends StatelessWidget {
  final List<LoopStep> steps;
  const _LoopProgress({required this.steps});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Workflow Steps',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            ...steps.map((s) => _StepTile(step: s)),
          ],
        ),
      ),
    );
  }
}

class _StepTile extends StatelessWidget {
  final LoopStep step;
  const _StepTile({required this.step});

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (step.status) {
      LoopStepStatus.pending => (Colors.grey.withValues(alpha: 0.4),
          Icons.radio_button_unchecked),
      LoopStepStatus.running => (AppTheme.accent, Icons.sync),
      LoopStepStatus.passed => (Colors.green, Icons.check_circle),
      LoopStepStatus.failed => (Colors.red, Icons.cancel),
      LoopStepStatus.skipped => (Colors.grey, Icons.remove_circle_outline),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          step.status == LoopStepStatus.running
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                )
              : Icon(icon, color: color, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      step.title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: step.status == LoopStepStatus.pending
                            ? Colors.grey
                            : null,
                      ),
                    ),
                    if (step.duration != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        '${step.duration!.inMilliseconds}ms',
                        style: const TextStyle(
                            fontSize: 11, color: Colors.grey),
                      ),
                    ],
                  ],
                ),
                if (step.detail != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    step.detail!,
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EvaluationCard extends StatelessWidget {
  final dynamic evaluation;
  final int correctionRounds;
  final bool running;
  const _EvaluationCard({
    required this.evaluation,
    required this.correctionRounds,
    required this.running,
  });

  @override
  Widget build(BuildContext context) {
    final int score = (evaluation.score as num?)?.toInt() ?? 0;
    final bool passed = (evaluation.passed as bool?) ?? false;
    final int threshold = (evaluation.threshold as num?)?.toInt() ?? 80;
    final String summary =
        evaluation.summary?.toString() ?? 'No evaluation summary.';
    final List<String> strengths =
        List<String>.from(evaluation.strengths ?? []);
    final List<String> improvements =
        List<String>.from(evaluation.improvements ?? []);

    final color =
        passed ? Colors.green : (running ? AppTheme.accent : Colors.orange);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Self-Evaluation',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                if (correctionRounds > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppTheme.accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'Correction \u00d7$correctionRounds',
                      style: const TextStyle(
                          color: AppTheme.accent, fontSize: 11),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                _ScoreRing(score: score, passed: passed),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        running
                            ? 'Evaluating\u2026'
                            : (passed
                                ? 'Passed \u2713'
                                : 'Below threshold'),
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: color,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Threshold: $threshold',
                        style: const TextStyle(
                            fontSize: 12, color: Colors.grey),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        summary,
                        style: const TextStyle(fontSize: 12, height: 1.4),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (strengths.isNotEmpty) ...[
              const SizedBox(height: 12),
              _BulletList(
                title: 'Strengths',
                items: strengths,
                color: Colors.green,
              ),
            ],
            if (improvements.isNotEmpty) ...[
              const SizedBox(height: 8),
              _BulletList(
                title: 'Improvements',
                items: improvements,
                color: Colors.orange,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ScoreRing extends StatelessWidget {
  final int score;
  final bool passed;
  const _ScoreRing({required this.score, required this.passed});

  @override
  Widget build(BuildContext context) {
    final color = passed ? Colors.green : Colors.orange;
    return SizedBox(
      width: 72,
      height: 72,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: 72,
            height: 72,
            child: CircularProgressIndicator(
              value: (score / 100).clamp(0.0, 1.0),
              strokeWidth: 7,
              backgroundColor: Colors.grey.withValues(alpha: 0.2),
              color: color,
            ),
          ),
          Text(
            '$score',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _BulletList extends StatelessWidget {
  final String title;
  final List<String> items;
  final Color color;
  const _BulletList({
    required this.title,
    required this.items,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w700, color: color)),
        const SizedBox(height: 4),
        ...items.map(
          (i) => Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.circle, size: 6, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(i, style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ResultCard extends StatelessWidget {
  final CortexResponse response;
  const _ResultCard({required this.response});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_awesome, color: AppTheme.accent),
                const SizedBox(width: 8),
                Text('Generated Output',
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.accent.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    response.source == 'cloud' ? 'Cloud' : 'Offline',
                    style: const TextStyle(
                        color: AppTheme.accent, fontSize: 11),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              response.plan,
              style: const TextStyle(fontSize: 13, height: 1.5),
            ),
            if (response.code.isNotEmpty) ...[
              const SizedBox(height: 12),
              CodeView(code: response.code, language: response.language),
            ],
          ],
        ),
      ),
    );
  }
}
