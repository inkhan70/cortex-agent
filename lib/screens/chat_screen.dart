import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/chat_message.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/agent_actions_sheet.dart';
import '../widgets/code_view.dart';

/// Chat interface where the user describes an app idea and Cortex responds
/// with a plan and generated code.
///
/// Enhanced build: keeps the Agent Actions bottom sheet entry point and the
/// background-action status banner alongside the previous-version visual style.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _textController = TextEditingController();
  final _scrollController = ScrollController();
  bool _busy = false;

  static const _suggestions = [
    'Build a habit tracker app',
    'Create a weather app with maps',
    'Make a to-do list with dark mode',
    'Build a chat app with login',
  ];

  @override
  void dispose() {
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Explicit learn pathway: stores this message in the local minimemory
  /// service via the controller. Shows inline feedback and never disturbs
  /// the conversation otherwise.
  Future<void> _rememberMessage(
      BuildContext context, ChatMessage message) async {
    final controller = context.read<AppController>();
    final messenger = ScaffoldMessenger.of(context);
    final ok = await controller.rememberInMemory(message.content);
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      content: Text(ok
          ? 'Saved to local memory'
          : 'Memory service unavailable (start server.py in Termux)'),
      duration: const Duration(seconds: 2),
    ));
  }

  Future<void> _send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _busy) return;
    _textController.clear();

    setState(() => _busy = true);
    _scrollToBottom();

    try {
      // Delegating to the controller keeps a single source of truth: it records
      // the user turn, runs the Cortex Loop, appends the reply and persists the
      // conversation. Doing this inline previously added the user message a
      // second time and never saved the history.
      await context.read<AppController>().submitPrompt(trimmed);
    } finally {
      if (mounted) setState(() => _busy = false);
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final messages = controller.messages;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.psychology_alt,
                  color: AppTheme.accent, size: 20),
            ),
            const SizedBox(width: 10),
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Cortex AI Agent',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                Text('Autonomous dev agent',
                    style: TextStyle(fontSize: 11, color: Colors.grey)),
              ],
            ),
          ],
        ),
        actions: [
          _OnlineBadge(online: controller.online),
          IconButton(
            tooltip: 'Clear chat',
            icon: const Icon(Icons.delete_outline),
            onPressed: messages.isEmpty
                ? null
                : () => controller.clearChat(),
          ),
        ],
      ),
      body: Column(
        children: [
          // Background action status banner (Deep research / Canvas / etc.)
          if (controller.activeActionStatus.isNotEmpty)
            Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              color: AppTheme.accent.withValues(alpha: 0.12),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      controller.activeActionStatus,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppTheme.accent,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: messages.isEmpty
                ? _EmptyState(
                    suggestions: _suggestions,
                    onTap: _send,
                    busy: _busy,
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(16),
                    itemCount: messages.length,
                    itemBuilder: (_, i) => _MessageBubble(
                      key: ValueKey(messages[i].id),
                      message: messages[i],
                      onRemember: () => _rememberMessage(context, messages[i]),
                    ),
                  ),
          ),
          if (_busy) const _TypingIndicator(),
          _InputBar(
            controller: _textController,
            busy: _busy,
            onSend: _send,
          ),
        ],
      ),
    );
  }
}

