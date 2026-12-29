import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// A ZIP held in memory. Nothing is extracted to disk.
class ZipWorkspace {
  ZipWorkspace._(this.files);
  final Map<String, List<int>> files;

  static const maxBytes = 50 * 1024 * 1024;

  static ZipWorkspace open(List<int> bytes) {
    if (bytes.length > maxBytes) throw const FormatException('ZIP is too large.');
    final archive = ZipDecoder().decodeBytes(bytes);
    var total = 0;
    for (final f in archive.files) {
      total += f.size;
      if (total > maxBytes * 4 || archive.files.length > 5000) {
        throw const FormatException('ZIP expands to too much data.');
      }
      final parts = f.name.split('/');
      if (f.name.startsWith('/') || f.name.contains('\\') || parts.contains('..')) {
        throw FormatException('Unsafe path in ZIP: ${f.name}');
      }
    }
    return ZipWorkspace._({
      for (final f in archive.files)
        if (f.isFile) f.name: f.content as List<int>,
    });
  }

  /// Returns null for binary files.
  String? readText(String name) {
    try {
      final text = utf8.decode(files[name]!);
      return text.contains('\u0000') ? null : text;
    } on FormatException {
      return null;
    }
  }

  void writeText(String name, String text) => files[name] = utf8.encode(text);

  Uint8List save() {
    final archive = Archive();
    files.forEach((name, data) =>
        archive.addFile(ArchiveFile(name, data.length, data)));
    return Uint8List.fromList(ZipEncoder().encode(archive)!);
  }
}
