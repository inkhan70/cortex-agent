import 'dart:io';

import 'package:cortex_ai_agent/services/platform_build_service.dart';

void main(List<String> args) async {
  final targetName = _value(args, '--target') ?? 'android-apk';
  final release = !args.contains('--debug');
  final bootstrap = !args.contains('--no-bootstrap');

  final target = _parseTarget(targetName);
  if (target == null) {
    stderr.writeln(
      'Unknown target "$targetName". Use: android-apk, android-aab, '
      'windows-exe, ios-ipa, web, macos-app, linux-app.',
    );
    exitCode = 64;
    return;
  }

  if (bootstrap) {
    final platform = target.flutterPlatform;
    // Never regenerate an existing platform directory: this protects custom
    // Android/iOS/desktop files from an unnecessary `flutter create`.
    final platformDir = Directory(platform);
    if (!platformDir.existsSync()) {
      stdout.writeln('Bootstrapping missing Flutter platform: $platform');
      final result = await Process.run(
        'flutter',
        ['create', '--platforms=$platform', '.'],
        runInShell: false,
      );
      stdout.write(result.stdout);
      stderr.write(result.stderr);
      if (result.exitCode != 0) {
        exitCode = result.exitCode;
        return;
      }
    } else {
      stdout.writeln('Platform $platform already exists; leaving it unchanged.');
    }
  }

  const service = CortexBuildService();
  stdout.writeln(
    'Cortex build: ${target.label} (${release ? 'release' : 'debug'})',
  );

  try {
    final result = await service.build(target, release: release);
    stdout.writeln(result.output);
    if (!result.succeeded) {
      stderr.writeln('Build failed with exit code ${result.exitCode}.');
      exitCode = result.exitCode;
      return;
    }
    stdout.writeln('Build completed: ${result.plan.artifactHint}');
  } on CortexBuildException catch (e) {
    stderr.writeln(e.message);
    exitCode = 1;
  }
}

String? _value(List<String> args, String key) {
  final index = args.indexOf(key);
  if (index < 0 || index + 1 >= args.length) return null;
  return args[index + 1];
}

CortexBuildTarget? _parseTarget(String value) {
  for (final target in CortexBuildTarget.values) {
    if (target.id == value) return target;
  }
  return null;
}
