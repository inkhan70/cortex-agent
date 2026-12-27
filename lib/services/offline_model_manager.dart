import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/offline_model.dart';

/// Thrown for any failure the Model Library should surface to the user.
class ModelLibraryException implements Exception {
  final String message;
  ModelLibraryException(this.message);
  @override
  String toString() => message;
}

/// Progress of an in-flight download.
@immutable
class DownloadProgress {
  final String modelId;
  final int receivedBytes;
  final int totalBytes;

  const DownloadProgress({
    required this.modelId,
    required this.receivedBytes,
    required this.totalBytes,
  });

  /// 0.0–1.0, or null when the server did not send a Content-Length.
  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;

  String get label => totalBytes > 0
      ? '${OfflineModel.formatBytes(receivedBytes)} / ${OfflineModel.formatBytes(totalBytes)}'
      : OfflineModel.formatBytes(receivedBytes);
}

/// Manages the on-device model directory: listing what is installed, download
/// with progress, importing a GGUF the user already has, and deleting.
///
/// Every path is confined to the app's documents directory so the app never
/// touches (or needs permission for) shared external storage.
class OfflineModelManager extends ChangeNotifier {
  OfflineModelManager({http.Client? client, Directory? modelsDirectory})
      : _client = client ?? http.Client(),
        _overrideDirectory = modelsDirectory;

  final http.Client _client;
  final Directory? _overrideDirectory;

  static const String _modelsDirName = 'models';

  Directory? _modelsDir;
  List<String> _installedFileNames = const [];
  bool _busy = false;
  DownloadProgress? _progress;
  String? _activeDownloadId;

  /// True while a download or import is running.
  bool get isBusy => _busy;

  /// Current download progress, or null when idle.
  DownloadProgress? get progress => _progress;

  /// Id of the model currently downloading, or null.
  String? get activeDownloadId => _activeDownloadId;

  /// File names present on disk, sorted for stable rendering.
  List<String> get installedFileNames => List.unmodifiable(_installedFileNames);

  /// The directory holding installed GGUF files.
  Future<Directory> modelsDirectory() async {
    if (_modelsDir != null) return _modelsDir!;
    final base = _overrideDirectory ?? await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/$_modelsDirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    _modelsDir = dir;
    return dir;
  }

  /// Rescans the models directory and caches the result.
  Future<List<String>> refresh() async {
    try {
      final dir = await modelsDirectory();
      final entries = await dir.list().toList();
      _installedFileNames = entries
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((name) => name.toLowerCase().endsWith('.gguf'))
          .toList()
        ..sort();
    } catch (e) {
      _log('refresh failed: $e');
      _installedFileNames = const [];
    }
    notifyListeners();
    return _installedFileNames;
  }

  /// Absolute path a catalogue model is stored at.
  Future<String> pathFor(OfflineModel model) async {
    final dir = await modelsDirectory();
    return '${dir.path}/${model.fileName}';
  }

  /// True when [model]'s file exists on disk.
  Future<bool> isInstalled(OfflineModel model) async {
    if (_installedFileNames.contains(model.fileName)) return true;
    final file = File(await pathFor(model));
    return file.exists();
  }

  /// Size on disk for [model], or null when it is not installed.
  Future<int?> installedSize(OfflineModel model) async {
    final file = File(await pathFor(model));
    if (!await file.exists()) return null;
    return file.length();
  }

  /// Downloads [model] into the models directory, reporting progress.
  ///
  /// The file is written to a `.part` sibling and renamed only after the full
  /// body has arrived, so an interrupted download can never be mistaken for a
  /// usable model (llama.cpp would reject a truncated GGUF anyway, but the
  /// rename also keeps the UI honest about what is installed).
  Future<String> download(OfflineModel model) async {
    if (_busy) {
      throw ModelLibraryException('Another model operation is already running.');
    }

    _busy = true;
    _activeDownloadId = model.id;
    _progress = DownloadProgress(
      modelId: model.id,
      receivedBytes: 0,
      totalBytes: model.sizeBytes,
    );
    notifyListeners();

    final targetPath = await pathFor(model);
    final partFile = File('$targetPath.part');

    try {
      final request = http.Request('GET', Uri.parse(model.downloadUrl));
      final response = await _client.send(request);

      if (response.statusCode != 200) {
        throw ModelLibraryException(
          'Download failed (HTTP ${response.statusCode}) for ${model.displayName}.',
        );
      }

      final total = response.contentLength ?? model.sizeBytes;
      if (await partFile.exists()) await partFile.delete();

      final sink = partFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          _progress = DownloadProgress(
            modelId: model.id,
            receivedBytes: received,
            totalBytes: total,
          );
          notifyListeners();
        }
      } finally {
        await sink.flush();
        await sink.close();
      }

