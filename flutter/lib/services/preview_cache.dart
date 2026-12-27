import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Dedicated cache, never referenced by original certificate records.
class PreviewCache {
  PreviewCache(String dataDir) : dir = Directory('$dataDir/sync-previews');
  final Directory dir;
  File get _index => File('${dir.path}/index.json');
  static final _id = RegExp(r'^[a-f0-9]{64}$');
  File _image(String id) {
    if (!_id.hasMatch(id)) throw const FormatException('预览索引损坏');
    return File('${dir.path}/$id.jpg');
  }

  Future<List<Map<String, String>>> list() async {
    if (!await _index.exists()) return [];
    final rows = jsonDecode(await _index.readAsString()) as List;
    return [for (final row in rows) Map<String, String>.from(row as Map)];
  }

  Future<List<int>> read(String id) async {
    final bytes = await _image(id).readAsBytes();
    if (sha256.convert(bytes).toString() != id) {
      throw const FormatException('离线图片已损坏，请重新下载');
    }
    return bytes;
  }

  Future<void> _prune(Set<String> keep) async {
    if (!await dir.exists()) return;
    await for (final e in dir.list(followLinks: false)) {
      final name = e.uri.pathSegments.last;
      if (e is File &&
          RegExp(r'^[a-f0-9]{64}\.jpg$').hasMatch(name) &&
          !keep.contains(name.substring(0, 64))) {
        await e.delete();
      }
    }
  }

  Future<void> clear() async {
    if (await _index.exists()) await _index.delete();
    await _prune({});
  }

  /// Replace the offline album only after every requested image is available.
  Future<int> refresh(
    List<Map<String, String>> items,
    Future<List<int>> Function(String name) download,
    void Function(int done, int total) progress, {
    required bool Function() cancelled,
  }) async {
    if (items.isEmpty) return 0;
    final rows = <Map<String, String>>[];
    final hashes = <String, String>{};
    final previous = await list();
    await dir.create(recursive: true);
    final temp = File('${_index.path}.tmp');
    var committed = false;
    try {
      for (final item in items) {
        if (cancelled()) throw StateError('下载已取消，原离线相册保留');
        final name = item['file']!;
        if (!hashes.containsKey(name)) {
          final bytes = await download(name);
          if (bytes.length < 4 ||
              bytes.length > 8388608 ||
              bytes[0] != 255 ||
              bytes[1] != 216 ||
              bytes[bytes.length - 2] != 255 ||
              bytes.last != 217) {
            throw const FormatException('预览图不是有效 JPEG');
          }
          final id = sha256.convert(bytes).toString();
          final file = _image(id);
          if (!await file.exists() ||
              (await sha256.bind(file.openRead()).first).toString() != id) {
            final part = File('${file.path}.tmp');
            try {
              await part.writeAsBytes(bytes, flush: true);
              await part.rename(file.path);
            } finally {
              if (await part.exists()) await part.delete();
            }
          }
          hashes[name] = id;
        }
        rows.add({
          'file': name,
          'title': item['title']!,
          'competition': item['competition'] ?? '',
          'hash': hashes[name]!,
        });
        progress(rows.length, items.length);
      }
      if (cancelled()) throw StateError('下载已取消，原离线相册保留');
      await temp.writeAsString(jsonEncode(rows), flush: true);
      await temp.rename(_index.path);
      committed = true;
      return hashes.length;
    } finally {
      if (await temp.exists()) await temp.delete();
      await _prune(
        (committed ? rows : previous).map((item) => item['hash']!).toSet(),
      );
    }
  }
}
