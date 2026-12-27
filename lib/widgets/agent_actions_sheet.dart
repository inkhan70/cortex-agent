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

              // Top Quick Actions Bar (Photos, Camera, Avatar)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _buildQuickAction(Icons.photo_outlined, 'Photos', () {
                    Navigator.pop(context);
                    controller.triggerVisionAnalysis(promptText: 'Analyze selected photo');
                  }),
                  _buildQuickAction(Icons.camera_alt_outlined, 'Camera', () {
                    Navigator.pop(context);
                    controller.triggerVisionAnalysis(promptText: 'Analyze camera snapshot');
                  }),
                  _buildQuickAction(Icons.face_outlined, 'Avatar', () {
                    Navigator.pop(context);
                    controller.submitPrompt('Start interactive voice avatar session');
                  }),
                ],
              ),

              const Divider(height: 32),

              // Feature List Items
              _buildListItem(
                icon: Icons.image_outlined,
                title: 'Images',
                subtitle: 'Create and edit',
                onTap: () {
                  Navigator.pop(context);
                  controller.submitPrompt('Generate image concept options');
                },
              ),
              _buildListItem(
                icon: Icons.music_note_outlined,
                title: 'Music',
                subtitle: 'Make audio tracks',
                onTap: () {
                  Navigator.pop(context);
                  controller.submitPrompt('Compose audio track arrangement');
                },
              ),
              _buildListItem(
                icon: Icons.note_add_outlined,
                title: 'Canvas',
                subtitle: 'Code, write, or make slides',
                onTap: () {
                  Navigator.pop(context);
                  controller.triggerCanvas('Multi-page Flutter Application');
                },
              ),
              _buildListItem(
                icon: Icons.grid_view_outlined,
                title: 'Deep research',
                subtitle: 'Get detailed reports',
                onTap: () {
                  Navigator.pop(context);
                  controller.triggerDeepResearch('Autonomous Flutter AI Coding Architecture');
                },
              ),
              _buildListItem(
                icon: Icons.menu_book_outlined,
                title: 'Guided learning',
                subtitle: 'Get step-by-step help',
                onTap: () {
                  Navigator.pop(context);
                  controller.triggerGuidedLearning('Building State Machines with Provider');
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

  Widget _buildQuickAction(IconData icon, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: Colors.grey.withValues(alpha: 0.12),
            child: Icon(icon, color: AppTheme.accent, size: 24),
          ),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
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
