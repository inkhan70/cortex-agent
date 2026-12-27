import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A command explicitly requested by the generated Cortex workflow.
///
/// Commands are kept as an executable plus argument list instead of being
/// passed through a shell. This prevents generated text from turning into an
/// arbitrary shell script.
class TerminalCommand {
  final String phase;
  final String executable;
  final List<String> arguments;

  const TerminalCommand({
    required this.phase,
    required this.executable,
    this.arguments = const <String>[],
  });

  String get display {
    if (arguments.isEmpty) return executable;
    return '$executable ${arguments.join(' ')}';
  }
}

class TerminalCommandResult {
  final TerminalCommand command;
  final int exitCode;
  final String stdout;
  final String stderr;
  final Duration duration;

  const TerminalCommandResult({
    required this.command,
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.duration,
  });

  bool get succeeded => exitCode == 0;

  String get output {
    final combined = [stdout.trim(), stderr.trim()]
        .where((part) => part.isNotEmpty)
        .join('\n');
    if (combined.isEmpty) return 'exit code $exitCode';
    return combined.length > 240
        ? '${combined.substring(0, 240)}… (exit code $exitCode)'
        : '$combined (exit code $exitCode)';
  }
}

class TerminalCommandException implements Exception {
  final String message;
  const TerminalCommandException(this.message);

  @override
  String toString() => message;
}

/// Runs only direct, allowlisted developer commands.
///
/// This is deliberately not a general shell bridge. An LLM response is
/// untrusted input, so shell operators, pipes, redirects, environment
/// assignments, and command substitution are rejected before a process starts.
abstract class TerminalCommandExecutor {
  bool get isSupported;
  String get unavailableReason;

  Future<TerminalCommandResult> execute(
    TerminalCommand command, {
    Duration timeout = const Duration(minutes: 2),
  });
}

class ProcessTerminalCommandExecutor implements TerminalCommandExecutor {
  static const _allowedExecutables = <String>{
    'dart',
    'flutter',
    'gradle',
    'gradlew',
    './gradlew',
    'echo',
    'pwd',
    'ls',
    'test',
  };

  final String? workingDirectory;
  final int maxOutputChars;

  ProcessTerminalCommandExecutor({
    String? workingDirectory,
    this.maxOutputChars = 100000,
  }) : workingDirectory = workingDirectory ??
            Platform.environment['CORTEX_PROJECT_DIR'];

  @override
  bool get isSupported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  String get unavailableReason => Platform.isAndroid
      ? 'The app sandbox cannot directly launch Termux commands. Use the MiniMemory CLI inside Termux or configure a remote CI runner.'
      : Platform.isIOS
          ? 'iOS does not permit general local terminal process execution. Configure a remote CI runner.'
          : 'Terminal execution is unavailable on this platform.';

