import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/offline_model.dart';
import '../services/app_controller.dart';
import '../services/device_capability_service.dart';
import '../services/offline_llm_service.dart';
import '../services/offline_model_manager.dart';
import '../theme/app_theme.dart';

/// Browse, download, import, select and delete on-device GGUF models.
///
/// Everything here works from the app's private documents directory, so no
/// storage permission is needed and a model that the user deletes is really gone.
class ModelLibraryScreen extends StatefulWidget {
  const ModelLibraryScreen({super.key});

  @override
  State<ModelLibraryScreen> createState() => _ModelLibraryScreenState();
}

class _ModelLibraryScreenState extends State<ModelLibraryScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Defer to the first frame so the model directory rescan never runs during
    // build (it performs real file I/O).
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  Future<void> _reload() async {
    final controller = context.read<AppController>();
    await controller.models.refresh();
    await controller.capabilities.read(forceRefresh: true);
    if (mounted) setState(() {});
  }

  /// Runs [action], surfacing any failure as a snack bar instead of a crash.
  Future<void> _guard(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on ModelLibraryException catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Unexpected error: ${e.toString().split('\n').first}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _download(AppController controller, OfflineModel model) async {
    final caps = await controller.capabilities.read();
    if (!caps.canDownload(model)) {
      final freeGb = (caps.freeStorageMb / 1024).toStringAsFixed(1);
      _snack(
        'Not enough free storage for ${model.displayName} '
        '(${model.sizeLabel} needed, $freeGb GB free).',
      );
      return;
    }
    if (caps.hasReliableRam && model.minRamMb > caps.ramBudgetMb) {
      // Warn rather than block: the user may still want it for a future device.
      _snack(
        'Heads up: ${model.displayName} needs about ${model.minRamLabel} of free RAM '
        'on this device and may fail to load.',
      );
    }

    await _guard(() async {
      await controller.models.download(model);
      await controller.selectOfflineModel(model);
      _snack('${model.displayName} downloaded and selected.');
    });
  }

  Future<void> _import(AppController controller) async {
    await _guard(() async {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );
      final path = result == null || result.files.isEmpty
          ? null
          : result.files.single.path;
      if (path == null) return;

      final savedPath = await controller.models.importFromPath(path);
      await controller.selectOfflineModelPath(savedPath);
      _snack('Model imported and selected.');
    });
  }

  Future<void> _delete(AppController controller, OfflineModel model) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete model?'),
        content: Text(
          '${model.displayName} (${model.sizeLabel}) will be removed from this '
          'device. You can download it again at any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _guard(() async {
      await controller.models.delete(model);
      // If the deleted model was active, drop the stale selection.
      if (controller.settings.offlineModelId == model.id) {
        await controller.clearOfflineModel();
      }
      _snack('${model.displayName} deleted.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final manager = controller.models;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Model Library'),
        actions: [
          IconButton(
            tooltip: 'Import a GGUF file',
            onPressed: _busy ? null : () => _import(controller),
            icon: const Icon(Icons.file_upload_outlined),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: FutureBuilder<DeviceCapabilities>(
        future: controller.capabilities.read(),
        builder: (context, snapshot) {
          final caps = snapshot.data;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              _RuntimeCard(controller: controller),
              const SizedBox(height: 12),
              if (caps != null) _DeviceCard(caps: caps),
              const SizedBox(height: 12),
              if (manager.isBusy && manager.progress != null)
                _DownloadBanner(progress: manager.progress!),
              if (manager.isBusy && manager.progress != null)
                const SizedBox(height: 12),
              const _SectionLabel('Available models'),
              ...OfflineModelRegistry.all.map(
                (model) => _ModelCard(
                  model: model,
                  installed: manager.installedFileNames.contains(model.fileName),
                  isActive: controller.settings.offlineModelId == model.id ||
                      (controller.settings.offlineModelPath ?? '')
                          .endsWith(model.fileName),
                  recommended: caps?.bestModel?.id == model.id,
                  runnable: caps == null || !caps.hasReliableRam
                      ? true
                      : model.minRamMb <= caps.ramBudgetMb,
                  busy: _busy || manager.isBusy,
                  progress: manager.activeDownloadId == model.id
                      ? manager.progress
                      : null,
                  onDownload: () => _download(controller, model),
                  onSelect: () => _guard(() => controller.selectOfflineModel(model)),
                  onDelete: () => _delete(controller, model),
                ),
              ),
              const SizedBox(height: 8),
              _ImportedSection(controller: controller, busy: _busy || manager.isBusy),
              const SizedBox(height: 16),
              const _SectionLabel('How it works'),
              const _InfoCard(),
            ],
          );
        },
      ),
    );
  }
}

