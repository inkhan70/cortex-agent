import 'profile_screen.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/app_info.dart';
import '../models/app_settings.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import 'about_screen.dart';
import 'model_library_screen.dart';

/// Settings screen: online/offline mode, API key management, theme toggle,
/// score threshold slider, and system diagnostics.
///
/// Enhanced build: keeps all five LLM providers (Gemini, GPT, Claude,
/// OpenRouter, DeepSeek) rendered in the previous-version visual style.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _apiKeyController;
  late final TextEditingController _memoryEndpointController;
  late LlmProvider _lastSelectedProvider;
  bool _saving = false;

  /// Live value while the threshold slider is being dragged. Persisting on
  /// every frame used to cause jank, so the write is deferred to drag-end.
  double? _pendingThreshold;

  @override
  void initState() {
    super.initState();
    final initialSettings = context.read<AppController>().settings;
    _lastSelectedProvider = initialSettings.provider;
    _apiKeyController = TextEditingController(
      text: _getApiKeyForProvider(initialSettings, initialSettings.provider),
    );
    _memoryEndpointController =
        TextEditingController(text: initialSettings.memoryEndpoint);
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _memoryEndpointController.dispose();
    super.dispose();
  }

  /// Saves the memory endpoint typed by the user (defensive trim).
  void _saveMemoryEndpoint(AppController controller) {
    final endpoint = _memoryEndpointController.text.trim();
    if (endpoint.isNotEmpty && endpoint != controller.settings.memoryEndpoint) {
      _save(controller,
          controller.settings.copyWith(memoryEndpoint: endpoint));
    }
  }

  /// Probes the local memory service and reports the result inline.
  Future<void> _testMemory(AppController controller) async {
    _saveMemoryEndpoint(controller);
    final health = await controller.memory.healthDetail();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!health.available) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Memory service unreachable '
            '(start it with: python server.py --root ~/minimemory_data)'),
      ));
    } else {
      messenger.showSnackBar(SnackBar(
        content: Text('Memory OK - ${health.totalMemories} memories '
            'across ${health.domains.length} domains'),
      ));
    }
  }

  /// Re-syncs the key field when the selected provider changes outside this
  /// screen (or via a previous build). Doing this in a lifecycle callback
  /// instead of during [build] avoids "setState during build" hazards.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = context.read<AppController>().settings;
    if (_lastSelectedProvider != settings.provider) {
      _lastSelectedProvider = settings.provider;
      _apiKeyController.text =
          _getApiKeyForProvider(settings, settings.provider);
    }
  }

  String _getApiKeyForProvider(AppSettings settings, LlmProvider provider) {
    return settings.apiKeyFor(provider);
  }

  String _apiKeyLabel(LlmProvider provider) {
    switch (provider) {
      case LlmProvider.gemini:
        return 'Gemini';
      case LlmProvider.openai:
        return 'OpenAI';
      case LlmProvider.claude:
        return 'Claude';
      case LlmProvider.openRouter:
        return 'OpenRouter';
      case LlmProvider.deepseek:
        return 'DeepSeek';
      case LlmProvider.local:
        return 'Local';
    }
  }

  Future<void> _save(AppController controller, AppSettings next) async {
    setState(() => _saving = true);
    await controller.updateSettings(next);
    if (mounted) setState(() => _saving = false);
  }

  void _onProviderChanged(AppController controller, LlmProvider newProvider) {
    final settings = controller.settings;
    if (_lastSelectedProvider != newProvider) {
      _lastSelectedProvider = newProvider;
      _apiKeyController.text = _getApiKeyForProvider(settings, newProvider);
    }
    _save(controller, settings.copyWith(provider: newProvider));
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final settings = controller.settings;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Settings',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _SectionCard(
            title: 'Operating Mode',
            icon: Icons.cloud_outlined,
            child: Column(
              children: [
                _SelectableTile(
                  title: 'Auto',
                  subtitle: 'Use cloud when online, fall back to offline',
                  icon: Icons.auto_awesome,
                  selected: settings.mode == AgentMode.auto,
                  onTap: () =>
                      _save(controller, settings.copyWith(mode: AgentMode.auto)),
                ),
                _SelectableTile(
                  title: 'Online',
                  subtitle: 'Always use cloud LLM (Gemini / GPT / Claude)',
                  icon: Icons.cloud,
                  selected: settings.mode == AgentMode.online,
                  onTap: () => _save(
                      controller, settings.copyWith(mode: AgentMode.online)),
                ),
                _SelectableTile(
                  title: 'Offline',
                  subtitle: 'Use the local engine, no network needed',
                  icon: Icons.offline_bolt,
                  selected: settings.mode == AgentMode.offline,
                  onTap: () => _save(
                      controller, settings.copyWith(mode: AgentMode.offline)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Provider',
            icon: Icons.cloud_queue,
            child: Column(
              children: [
                _SelectableTile(
                  title: 'Gemini',
                  subtitle: 'Google Generative AI',
                  icon: Icons.smart_toy_outlined,
                  selected: settings.provider == LlmProvider.gemini,
                  onTap: () => _onProviderChanged(controller, LlmProvider.gemini),
                ),
                _SelectableTile(
                  title: 'GPT (OpenAI)',
                  subtitle: 'OpenAI chat completions',
                  icon: Icons.bolt,
                  selected: settings.provider == LlmProvider.openai,
                  onTap: () => _onProviderChanged(controller, LlmProvider.openai),
                ),
                _SelectableTile(
                  title: 'Claude (Anthropic)',
                  subtitle: 'Anthropic Messages API',
                  icon: Icons.psychology_outlined,
                  selected: settings.provider == LlmProvider.claude,
                  onTap: () => _onProviderChanged(controller, LlmProvider.claude),
                ),
                _SelectableTile(
                  title: 'OpenRouter',
                  subtitle: 'Unified API for open models',
                  icon: Icons.hub_outlined,
                  selected: settings.provider == LlmProvider.openRouter,
                  onTap: () =>
                      _onProviderChanged(controller, LlmProvider.openRouter),
                ),
                _SelectableTile(
                  title: 'DeepSeek',
                  subtitle: 'DeepSeek reasoning LLMs',
                  icon: Icons.memory,
                  selected: settings.provider == LlmProvider.deepseek,
                  onTap: () =>
                      _onProviderChanged(controller, LlmProvider.deepseek),
                ),
                _SelectableTile(
                  title: 'Local / Offline',
                  subtitle:
                      'Run a GGUF model on this device - no network, no API key',
                  icon: Icons.offline_bolt_outlined,
                  selected: settings.provider == LlmProvider.local,
                  onTap: () =>
                      _onProviderChanged(controller, LlmProvider.local),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Offline Model Library',
            icon: Icons.download_for_offline_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Download, import and manage on-device models. Prompts sent to '
                  'a local model never leave the device.',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: Colors.grey),
                ),
                const SizedBox(height: 6),
                Text(
                  controller.offlineStatus,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: AppTheme.accent),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const ModelLibraryScreen(),
                      ),
                    ),
                    icon: const Icon(Icons.library_books_outlined, size: 18),
                    label: const Text('Open Model Library'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (settings.provider.requiresApiKey)
            _SectionCard(
            title: 'API Key',
            icon: Icons.key,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _apiKeyController,
                  obscureText: true,
                  decoration: InputDecoration(
                    hintText:
                        'Paste your ${_apiKeyLabel(settings.provider)} API key',
                    prefixIcon: const Icon(Icons.vpn_key, size: 20),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Required for online mode. Stored locally on your device.',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: Colors.grey),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton(
                    onPressed: _saving
                        ? null
                        : () {
                            final text = _apiKeyController.text.trim();
                            final updated = switch (settings.provider) {
                              LlmProvider.gemini =>
                                settings.copyWith(apiKey: text),
                              LlmProvider.openai =>
                                settings.copyWith(openAiApiKey: text),
                              LlmProvider.claude =>
                                settings.copyWith(claudeApiKey: text),
                              LlmProvider.openRouter =>
                                settings.copyWith(openRouterApiKey: text),
                              LlmProvider.deepseek =>
                                settings.copyWith(deepSeekApiKey: text),
                              LlmProvider.local => settings,
                            };
                            _save(controller, updated);
                          },
                    child: const Text('Save Key'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Appearance',
            icon: Icons.palette_outlined,
            child: Column(
              children: [
                _SelectableTile(
                  title: 'Dark mode',
                  subtitle: 'Tech / developer aesthetic',
                  icon: Icons.dark_mode_outlined,
                  selected: settings.themeMode == ThemeMode.dark,
                  onTap: () => _save(
                      controller, settings.copyWith(themeMode: ThemeMode.dark)),
                ),
                _SelectableTile(
                  title: 'Light mode',
                  subtitle: 'Clean and minimal',
                  icon: Icons.light_mode_outlined,
                  selected: settings.themeMode == ThemeMode.light,
                  onTap: () => _save(
                      controller, settings.copyWith(themeMode: ThemeMode.light)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Self-Evaluation',
            icon: Icons.insights,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('Score threshold'),
                    const Spacer(),
                    Text(
                      '${_pendingThreshold?.round() ?? settings.scoreThreshold}',
                      style: const TextStyle(
                        color: AppTheme.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: _pendingThreshold ??
                      settings.scoreThreshold.toDouble().clamp(50, 100),
                  min: 50,
                  max: 100,
                  divisions: 10,
                  label:
                      '${_pendingThreshold?.round() ?? settings.scoreThreshold}',
                  // Update locally while dragging; only persist when the drag
                  // finishes (writing on every frame caused visible jank).
                  onChanged: (v) => setState(() => _pendingThreshold = v),
                  onChangeEnd: (v) {
                    setState(() => _pendingThreshold = null);
                    _save(
                      controller,
                      settings.copyWith(scoreThreshold: v.round()),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Network Status',
            icon: Icons.wifi,
            child: Row(
              children: [
                Icon(
                  controller.online ? Icons.cloud_done : Icons.cloud_off,
                  color: controller.online ? Colors.green : Colors.orange,
                ),
                const SizedBox(width: 10),
                Text(controller.online ? 'Connected' : 'Offline'),
                const Spacer(),
                OutlinedButton(
                  onPressed: () => controller.refreshNetwork(),
                  child: const Text('Check'),
                ),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('Profile and privacy'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => ProfileScreen(
                    endpoint: controller.settings.memoryEndpoint))),
          ),
          _SectionCard(
            title: 'Local Memory (minimemory)',
            icon: Icons.psychology_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.memory, color: AppTheme.accent),
                  title: const Text('Enrich prompts with local memory'),
                  subtitle: const Text(
                    'Optional. Cortex works normally when the memory '
                    'service is off or unavailable.',
                    style: TextStyle(fontSize: 12),
                  ),
                  value: settings.memoryEnabled,
                  onChanged: (v) => _save(
                      controller, settings.copyWith(memoryEnabled: v)),
                ),
                if (settings.memoryEnabled) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: _memoryEndpointController,
                    enabled: settings.memoryEnabled,
                    decoration: const InputDecoration(
                      labelText: 'Memory service URL',
                      hintText: 'http://127.0.0.1:8765',
                      prefixIcon: Icon(Icons.lan_outlined),
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    onSubmitted: (_) => _saveMemoryEndpoint(controller),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _testMemory(controller),
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: const Text('Test connection'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.info_outline, color: AppTheme.accent),
              title: const Text(
                'About',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: const Text(kAboutCredit),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const AboutScreen()),
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;
  const _SectionCard({
    required this.title,
    required this.icon,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: AppTheme.accent),
                const SizedBox(width: 8),
                Text(title,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class _SelectableTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  const _SelectableTile({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.1)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? AppTheme.accent.withValues(alpha: 0.5)
                : Colors.grey.withValues(alpha: 0.15),
          ),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 20,
                color: selected ? AppTheme.accent : Colors.grey),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: selected ? AppTheme.accent : null,
                      )),
                  if (subtitle.isNotEmpty)
                    Text(subtitle,
                        style: const TextStyle(
                            fontSize: 12, color: Colors.grey)),
                ],
              ),
            ),
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 20,
              color: selected ? AppTheme.accent : Colors.grey,
            ),
          ],
        ),
      ),
    );
  }
}