      if (received == 0) {
        throw ModelLibraryException('Download returned no data for ${model.displayName}.');
      }

      // A dropped connection can end the stream early without an error.
      final expected = response.contentLength;
      if (expected != null && received != expected) {
        throw ModelLibraryException(
          'Download of ${model.displayName} was incomplete '
          '($received of $expected bytes). Try again.',
        );
      }

      final target = File(targetPath);
      if (await target.exists()) await target.delete();
      await partFile.rename(targetPath);

      await refresh();
      _log('downloaded ${model.fileName} ($received bytes)');
      return targetPath;
    } catch (e) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {
          // Leaving a stale .part file is harmless; it is never listed.
        }
      }
      if (e is ModelLibraryException) rethrow;
      throw ModelLibraryException(
        'Could not download ${model.displayName}: ${e.toString().split('\n').first}',
      );
    } finally {
      _busy = false;
      _activeDownloadId = null;
      _progress = null;
      notifyListeners();
    }
  }

  /// Copies an existing GGUF file at [sourcePath] into the models directory.
  ///
  /// Returns the destination path. Imported files are usable immediately even
  /// when they are not part of the catalogue — the loader works from the path.
  Future<String> importFromPath(String sourcePath) async {
    if (_busy) {
      throw ModelLibraryException('Another model operation is already running.');
    }

    final source = File(sourcePath);
    if (!await source.exists()) {
      throw ModelLibraryException('No file found at $sourcePath.');
    }
    if (!sourcePath.toLowerCase().endsWith('.gguf')) {
      throw ModelLibraryException(
        'Only .gguf model files can be imported. Pick a GGUF file exported for llama.cpp.',
      );
    }

    _busy = true;
    notifyListeners();

    try {
      final dir = await modelsDirectory();
      final fileName = source.uri.pathSegments.last;
      final destination = File('${dir.path}/$fileName');

      // Copying onto itself would truncate the file on some platforms.
      if (source.absolute.path == destination.absolute.path) {
        await refresh();
        return destination.path;
      }

      // Copy to a temporary name so an interrupted copy is never listed.
      final part = File('${destination.path}.part');
      try {
        await source.copy(part.path);
        await part.rename(destination.path);
      } finally {
        if (await part.exists()) await part.delete();
      }
      await refresh();
      _log('imported $fileName');
      return destination.path;
    } catch (e) {
      if (e is ModelLibraryException) rethrow;
      throw ModelLibraryException(
        'Could not import the model file: ${e.toString().split('\n').first}',
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Removes an installed model, freeing its storage.
  Future<void> delete(OfflineModel model) async {
    await deletePath(await pathFor(model), displayName: model.displayName);
  }

  /// Removes a model file by absolute path.
  ///
  /// Used for imported GGUF files, which have no catalogue entry to resolve.
  Future<void> deletePath(String path, {String? displayName}) async {
    if (_busy) {
      throw ModelLibraryException('Another model operation is already running.');
    }
    final name = displayName ?? path.split('/').last;

    _busy = true;
    notifyListeners();

    try {
      final file = File(path);
      if (await file.exists()) await file.delete();

      // Clean up an abandoned partial download for the same model.
      final part = File('$path.part');
      if (await part.exists()) await part.delete();

      await refresh();
      _log('deleted $name');
    } catch (e) {
      throw ModelLibraryException(
        'Could not delete $name: ${e.toString().split('\n').first}',
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Deletes every installed model.
  Future<void> deleteAll() async {
    try {
      final dir = await modelsDirectory();
      if (await dir.exists()) await dir.delete(recursive: true);
      _modelsDir = null;
      await refresh();
    } catch (e) {
      throw ModelLibraryException(
        'Could not clear the model library: ${e.toString().split('\n').first}',
      );
    }
  }

  /// Where the app records which model the user selected. Kept alongside the
  /// other preferences so the selection survives a restart.
  static const String selectedModelPrefsKey = 'cortex_offline_model_id';

  /// Encodes a tiny JSON sidecar next to the models, used only for diagnostics.
  Future<String> describeInstalled() async {
    final map = <String, dynamic>{
      'installed': _installedFileNames,
      'directory': (await modelsDirectory()).path,
    };
    return jsonEncode(map);
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  void _log(String message) {
    if (kDebugMode) debugPrint('OfflineModelManager: $message');
  }
}
