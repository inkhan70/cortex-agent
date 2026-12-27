/// Result of the Cortex self-evaluation phase.
class EvaluationResult {
  final int score; // 0-100
  final bool passed; // score >= threshold
  final int threshold;
  final int correctionRounds;
  final List<String> strengths;
  final List<String> improvements;
  final String summary;

  const EvaluationResult({
    required this.score,
    required this.passed,
    required this.threshold,
    required this.correctionRounds,
    required this.strengths,
    required this.improvements,
    required this.summary,
  });

  factory EvaluationResult.initial({int threshold = 80}) => EvaluationResult(
        score: 0,
        passed: false,
        threshold: threshold,
        correctionRounds: 0,
        strengths: const [],
        improvements: const [],
        summary: 'Awaiting evaluation…',
      );

  EvaluationResult copyWith({
    int? score,
    bool? passed,
    int? threshold,
    int? correctionRounds,
    List<String>? strengths,
    List<String>? improvements,
    String? summary,
  }) {
    return EvaluationResult(
      score: score ?? this.score,
      passed: passed ?? this.passed,
      threshold: threshold ?? this.threshold,
      correctionRounds: correctionRounds ?? this.correctionRounds,
      strengths: strengths ?? this.strengths,
      improvements: improvements ?? this.improvements,
      summary: summary ?? this.summary,
    );
  }
}