  @override
  Future<TerminalCommandResult> execute(
    TerminalCommand command, {
    Duration timeout = const Duration(minutes: 2),
  }) async {
    if (!isSupported) {
      throw TerminalCommandException(unavailableReason);
    }

    final executable = command.executable.trim();
    _validateArguments(executable, command.arguments);
    // Exact match only: matching on the basename would let
    // `/any/path/dart` run an arbitrary binary.
    if (!_allowedExecutables.contains(executable)) {
      throw TerminalCommandException(
        'Command rejected by the Cortex safety policy: ${command.display}',
      );
    }

    final workspace = workingDirectory;
    if (workspace == null || workspace.trim().isEmpty) {
      throw const TerminalCommandException(
        'No project workspace selected. Set CORTEX_PROJECT_DIR or provide a workspace path.',
      );
    }
    if (!Directory(workspace).existsSync()) {
      throw TerminalCommandException('Project workspace does not exist: $workspace');
    }

    final stopwatch = Stopwatch()..start();
    try {
      final process = await Process.start(
        executable,
        command.arguments,
        workingDirectory: workspace,
        runInShell: false,
      );
      final out = _readBounded(process.stdout, maxOutputChars);
      final err = _readBounded(process.stderr, maxOutputChars);
      final int exitCode;
      try {
        exitCode = await process.exitCode.timeout(timeout);
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill); // do not leave it running
        await Future.wait([out, err]);
        rethrow;
      }
      final stdoutText = await out;
      final stderrText = await err;
      stopwatch.stop();

      return TerminalCommandResult(
        command: command,
        exitCode: exitCode,
        stdout: stdoutText,
        stderr: stderrText,
        duration: stopwatch.elapsed,
      );
    } on TimeoutException {
      stopwatch.stop();
      throw TerminalCommandException(
        'Command timed out after ${timeout.inSeconds}s: ${command.display}',
      );
    } on ProcessException catch (e) {
      stopwatch.stop();
      throw TerminalCommandException(
        'Could not start ${command.display}: ${e.message}',
      );
    }
  }

  Future<String> _readBounded(Stream<List<int>> stream, int maxChars) async {
    final buffer = StringBuffer();
    var remaining = maxChars.clamp(1024, 1000000).toInt();
    var truncated = false;
    await for (final chunk in stream.transform(const Utf8Decoder(allowMalformed: true))) {
      if (remaining <= 0) {
        truncated = true;
        continue;
      }
      final part = chunk.length <= remaining ? chunk : chunk.substring(0, remaining);
      buffer.write(part);
      remaining -= part.length;
      if (part.length < chunk.length) truncated = true;
    }
    if (truncated) buffer.write('\n[output truncated by Cortex]');
    return buffer.toString();
  }

  /// Allow only the small set of toolchain operations Cortex actually needs.
  /// In particular, do not let an LLM turn dart/flutter into an arbitrary
  /// code-execution launcher.
  static void _validateArguments(String executable, List<String> args) {
    final shellPattern = RegExp(r'[;&|><`]|[$][(]|[$][{]|\\n|\\r');
    if (args.any(shellPattern.hasMatch)) {
      throw const TerminalCommandException(
        'Command rejected: shell syntax is not permitted in arguments.',
      );
    }

    final base = executable.split('/').last;
    if (base == 'dart') {
      if (args.isEmpty ||
          !(args[0] == 'pub' || args[0] == 'analyze' || args[0] == 'test')) {
        throw const TerminalCommandException(
          'Only dart pub/analyze/test commands are allowed.',
        );
      }
      if (args.contains('run') ||
          args.contains('compile') ||
          args.contains('eval')) {
        throw const TerminalCommandException(
          'Arbitrary Dart execution is not allowed by the Cortex verifier.',
        );
      }
    }

    // `pub global activate`, `pub publish` and friends change the machine or
    // upload code, so only dependency operations are accepted.
    if ((base == 'dart' || base == 'flutter') &&
        args.isNotEmpty &&
        args[0] == 'pub' &&
        (args.length < 2 ||
            !const {'get', 'upgrade', 'outdated', 'deps'}.contains(args[1]))) {
      throw const TerminalCommandException(
        'Only pub get/upgrade/outdated/deps are allowed.',
      );
    }

    if (base == 'flutter') {
      if (args.isEmpty) {
        throw const TerminalCommandException('Incomplete Flutter command.');
      }
      const allowed = {
        'pub',
        'analyze',
        'test',
        'build',
        'doctor',
        'config',
      };
      if (!allowed.contains(args[0])) {
        throw const TerminalCommandException(
          'Only Flutter pub/analyze/test/build/doctor/config commands are allowed.',
        );
      }
      if (args[0] == 'build' &&
          (args.length < 2 || !const {
            'apk',
            'appbundle',
            'windows',
            'ios',
            'ipa',
            'web',
            'macos',
            'linux',
          }.contains(args[1]))) {
        throw const TerminalCommandException('Unsupported Flutter build target.');
      }
    }

    if (base == 'gradle' || base == 'gradlew') {
      final tasks = args.where((a) => !a.startsWith('-')).toList();
      final taskPattern = RegExp(r'^(assemble|bundle|test|lint)[A-Za-z0-9:_-]*$');
      if (tasks.isEmpty || tasks.any((task) => !taskPattern.hasMatch(task))) {
        throw const TerminalCommandException(
          'Only Gradle build/test/lint tasks are allowed.',
        );
      }
    }
  }

  /// Parses the optional `## Commands` section emitted by Cortex.
  ///
  /// Each command must be on its own line:
  ///
  ///     resolve: dart pub get
  ///     lint: dart analyze
  ///     test: dart test
  ///     build: flutter build apk --release
  ///
  /// Only the four executable phases are accepted. The parser intentionally
  /// rejects shell syntax and never uses `sh -c`.
  static List<TerminalCommand> parse(String raw) {
    final header =
        RegExp(r'##\s*Commands\s*\n([\s\S]*)', caseSensitive: false)
            .firstMatch(raw);
    if (header == null) return const <TerminalCommand>[];

    final commands = <TerminalCommand>[];
    for (final rawLine in header.group(1)!.split('\n')) {
      var line = rawLine.trim();
      if (line.isEmpty || line.startsWith('```')) continue;
      if (line.startsWith('- ')) line = line.substring(2).trim();

      final separator = line.indexOf(':');
      if (separator <= 0 || separator == line.length - 1) continue;
      final phase = line.substring(0, separator).trim().toLowerCase();
      if (!const {'resolve', 'lint', 'test', 'build'}.contains(phase)) {
        continue;
      }

      final commandText = line.substring(separator + 1).trim();
      if (_containsShellSyntax(commandText)) continue;
      final tokens = _tokenize(commandText);
      if (tokens.isEmpty) continue;

      commands.add(TerminalCommand(
        phase: phase,
        executable: tokens.first,
        arguments: tokens.skip(1).toList(growable: false),
      ));
    }
    return commands;
  }

  static bool _containsShellSyntax(String text) =>
      RegExp(r'''[;&|><`]|[$][(]|[$][{]|\n|\r''').hasMatch(text);

  static List<String> _tokenize(String text) {
    final tokens = <String>[];
    final current = StringBuffer();
    String? quote;

    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          current.write(char);
        }
      } else if (char == "'" || char == '"') {
        quote = char;
      } else if (char.trim().isEmpty) {
        if (current.length > 0) {
          tokens.add(current.toString());
          current.clear();
        }
      } else {
        current.write(char);
      }
    }

    if (quote != null) return const <String>[];
    if (current.length > 0) tokens.add(current.toString());
    return tokens;
  }
}