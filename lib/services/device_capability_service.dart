import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/offline_model.dart';

/// A snapshot of the device's ability to run a local model.
@immutable
class DeviceCapabilities {
  /// Total physical RAM in MB (0 when it could not be determined).
  final int totalRamMb;

  /// Currently available RAM in MB (0 when it could not be determined).
  final int availableRamMb;

  /// Free space on the volume holding the models directory, in MB.
  /// Meaningful only when [hasReliableStorage] is true.
  final int freeStorageMb;

  /// True when RAM could not be read, in which case [hasReliableRam] is false
  /// and the app must not block a download it cannot actually measure.
  final bool hasReliableRam;

  /// False means the storage probe failed. Unknown storage must not be shown as
  /// zero free or used to block a download.
  final bool hasReliableStorage;

  const DeviceCapabilities({
    required this.totalRamMb,
    required this.availableRamMb,
    required this.freeStorageMb,
    required this.hasReliableRam,
    this.hasReliableStorage = true,
  });

  /// Conservative budget for loading a model: the smaller of free RAM and half
  /// of total RAM, because Android reclaims background memory aggressively and
  /// a model that exactly equals free RAM will be killed mid-generation.
  int get ramBudgetMb {
    if (!hasReliableRam) return 0;
    final half = totalRamMb ~/ 2;
    return availableRamMb < half ? availableRamMb : half;
  }

  /// The largest catalogue model this device can run, or null when none fit.
  OfflineModel? get bestModel {
    if (!hasReliableRam) return null;
    final runnable = OfflineModelRegistry.runnableOn(ramBudgetMb);
    if (runnable.isEmpty) return null;
    return runnable.reduce((a, b) => a.minRamMb >= b.minRamMb ? a : b);
  }

  /// True when no catalogue model fits in the current RAM budget.
  bool get cannotRunAnyModel => hasReliableRam && ramBudgetMb < _smallestModelMb;

  static int get _smallestModelMb => OfflineModelRegistry.all
      .map((m) => m.minRamMb)
      .reduce((a, b) => a < b ? a : b);

  /// Whether [model] can be downloaded with the measured free storage.
  /// If storage could not be measured, allow the attempt and handle write
  /// failures gracefully rather than falsely claiming the device is full.
  bool canDownload(OfflineModel model) =>
      !hasReliableStorage || freeStorageMb * 1024 * 1024 > model.sizeBytes;

  /// Human-readable summary for the Model Library header.
  String get summary {
    final ram = hasReliableRam ? _ramSummary : 'RAM unknown';
    final storage = _storageSummary;
    return hasReliableRam ? '$ram · $storage' : '$storage · $ram';
  }

  String get _ramSummary =>
      '${(ramBudgetMb / 1024).toStringAsFixed(1)} GB usable RAM';

  String get _storageSummary => !hasReliableStorage
      ? 'storage unknown'
      : '${(freeStorageMb / 1024).toStringAsFixed(1)} GB free';
}

/// Reads device RAM and the storage volume that actually contains the models.
/// Android uses StatFs through a small platform channel; it does not rely on a
/// shell `df` command or request broad storage permissions.
class DeviceCapabilityService {
  /// Allows tests to supply deterministic values instead of probing the host.
  DeviceCapabilityService({DeviceCapabilities? forced}) : _forced = forced;

  static const MethodChannel _storageChannel =
      MethodChannel('com.clusterlab.cortex_ai_agent/storage');

  final DeviceCapabilities? _forced;

  /// Cached result; the values change slowly and probing is comparatively costly.
  DeviceCapabilities? _cached;

  /// Reads (and caches) the current capabilities.
  Future<DeviceCapabilities> read({bool forceRefresh = false}) async {
    if (_forced != null) return _forced;
    if (!forceRefresh && _cached != null) return _cached!;

    final storage = await _freeStorageMb();
    final caps = DeviceCapabilities(
      totalRamMb: await _totalRamMb(),
      availableRamMb: await _availableRamMb(),
      freeStorageMb: storage ?? 0,
      hasReliableRam: _hasReliableRam,
      hasReliableStorage: storage != null,
    );
    _cached = caps;
    return caps;
  }

