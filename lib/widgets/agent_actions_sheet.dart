import '../screens/zip_screen.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/app_controller.dart';
import '../theme/app_theme.dart';

void showAgentActionsMenu(BuildContext context) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (context) => const AgentActionsSheet(),
  );
}

class AgentActionsSheet extends StatelessWidget {
  const AgentActionsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.surfaceDark : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Handle indicator
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 20),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),

              if (controller.activeActionStatus.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accent),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          controller.activeActionStatus,
                          style: const TextStyle(fontSize: 12, color: AppTheme.accent),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              _buildListItem(
                icon: Icons.folder_zip_outlined,
                title: 'Upload ZIP',
                subtitle: 'Read, edit and save files in a ZIP',
                onTap: () {
                  final nav = Navigator.of(context)..pop();
                  nav.push(MaterialPageRoute<void>(
                      builder: (_) => ZipScreen(controller: controller)));
                },
              ),
              _buildListItem(
                icon: Icons.note_add_outlined,
                title: 'Canvas',
                subtitle: 'Code, write, or make slides',
                onTap: () {
                  _withTopic(context, 'Canvas', controller.triggerCanvas);
                },
              ),
              _buildListItem(
                icon: Icons.grid_view_outlined,
                title: 'Deep research',
                subtitle: 'Get detailed reports',
                onTap: () {
                  _withTopic(context, 'Deep research', controller.triggerDeepResearch);
                },
              ),
              _buildListItem(
                icon: Icons.menu_book_outlined,
                title: 'Guided learning',
                subtitle: 'Get step-by-step help',
                onTap: () {
                  _withTopic(context, 'Guided learning', controller.triggerGuidedLearning);
                },
              ),

              const SizedBox(height: 8),

              // Personal Intelligence Switch Toggle
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.person_outline),
                title: Row(
                  children: [
                    const Text(
                      'Personal Intelligence',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.grey.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text('Labs', style: TextStyle(fontSize: 10)),
                    ),
                  ],
                ),
                subtitle: const Text('Personalize chat if helpful'),
                value: controller.personalIntelligence,
                onChanged: (val) => controller.togglePersonalIntelligence(val),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _withTopic(BuildContext context, String title,
      Future<void> Function(String) run) async {
    final nav = Navigator.of(context)..pop();
    var topic = '';
    final ok = await showDialog<bool>(
      context: nav.context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: const Key('topicField'),
          autofocus: true,
          decoration: const InputDecoration(hintText: 'What topic?'),
          onChanged: (value) => topic = value,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Start')),
        ],
      ),
    );
    if (ok == true && topic.trim().isNotEmpty) await run(topic.trim());
  }

  Widget _buildListItem({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 26, color: AppTheme.accent),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      onTap: onTap,
    );
  }
}
