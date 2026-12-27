import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/theme_map.dart';

import '../theme/app_theme.dart';

/// Interactive code frame featuring syntax highlighting, line numbers,
/// copy feedback, and code execution simulation.
class CodeView extends StatefulWidget {
  final String code;
  final String language;
  final double maxHeight;
  final bool enableExecution;

  const CodeView({
    super.key,
    required this.code,
    this.language = 'dart',
    this.maxHeight = 380.0,
    this.enableExecution = true,
  });

  @override
  State<CodeView> createState() => _CodeViewState();
}

class _CodeViewState extends State<CodeView> {
  bool _copied = false;
  Timer? _copyTimer;

  bool _isExecuting = false;
  bool _showConsole = false;
  List<String> _consoleLogs = [];

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  void _copyToClipboard() async {
    if (widget.code.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: widget.code));

    if (!mounted) return;

    _copyTimer?.cancel();
    setState(() => _copied = true);

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${widget.language.toUpperCase()} snippet copied to clipboard!'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );

    _copyTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _simulateCodeExecution() async {
    if (_isExecuting) return;

    setState(() {
      _isExecuting = true;
      _showConsole = true;
      _consoleLogs = ['[Runner] Compiling ${widget.language.toUpperCase()} script...'];
    });

    await Future.delayed(const Duration(milliseconds: 600));

    if (!mounted) return;
    setState(() {
      _consoleLogs.add('[Runner] Initializing runtime sandbox environment...');
    });

    await Future.delayed(const Duration(milliseconds: 800));

    if (!mounted) return;
    setState(() {
      _consoleLogs.addAll([
        '[Stdout] Execution started.',
        ..._extractPrintStatements(widget.code),
        '[Process] Exited with code 0 (0x0).',
      ]);
      _isExecuting = false;
    });
  }

  List<String> _extractPrintStatements(String source) {
    final printRegex = RegExp(r'(?:print|console\.log|printf|std::cout\s*<<)\s*\((.*?)\);?');
    final matches = printRegex.allMatches(source);

    if (matches.isEmpty) {
      return ['[Stdout] Program finished execution with no console output.'];
    }

    return matches.map((m) {
      final raw = m.group(1)?.replaceAll(RegExp(r'["\x27]'), '').trim() ?? 'null';
      return '[Stdout] $raw';
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0D1117) : const Color(0xFFF6F8FA);
    final headerColor = isDark ? const Color(0xFF161B22) : const Color(0xFFEAEEF2);
    final borderColor = isDark ? const Color(0xFF30363D) : const Color(0xFFD0D7DE);

    final highlightTheme = isDark
        ? themeMap['atom-one-dark'] ?? {}
        : themeMap['atom-one-light'] ?? {};

    final lines = widget.code.split('\n');

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header Controls Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: headerColor,
            child: Row(
              children: [
                const Icon(Icons.code_rounded, size: 16, color: AppTheme.accent),
                const SizedBox(width: 8),
                Text(
                  widget.language.toUpperCase(),
                  style: const TextStyle(
                    color: AppTheme.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
                const Spacer(),
                if (widget.enableExecution) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: _isExecuting ? null : _simulateCodeExecution,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      child: Row(
                        children: [
                          _isExecuting
                              ? const SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.5,
                                    color: AppTheme.accent,
                                  ),
                                )
                              : const Icon(Icons.play_arrow_rounded,
                                  size: 16, color: Colors.greenAccent),
                          const SizedBox(width: 4),
                          Text(
                            _isExecuting ? 'Running...' : 'Run',
                            style: TextStyle(
                              color: _isExecuting ? Colors.grey : Colors.greenAccent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: _copyToClipboard,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(
                      children: [
                        Icon(
                          _copied ? Icons.check_circle_outline_rounded : Icons.copy_rounded,
                          size: 14,
                          color: _copied ? Colors.greenAccent : Colors.grey,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _copied ? 'Copied' : 'Copy',
                          style: TextStyle(
                            color: _copied ? Colors.greenAccent : Colors.grey,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Code Content Box
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            child: SingleChildScrollView(
              scrollDirection: Axis.vertical,
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Line Numbers Column
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: List.generate(
                      lines.length,
                      (index) => Text(
                        '${index + 1}',
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: const ['JetBrains Mono', 'Courier'],
                          fontSize: 12,
                          height: 1.5,
                          color: Colors.grey.withValues(alpha: 0.4),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Highlighted Code View
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: HighlightView(
                        widget.code,
                        language: widget.language.toLowerCase(),
                        theme: highlightTheme,
                        padding: EdgeInsets.zero,
                        textStyle: const TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: ['JetBrains Mono', 'Courier'],
                          fontSize: 12.5,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Interactive Execution Terminal Console
          if (_showConsole)
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF040608) : const Color(0xFF1E242B),
                border: Border(
                  top: BorderSide(color: borderColor),
                ),
              ),
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.terminal_rounded, size: 14, color: Colors.grey),
                      const SizedBox(width: 6),
                      const Text(
                        'EXECUTION CONSOLE',
                        style: TextStyle(
                          color: Colors.grey,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.8,
                        ),
                      ),
                      const Spacer(),
                      InkWell(
                        onTap: () => setState(() => _showConsole = false),
                        child: const Icon(Icons.close_rounded, size: 14, color: Colors.grey),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ..._consoleLogs.map(
                    (log) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 1),
                      child: Text(
                        log,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: log.contains('[Process]')
                              ? AppTheme.accent
                              : (log.contains('[Stdout]') ? Colors.white : Colors.grey),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