/// Shown when the native runtime or a selected model is missing.
class _RuntimeCard extends StatelessWidget {
  const _RuntimeCard({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final engine = OfflineInference.engine;
    final supported = engine.isSupported;
    final hasModel = controller.settings.hasOfflineModel;

    final Color tint;
    final IconData icon;
    final String title;
    final String body;

    if (!supported) {
      tint = Colors.orange;
      icon = Icons.memory_outlined;
      title = 'Local runtime unavailable';
      body = engine.backendInfo;
    } else if (!hasModel) {
      tint = AppTheme.accent;
      icon = Icons.download_for_offline_outlined;
      title = 'No model installed yet';
      body = 'Download a model below, or import a .gguf file you already have. '
          'Models run entirely on this device.';
    } else {
      tint = AppTheme.accent;
      icon = Icons.check_circle_outline;
      title = 'Active: ${controller.offlineStatus}';
      body = 'Offline inference is ready. Prompts run locally with no network '
          'and no API key.';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tint.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: tint),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(body, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Device RAM / storage readout and the device-appropriate recommendation.
class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.caps});

  final DeviceCapabilities caps;

  @override
  Widget build(BuildContext context) {
    final best = caps.bestModel;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.phone_android, size: 18, color: AppTheme.accent),
              const SizedBox(width: 8),
              Text('This device',
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 8),
          Text(caps.summary, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          if (caps.cannotRunAnyModel)
            Text(
              'This device does not have enough free RAM for the smallest '
              'supported model. Close other apps and reopen this screen, or use '
              'a cloud provider instead.',
              style: TextStyle(color: Colors.orange.shade300, fontSize: 12.5),
            )
          else if (best != null)
            Text(
              'Recommended for this device: ${best.displayName} '
              '(${best.parameters}, ${best.sizeLabel}).',
              style: const TextStyle(color: AppTheme.accent, fontSize: 12.5),
            ),
        ],
      ),
    );
  }
}

/// Live progress for the model currently downloading.
class _DownloadBanner extends StatelessWidget {
  const _DownloadBanner({required this.progress});

  final DownloadProgress progress;

