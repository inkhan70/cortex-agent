import 'package:flutter/material.dart';

/// Status of a single Cortex Loop step.
enum LoopStepStatus { pending, running, passed, failed, skipped }

/// A single step in the Cortex Loop workflow.
class LoopStep {
  final String id;
  final String title;
  final String description;
  final IconData icon;
  LoopStepStatus status;
  String? detail;
  Duration? duration;

  LoopStep({
    required this.id,
    required this.title,
    required this.description,
    required this.icon,
    this.status = LoopStepStatus.pending,
    this.detail,
    this.duration,
  });

  LoopStep copyWith({
    LoopStepStatus? status,
    String? detail,
    Duration? duration,
  }) {
    return LoopStep(
      id: id,
      title: title,
      description: description,
      icon: icon,
      status: status ?? this.status,
      detail: detail ?? this.detail,
      duration: duration ?? this.duration,
    );
  }
}

/// The canonical Cortex Loop workflow steps.
final List<LoopStep> kCortexLoopSteps = [
  LoopStep(
    id: 'init',
    title: 'Init',
    description: 'Parse the idea and define project scope',
    icon: Icons.rocket_launch,
  ),
  LoopStep(
    id: 'generate',
    title: 'Generate',
    description: 'Generate project structure & source code',
    icon: Icons.code,
  ),
  LoopStep(
    id: 'resolve',
    title: 'Resolve Dependencies',
    description: 'Install & resolve package dependencies',
    icon: Icons.inventory_2,
  ),
  LoopStep(
    id: 'lint',
    title: 'Lint',
    description: 'Static analysis & style checks',
    icon: Icons.rule,
  ),
  LoopStep(
    id: 'test',
    title: 'Test',
    description: 'Run unit & widget tests',
    icon: Icons.science,
  ),
  LoopStep(
    id: 'build',
    title: 'Build',
    description: 'Compile the release artifact',
    icon: Icons.build,
  ),
  LoopStep(
    id: 'evaluate',
    title: 'Evaluate',
    description: 'Self-score against the 80-point threshold',
    icon: Icons.insights,
  ),
  LoopStep(
    id: 'deploy',
    title: 'Review & Deploy',
    description: 'Final review and delivery',
    icon: Icons.cloud_upload,
  ),
];