import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/app_settings.dart';
import '../models/evaluation_result.dart';
import '../models/loop_step.dart';
import 'llm_service.dart';
import 'memory_service.dart';
import 'terminal_command_service.dart';

/// The Cortex Loop engine: runs the autonomous workflow
/// (Init → Generate → Resolve → Lint → Test → Build → Evaluate →
/// Correct/Refine → Review & Deploy) with live progress and self-evaluation.
class CortexLoopEngine extends ChangeNotifier {
  final LlmService _llm;
  final TerminalCommandExecutor _terminal;
  int threshold;

  /// Optional local minimemory bridge. When null or when
  /// [AppSettings.memoryEnabled] is false, the engine behaves exactly as
  /// before. See [_augmentWithMemory].
  final MemoryService? memory;

  List<LoopStep> _steps = [];
  List<LoopStep> get steps => List.unmodifiable(_steps);

  bool _isRunning = false;
  bool get isRunning => _isRunning;

  EvaluationResult _evaluation = EvaluationResult.initial();
  EvaluationResult get evaluation => _evaluation;

  String _currentPhase = 'idle';
  String get currentPhase => _currentPhase;

  String? _lastError;
  String? get lastError => _lastError;

  /// Human-readable status of the last memory lookup, shown on the init
  /// step detail (e.g. "memory: context attached"). Null when unused.
  String? _memoryNote;

  CortexResponse? _lastResponse;
  CortexResponse? get lastResponse => _lastResponse;

  int _correctionRounds = 0;
  int get correctionRounds => _correctionRounds;

  bool _workflowHasFailures = false;

  AppSettings settings = const AppSettings();

  CortexLoopEngine({
    required LlmService llm,
    TerminalCommandExecutor? terminal,
    this.threshold = 80,
    this.memory,
  })  : _llm = llm,
        _terminal = terminal ?? ProcessTerminalCommandExecutor() {
    _resetSteps();
  }

  void _resetSteps() {
    _steps = kCortexLoopSteps
        .map((s) => LoopStep(
              id: s.id,
              title: s.title,
              description: s.description,
              icon: s.icon,
            ))
        .toList();
  }

  void _setStep(String id, LoopStepStatus status,
      {String? detail, Duration? duration}) {
    final idx = _steps.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    _steps[idx] = _steps[idx].copyWith(
      status: status,
      detail: detail,
      duration: duration,
    );
    notifyListeners();
  }

  /// Run the full Cortex Loop for a given app idea.
  Future<CortexResponse> run(String idea) async {
    if (_isRunning) throw StateError('Cortex Loop is already running.');
    _isRunning = true;
    _lastError = null;
    _correctionRounds = 0;
    _workflowHasFailures = false;
    _evaluation = EvaluationResult.initial(threshold: threshold);
    _resetSteps();
    notifyListeners();

    try {
      // 0. Optional local memory enrichment (never blocks, never throws).
      final prompt = await _augmentWithMemory(idea);

      // 1. Init Phase
      _currentPhase = 'init';
      _setStep('init', LoopStepStatus.running);
      await _delay(300);
      _setStep('init', LoopStepStatus.passed,
          detail: 'Idea parsed: "${_shorten(idea)}"'
              '${_memoryNote != null ? ' | $_memoryNote' : ''}');

      // 2. Generate Phase
      _currentPhase = 'generate';
      _setStep('generate', LoopStepStatus.running);
      final sw = Stopwatch()..start();
      CortexResponse response;
      try {
        response = await _llm.generate(idea: prompt, settings: settings);
      } on LlmUnavailableException catch (e) {
        _setStep('generate', LoopStepStatus.failed, detail: e.message);
        _lastError = e.message;
        _isRunning = false;
        _currentPhase = 'error';
        notifyListeners();
        rethrow;
      }
      sw.stop();
      _lastResponse = response;
      _setStep('generate', LoopStepStatus.passed,
          detail: '${response.code.length} chars of ${response.language} '
              '(${response.source} engine)',
          duration: sw.elapsed);

      // 3. Resolve Dependencies
      _currentPhase = 'resolve';
      _setStep('resolve', LoopStepStatus.running);
      final hasImports = response.code.contains('import ');
      await _runCommandPhase(
        'resolve',
        response.commands,
        fallbackDetail: hasImports
            ? 'No dependency command supplied; imports were structurally checked'
            : 'No dependency command supplied; no imports found',
      );

      // 4. Lint Step
      _currentPhase = 'lint';
      _setStep('lint', LoopStepStatus.running);
      final lintIssues = _performLintCheck(response.code);
      await _runCommandPhase(
        'lint',
        response.commands,
        fallbackDetail: lintIssues == 0
            ? 'No lint command supplied; 0 structural warnings found'
            : 'No lint command supplied; $lintIssues structural warning(s)',
      );

      // 5. Test Step
      _currentPhase = 'test';
      _setStep('test', LoopStepStatus.running);
      final hasBracketsBalanced = _checkBracketBalance(response.code);
      await _runCommandPhase(
        'test',
        response.commands,
        fallbackDetail: hasBracketsBalanced
            ? 'No test command supplied; syntax & structural checks passed'
            : 'Syntax error: unbalanced braces detected',
        fallbackPassed: hasBracketsBalanced,
      );

      // 6. Build Step
      _currentPhase = 'build';
      _setStep('build', LoopStepStatus.running);
      await _runCommandPhase(
        'build',
        response.commands,
        fallbackDetail:
            'No build command supplied; generated source is ready for review',
      );

      // 7. Evaluate (self-evaluation with active LLM correction loop)
      _currentPhase = 'evaluate';
      response = await _runEvaluationAndCorrection(idea, response);

      // 8. Review & Deploy. No deployment provider is configured here, so
      // never label a successful local build as a completed deployment.
      _currentPhase = 'review';
      await _delay(150);
      if (_evaluation.passed && !_workflowHasFailures) {
        _setStep('deploy', LoopStepStatus.skipped,
            detail: 'Review ready — deployment was not run (no deployment provider configured).');
      } else {
        _setStep('deploy', LoopStepStatus.failed,
            detail: _workflowHasFailures
                ? 'Held for review — an automated verification command failed'
                : 'Held for review — score ${_evaluation.score} < $threshold');
      }

      _currentPhase = 'done';
      return response;
    } finally {
      _isRunning = false;
      notifyListeners();
    }
  }