  /// Clears the cache so the next [read] probes again.
  void invalidate() => _cached = null;

  /// Last measured capabilities (or forced test values) without probing.
  /// Null before the first [read] or after [invalidate].
  DeviceCapabilities? get cached => _forced ?? _cached;

  bool _hasReliableRam = false;

  /// Total RAM from /proc/meminfo (MB).
  Future<int> _totalRamMb() async {
    try {
      final info = await File('/proc/meminfo').readAsString();
      final kb = _meminfoValueKb(info, 'MemTotal');
      if (kb > 0) {
        _hasReliableRam = true;
        return kb ~/ 1024;
      }
    } catch (e) {
      _log('total RAM unavailable: $e');
    }
    return 0;
  }

  /// Available RAM from /proc/meminfo (MB).
  ///
  /// MemAvailable is the kernel's own estimate of what can be allocated without
  /// swapping; it is a far better signal than MemFree, which excludes reclaimable
  /// page cache and would make almost every device look full.
  Future<int> _availableRamMb() async {
    try {
      final info = await File('/proc/meminfo').readAsString();
      final kb = _meminfoValueKb(info, 'MemAvailable');
      if (kb > 0) {
        _hasReliableRam = true;
        return kb ~/ 1024;
      }
      // Older kernels lack MemAvailable; MemFree is the only fallback.
      final free = _meminfoValueKb(info, 'MemFree');
      if (free > 0) return free ~/ 1024;
    } catch (e) {
      _log('available RAM unavailable: $e');
    }
    return 0;
  }

  /// Measures the filesystem containing the app's model directory.
  /// Returns null when the platform cannot provide a trustworthy measurement.
  Future<int?> _freeStorageMb() async {
    try {
      final documents = await getApplicationDocumentsDirectory();
      final modelsDir = Directory('${documents.path}/models');
      await modelsDir.create(recursive: true);

      if (Platform.isAndroid) {
        final result = await _storageChannel.invokeMapMethod<String, dynamic>(
          'getStorageInfo',
          <String, Object>{'path': modelsDir.path},
        );
        final availableBytes = result?['availableBytes'];
        if (availableBytes is int && availableBytes >= 0) {
          return availableBytes ~/ (1024 * 1024);
        }
        return null;
      }

      // Desktop fallback. -P forces a predictable one-line format; query the
      // model directory, not Directory.current (which may be unrelated).
      if (Platform.isLinux || Platform.isMacOS) {
        final result = await Process.run('df', ['-Pk', modelsDir.path]);
        if (result.exitCode == 0) {
          final lines = (result.stdout as String)
              .trim()
              .split('\n')
              .where((line) => line.trim().isNotEmpty)
              .toList();
          if (lines.length >= 2) {
            final cols = lines.last.trim().split(RegExp(r'\s+'));
            // POSIX df -P columns: filesystem, blocks, used, available, use%, mount.
            if (cols.length >= 4) {
              final availableKb = int.tryParse(cols[3]);
              if (availableKb != null && availableKb >= 0) {
                return availableKb ~/ 1024;
              }
            }
          }
        }
      }
    } catch (e) {
      _log('free storage unavailable: $e');
    }
    return null;
  }

  /// Parses a `Name:  12345 kB` line out of /proc/meminfo.
  int _meminfoValueKb(String meminfo, String key) {
    for (final line in meminfo.split('\n')) {
      if (line.startsWith('$key:')) {
        final match = RegExp(r'(\d+)').firstMatch(line.substring(key.length + 1));
        if (match != null) return int.tryParse(match.group(1)!) ?? 0;
      }
    }
    return 0;
  }

  void _log(String message) {
    if (kDebugMode) debugPrint('DeviceCapabilityService: $message');
  }
}
