import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/data/exchange.dart';
import 'package:workcalendar/domain/import_parsers.dart';
import 'package:workcalendar/domain/rules.dart';
import 'package:workcalendar/domain/models.dart';
import 'package:workcalendar/ui/legacy/settings.dart';
import 'package:workcalendar/main.dart';
import 'package:workcalendar/state/providers.dart';
import 'package:workcalendar/ui/legacy/overview.dart';
import 'package:workcalendar/ui/legacy/shell.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late WcRepository repo;
  final boundary = GlobalKey();
  setUpAll(() async {
    final serif = FontLoader('SourceHanSerifCN');
    for (final face in ['Regular', 'Bold']) {
      serif.addFont(rootBundle.load('assets/fonts/SourceHanSerifCN-$face.otf'));
    }
    await serif.load();
    if (Platform.isWindows &&
        File(r'C:\Windows\Fonts\segoeui.ttf').existsSync()) {
      final digits = FontLoader('Segoe UI');
      for (final face in ['segoeui', 'segoeuib']) {
        digits.addFont(
          File('C:/Windows/Fonts/$face.ttf')
              .readAsBytes()
              .then((bytes) => ByteData.sublistView(bytes)),
        );
      }
      await digits.load();
    }
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wc_ui_');
    repo = await WcRepository.open(dir.path);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test('Markdown retains official date and time note without exporting historical warning dates', () async {
    await repo.applyImport(
      compRecords: [
        {
          'name': '示例',
          'deadline': '2027-01-02',
          'suggested_deadline': '2026-12-19',
          'deadline_note': '北京时间 16:00',
          'category': '绘画',
        },
      ],
    );
    final file = await exportMarkdown(repo);
    final contents = await File(file.path).readAsString();
    expect(contents, isNot(contains('2026-12-19')));
    expect(contents, isNot(contains('临期线')));
    final row = parseMarkdownTable(contents).single;
    expect(row['deadline'], '2027-01-02');
    expect(row['deadline_note'], '北京时间 16:00');
    expect(row['category'], '绘画');
  });
  Future<void> seed({bool long = false}) async {
    const names = [
      '城市与自然 · 青年设计作品征集',
      '全国大学生数字艺术设计大赛',
      '未来生活创意产品设计奖',
      '青年视觉设计邀请展',
    ];
    final base = today();
    final r = await repo.applyImport(
      compRecords: [
        for (var i = 0; i < 39; i++)
          {
            'id': 'c_$i',
            'name': i == 0 && long
                ? '国际艺术与设计创意创新征集活动超长标题测试' * 10
                : i < 4
                ? names[i]
                : '创意作品征集 第 $i 期',
            'category': i == 0 && long
                ? '多媒体与交互设计 / 无障碍设计' * 15
                : ['平面设计', '数字媒体', '产品设计', '视觉传达'][i % 4],
            if (long) ...{
              'milestones': [
                {
                  'name': '阶段性材料提交节点' * 20,
                  'date': dateIso(base.add(const Duration(days: 1))),
                },
              ],
              'deliverables': ['设计方案文件及附件' * 30],
            },
            'organizer': long ? '长主办方名称' * 30 : '创意中心',
            'deadline': dateIso(base.add(Duration(days: i * 2 + 1))),
            'suggested_deadline': dateIso(
              base.subtract(const Duration(days: 4)),
            ),
            if (i > 32) 'status_override': 'submitted',
          },
      ],
    );
    expect(r.errors, isEmpty);
  }

  Future<void> show(
    WidgetTester t,
    Size size,
    double scale, {
    bool dark = false,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      t.platformDispatcher.clearTextScaleFactorTestValue();
    });
    if (dark) {
      await t.runAsync(() => writeAppSetting(repo, 'legacy_dark', true));
    }
    await t.pumpWidget(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(repo)],
        child: RepaintBoundary(key: boundary, child: const WorkCalendarApp()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byType(LegacyShell), findsOneWidget);
    expect(t.takeException(), isNull);
  }

  Future<void> capture(WidgetTester t, String name) async {
    final folder = Platform.environment['WC_UI_SHOTS'];
    if (folder == null) return;
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await render.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$folder/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  for (final (w, h, scale) in [
    (320, 568, 2.0),
    (360, 800, 1.0),
    (480, 320, 1.25),
    (720, 520, 1.0),
    (800, 600, 1.0),
    (1024, 600, 1.25),
    (1100, 660, 1.0),
    (1280, 720, 1.0),
    (1366, 768, 1.5),
    (1440, 900, 1.0),
    (1920, 1080, 2.0),
  ]) {
    testWidgets(
      'classic $w x $h @ $scale long content, overview and filtered results',
      (t) async {
        await t.runAsync(() => seed(long: true));
        await show(t, Size(w.toDouble(), h.toDouble()), scale, dark: w == 1024);
        final week = find.byKey(const ValueKey('summary-week'));
        await t.ensureVisible(week);
        await t.pumpAndSettle();
        await t.tap(week);
        await t.pumpAndSettle();
        expect(find.text('4 条'), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('default desk, search, clear and navigation', (t) async {
    await t.runAsync(() => seed());
    await show(t, const Size(1440, 900), 1);
    await capture(t, 'desktop');
    await t.tap(find.byKey(const ValueKey('summary-week')));
    await t.pumpAndSettle();
    await capture(t, 'list');
    expect(find.text('4 条'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '未来生活');
    await t.pumpAndSettle();
    expect(find.text('1 条'), findsOneWidget);
    await t.tap(find.text('清除筛选'));
    await t.pumpAndSettle();
    expect(find.text('39 条'), findsOneWidget);
    await t.tap(find.text('总览'));
    await t.pumpAndSettle();
    await t.drag(find.byType(LegacyOverview), const Offset(0, -660));
    await t.pumpAndSettle();
    await capture(t, 'chart');
    await t.pumpWidget(const SizedBox());
  });

  test('final audit rejects bad milestone dates and preserves colons', () {
    expect(parseMilestoneLines('初审:材料：2027-02-01').single.name, '初审:材料');
    expect(
      () => parseMilestoneLines('终稿:2027-02-30'),
      throwsA(isA<ValidationError>()),
    );
    expect(() => parseMilestoneLines('没有日期'), throwsA(isA<ValidationError>()));
  });
  test('final audit rejects blank IDs and stale award writes', () async {
    await expectLater(
      repo.upsertAward(Award(id: '', name: '测试')),
      throwsA(isA<ValidationError>()),
    );
    await repo.upsertAward(Award(id: 'a1', name: '测试'));
    final old = repo.getAward('a1')!;
    final updated = repo.getAward('a1')!..role = '成员';
    await repo.upsertAward(updated);
    await expectLater(repo.upsertAward(old), throwsStateError);
    expect(repo.getAward('a1')!.role, '成员');
  });
  Future<void> finishWrite(WidgetTester t, bool Function() done) async {
    for (var n = 0; n < 300 && !done(); n++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump(const Duration(milliseconds: 15));
    }
    expect(done(), isTrue);
    await t.pumpAndSettle();
  }

  testWidgets('final audit legacy paste waits for confirmation', (t) async {
    await show(t, const Size(1440, 900), 1);
    await t.tap(find.text('设置'));
    await t.pumpAndSettle();
    final area = find.byType(LegacySettingsPage);
    final input = find
        .descendant(of: area, matching: find.byType(TextField))
        .first;
    await t.ensureVisible(input);
    await t.enterText(input, '[{"name":"未确认","deadline":"2027-01-02"}]');
    final button = find.descendant(of: area, matching: find.text('导入'));
    await t.ensureVisible(button);
    await t.tap(button);
    await t.pumpAndSettle();
    await finishWrite(t, () => find.text('确认导入').evaluate().isNotEmpty);
    expect(find.text('确认导入'), findsOneWidget);
    expect(repo.compCount, 0);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(repo.compCount, 0);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'final audit new desktop awards keep independent ids and attachment actions',
    (t) async {
      await show(t, const Size(1440, 900), 1);
      await t.tap(find.text('获奖'));
      await t.pumpAndSettle();
      for (var i = 1; i <= 2; i++) {
        await t.tap(find.text('＋ 添加获奖'));
        await t.pumpAndSettle();
        expect(find.text('添加获奖'), findsOneWidget);
        expect(find.text('添加凭证'), findsOneWidget);
        await t.enterText(find.byType(TextFormField).first, '独立奖项 $i');
        await t.tap(find.text('保存'));
        await finishWrite(
          t,
          () =>
              repo.awardCount == i && find.text('＋ 添加获奖').evaluate().isNotEmpty,
        );
      }
      expect(repo.allAwards().map((a) => a.id).toSet().length, 2);
      await t.pumpWidget(const SizedBox());
      WcRepository? other;
      WcRepository.open(dir.path).then((r) => other = r);
      await finishWrite(t, () => other != null);
      expect(
        other!.allAwards().map((a) => a.name),
        unorderedEquals(['独立奖项 1', '独立奖项 2']),
      );
    },
  );
  testWidgets('final audit mobile award editor at 200 percent', (t) async {
    await show(t, const Size(320, 568), 2);
    await t.tap(find.text('获奖'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('添加获奖'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField).first, '手机奖项');
    await t.pumpAndSettle();
    await t.drag(find.byType(ListView).last, const Offset(0, -1600));
    await t.pumpAndSettle();
    expect(find.text('添加凭证'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'final audit cancelling award edits preserves certificate links',
    (t) async {
      await t.runAsync(
        () => repo.upsertAward(
          Award(id: 'edit1', name: '保留关联', certificateFiles: ['demo.pdf']),
        ),
      );
      await show(t, const Size(1440, 900), 1);
      await t.tap(find.text('获奖'));
      await t.pumpAndSettle();
      await t.tap(find.text('编辑').last);
      await t.pumpAndSettle();
      await t.ensureVisible(find.byTooltip('移除引用'));
      await t.tap(find.byTooltip('移除引用'));
      await t.pumpAndSettle();
      await t.tap(find.text('移除'));
      await t.pumpAndSettle();
      expect(find.byTooltip('移除引用'), findsNothing);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(repo.getAward('edit1')!.certificateFiles, ['demo.pdf']);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('final audit desktop edits keep unknown fields', (t) async {
    await t.runAsync(
      () => repo.applyImport(
        compRecords: [
          {
            'name': '编辑测试',
            'id': 'fresh',
            'deadline': dateIso(today()),
            'submission': {'extra': '保持原样'},
            'format': {
              'extra': ['保留'],
              'max_size_mb': 2.5,
            },
            'milestones': [
              {'name': '材料:版本', 'date': dateIso(today())},
            ],
          },
        ],
      ),
    );
    await show(t, const Size(1440, 900), 1);
    await t.tap(find.text('列表'));
    await t.pumpAndSettle();
    await t.tap(find.text('编辑').first);
    await t.pumpAndSettle();
    final name = find.widgetWithText(TextField, '编辑测试').last;
    await t.enterText(name, '已改名');
    await t.tap(find.text('保存'));
    await finishWrite(
      t,
      () =>
          repo.getComp('fresh')?.name == '已改名' &&
          find.text('保存').evaluate().isEmpty,
    );
    final c = repo.getComp('fresh')!;
    expect(c.submission['extra'], '保持原样');
    expect(c.format['extra'], ['保留']);
    expect(c.format['max_size_mb'], 2.5);
    expect(c.milestones.single.name, '材料:版本');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('phone overview and official deadline list', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
    await t.runAsync(() => seed());
    await show(t, const Size(390, 844), 1);
    expect(find.text('剩 1 天'), findsOneWidget);
    expect(
      find.textContaining(
        '官方截止 ${dateIso(today().add(const Duration(days: 1)))}',
      ),
      findsOneWidget,
    );
    await capture(t, 'phone');
    await t.tap(find.text('列表'));
    await t.pumpAndSettle();
    await capture(t, 'phoneList');
    debugDefaultTargetPlatformOverride = null;
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('compact and dark, live resize without losing current view', (
    t,
  ) async {
    await t.runAsync(() => seed());
    await show(t, const Size(390, 844), 1, dark: true);
    await capture(t, 'mobile');
    t.view.physicalSize = const Size(1280, 760);
    await t.pumpAndSettle();
    expect(find.byType(LegacyOverview), findsOneWidget);
    await capture(t, 'dark');
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('empty home with add and import actions', (t) async {
    await show(t, const Size(1280, 760), 1);
    expect(find.text('还没有比赛安排'), findsOneWidget);
    await capture(t, 'empty');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('open long title, close, reset quick filters and resize', (
    t,
  ) async {
    await t.runAsync(() => seed(long: true));
    await show(t, const Size(1366, 768), 1);
    await t.tap(find.byType(ClassicEntry).first);
    await t.pumpAndSettle();
    expect(find.text('提交链路（里程碑）'), findsOneWidget);
    await capture(t, 'drawer');
    expect(t.takeException(), isNull);
    t.view.physicalSize = const Size(600, 400);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    t.view.physicalSize = const Size(1366, 768);
    await t.pumpAndSettle();
    await t.tap(find.text('列表'));
    await t.pumpAndSettle();
    await t.tap(find.text('进行中').first);
    await t.pumpAndSettle();
    expect(find.text('33 条'), findsOneWidget);
    await t.tap(find.text('已过期').first);
    await t.pumpAndSettle();
    expect(find.text('0 条'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('menu and search with enlarged text at mobile width', (t) async {
    await t.runAsync(() => seed());
    await show(t, const Size(320, 568), 2);
    await t.tap(find.byTooltip('导航'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(find.text('列表').last);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('搜索比赛'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '未来生活');
    await t.pumpAndSettle();
    expect(find.text('1 条'), findsOneWidget);
    await capture(t, 'compactSearch');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('dense reminders, same month and recent imports', (t) async {
    await t.runAsync(() async {
      await repo.applyImport(
        compRecords: [
          for (int i = 0; i < 44; i++)
            {
              'name': '作品征集 $i',
              'deadline': dateIso(today()),
              'suggested_deadline': dateIso(today()),
            },
        ],
      );
      await writeAppSetting(repo, 'recent_imports', [
        {
          'date': '2026-12-11T12:03:00.000',
          'added': 44,
          'updated': 0,
          'files': 0,
        },
      ]);
    });
    await show(t, const Size(1180, 720), 1);
    expect(find.byType(ClassicEntry), findsNWidgets(8));
    expect(find.textContaining('新增 44'), findsOneWidget);
    await t.tap(find.text('查看全部 44 条 →'));
    await t.pumpAndSettle();
    expect(find.text('44 条'), findsOneWidget);
    await t.tap(find.text('总览'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('summary-month')));
    await t.pumpAndSettle();
    expect(find.text('44 条'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final (w, h, s) in [
    (320, 400, 2.0),
    (480, 320, 1.5),
    (2200, 1120, 2.0),
    (320, 568, 2.0),
    (360, 800, 1.0),
    (600, 360, 1.3),
    (800, 600, 1.0),
    (1100, 540, 1.0),
    (1440, 900, 1.25),
    (1920, 1080, 1.75),
  ]) {
    for (final label in ['获奖', '设置', '时间线', '详情', '添加比赛', 'AI 助手']) {
      testWidgets('audit $w x $h @ $s $label', (t) async {
        if (w <= 600) {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          addTearDown(() {
            debugDefaultTargetPlatformOverride = null;
          });
        }
        await t.runAsync(() async {
          await seed(long: true);
          final r = await repo.applyImport(
            awardRecords: [
              {
                'id': 'a1',
                'name': '设计类获奖' * 28,
                'level': '国家级',
                'award_rank': '一等奖' * 20,
                'competition': '测试比赛' * 35,
                'role': '作者' * 50,
                'award_date': '2026-11-01',
              },
            ],
          );
          expect(r.errors, isEmpty);
          expect(repo.awardCount, 1);
        });
        await show(
          t,
          Size(w.toDouble(), h.toDouble()),
          s,
          dark: w == 320 || w == 1440,
        );
        Finder target;
        if (label == '详情') {
          target = find.byType(ClassicEntry).first;
        } else if (label == '添加比赛') {
          target = find.text('＋ 添加比赛');
          if (target.evaluate().isEmpty) {
            await t.tap(find.byTooltip('更多'));
            await t.pumpAndSettle();
            target = find.text(label).last;
          }
        } else {
          if (find.byTooltip('导航').evaluate().isNotEmpty) {
            await t.tap(find.byTooltip('导航'));
            await t.pumpAndSettle();
          }
          target = find.text(label).last;
        }
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
        await capture(t, '$w-$h-$label');
        expect(find.textContaining('临期线'), findsNothing);
        if (label == '添加比赛' && w <= 600) {
          expect(find.text('截止日期必填'), findsNothing);
          await t.enterText(find.byType(TextFormField).first, '新比赛');
          await t.pumpAndSettle();
          await t.tap(find.text('保存'));
          await t.pumpAndSettle();
          expect(find.text('截止日期必填'), findsOneWidget);
          t.view.viewInsets = FakeViewPadding(bottom: h * 0.4);
          addTearDown(t.view.resetViewInsets);
          await t.pumpAndSettle();
          await capture(t, '$w-$h-keyboard');
          t.view.resetViewInsets();
          await t.pumpAndSettle();
          await t.drag(find.byType(ListView).last, const Offset(0, -2400));
          await t.pumpAndSettle();
          await t.pump(const Duration(seconds: 6));
          await t.pumpAndSettle();
          await capture(t, '$w-$h-edit-bottom');
          if (w == 360) {
            final add = find.widgetWithText(TextButton, '添加');
            await t.ensureVisible(add);
            await t.tap(add);
            await t.pumpAndSettle();
            expect(find.byTooltip('删除里程碑'), findsOneWidget);
          }
        }
        if (label == '获奖') {
          if (find.byTooltip('筛选').evaluate().isNotEmpty) {
            await t.tap(find.byTooltip('筛选'));
            await t.pumpAndSettle();
            await capture(t, '$w-$h-filter');
            final input = find.byType(TextFormField).last;
            await t.ensureVisible(input);
            await t.enterText(input, '设计');
            t.view.viewInsets = FakeViewPadding(bottom: h * 0.4);
            addTearDown(t.view.resetViewInsets);
            await t.pumpAndSettle();
            final level = find.widgetWithText(ChoiceChip, '国家级');
            await t.ensureVisible(level);
            await t.pumpAndSettle();
            await t.tap(level);
            await t.pumpAndSettle();
            expect(t.widget<ChoiceChip>(level).selected, isTrue);
            expect(
              t
                  .widget<TextField>(
                    find.descendant(
                      of: input,
                      matching: find.byType(TextField),
                    ),
                  )
                  .controller
                  ?.text,
              '设计',
            );
            t.view.resetViewInsets();
            await t.pumpAndSettle();
            Navigator.of(t.element(input)).pop();
            await t.pumpAndSettle();
            expect(find.text('清除筛选'), findsOneWidget);
          } else {
            expect(find.text('国家级'), findsAtLeastNWidgets(2));
            expect(find.text('待提交'), findsNothing);
            await t.tap(find.text('详情').last);
            await t.pumpAndSettle();
            await capture(t, '$w-$h-award');
            expect(find.text('作者：${'作者' * 50}'), findsOneWidget);
          }
        }
        debugDefaultTargetPlatformOverride = null;
        await t.pumpWidget(const SizedBox());
      });
    }
  }
}