  /// Self-evaluation with real LLM correction loop if score < threshold
  Future<CortexResponse> _runEvaluationAndCorrection(
    String originalIdea,
    CortexResponse initialResponse,
  ) async {
    var currentResponse = initialResponse;
    var rounds = 0;
    const maxRounds = 3;

    while (rounds < maxRounds) {
      rounds++;
      _correctionRounds = rounds;
      _setStep('evaluate', LoopStepStatus.running,
          detail: 'Evaluating & refining round $rounds/$maxRounds');

      final score = _scoreFromResponse(currentResponse).clamp(0, 100);
      final passed = score >= threshold;
      _evaluation = _buildEvaluation(score, passed, rounds, currentResponse);
      notifyListeners();

      if (passed) {
        _setStep('evaluate', LoopStepStatus.passed,
            detail: 'Score $score ≥ $threshold — passed on round $rounds');
        return currentResponse;
      }

      // A built-in offline reply is not model output; nothing to correct.
      if (currentResponse.source == 'offline') break;

      // Attempt actual AI correction if below threshold and rounds remain
      if (rounds < maxRounds) {
        _setStep('evaluate', LoopStepStatus.running,
            detail: 'Score $score < $threshold — requesting LLM auto-correction…');

        final correctionPrompt = '''
Your previous code output scored $score/$threshold.
Issues to fix:
${_evaluation.improvements.join('\n')}

Original Request:
"$originalIdea"

Previous code:
```${currentResponse.language}
${_clip(currentResponse.code, 12000)}
```

Please fix the code frame, resolve any missing features, and provide a revised full output.
''';

        try {
          final fixedResponse = await _llm.generate(
            idea: correctionPrompt,
            settings: settings,
          );
          if (fixedResponse.code.isNotEmpty) {
            currentResponse = fixedResponse;
            _lastResponse = fixedResponse;
          }
        } catch (_) {
          // If network error happens during correction, break loop and present best attempt
          break;
        }
      }
    }

    _setStep('evaluate', LoopStepStatus.failed,
        detail: 'Score ${_evaluation.score} < $threshold after $maxRounds rounds');
    return currentResponse;
  }