class _OnlineBadge extends StatelessWidget {
  final bool online;
  const _OnlineBadge({required this.online});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: (online ? Colors.green : Colors.orange)
              .withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              online ? Icons.cloud_done : Icons.cloud_off,
              size: 14,
              color: online ? Colors.green : Colors.orange,
            ),
            const SizedBox(width: 4),
            Text(
              online ? 'Online' : 'Offline',
              style: TextStyle(
                fontSize: 11,
                color: online ? Colors.green : Colors.orange,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final VoidCallback? onRemember;
  const _MessageBubble({super.key, required this.message, this.onRemember});

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == MessageRole.user;
    final isSystem = message.role == MessageRole.system;

    if (isSystem) {
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
        ),
        child: Text(
          message.content,
          style: const TextStyle(color: Colors.orange, fontSize: 13),
        ),
      );
    }

    if (message.isCode) {
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        child: CodeView(
          code: message.content,
          language: message.codeLanguage ?? 'dart',
        ),
      );
    }

    final align = isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: onRemember,
        child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? AppTheme.accent.withValues(alpha: 0.15)
              : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(isUser ? 16 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 16),
          ),
          border: isUser
              ? Border.all(color: AppTheme.accent.withValues(alpha: 0.4))
              : Border.all(color: Colors.grey.withValues(alpha: 0.2)),
        ),
        child: Column(
          crossAxisAlignment: align,
          children: [
            Text(
              message.content,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    height: 1.5,
                  ),
            ),
            const SizedBox(height: 6),
            Text(
              _formatTime(message.timestamp),
              style: TextStyle(
                fontSize: 10,
                color: Colors.grey.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  String _formatTime(DateTime t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

class _TypingIndicator extends StatelessWidget {
  const _TypingIndicator();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: _Dot(i: i),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Dot extends StatefulWidget {
  final int i;
  const _Dot({required this.i});

  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) {
        final phase = (_c.value + widget.i * 0.2) % 1.0;
        return Opacity(
          opacity: 0.3 + 0.7 * phase,
          child: Container(
            width: 8,
            height: 8,
            decoration: const BoxDecoration(
              color: AppTheme.accent,
              shape: BoxShape.circle,
            ),
          ),
        );
      },
    );
  }
}

class _InputBar extends StatelessWidget {
  final TextEditingController controller;
  final bool busy;
  final ValueChanged<String> onSend;
  const _InputBar({
    required this.controller,
    required this.busy,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Row(
          children: [
            // Agent Actions bottom-sheet entry point (enhanced feature).
            IconButton(
              onPressed: busy ? null : () => showAgentActionsMenu(context),
              tooltip: 'Agent features',
              style: IconButton.styleFrom(
                foregroundColor: AppTheme.accent,
              ),
              icon: const Icon(Icons.add_circle_outline),
            ),
            Expanded(
              child: TextField(
                controller: controller,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  hintText: 'Describe an app idea\u2026',
                  prefixIcon: Icon(Icons.lightbulb_outline, size: 20),
                ),
                onSubmitted: busy ? null : onSend,
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: busy ? null : () => onSend(controller.text),
              style: IconButton.styleFrom(
                backgroundColor: AppTheme.accent,
                foregroundColor: Colors.black,
              ),
              icon: const Icon(Icons.send),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final List<String> suggestions;
  final ValueChanged<String> onTap;
  final bool busy;
  const _EmptyState({
    required this.suggestions,
    required this.onTap,
    required this.busy,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? const Color(0xFF4FFFD4) : AppTheme.accentDark;

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      children: [
        const SizedBox(height: 16),
        Center(
          child: Container(
            width: 104,
            height: 104,
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF0E2325)
                  : AppTheme.accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(40),
            ),
            child: Icon(Icons.psychology_alt, color: accent, size: 52),
          ),
        ),
        const SizedBox(height: 28),
        const Text(
          'What should we build?',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Describe an app idea and Cortex will plan it, generate code, and '
          'run the full Cortex Loop to evaluate it.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            color: Colors.grey.withValues(alpha: 0.9),
          ),
        ),
        const SizedBox(height: 32),
        ...suggestions.map(
          (s) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: busy ? null : () => onTap(s),
                style: OutlinedButton.styleFrom(
                  alignment: Alignment.centerLeft,
                  foregroundColor: accent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  side: BorderSide(color: accent, width: 1),
                  shape: const StadiumBorder(),
                ),
                child: Row(
                  children: [
                    Icon(Icons.auto_awesome, size: 16, color: accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        s,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
