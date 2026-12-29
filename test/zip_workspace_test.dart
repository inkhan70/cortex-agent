import 'package:archive/archive.dart';
import 'package:cortex_ai_agent/services/zip_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> zipOf(String name) => ZipEncoder()
    .encode(Archive()..addFile(ArchiveFile(name, 2, [104, 105])))!;

void main() {
  test('reads, writes and saves', () {
    final zip = ZipWorkspace.open(zipOf('a/b.txt'));
    expect(zip.readText('a/b.txt'), 'hi');
    zip.writeText('a/b.txt', 'اردو');
    expect(ZipWorkspace.open(zip.save()).readText('a/b.txt'), 'اردو');
  });

  test('rejects path traversal', () {
    expect(() => ZipWorkspace.open(zipOf('../x')), throwsFormatException);
  });
}
