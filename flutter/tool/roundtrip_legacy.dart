// Import a read-only source into a temporary store. At most two sets of files
// are retained at once. No credentials, original names or records in output.
import 'dart:convert';
import 'dart:io';

import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/data/exchange.dart';
import 'package:crypto/crypto.dart';

Future<void> main(List<String> args) async {
  final src = await parseLegacyDirectory(args.single);
  final dir = await Directory.systemTemp.createTemp('wc_roundtrip_');
  Future<WcRepository> stage(String name, ImportBundle bundle) async {
    final path = '${dir.path}/$name';
    final repo = await WcRepository.open(path);
    final result = await repo.applyImport(
      compRecords: bundle.comps,
      awardRecords: bundle.awards,
      files: bundle.files,
      generatePreviews: false,
    );
    if (result.errors.isNotEmpty ||
        result.warnings.isNotEmpty ||
        result.added != src.comps.length + src.awards.length) {
      throw StateError('Import mismatch');
    }
    return WcRepository.open(path);
  }

  try {
    final first = await stage('first', src);
    final backup = await exportV2Backup(first);
    final zip = await File(backup.path).rename('${dir.path}/test.zip');
    stdout.writeln('ZIP bytes ${await zip.length()}');
    await Directory('${dir.path}/first').delete(recursive: true);
    final bundle = await loadBackup(zip.path);
    try {
      await zip.delete();
      final restored = await stage('restored', bundle);
      final diff = <String, int>{};
      for (final comp in [true, false]) {
        for (final raw in comp ? src.comps : src.awards) {
          final id = '${raw['id']}';
          final row = comp
              ? restored.getComp(id)?.toLegacyJson()
              : restored.getAward(id)?.toLegacyJson();
          if (row == null) throw StateError('Missing record');
          for (final k in raw.keys) {
            if (raw[k] != null &&
                raw[k] != '' &&
                jsonEncode(row[k]) != jsonEncode(raw[k])) {
              diff[k] = (diff[k] ?? 0) + 1;
            }
          }
        }
      }
      var hashes = 0;
      for (final e in src.files.entries) {
        final a = await sha256.bind(e.value.openRead()).first;
        final b = await sha256
            .bind(File(restored.certs.path(e.key)).openRead())
            .first;
        if (a != b) throw StateError('Attachment mismatch');
        hashes++;
      }
      stdout.writeln(
        jsonEncode({
          'competitions': restored.compCount,
          'awards': restored.awardCount,
          'matched': hashes,
          'changedNonempty': diff,
        }),
      );
      if (diff.isNotEmpty) {
        throw StateError('Record differences');
      }
    } finally {
      await bundle.dispose();
    }
  } finally {
    await dir.delete(recursive: true);
  }
}
