import 'dart:async';
import 'dart:io';

import 'services/release_updater.dart';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/repository.dart';
import 'state/providers.dart';
import 'ui/legacy/shell.dart' as legacy;
import 'ui/legacy/tokens.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart' show appMessengerKey;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final dir = await defaultDataDir();
    final repo = await WcRepository.open(dir);
    if (Platform.isWindows) unawaited(ReleaseUpdater.instance.check());
    runApp(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(repo)],
        child: const WorkCalendarApp(),
      ),
    );
  } catch (e) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(28),
              children: [
                const Text(
                  '工作日历未能打开数据',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text('已停止写入。请保留原目录，关闭其他窗口，并核对备份与磁盘空间。'),
                SelectableText('$e'),
                FilledButton(onPressed: main, child: const Text('重试')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class WorkCalendarApp extends ConsumerWidget {
  const WorkCalendarApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uiMode = ref.watch(uiModeProvider);
    if (uiMode == 'legacy') {
      final dark = ref.watch(legacyDarkProvider);
      final base = ThemeData(
        useMaterial3: true,
        brightness: dark ? Brightness.dark : Brightness.light,
        fontFamily: 'SourceHanSerifCN',
        colorSchemeSeed: dark ? LegacyTokens.primaryD : LegacyTokens.primaryL,
      );
      return MaterialApp(
        scaffoldMessengerKey: appMessengerKey,
        debugShowCheckedModeBanner: false,
        title: '工作日历',
        theme: base.copyWith(
          scaffoldBackgroundColor: dark ? LegacyTokens.bgD : LegacyTokens.bgL,
          colorScheme: base.colorScheme.copyWith(
            primary: dark ? LegacyTokens.primaryD : LegacyTokens.primaryL,
            surface: dark ? LegacyTokens.cardD : LegacyTokens.cardL,
          ),
        ),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const legacy.LegacyShell(),
      );
    }
    final mode = ref.watch(themeModeProvider);
    final preset = skinPresets[ref.watch(skinSeedProvider)];
    final serif = ref.watch(serifFontProvider);
    return MaterialApp(
      scaffoldMessengerKey: appMessengerKey,
      debugShowCheckedModeBanner: false,
      title: '工作日历',
      theme: preset.design
          ? AppTheme.design(Brightness.light)
          : AppTheme.light(seed: preset.seed, serif: serif),
      darkTheme: preset.design
          ? AppTheme.design(Brightness.dark)
          : AppTheme.dark(seed: preset.seed, serif: serif),
      themeMode: mode,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const Shell(),
    );
  }
}
