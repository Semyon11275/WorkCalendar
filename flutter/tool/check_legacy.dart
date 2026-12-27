// Read-only preflight. Never open the source as a live repository.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:workcalendar/data/exchange.dart';
import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/domain/models.dart';

Future<void> main(List<String> args) async {
  final seen = <String, String>{};
  for (final path in args) {
    final staging = await Directory.systemTemp.createTemp('wc_check_');
    try {
      final bundle = await parseLegacyDirectory(path);
      final repo = await WcRepository.open(staging.path);
      final result = await repo.applyImport(
        compRecords: bundle.comps,
        awardRecords: bundle.awards,
        files: bundle.files,
        preview: true,
      );
      final ids = <String>{};
      final keys = <String>{};
      final refs = <String>{};
      final fields = <String, int>{};
      int dupId = 0,
          dupKey = 0,
          invalid = 0,
          missing = 0,
          total = 0,
          same = 0,
          changed = 0;
      for (final isComp in [true, false]) {
        for (final raw in isComp ? bundle.comps : bundle.awards) {
          try {
            final map = isComp
                ? Competition.fromLegacyJson(raw).toLegacyJson()
                : Award.fromLegacyJson(raw).toLegacyJson();
            if (!ids.add('$isComp:${map['id']}')) dupId++;
            if (isComp &&
                !keys.add(repo.compKey(Competition.fromLegacyJson(raw)))) {
              dupKey++;
            }
            if (!isComp) {
              refs.addAll((map['certificate_files'] as List).cast<String>());
            }
            for (final key in raw.keys) {
              if (raw[key] != null &&
                  raw[key] != '' &&
                  jsonEncode(raw[key]) != jsonEncode(map[key])) {
                fields[key] = (fields[key] ?? 0) + 1;
              }
            }
          } catch (_) {
            invalid++;
          }
        }
      }
      stdout.writeln(
        jsonEncode({
          'comps': bundle.comps.length,
          'awards': bundle.awards.length,
          'wouldAdd': result.added,
          'wouldUpdate': result.updated,
          'duplicateId': dupId,
          'duplicateCompKey': dupKey,
          'invalid': invalid,
          'errors': result.errors.length,
          'warnings': result.warnings.length,
          'sourceWarnings': bundle.warnings.length,
          'refs': refs.length,
          'files': bundle.files.length,
          'changedFields': fields,
        }),
      );
      for (final name in refs) {
        final f = bundle.files[name];
        if (f == null) {
          missing++;
          continue;
        }
        total += await f.length();
        final hash = (await sha256.bind(f.openRead()).first).toString();
        if (seen.containsKey(name)) {
          if (hash == seen[name]) {
            same++;
          } else {
            changed++;
          }
        }
        seen[name] = hash;
      }
      stdout.writeln(
        jsonEncode({
          'missing': missing,
          'referenceBytes': total,
          'matchedEarlierNameAndHash': same,
          'sameNameDifferentBytes': changed,
        }),
      );
    } finally {
      await staging.delete(recursive: true);
    }
  }
}
