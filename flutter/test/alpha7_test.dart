import 'dart:async';
import 'dart:typed_data';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/data/exchange.dart';
import 'package:workcalendar/domain/models.dart';
import 'package:workcalendar/main.dart';
import 'package:workcalendar/state/providers.dart';
import 'package:workcalendar/ui/award_edit.dart';
import 'package:workcalendar/ui/widgets.dart' show appMessengerKey;
import 'package:workcalendar/services/attachments.dart';
import 'package:archive/archive.dart';
import 'package:workcalendar/services/sync_review.dart';
import 'package:workcalendar/services/release_updater.dart';

void main() {
  late Directory dir;
  late WcRepository repo;
  Map<String, dynamic> c(String name) => {
    'id': 'c_same',
    'name': name,
    'deadline': '2027-12-22',
  };
  final a = {
    'name': 'gold',
    'id': 'a1',
    'certificate_files': ['x.pdf'],
  };
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wc7_');
    repo = await WcRepository.open(dir.path);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test('writes wait for async completion', () async {
    final gate = Completer<void>();
    final q = WriteMutex();
    final seen = <int>[];
    final first = q.run(() async {
      seen.add(1);
      await gate.future;
      seen.add(2);
    });
    final second = q.run(() async {
      seen.add(3);
    });
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    await Future.wait([first, second]);
    expect(seen, [1, 2, 3]);
  });
  test('batch identity and sync rename', () async {
    final r = await repo.applyImport(compRecords: [c('A'), c('B')]);
    expect(r.added, 2);
    expect(repo.compCount, 2);
    await repo.applyImport(compRecords: [c('renamed')], sync: true);
    expect(repo.getComp('c_same')?.name, 'renamed');
    expect(repo.compCount, 2);
  });
  test('preview and invalid mixed input stay read-only', () async {
    await repo.applyImport(compRecords: [c('A')], preview: true);
    expect(repo.compCount, 0);
    final r = await repo.applyImport(
      compRecords: [c('A'), {}],
      awardRecords: [a],
      certificates: {
        'x.pdf': [1],
      },
    );
    expect(r.errors, isNotEmpty);
    expect(repo.compCount, 0);
    expect(await repo.certs.list(), isEmpty);
  });
  test('duplicate awards in different events survive', () async {
    await repo.applyImport(
      awardRecords: [
        for (final name in ['A', 'B']) {'competition': name, 'name': 'gold'},
      ],
    );
    expect(repo.awardCount, 2);
  });
  test('stale instances and invalid edits fail before mutation', () async {
    final second = await WcRepository.open(dir.path);
    await repo.upsertComp(Competition.fromLegacyJson(c('old')));
    await expectLater(second.deleteComp('c_same'), throwsStateError);
    final x = repo.getComp('c_same')!
      ..signupStart = DateTime(2027, 3)
      ..signupEnd = DateTime(2027, 1);
    await expectLater(repo.upsertComp(x), throwsA(anything));
    expect(repo.getComp('c_same')!.signupStart, isNull);
  });
  test('disk failure leaves no phantom write', () async {
    await Directory('${repo.compsPath}.tmp').create();
    await expectLater(
      repo.upsertComp(Competition.fromLegacyJson(c('bad'))),
      throwsA(isA<FileSystemException>()),
    );
    expect(repo.compCount, 0);
  });
  test('missing main and invalid nested data recover from SQL', () async {
    await repo.upsertComp(Competition.fromLegacyJson(c('saved')));
    await File(repo.compsPath).delete();
    expect((await WcRepository.open(dir.path)).compCount, 1);
    await File(repo.compsPath).writeAsString(
      jsonEncode([
        {...c('bad'), 'milestones': 'invalid'},
      ]),
    );
    expect(
      (await WcRepository.open(dir.path)).getComp('c_same')!.name,
      'saved',
    );
  });
  test(
    'collision mapping, dedup, reference-only ZIP and update lock',
    () async {
      await repo.certs.save('x.pdf', [1]);
      await repo.applyImport(
        awardRecords: [
          {'id': 'a1', 'name': 'gold'},
        ],
      );
      for (var i = 0; i < 2; i++) {
        await repo.applyImport(
          awardRecords: [a],
          certificates: {
            'x.pdf': [2],
          },
        );
      }
      final name = repo.getAward('a1')!.certificateFiles.single;
      expect(await repo.certs.read(name), [2]);
      expect(await repo.certs.read('x.pdf'), [1]);
      final out = await exportV2Backup(repo);
      final b = await loadBackup(out.path);
      expect(b.files.keys, [name]);
      await b.dispose();
      await repo.deleteAward('a1');
      final empty = await loadBackup((await exportV2Backup(repo)).path);
      expect(empty.files, isEmpty);
      await empty.dispose();
      await repo.prepareForUpdate();
      await expectLater(repo.certs.save('never.pdf', [3]), throwsStateError);
      expect(await repo.certs.exists('never.pdf'), false);
    },
  );
  test('deleted records require explicit reconciliation', () async {
    await repo.applyImport(compRecords: [c('A')]);
    final original = repo.allComps().single.toLegacyJson();
    final peer = await WcRepository.open('${dir.path}/peer');
    await peer.applyImport(compRecords: [original], sync: true);
    await repo.deleteComp('c_same');
    final restored = await WcRepository.open(dir.path);
    expect(restored.deleted.length, 1);
    await restored.applyImport(compRecords: [original], sync: true);
    expect(restored.compCount, 0);
    expect(peer.compCount, 1);
    expect(await peer.acceptDeletions(restored.deleted), 1);
    expect(peer.compCount, 0);
  });
  test('spreadsheet reads cached values with cell coordinates', () {
    final z = Archive()
      ..addFile(
        ArchiveFile.bytes(
          'xl/worksheets/sheet1.xml',
          utf8.encode(
            '<worksheet><row><c r="A1"><v>42</v></c></row></worksheet>',
          ),
        ),
      );
    expect(
      officeText(Uint8List.fromList(ZipEncoder().encode(z)), false),
      contains('A1:42'),
    );
  });
  for (final mode in ['design', 'legacy']) {
    testWidgets('360px $mode shows compact layout and timeline', (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.runAsync(() async {
        await writeAppSetting(repo, 'ui_mode', mode);
        await repo.upsertComp(Competition.fromLegacyJson(c('sample')));
      });
      await t.pumpWidget(
        ProviderScope(
          overrides: [repositoryProvider.overrideWithValue(repo)],
          child: const WorkCalendarApp(),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.tap(find.byTooltip('时间线'));
      await t.pumpAndSettle();
      expect(find.text('时间线'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('empty award stays open', (t) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(repo)],
        child: MaterialApp(
          scaffoldMessengerKey: appMessengerKey,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => Navigator.push(ctx, AwardEditPage.route()),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('名称必填'), findsOneWidget);
    expect(repo.awardCount, 0);
  });

  test('Android preview7 update only accepts the matching package channel', () {
    const name = 'WorkCalendar-Flutter-Android-preview7-v1.0.0-alpha.12.apk';
    final release = {
      'tag_name': 'flutter-v1.0.0-alpha.12',
      'assets': [
        {
          'name': name,
          'size': 42,
          'browser_download_url':
              'https://github.com/Semyon11275/WorkCalendar/releases/download/flutter-v1.0.0-alpha.12/$name',
          'digest': 'sha256:${'e' * 64}',
        },
      ],
    };
    expect(
      selectFlutterUpdate([release], updaterVersion, android: true)!['size'],
      42,
    );
    expect(
      () => selectFlutterUpdate([release], updaterVersion),
      throwsFormatException,
    );
  });

  test(
    'incomplete pair of JSON files rolls back together on restart',
    () async {
      await repo.applyImport(
        compRecords: [c('saved')],
        awardRecords: [
          {'id': 'a1', 'name': 'gold'},
        ],
      );
      final marker = File('${dir.path}/.pending-transaction');
      await marker.writeAsString('interrupted');
      await File(repo.compsPath).writeAsString('{"competitions":[]}');
      final reopened = await WcRepository.open(dir.path);
      expect(reopened.getComp('c_same')!.name, 'saved');
      expect(reopened.getAward('a1')!.name, 'gold');
      expect(await marker.exists(), false);
    },
  );
  test('new records retain historical timestamps after ZIP restore', () async {
    const stamp = '2022-01-11T05:02:03Z';
    await repo.applyImport(
      compRecords: [
        {...c('event'), 'updated_at': stamp},
      ],
      awardRecords: [
        {'id': 'a1', 'name': 'gold', 'updated_at': stamp},
      ],
    );
    final archive = await loadBackup((await exportV2Backup(repo)).path);
    try {
      final copy = await WcRepository.open('${dir.path}/copy');
      await copy.applyImport(
        compRecords: archive.comps,
        awardRecords: archive.awards,
      );
      expect(copy.getComp('c_same')!.updatedAt, stamp);
      expect(copy.getAward('a1')!.updatedAt, stamp);
    } finally {
      await archive.dispose();
    }
  });
  test('older remote change aborts all records in the same batch', () async {
    await repo.applyImport(compRecords: [c('local')]);
    final r = await repo.applyImport(
      sync: true,
      compRecords: [
        {...c('new'), 'id': 'other'},
        {...c('old'), 'updated_at': '2010-01-01T00:00:00Z'},
      ],
    );
    expect(r.errors, isNotEmpty);
    expect(repo.getComp('c_same')!.name, 'local');
    expect((await WcRepository.open(dir.path)).compCount, 1);
  });
  test('stale deletion aborts the whole selection', () async {
    await repo.applyImport(
      compRecords: [c('local')],
      awardRecords: [
        {'id': 'a1', 'name': 'gold'},
      ],
    );
    await expectLater(
      repo.acceptDeletions([
        {
          'kind': 'award',
          'name': 'gold',
          'id': 'a1',
          'previous': repo.getAward('a1')!.updatedAt,
        },
        {
          'kind': 'competition',
          'id': 'c_same',
          'name': 'local',
          'previous': 'obsolete',
        },
      ]),
      throwsStateError,
    );
    expect(repo.awardCount, 1);
    expect(repo.compCount, 1);
    expect(repo.deleted, isEmpty);
  });
  for (final absent in [true, false]) {
    test(
      'strict backup rejects ${absent ? 'missing' : 'altered'} declared records',
      () async {
        final z = Archive()
          ..addFile(
            ArchiveFile.bytes(
              'manifest.json',
              utf8.encode(
                jsonEncode({
                  'kind': 'workcalendar_v2_backup',
                  'files': {'competitions.json': '0' * 64},
                }),
              ),
            ),
          );
        if (!absent) {
          z.addFile(
            ArchiveFile.bytes(
              'competitions.json',
              utf8.encode('{"competitions":[]}'),
            ),
          );
        }
        final file = await File('${dir.path}/invalid.zip')
            .writeAsBytes(ZipEncoder().encode(z));
        await expectLater(
          loadBackup(file.path),
          throwsA(isA<ExchangeException>()),
        );
        expect(repo.compCount, 0);
      },
    );
  }

  test(
    'pull review applies checked fields only and no unselected attachments',
    () async {
      await repo.applyImport(
        compRecords: [
          {...c('local'), 'notes': 'mine'},
        ],
        awardRecords: [
          {'id': 'a1', 'name': 'silver'},
        ],
      );
      final plan = PullReview(repo, {
        'competitions': [
          {...c('remote'), 'notes': 'theirs', 'updated_at': '2011-01-01'},
        ],
        'awards': [a],
        'certificates': [
          {'name': 'x.pdf'},
        ],
      });
      expect(plan.materialize()['awards'], isEmpty);
      expect(plan.materialize()['certificates'], isEmpty);
      final change = plan.changes.first;
      change.selected.add('notes');
      final r = await repo.applyImport(
        compRecords: [change.merged()],
        sync: true,
        reviewedSnapshot: plan.baseline,
      );
      expect(r.errors, isEmpty);
      expect(repo.getComp('c_same')!.name, 'local');
      expect(repo.getComp('c_same')!.notes, 'theirs');
      expect(repo.getAward('a1')!.name, 'silver');
      await expectLater(
        repo.applyImport(
          compRecords: [change.merged()],
          sync: true,
          reviewedSnapshot: plan.baseline,
        ),
        throwsStateError,
      );
    },
  );
}
