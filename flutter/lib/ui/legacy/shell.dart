/// 旧版界面外壳：顶栏（品牌 + 全局搜索 + 类别/状态下拉 + 添加比赛 + 导入 +
/// 深浅切换）+ 左侧 192px 分组导航（浏览/管理）+ 底部端口信息卡。
/// 视图：总览/列表/时间线/AI 助手/获奖/设置。
library;

import 'dart:io';
import 'dart:async';

import 'package:flutter/services.dart';

import '../competition_edit.dart';
import '../competitions_detail.dart';
import '../awards.dart';
import '../award_edit.dart';
import '../settings.dart';
import '../timeline_page.dart';
import '../management_page.dart';

import '../exchange_page.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repository.dart' show WcRepository;
// ImportStage 实际定义于 repository.dart

import '../../domain/models.dart';
import '../../domain/classification.dart';
import '../../state/providers.dart';
import '../../domain/rules.dart';
import 'awards.dart';
import 'dialogs.dart';
import 'list.dart';
import 'drawer.dart';
import 'overview.dart';
import 'settings.dart';
import 'timeline.dart';
import '../widgets.dart' show appToast, confirmDialog;
import 'tokens.dart';
import 'widgets.dart';

class LegacyShell extends ConsumerStatefulWidget {
  const LegacyShell({super.key});

  @override
  ConsumerState<LegacyShell> createState() => _LegacyShellState();
}

enum _LegacyView { overview, list, timeline, awards, settings, ai }

class _LegacyShellState extends ConsumerState<LegacyShell> {
  _LegacyView _view = _LegacyView.overview;
  final _searchCtrl = TextEditingController();
  String _category = ''; // '' = 全部类别
  String _statusFilter = ''; // '' = 全部状态（隐藏过期）| 'all' = 全览 | 具体状态

  final _searchFocus = FocusNode();
  final _scaffold = GlobalKey<ScaffoldState>();
  bool _searching = false;
  late String _dismissed;
  List<Map> _recent = [];
  late DateTime _today;
  Timer? _midnight;
  @override
  void initState() {
    super.initState();
    _tick();
    final prefs = readAppSettings(ref.read(repositoryProvider));
    _dismissed = prefs['dismissed_deadlines']?.toString() ?? '';
    _readHistory();
  }

  void _tick() {
    _today = today();
    _midnight = Timer(
      DateTime(
            _today.year,
            _today.month,
            _today.day + 1,
          ).difference(DateTime.now()) +
          const Duration(seconds: 1),
      () {
        if (mounted) setState(_tick);
      },
    );
  }

  void _readHistory() {
    final rows = readAppSettings(
      ref.read(repositoryProvider),
    )['recent_imports'];
    _recent = rows is List ? rows.whereType<Map>().take(5).toList() : [];
  }

  void _go(_LegacyView view) {
    _closeDrawer();
    _scaffold.currentState?.closeDrawer();
    _searchFocus.unfocus();
    setState(() {
      _view = view;
      _searching = false;
      if (view == _LegacyView.overview) {
        _category = '';
        _statusFilter = '';
        _searchCtrl.clear();
        _readHistory();
      }
    });
  }

  void _filter(String value) {
    _go(_LegacyView.list);
    setState(() => _statusFilter = value);
  }