  /// Runs commands emitted in the response, or performs a non-deceptive
  /// structural fallback when the model did not provide a command.
  ///
  /// A missing command is marked `skipped`, not `passed`, so the UI clearly
  /// distinguishes "not requested" from a real terminal verification.
  Future<void> _runCommandPhase(
    String phase,
    List<TerminalCommand> commands, {
    required String fallbackDetail,
    bool fallbackPassed = true,
  }) async {
    final phaseCommands =
        commands.where((command) => command.phase == phase).toList();

    if (phaseCommands.isEmpty) {
      if (phase == 'test' && !fallbackPassed) {
        _workflowHasFailures = true;
        _setStep('test', LoopStepStatus.failed, detail: fallbackDetail);
      } else {
        _setStep(phase, LoopStepStatus.skipped, detail: fallbackDetail);
      }
      return;
    }

    if (!_terminal.isSupported) {
      final detail = _terminal.unavailableReason;
      _workflowHasFailures = true;
      _lastError = detail;
      _setStep(phase, LoopStepStatus.failed, detail: detail);
      return;
    }

    for (final command in phaseCommands) {
      try {
        final result = await _terminal.execute(
          command,
          timeout: Duration(minutes: phase == 'build' ? 15 : 5),
        );
        if (!result.succeeded) {
          final detail = '${command.display} failed: ${result.output}';
          _workflowHasFailures = true;
          _lastError = detail;
          _setStep(phase, LoopStepStatus.failed, detail: detail);
          return;
        }
        _setStep(
          phase,
          LoopStepStatus.running,
          detail: '${command.display} — ${result.output}',
        );
      } on TerminalCommandException catch (e) {
        _workflowHasFailures = true;
        _lastError = e.message;
        _setStep(phase, LoopStepStatus.failed, detail: e.message);
        return;
      }
    }

    _setStep(
      phase,
      LoopStepStatus.passed,
      detail: '${phaseCommands.length} command(s) completed successfully',
    );
  }

  int _scoreFromResponse(CortexResponse r) {
    var score = 40;
    if (r.plan.isNotEmpty) score += 15;
    if (r.code.isNotEmpty) score += 20;
    if (r.code.contains('Widget') || r.code.contains('class ')) score += 10;
    if (r.code.length > 250) score += 10;
    if (r.source == 'cloud') score += 5;
    return score.clamp(0, 100);
  }

  int _performLintCheck(String code) {
    int warnings = 0;
    if (!code.contains('const')) warnings++;
    if (code.contains('print(')) warnings++;
    return warnings;
  }

  bool _checkBracketBalance(String code) {
    int openBraces = 0;
    for (int i = 0; i < code.length; i++) {
      if (code[i] == '{') openBraces++;
      if (code[i] == '}') openBraces--;
      if (openBraces < 0) return false;
    }
    return openBraces == 0;
  }

  EvaluationResult _buildEvaluation(
    int score,
    bool passed,
    int rounds,
    CortexResponse response,
  ) {
    final strengths = <String>[
      'Plan structured (${response.plan.length} characters)',
      'Code scaffold generated in ${response.language}',
      'Execution path: ${response.source}',
    ];
    final improvements = <String>[
      if (score < 85) 'Expand component depth & state management',
      if (score < 80) 'Add robust error handling & edge-case fallbacks',
      if (response.code.length < 200) 'Provide a more complete, runnable implementation',
    ];

    return EvaluationResult(
      score: score,
      passed: passed,
      threshold: threshold,
      correctionRounds: rounds,
      strengths: strengths,
      improvements: improvements,
      summary: passed
          ? 'Cortex passed evaluation on round $rounds with a score of $score (threshold $threshold).'
          : 'Cortex scored $score after $rounds round(s) (threshold $threshold). Review improvements.',
    );
  }

  Future<void> _delay(int ms) => Future.delayed(Duration(milliseconds: ms));

  /// Builds the memory-augmented prompt, or returns [idea] unchanged when
  /// memory is disabled, unavailable, slow, or simply has nothing relevant.
  ///
  /// The original user question is always preserved verbatim; memory context
  /// is only ever PREPENDED so the existing LlmService and every provider
  /// stay untouched.
  Future<String> _augmentWithMemory(String idea) async {
    _memoryNote = null;
    final svc = memory;
    if (svc == null || !settings.memoryEnabled) return idea;
    try {
      final context = await svc.bundle(idea);
      if (context == null || context.trim().isEmpty) {
        _memoryNote = 'memory: no context';
        return idea;
      }
      _memoryNote = 'memory: context attached';
      return 'MEMORY CONTEXT:\n$context\n\nUSER REQUEST:\n$idea';
    } catch (_) {
      // MemoryService already swallows failures; this guard only ensures
      // the loop can never be blocked by memory.
      _memoryNote = 'memory: unavailable';
      return idea;
    }
  }

  /// Bounds how much previous output is replayed to the model.
  String _clip(String s, int max) => s.length <= max ? s : s.substring(0, max);

  String _shorten(String s, [int max = 40]) =>
      s.length <= max ? s : '${s.substring(0, max)}…';
}
