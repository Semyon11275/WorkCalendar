import 'dart:io';

import 'package:workcalendar/services/preview_cache.dart';
import 'package:workcalendar/services/sync_service.dart';
import 'package:image/image.dart' as img;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/state/providers.dart';
import 'package:workcalendar/domain/classification.dart';
import 'package:workcalendar/ui/award_sections.dart';
import 'package:workcalendar/ui/awards.dart';
import 'package:workcalendar/ui/legacy/awards.dart';
import 'package:workcalendar/ui/legacy/widgets.dart';
import 'package:workcalendar/ui/sync_page.dart';
import 'package:workcalendar/services/pair_qr.dart';

class _MemoryFolds extends AwardFolds {
  @override
  Future<void> change(Map<String, bool> updates) async {
    state = {...state, ...updates};
  }
}

void main() {
  final address = 'https://192.168.5.16:54433#${'a' * 64}';
  final qr = 'WC1|$address|ab12CDef';
  test('pairing QR only allows complete private HTTPS addresses', () {
    expect(parsePairQr(qr), (address, 'ab12CDef'));
    for (final bad in [
      'junk',
      qr.replaceFirst('https', 'http'),
      qr.replaceFirst('192.168', '192.167'),
      qr.replaceFirst('192.168', '127.0'),
      qr.replaceFirst('192.168', '172.32'),
      qr.replaceFirst('192.168', '10.256'),
      qr.replaceFirst(':54433', ':0'),
      qr.replaceFirst(':54433', ':99999'),
      qr.replaceFirst('#a', '#'),
      qr.replaceFirst('#', '/path#'),
      '$qr|more',
    ]) {
      expect(() => parsePairQr(bad), throwsFormatException);
    }
    expect(pairMatrix(qr).length, 41);
    expect(() => pairMatrix('x' * 135), throwsArgumentError);
  });
  testWidgets('QR painter fits a narrow dark screen', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Center(child: SizedBox(width: 230, child: PairingImage(qr))),
        ),
      ),
    );
    expect(t.takeException(), isNull);
  });

  late Directory dir;
  late WcRepository repo;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wc_fold_');
    repo = await WcRepository.open(dir.path);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  Future<void> seed(int count) async {
    await repo.applyImport(
      awardRecords: [
        for (int i = 1; i <= count; i++)
          {
            'id': 'a_$i',
            'name': '获奖作品$i',
            'competition': '同类奖项',
            'award_rank': '一等奖',
            'level': '国家级',
          },
      ],
    );
    expect(repo.awardCount, count);
  }

  for (final classic in [true, false]) {
    for (final count in [20, 21, 45]) {
      testWidgets('$classic layout folds $count awards and reopens parts', (
        t,
      ) async {
        await t.runAsync(() => seed(count));
        t.view.physicalSize = classic
            ? const Size(1450, 950)
            : const Size(360, 780);
        t.view.devicePixelRatio = 1;
        addTearDown(() {
          t.view.resetPhysicalSize();
          t.view.resetDevicePixelRatio();
        });
        final container = ProviderContainer(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            awardFoldsProvider.overrideWith(_MemoryFolds.new),
          ],
        );
        addTearDown(container.dispose);
        bool touched = false;
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: classic
                  ? Scaffold(
                      body: LegacyAwards(
                        p: LegacyPalette(false),
                        onEdit: (_) {},
                        onOpenDrawer: (_) => touched = true,
                      ),
                    )
                  : const AwardsPage(),
            ),
          ),
        );
        await t.pumpAndSettle();
        final rows = find.textContaining('获奖作品');
        expect(rows, findsNothing);
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f.first);
          await t.pumpAndSettle();
          await t.tap(f.first);
          await t.pumpAndSettle();
        }

        await tap(find.text('同类奖项'));
        expect(rows, findsNWidgets(20));
        if (classic) {
          await tap(rows);
          expect(touched, true);
        }
        final first = find.textContaining('第 1–20 条');
        if (count > 20) {
          await tap(find.text('展开各段'));
          expect(rows, findsNWidgets(count));
          await tap(find.text('收起各段'));
          expect(rows, findsNothing);
          await tap(first);
          expect(rows, findsNWidgets(20));
          await tap(first);
          expect(rows, findsNothing);
          await tap(find.textContaining('第 21–'));
          expect(rows, findsNWidgets(count == 21 ? 1 : 20));
          await tap(find.text('同类奖项'));
          expect(rows, findsNothing);
          await tap(find.text('同类奖项'));
          expect(rows, findsNWidgets(count == 21 ? 1 : 20));
        } else {
          expect(first, findsNothing);
        }
        await tap(classic ? find.text('全部折叠') : find.byTooltip('全部折叠'));
        expect(rows, findsNothing);
        await tap(classic ? find.text('全部展开') : find.byTooltip('全部展开'));
        expect(rows, findsNWidgets(count));
        if (!classic) {
          container
              .read(awardFilterProvider.notifier)
              .update(AwardFilter(keyword: '作品'));
          await t.pumpAndSettle();
          await tap(find.text('同类奖项'));
          expect(rows, findsNothing);
          container.read(awardFilterProvider.notifier).update(AwardFilter());
          await t.pumpAndSettle();
          expect(rows, findsNWidgets(count));
        }

        expect(t.takeException(), isNull);
      });
    }
  }

  test('folds persist by grouping and retain legacy choices', () async {
    await writeAppSetting(repo, 'awards_open', {'一等奖': false});
    final c = ProviderContainer(
      overrides: [repositoryProvider.overrideWithValue(repo)],
    );
    final competition = foldKey(AwardGrouping.competition, '一等奖');
    final rank = foldKey(AwardGrouping.rank, '一等奖');
    final page = foldKey(AwardGrouping.rank, '一等奖', 20);
    expect(c.read(awardFoldsProvider)[competition], false);
    await c.read(awardFoldsProvider.notifier).change({rank: true, page: false});
    c.dispose();
    final reopened = ProviderContainer(
      overrides: [repositoryProvider.overrideWithValue(repo)],
    );
    expect(reopened.read(awardFoldsProvider), {
      competition: false,
      rank: true,
      page: false,
    });
    reopened.dispose();
  });

  test('offline preview refresh, interrupted replacement and clearing preserve originals', () async {
    final cache = PreviewCache(repo.dataDir);
    final jpg = img.encodeJpg(img.Image(width: 6, height: 4));
    final original = File(repo.certs.path('keep.jpg'));
    await original.parent.create(recursive: true);
    await original.writeAsBytes(jpg);
    const item = {'title': '获奖样本', 'file': '照片.jpg'};
    int requests = 0;
    final n = await cache.refresh(
      [item, item],
      (name) async {
        requests++;
        return jpg;
      },
      (_, _) {},
      cancelled: () => false,
    );
    expect(n, 1);
    expect(requests, 1);
    final old = await cache.list();
    expect(old.length, 2);
    expect(await cache.read(old.first['hash']!), jpg);
    await expectLater(cache.read('../keep.jpg'), throwsFormatException);
    await expectLater(
      cache.refresh(
        [item],
        (_) async => [0, 1, 2],
        (_, _) {},
        cancelled: () => false,
      ),
      throwsFormatException,
    );
    bool stop = false;
    await expectLater(
      cache.refresh(
        [item],
        (_) async => img.encodeJpg(img.Image(width: 10, height: 10)),
        (_, _) => stop = true,
        cancelled: () => stop,
      ),
      throwsStateError,
    );
    expect(await cache.list(), old);
    expect(await cache.read(old.first['hash']!), jpg);
    await cache.clear();
    expect(await cache.list(), isEmpty);
    expect(await original.readAsBytes(), jpg);
    expect(await cache.dir.list().toList(), isEmpty);
  });
  test('sync result identifies changes, transfer and conflict counts', () {
    final s = syncSummary({
      'ok': false,
      'added': 2,
      'updated': 3,
      'skipped': 4,
      'sent_files': 1,
      'reused_files': 8,
      'errors': ['字段冲突'],
    }, push: false);
    expect(s, contains('新增 2，更新 3，跳过 4\n凭证下载 1，复用 8'));
    expect(s, contains('字段冲突'));
  });
}