  @override
  Widget build(BuildContext context) {
    final fraction = progress.fraction;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Downloading ${progress.modelId}…',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 8,
              backgroundColor: Colors.white12,
            ),
          ),
          const SizedBox(height: 6),
          Text(progress.label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// One catalogue entry with its download / select / delete actions.
class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.model,
    required this.installed,
    required this.isActive,
    required this.recommended,
    required this.runnable,
    required this.busy,
    required this.progress,
    required this.onDownload,
    required this.onSelect,
    required this.onDelete,
  });

  final OfflineModel model;
  final bool installed;
  final bool isActive;
  final bool recommended;
  final bool runnable;
  final bool busy;
  final DownloadProgress? progress;
  final VoidCallback onDownload;
  final VoidCallback onSelect;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _Panel(
        borderColor: isActive ? AppTheme.accent : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        model.displayName,
                        style: Theme.of(context)
                            .textTheme
                            .titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(model.subtitle,
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                if (isActive)
                  const _Tag(text: 'ACTIVE', color: AppTheme.accent)
                else if (recommended && runnable)
                  const _Tag(text: 'BEST FIT', color: AppTheme.accent)
                else if (!runnable)
                  _Tag(text: 'NEEDS RAM', color: Colors.orange.shade300),
              ],
            ),
            const SizedBox(height: 10),
            Text(model.description, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                _Meta(icon: Icons.download, text: model.sizeLabel),
                _Meta(icon: Icons.memory, text: '${model.minRamLabel}+ RAM'),
                _Meta(icon: Icons.straighten, text: '${model.contextLength} ctx'),
                if (model.isCoder)
                  const _Meta(icon: Icons.code, text: 'Code-tuned'),
              ],
            ),
            const SizedBox(height: 12),
            if (progress != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: progress!.fraction,
                  minHeight: 6,
                  backgroundColor: Colors.white12,
                ),
              ),
              const SizedBox(height: 6),
              Text(progress!.label,
                  style: Theme.of(context).textTheme.bodySmall),
            ] else
              Row(
                children: [
                  if (!installed)
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: busy ? null : onDownload,
                        icon: const Icon(Icons.download, size: 18),
                        label: const Text('Download'),
                      ),
                    )
                  else ...[
                    Expanded(
                      child: isActive
                          ? OutlinedButton.icon(
                              onPressed: null,
                              icon: const Icon(Icons.check, size: 18),
                              label: const Text('Selected'),
                            )
                          : FilledButton.icon(
                              onPressed: busy ? null : onSelect,
                              icon: const Icon(Icons.play_arrow, size: 18),
                              label: const Text('Select'),
                            ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Delete from device',
                      onPressed: busy ? null : onDelete,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// GGUF files on disk that are not part of the catalogue.
class _ImportedSection extends StatelessWidget {
  const _ImportedSection({required this.controller, required this.busy});

  final AppController controller;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final catalogueNames =
        OfflineModelRegistry.all.map((m) => m.fileName).toSet();
    final imported = controller.models.installedFileNames
        .where((name) => !catalogueNames.contains(name))
        .toList();

    if (imported.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionLabel('Imported models'),
        ...imported.map(
          (name) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _Panel(
              child: Row(
                children: [
                  const Icon(Icons.description_outlined, color: AppTheme.accent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(name,
                        style: Theme.of(context).textTheme.bodyMedium),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            final dir = await controller.models.modelsDirectory();
                            await controller.selectOfflineModelPath(
                              '${dir.path}/$name',
                              displayName: name,
                            );
                          },
                    child: const Text('Select'),
                  ),
                  IconButton(
                    tooltip: 'Delete from device',
                    onPressed: busy
                        ? null
                        : () async {
                            final dir = await controller.models.modelsDirectory();
                            final path = '${dir.path}/$name';
                            try {
                              await controller.models.deletePath(path,
                                  displayName: name);
                              if ((controller.settings.offlineModelPath ?? '') ==
                                  path) {
                                await controller.clearOfflineModel();
                              }
                            } on ModelLibraryException catch (e) {
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(e.message)),
                              );
                            }
                          },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Explains download locations, RAM guidance and privacy.
class _InfoCard extends StatelessWidget {
  const _InfoCard();

  @override
  Widget build(BuildContext context) {
    return const _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Bullet('Models are stored in this app’s private folder — no storage '
              'permission is required and nothing is shared with other apps.'),
          _Bullet('Pick by RAM: 1.5B–2B models run on 4 GB phones, 3B on 6 GB, '
              'and the 7B flagship needs roughly 8 GB of free memory.'),
          _Bullet('Downloads resume from scratch if interrupted; a partial file '
              'is never treated as an installed model.'),
          _Bullet('You can import any GGUF file exported for llama.cpp, even one '
              'that is not listed above.'),
          _Bullet('Prompts sent to a local model never leave the device.'),
        ],
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 5, right: 8),
            child: Icon(Icons.circle, size: 6, color: AppTheme.accent),
          ),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              letterSpacing: 1.2,
              fontWeight: FontWeight.w700,
              color: Colors.white70,
            ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: Colors.white54),
        const SizedBox(width: 4),
        Text(text, style: const TextStyle(fontSize: 11.5, color: Colors.white70)),
      ],
    );
  }
}

/// Flat themed container used by every card on this screen.
class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.borderColor});

  final Widget child;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: borderColor ?? theme.dividerColor,
          width: borderColor != null ? 1.5 : 1,
        ),
      ),
      child: child,
    );
  }
}
