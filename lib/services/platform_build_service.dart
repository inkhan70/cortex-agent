import 'dart:async';
import 'dart:io';

/// Supported host build targets. iOS/IPA requires macOS + Xcode and Windows
/// requires a Windows host; Android/web can be built on supported Flutter hosts.
enum CortexBuildTarget {
  androidApk,
  androidAab,
  windowsExe,
  iosIpa,
  web,
  macosApp,
  linuxApp,
}

extension CortexBuildTargetInfo on CortexBuildTarget {
  String get id => switch (this) {
        CortexBuildTarget.androidApk => 'android-apk',
        CortexBuildTarget.androidAab => 'android-aab',
        CortexBuildTarget.windowsExe => 'windows-exe',
        CortexBuildTarget.iosIpa => 'ios-ipa',
        CortexBuildTarget.web => 'web',
        CortexBuildTarget.macosApp => 'macos-app',
        CortexBuildTarget.linuxApp => 'linux-app',
      };

  String get label => switch (this) {
        CortexBuildTarget.androidApk => 'Android APK',
        CortexBuildTarget.androidAab => 'Android App Bundle',
        CortexBuildTarget.windowsExe => 'Windows EXE',
        CortexBuildTarget.iosIpa => 'iOS IPA',
        CortexBuildTarget.web => 'Web',
        CortexBuildTarget.macosApp => 'macOS',
        CortexBuildTarget.linuxApp => 'Linux',
      };

  String get flutterPlatform => switch (this) {
        CortexBuildTarget.androidApk ||
        CortexBuildTarget.androidAab => 'android',
        CortexBuildTarget.windowsExe => 'windows',
        CortexBuildTarget.iosIpa => 'ios',
        CortexBuildTarget.web => 'web',
        CortexBuildTarget.macosApp => 'macos',
        CortexBuildTarget.linuxApp => 'linux',
      };
}

/// A build command is deliberately produced by Cortex itself, not accepted
/// as arbitrary shell text from an LLM.
class CortexBuildPlan {
  final CortexBuildTarget target;
  final List<String> arguments;
  final String artifactHint;

  const CortexBuildPlan({
    required this.target,
    required this.arguments,
    required this.artifactHint,
  });

  String get display => 'flutter ${arguments.join(' ')}';
}

class CortexBuildResult {
  final CortexBuildPlan plan;
  final int exitCode;
  final String output;
  final Duration duration;

  const CortexBuildResult({
    required this.plan,
    required this.exitCode,
    required this.output,
    required this.duration,
  });

  bool get succeeded => exitCode == 0;
}

/// Explicit cross-platform build orchestrator.
///
/// Important: this service does not magically provide SDKs. It verifies the
/// host toolchain and then runs Flutter's official build command. A remote CI
/// runner is required when the current machine cannot host the target SDK
/// (notably Windows for Windows EXE and macOS/Xcode for IPA).
class CortexBuildService {
  const CortexBuildService();

  CortexBuildPlan plan(CortexBuildTarget target, {bool release = true}) {
    final mode = release ? '--release' : '--debug';
    return switch (target) {
      CortexBuildTarget.androidApk => CortexBuildPlan(
          target: target,
          arguments: ['build', 'apk', mode],
          artifactHint: 'build/app/outputs/flutter-apk/app-release.apk',
        ),
      CortexBuildTarget.androidAab => CortexBuildPlan(
          target: target,
          arguments: ['build', 'appbundle', mode],
          artifactHint: 'build/app/outputs/bundle/release/app-release.aab',
        ),
      CortexBuildTarget.windowsExe => CortexBuildPlan(
          target: target,
          arguments: ['build', 'windows', mode],
          artifactHint: 'build/windows/x64/runner/Release/',
        ),
      CortexBuildTarget.iosIpa => CortexBuildPlan(
          target: target,
          arguments: ['build', 'ipa', mode],
          artifactHint: 'build/ios/ipa/*.ipa',
        ),
      CortexBuildTarget.web => CortexBuildPlan(
          target: target,
          arguments: ['build', 'web', mode],
          artifactHint: 'build/web/',
        ),
      CortexBuildTarget.macosApp => CortexBuildPlan(
          target: target,
          arguments: ['build', 'macos', mode],
          artifactHint: 'build/macos/Build/Products/Release/',
        ),
      CortexBuildTarget.linuxApp => CortexBuildPlan(
          target: target,
          arguments: ['build', 'linux', mode],
          artifactHint: 'build/linux/x64/release/bundle/',
        ),
    };
  }

  /// Returns whether the current host can normally build [target].
  bool hostCanBuild(CortexBuildTarget target) {
    switch (target) {
      case CortexBuildTarget.windowsExe:
        return Platform.isWindows;
      case CortexBuildTarget.iosIpa:
      case CortexBuildTarget.macosApp:
        return Platform.isMacOS;
      case CortexBuildTarget.linuxApp:
        return Platform.isLinux;
      case CortexBuildTarget.androidApk:
      case CortexBuildTarget.androidAab:
        return Platform.isWindows || Platform.isLinux || Platform.isMacOS;
      case CortexBuildTarget.web:
        return Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    }
  }

  Future<CortexBuildResult> build(
    CortexBuildTarget target, {
    bool release = true,
    String? workingDirectory,
    Duration timeout = const Duration(minutes: 20),
  }) async {
    final plan = this.plan(target, release: release);
    if (!hostCanBuild(target)) {
      throw CortexBuildException(
        '${target.label} cannot be built on this host. '
        'Use the matching host or the included CI workflow.',
      );
    }

    final started = Stopwatch()..start();
    try {
      final result = await Process.run(
        'flutter',
        plan.arguments,
        workingDirectory: workingDirectory,
        runInShell: false,
      ).timeout(timeout);
      started.stop();
      final output = [
        result.stdout.toString().trim(),
        result.stderr.toString().trim(),
      ].where((x) => x.isNotEmpty).join('\n');
      return CortexBuildResult(
        plan: plan,
        exitCode: result.exitCode,
        output: output,
        duration: started.elapsed,
      );
    } on TimeoutException {
      started.stop();
      throw CortexBuildException(
        '${target.label} build timed out after ${timeout.inMinutes} minutes.',
      );
    } on ProcessException catch (e) {
      started.stop();
      throw CortexBuildException(
        'Flutter build could not start: ${e.message}',
      );
    }
  }
}

class CortexBuildException implements Exception {
  final String message;
  const CortexBuildException(this.message);

  @override
  String toString() => message;
}