  void _find() {
    _closeDrawer();
    setState(() {
      _searching = true;
      _view = _LegacyView.list;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _clear() {
    setState(() {
      _category = '';
      _statusFilter = '';
      _searchCtrl.clear();
    });
  }

  double get _scale =>
      (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 4.0);
  bool get _roomy =>
      MediaQuery.sizeOf(context).width >= 1100 * _scale &&
      MediaQuery.sizeOf(context).height >= 540 * _scale;
  bool get _rail => MediaQuery.sizeOf(context).width >= 740 * _scale;
  final _drawerComp = ValueNotifier<String?>(null);
  final _drawerAward = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _searchFocus.dispose();
    _midnight?.cancel();
    _searchCtrl.dispose();
    _drawerComp.dispose();
    _drawerAward.dispose();
    super.dispose();
  }

  /// 搜索与筛选进入比赛列表，总览始终反映整个库。
  List<Competition> _visible(List<Competition> comps) {
    var out = comps;
    if (_category.isNotEmpty) {
      out = out
          .where((c) => competitionDirections(c).contains(_category))
          .toList();
    }
    out = out.where((c) => classicMatches(c, _statusFilter, _today)).toList();
    final kw = _searchCtrl.text.trim().toLowerCase();
    if (kw.isNotEmpty) {
      out = out
          .where(
            (c) =>
                c.name.toLowerCase().contains(kw) ||
                c.notes.toLowerCase().contains(kw) ||
                c.category.toLowerCase().contains(kw) ||
                c.tags.any((tag) => tag.toLowerCase().contains(kw)) ||
                c.organizer.toLowerCase().contains(kw),
          )
          .toList();
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.legacy;
    final lib = ref.watch(libraryProvider);
    final repo = ref.watch(repositoryProvider);
    final visible = _view == _LegacyView.list || _view == _LegacyView.timeline
        ? _visible(lib.comps)
        : lib.comps;
    final openDrawer = _roomy;

    final wallpaperOn = ref.watch(legacyWallpaperProvider) == 1;
    final pet = ref.watch(legacyPetProvider);
    final wallpaperFile = File(
      '${repo.dataDir}${Platform.pathSeparator}wallpaper.img',
    );
    final compact = MediaQuery.sizeOf(context).width < 600;
    final inset = compact ? 10.0 : (_rail ? 22.0 : 16.0);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _find,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_drawerComp.value != null || _drawerAward.value != null) {
            _closeDrawer();
            return;
          }
          if (_scaffold.currentState?.isDrawerOpen == true) {
            _scaffold.currentState?.closeDrawer();
            return;
          }
          _searchFocus.unfocus();
          _clear();
          setState(() => _searching = false);
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _scaffold,
          bottomNavigationBar:
              compact &&
                  MediaQuery.sizeOf(context).height > 500 &&
                  MediaQuery.viewInsetsOf(context).bottom == 0
              ? Material(
                  color: p.navBg,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          for (final (view, icon, title) in const [
                            (
                              _LegacyView.overview,
                              Icons.grid_view_rounded,
                              '总览',
                            ),
                            (_LegacyView.list, Icons.list, '列表'),
                            (
                              _LegacyView.awards,
                              Icons.workspace_premium_outlined,
                              '获奖',
                            ),
                            (
                              _LegacyView.settings,
                              Icons.settings_outlined,
                              '设置',
                            ),
                          ])
                            Expanded(
                              child: Semantics(
                                selected: view == _view,
                                button: true,
                                child: InkWell(
                                  onTap: () => _go(view),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 5,
                                          horizontal: 16,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            22,
                                          ),
                                          color: view == _view
                                              ? (p.dark
                                                    ? LegacyTokens.navActiveBgD
                                                    : LegacyTokens.navActiveBgL)
                                              : null,
                                        ),
                                        child: Icon(
                                          icon,
                                          size: 20,
                                          color: view == _view
                                              ? p.primary
                                              : p.muted,
                                        ),
                                      ),
                                      Text(
                                        title,
                                        style: TextStyle(
                                          color: view == _view
                                              ? p.primary
                                              : p.muted,
                                          fontSize: 12,
                                          fontWeight: view == _view
                                              ? FontWeight.bold
                                              : FontWeight.normal,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                )
              : null,
          drawer: _rail
              ? null
              : Drawer(
                  width: 270,
                  child: SafeArea(child: _nav(context, p, lib, repo)),
                ),

          backgroundColor: p.bg,
          body: SafeArea(
            child: Stack(
              children: [
                // 壁纸层（自动淡化保证内容可读——原版行为）
                if (wallpaperOn && wallpaperFile.existsSync())
                  Positioned.fill(
                    child: Image.file(
                      wallpaperFile,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                if (wallpaperOn && wallpaperFile.existsSync())
                  Positioned.fill(
                    child: ColoredBox(
                      color: p.dark
                          ? Colors.black.withValues(alpha: 0.78)
                          : Colors.white.withValues(alpha: 0.78),
                    ),
                  ),
                Column(
                  children: [
                    _header(context, p),
                    Divider(height: 1, thickness: 1, color: p.hairline),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_rail) ...[
                            _nav(context, p, lib, repo),
                            Container(width: 1, color: p.hairline),
                          ],
                          Expanded(
                            child: ClipRect(
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    child: Padding(
                                      padding:
                                          _view == _LegacyView.overview ||
                                              _view == _LegacyView.list ||
                                              _roomy
                                          ? EdgeInsets.fromLTRB(
                                              inset,
                                              inset,
                                              inset,
                                              0,
                                            )
                                          : EdgeInsets.zero,
                                      child: KeyedSubtree(
                                        key: ValueKey(_view),
                                        child: _viewBody(context, p, visible),
                                      ),
                                    ),
                                  ),
                                  // 右侧抽屉层（原版 drawerPanel：500px，max 94vw）
                                  ValueListenableBuilder<String?>(
                                    valueListenable: _drawerComp,
                                    builder: (ctx, compId, _) =>
                                        ValueListenableBuilder<String?>(
                                          valueListenable: _drawerAward,
                                          builder: (ctx, awardId, child) {
                                            final open =
                                                openDrawer &&
                                                (compId != null ||
                                                    awardId != null);
                                            return Positioned.fill(
                                              child: IgnorePointer(
                                                ignoring: !open,
                                                child: AnimatedOpacity(
                                                  opacity: open ? 1 : 0,
                                                  duration: const Duration(
                                                    milliseconds:
                                                        LegacyTokens.drawerMs,
                                                  ),
                                                  child: open
                                                      ? GestureDetector(
                                                          onTap: _closeDrawer,
                                                          child: Container(
                                                            color: Colors.black
                                                                .withValues(
                                                                  alpha: 0.35,
                                                                ),
                                                          ),
                                                        )
                                                      : const SizedBox.shrink(),
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                  ),
                                  ValueListenableBuilder<String?>(
                                    valueListenable: _drawerComp,
                                    builder: (ctx, compId, _) {
                                      if (!openDrawer || compId == null) {
                                        return const SizedBox.shrink();
                                      }
                                      final c = lib.comps
                                          .where((x) => x.id == compId)
                                          .firstOrNull;
                                      if (c == null) {
                                        return const SizedBox.shrink();
                                      }
                                      return _drawerPanel(
                                        context,
                                        LegacyCompDrawer(
                                          p: p,
                                          comp: c,
                                          onClose: _closeDrawer,
                                          onEdit: () =>
                                              _openCompDialog(existing: c),
                                          onDelete: () => _deleteComp(c),
                                          onOverride: (s) async {
                                            await ref
                                                .read(libraryProvider.notifier)
                                                .markStatus(c.id, s);
                                            appToast(
                                              s == null
                                                  ? '已恢复自动状态'
                                                  : s == 'submitted'
                                                  ? '已标记为已提交'
                                                  : s == 'done'
                                                  ? '已完成 🏁'
                                                  : '已标记放弃',
                                            );
                                          },
                                        ),
                                      );
                                    },
                                  ),
                                  ValueListenableBuilder<String?>(
                                    valueListenable: _drawerAward,
                                    builder: (ctx, awardId, _) {
                                      if (!openDrawer || awardId == null) {
                                        return const SizedBox.shrink();
                                      }
                                      final a = lib.awards
                                          .where((x) => x.id == awardId)
                                          .firstOrNull;
                                      if (a == null) {
                                        return const SizedBox.shrink();
                                      }
                                      return _drawerPanel(
                                        context,
                                        LegacyAwardDrawer(
                                          p: p,
                                          award: a,
                                          onClose: _closeDrawer,
                                          onEdit: () =>
                                              _openAwardDialog(existing: a),
                                          onDelete: () => _deleteAward(a),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                // 桌面宠物（原版外观开关）
                if (pet &&
                    _rail &&
                    MediaQuery.sizeOf(context).height > 640 * _scale)
                  Positioned(
                    left: 66,
                    bottom: 110,
                    child: IconButton(
                      tooltip: '桌面宠物',
                      onPressed: () => appToast('喵～记得看看近期截止的比赛。'),
                      icon: const Text('🐱', style: TextStyle(fontSize: 24)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openCompDrawer(String id) {
    _searchFocus.unfocus();
    if (!_roomy) {
      Navigator.of(context).push(CompetitionDetailPage.route(id));
      return;
    }
    _drawerAward.value = null;
    _drawerComp.value = id;
  }

  void _openAwardDrawer(String id) => _drawerAward.value = id;
  void _closeDrawer() {
    _drawerComp.value = null;
    _drawerAward.value = null;
  }

  void _openCompDialog({Competition? existing}) {
    if (!_roomy) {
      Navigator.of(context).push(CompetitionEditPage.route(existing: existing));
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          LegacyCompDialog(existing: existing, palette: context.legacy),
    ).then((saved) {
      if (saved == true && mounted) _closeDrawer();
    });
  }

  void _openAwardDialog({Award? existing}) {
    _closeDrawer();
    Navigator.of(context).push(AwardEditPage.route(existing: existing));
  }

  Future<void> _deleteComp(Competition c) async {
    final ok = await confirmDialog(
      context,
      '删除比赛',
      '确定删除「${c.name}」？删除前会自动备份。',
      okText: '删除',
      danger: true,
    );
    if (ok == true) {
      await ref.read(libraryProvider.notifier).deleteCompById(c.id);
      appToast('已删除');
      _closeDrawer();
    }
  }

  Future<void> _deleteAward(Award a) async {
    final ok = await confirmDialog(
      context,
      '删除获奖记录',
      '确定删除这条获奖记录？删除前会自动备份。',
      okText: '删除',
      danger: true,
    );
    if (ok == true) {
      await ref.read(libraryProvider.notifier).deleteAwardById(a.id);
      appToast('已删除');
      _closeDrawer();
    }
  }

  Future<void> _importFile() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ExchangePage()),
    );
    if (mounted) setState(_readHistory);
  }

  Widget _header(BuildContext context, LegacyPalette p) {
    final categories = <String>{
      for (final c in ref.watch(libraryProvider).comps)
        ...competitionDirections(c),
    }..remove('');
    final options = {
      '': '默认（隐藏过期）',
      'all': '全览（含过期）',
      ...classicFilters,
      ...statusLabels,
    };
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 1040 * _scale;
    final small = width < 680 * _scale;
    final action = IconButton(
      tooltip: '导入',
      onPressed: _importFile,
      icon: const Icon(Icons.file_download_outlined, size: 21),
    );
    final dark = IconButton(
      tooltip: p.dark ? '切换浅色' : '切换深色',
      onPressed: () => ref.read(legacyDarkProvider.notifier).set(!p.dark),
      icon: Icon(
        p.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        size: 20,
      ),
    );
    final search = TextField(
      controller: _searchCtrl,
      focusNode: _searchFocus,
      textInputAction: TextInputAction.search,
      style: TextStyle(fontSize: 14, color: p.text),
      textAlignVertical: TextAlignVertical.center,
      decoration: InputDecoration(
        hintText: '搜索比赛…',
        isDense: true,
        filled: true,
        fillColor: p.card,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 11,
        ),
        prefixIcon: Icon(Icons.search, size: 19, color: p.muted),
        prefixIconConstraints: const BoxConstraints(minWidth: 40),
        suffixIcon: _searchCtrl.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清除搜索',
                onPressed: () => setState(_searchCtrl.clear),
                icon: const Icon(Icons.close, size: 17),
              ),
        suffixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 36,
        ),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: p.hairline),
          borderRadius: BorderRadius.circular(24),
        ),
      ),
      onTap: () {
        _closeDrawer();
        if (_view != _LegacyView.list) setState(() => _view = _LegacyView.list);
      },
      onChanged: (_) => setState(() => _view = _LegacyView.list),
    );
    final filtering = _statusFilter != '' || _category != '';
    Widget filter() => PopupMenuButton<String>(
      tooltip: '筛选比赛',
      icon: Icon(
        filtering ? Icons.filter_alt : Icons.tune,
        color: filtering ? p.primary : p.muted,
      ),
      onSelected: (key) {
        if (key == 'clear') {
          _clear();
          return;
        }
        if (key.startsWith('cat:')) {
          _go(_LegacyView.list);
          setState(() => _category = key.substring(4));
        } else {
          _filter(key);
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'clear', child: Text('清除筛选')),
        for (final e in options.entries)
          CheckedPopupMenuItem(
            value: e.key,
            checked: e.key == _statusFilter,
            child: Text(e.value),
          ),
        const PopupMenuDivider(),
        for (final cat in ['', ...(categories.toList()..sort())])
          CheckedPopupMenuItem(
            value: 'cat:$cat',
            checked: _category == cat,
            child: Text(cat.isEmpty ? '全部类别' : cat),
          ),
      ],
    );
    final showSearch = small && _searching;
    return Material(
      color: p.headerBg,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: small ? 4 : 18,
          vertical: small ? 5 : 9,
        ),
        child: Row(
          children: [
            if (!_rail && !showSearch)
              IconButton(
                tooltip: '导航',
                icon: const Icon(Icons.menu),
                onPressed: () => _scaffold.currentState?.openDrawer(),
              ),
            if (showSearch) ...[
              IconButton(
                tooltip: '返回',
                onPressed: () {
                  _searchFocus.unfocus();
                  setState(() => _searching = false);
                },
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(child: search),
              filter(),
            ] else ...[
              if (!small) ...[
                CircleAvatar(
                  radius: 18,
                  backgroundColor: p.primary,
                  child: Icon(
                    Icons.event_available_outlined,
                    color: p.onPrimary,
                    size: 21,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                flex: wide ? 3 : 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '工作日历',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: p.primary,
                      ),
                    ),
                    if (wide)
                      Text(
                        'WorkCalendar · 本地单机',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.muted),
                      ),
                  ],
                ),
              ),
              if (!small) ...[
                Expanded(
                  flex: 3,
                  child: Align(
                    alignment: Alignment.centerRight,
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 280),
                      child: search,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ] else
                IconButton(
                  tooltip: '搜索比赛',
                  onPressed: _find,
                  icon: const Icon(Icons.search),
                ),
              if (wide) ...[
                _menu(
                  p,
                  _category,
                  {
                    '': '全部类别',
                    for (final c in categories.toList()..sort()) c: c,
                  },
                  132 * _scale,
                  (v) {
                    _go(_LegacyView.list);
                    setState(() => _category = v);
                  },
                ),
                const SizedBox(width: 10),
                _menu(p, _statusFilter, options, 156 * _scale, _filter),
                const SizedBox(width: 12),
              ] else if (!small || _view == _LegacyView.list)
                filter(),
              if (!small) ...[
                LButton(
                  label: '＋ 添加比赛',
                  kind: LBtnKind.primary,
                  onPressed: () => _openCompDialog(),
                ),
                const SizedBox(width: 8),
                if (wide)
                  LButton(label: '导入', onPressed: _importFile)
                else
                  action,
                const SizedBox(width: 6),
                dark,
              ] else ...[
                if (width > 510 * _scale) action,
                if (width > 360 * _scale && _view != _LegacyView.list)
                  IconButton(
                    tooltip: '添加比赛',
                    onPressed: () => _openCompDialog(),
                    icon: Icon(Icons.add_circle_outline, color: p.primary),
                  ),
                if (!_rail &&
                    width >= 208 + 68 * _scale &&
                    (_view != _LegacyView.list || width > 450 * _scale))
                  IconButton(
                    tooltip: '时间线',
                    onPressed: () => _go(_LegacyView.timeline),
                    icon: const Icon(Icons.calendar_month_outlined),
                  ),
                PopupMenuButton<String>(
                  tooltip: '更多',
                  onSelected: (s) {
                    switch (s) {
                      case 'add':
                        _openCompDialog();
                      case 'import':
                        _importFile();
                      case 'theme':
                        ref.read(legacyDarkProvider.notifier).set(!p.dark);
                      case 'home':
                        _go(_LegacyView.overview);
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'home', child: Text('返回总览')),
                    const PopupMenuItem(value: 'add', child: Text('添加比赛')),
                    const PopupMenuItem(value: 'import', child: Text('导入')),
                    PopupMenuItem(
                      value: 'theme',
                      child: Text(p.dark ? '浅色模式' : '深色模式'),
                    ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _menu(
    LegacyPalette p,
    String current,
    Map<String, String> choices,
    double width,
    ValueChanged<String> pick,
  ) {
    final label = choices[current] ?? current;
    return PopupMenuButton<String>(
      tooltip: label,
      onSelected: pick,
      itemBuilder: (_) => [
        for (final e in choices.entries)
          CheckedPopupMenuItem(
            value: e.key,
            checked: e.key == current,
            child: Text(e.value),
          ),
      ],
      child: Container(
        width: width,
        padding: const EdgeInsets.fromLTRB(14, 9, 9, 9),
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.hairline),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: p.text),
              ),
            ),
            Icon(Icons.expand_more, size: 18, color: p.muted),
          ],
        ),
      ),
    );
  }

  Widget _nav(
    BuildContext context,
    LegacyPalette p,
    LibraryState lib,
    WcRepository repo,
  ) {
    Widget item(
      _LegacyView view,
      IconData icon,
      String label, {
      bool enabled = true,
      String? badge,
      String? tooltip,
    }) {
      final selected = _view == view;
      final row = Container(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? (p.dark ? LegacyTokens.navActiveBgD : LegacyTokens.navActiveBgL)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: enabled
                  ? (selected
                        ? (p.dark
                              ? LegacyTokens.navActiveTextD
                              : LegacyTokens.navActiveTextL)
                        : (p.dark
                              ? LegacyTokens.navTextD
                              : LegacyTokens.navTextL))
                  : p.muted.withValues(alpha: 0.6),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                  color: enabled
                      ? (selected
                            ? (p.dark
                                  ? LegacyTokens.navActiveTextD
                                  : LegacyTokens.navActiveTextL)
                            : (p.dark
                                  ? LegacyTokens.navTextD
                                  : LegacyTokens.navTextL))
                      : p.muted.withValues(alpha: 0.6),
                ),
              ),
            ),
            if (badge != null && badge.isNotEmpty)
              Text(
                badge,
                style: TextStyle(
                  fontSize: 12,
                  color: p.muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      );
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: enabled
            ? InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => _go(view),
                child: row,
              )
            : Tooltip(message: tooltip ?? '', child: row),
      );
    }

    return Container(
      width: _rail ? 192 : null,
      color: p.navBg,
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: LayoutBuilder(
        builder: (_, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 4, 12, 6),
                    child: Text(
                      '浏览',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2.6,
                        color: p.dark
                            ? const Color(0xFF6B7079)
                            : const Color(0xFF8A8F9E),
                      ),
                    ),
                  ),
                  item(_LegacyView.overview, Icons.grid_view_outlined, '总览'),
                  item(
                    _LegacyView.list,
                    Icons.list,
                    '列表',
                    badge: '${repo.compCount}',
                  ),
                  item(
                    _LegacyView.timeline,
                    Icons.calendar_today_outlined,
                    '时间线',
                  ),
                  item(_LegacyView.ai, Icons.smart_toy_outlined, 'AI 助手'),
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 4, 12, 6),
                    child: Text(
                      '管理',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2.6,
                        color: p.dark
                            ? const Color(0xFF6B7079)
                            : const Color(0xFF8A8F9E),
                      ),
                    ),
                  ),
                  item(
                    _LegacyView.awards,
                    Icons.workspace_premium_outlined,
                    '获奖',
                    badge: '${repo.awardCount}',
                  ),
                  item(_LegacyView.settings, Icons.settings_outlined, '设置'),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: p.portInfo,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${repo.compCount} 个比赛 · ${repo.awardCount} 获奖',
                            style: TextStyle(fontSize: 11, color: p.muted),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '本地优先 · 同步需手动开启',
                            style: TextStyle(fontSize: 10, color: p.muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _viewBody(
    BuildContext context,
    LegacyPalette p,
    List<Competition> visible,
  ) {
    final lib = ref.watch(libraryProvider);
    switch (_view) {
      case _LegacyView.ai:
        return const ManagementPage();
      case _LegacyView.overview:
        return LegacyOverview(
          p: p,
          visible: lib.comps,
          now: _today,
          dismissed: _dismissed,
          onDismiss: (value) {
            setState(() => _dismissed = value);
            writeAppSetting(
              ref.read(repositoryProvider),
              'dismissed_deadlines',
              value,
            );
          },
          onOpenComp: _openCompDrawer,
          onAdd: () => _openCompDialog(),
          onImport: _importFile,
          onFilter: _filter,
          recent: _recent,
        );
      case _LegacyView.list:
        return LegacyList(
          filter: _statusFilter,
          onFilter: _filter,
          onClear: _clear,
          category: _category,
          query: _searchCtrl.text,
          p: p,
          visible: visible,
          onOpenDrawer: _openCompDrawer,
          onEdit: (c) => _openCompDialog(existing: c),
        );
      case _LegacyView.timeline:
        if (!_roomy) return const TimelinePage();
        return LegacyTimeline(
          p: p,
          visible: visible,
          onOpenDrawer: _openCompDrawer,
        );
      case _LegacyView.awards:
        if (!_roomy) return const AwardsPage();
        return LegacyAwards(
          p: p,
          onOpenDrawer: _openAwardDrawer,
          onEdit: (a) => _openAwardDialog(existing: a),
        );
      case _LegacyView.settings:
        if (!_roomy) return const SettingsPage();
        return LegacySettingsPage(p: p);
    }
  }

  Widget _drawerPanel(BuildContext context, Widget child) {
    final width = MediaQuery.sizeOf(context).width;
    final panelWidth = width < 540 ? width * 0.94 : 500.0;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        width: panelWidth,
        height: double.infinity,
        decoration: BoxDecoration(
          color: context.legacy.drawerBg,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.35),
              blurRadius: 24,
              offset: const Offset(-4, 0),
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}
