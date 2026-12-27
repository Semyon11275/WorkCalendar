import 'dart:io';

import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/data/exchange.dart';
import 'package:workcalendar/domain/models.dart';
import 'package:crypto/crypto.dart';

Future<void> main(List<String> args) async {
  final root = await Directory.systemTemp.createTemp('wc_large_');
  try {
    final count = int.parse(args.first);
    final a = await WcRepository.open('${root.path}/a');
    final awards = <Award>[];
    for (int i = 0; i < count; i++) {
      final n = 'sample_$i.pdf';
      final f = await File(a.certs.path(n)).open(mode: FileMode.write);
      await f.writeByte(i % 255);
      await f.truncate(22 * 1024 * 1024);
      await f.close();
      awards.add(Award(id: 'a_$i', name: 'demo$i', certificateFiles: [n]));
    }
    await a.upsertAwards(awards);
    final expected = <String, String>{};
    for (final n in await a.certs.list()) {
      expected[n] =
          '${await sha256.bind(File(a.certs.path(n)).openRead()).first}';
    }
    final out = await exportV2Backup(a);
    for (final n in expected.keys) {
      await File(a.certs.path(n)).delete();
    }
    stdout.writeln('archive=${await File(out.path).length()}');
    final b = await WcRepository.open('${root.path}/b');
    final bundle = await loadBackup(out.path);
    try {
      final r = await b.applyImport(
        awardRecords: bundle.awards,
        files: bundle.files,
      );
      if (r.added != count || b.awardCount != count) throw StateError('counts');
      for (final n in expected.keys) {
        if (expected[n] !=
            '${await sha256.bind(File(b.certs.path(n)).openRead()).first}') {
          throw StateError('bytes');
        }
      }
      stdout.writeln('verified $count files, ${22 * count} MiB');
    } finally {
      await bundle.dispose();
    }
  } finally {
    await root.delete(recursive: true);
  }
}
