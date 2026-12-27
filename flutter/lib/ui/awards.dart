/// 获奖页：级别筛选、一作筛选、搜索，按关联比赛分组折叠展示。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models.dart';
import '../domain/classification.dart';
import '../domain/rules.dart';
import '../state/providers.dart';
import 'award_sections.dart';
import 'award_detail.dart';
import 'award_edit.dart';
import 'certificate_viewer.dart';
import 'motion.dart';
import 'widgets.dart';

class AwardsPage extends ConsumerStatefulWidget {
  const AwardsPage({super.key});

  @override
  ConsumerState<AwardsPage> createState() => _AwardsPageState();
}

class _AwardsPageState extends ConsumerState<AwardsPage> {
  final _sections = AwardSections();

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(groupedAwardsProvider);
    final filter = ref.watch(awardFilterProvider);
    _sections.bind(ref, filter, () => setState(() {}));
    final notifier = ref.read(awardFilterProvider.notifier);
    final lib = ref.watch(libraryProvider);
    final stats = lib.awardStats;
    final scheme = Theme.of(context).colorScheme;

    final compact =
        MediaQuery.sizeOf(context).width <= 600 ||
        MediaQuery.sizeOf(context).height < 480;
    void addAward() => Navigator.push(context, AwardEditPage.route());
    return Scaffold(
      appBar: AppBar(
        title: const Text('获奖'),
        actions: [
          if (compact)
            IconButton(
              tooltip: '添加获奖',
              icon: const Icon(Icons.add_circle_outline),
              onPressed: addAward,
            ),
          IconButton(
            tooltip: '全部展开',
            icon: const Icon(Icons.unfold_more),
            onPressed: groups.isEmpty
                ? null
                : () => _sections.setAll(groups, true),
          ),
          IconButton(
            tooltip: '全部折叠',
            icon: const Icon(Icons.unfold_less),
            onPressed: groups.isEmpty
                ? null
                : () => _sections.setAll(groups, false),
          ),
          IconButton(
            tooltip: '筛选',
            icon: Badge(
              isLabelVisible: filter.hasFilter,
              child: const Icon(Icons.filter_list),
            ),
            onPressed: () => _openFilterSheet(context, notifier),
          ),
        ],
      ),
      floatingActionButton: compact
          ? null
          : FloatingActionButton.extended(
              onPressed: addAward,
              icon: const Icon(Icons.add),
              label: const Text('添加获奖'),
            ),
      body: groups.isEmpty
          ? EmptyView(
              icon: Icons.workspace_premium_outlined,
              title: filter.hasFilter ? '没有符合条件的获奖记录' : '还没有获奖记录',
              hint: filter.hasFilter ? '试试调整筛选' : null,
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                DropdownButton<AwardGrouping>(
                  value: ref.watch(awardGroupingProvider),
                  items: [
                    for (final g in AwardGrouping.values)
                      DropdownMenuItem(
                        value: g,
                        child: Text('按${awardGroupingLabels[g]}'),
                      ),
                  ],
                  onChanged: (g) {
                    if (g != null) {
                      ref.read(awardGroupingProvider.notifier).select(g);
                    }
                  },
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _Stat(text: '共 ${stats.total} 条'),
                    _Stat(text: '一作 ${stats.firstAuthor} 条'),
                    if (filter.hasFilter)
                      TextButton(
                        onPressed: () => notifier.update(AwardFilter()),
                        child: const Text('清除筛选'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final g in groups)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      children: [
                        PressableScale(
                          child: InkWell(
                            onTap: () => _sections.toggle(
                              g.key,
                              _sections.open(g.key, g.value.length),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 14,
                              ),
                              child: Row(
                                children: [
                                  AnimatedRotation(
                                    turns: _sections.open(g.key, g.value.length)
                                        ? 0.25
                                        : 0,
                                    duration: Duration(
                                      milliseconds:
                                          ref.watch(reducedMotionProvider) ||
                                              MediaQuery.disableAnimationsOf(
                                                context,
                                              )
                                          ? 0
                                          : 280,
                                    ),
                                    child: const Icon(Icons.chevron_right),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          g.key,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _groupMeta(g.value),
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // 展开/收起 200ms；减少动效时零时长直接切换
                        AnimatedSize(
                          duration: Duration(
                            milliseconds:
                                ref.watch(reducedMotionProvider) ||
                                    MediaQuery.disableAnimationsOf(context)
                                ? 0
                                : 300,
                          ),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: _sections.open(g.key, g.value.length)
                              ? _sections.rows(
                                  g.key,
                                  g.value,
                                  (a) => _AwardTile(award: a),
                                )
                              : const SizedBox(width: double.infinity),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  String _groupMeta(List<Award> items) {
    final first = items.where((a) => a.isFirstAuthor).length;
    final levels = items.map((a) => a.level).toSet().join('/');
    final dates = items
        .where((a) => a.awardDate != null)
        .map((a) => a.awardDate!);
    final latest = dates.isEmpty
        ? ''
        : ' · 最近 ${dateIso(dates.reduce((a, b) => a.isAfter(b) ? a : b))}';
    return '${items.length} 条 · 一作 $first · $levels$latest';
  }

  void _openFilterSheet(BuildContext context, AwardFilterNotifier notifier) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Consumer(
        builder: (ctx, ref, _) {
          final filter = ref.watch(awardFilterProvider);
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('筛选', style: Theme.of(ctx).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: filter.keyword,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: '搜索名称 / 关联比赛 / 备注',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) =>
                        notifier.update(filter.copyWith(keyword: v)),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('全部'),
                        selected: filter.level.isEmpty,
                        onSelected: (_) =>
                            notifier.update(filter.copyWith(level: '')),
                      ),
                      for (final l in validAwardLevels)
                        ChoiceChip(
                          label: Text(l),
                          selected: filter.level == l,
                          onSelected: (_) =>
                              notifier.update(filter.copyWith(level: l)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    title: const Text('仅看一作'),
                    value: filter.firstOnly,
                    onChanged: (v) =>
                        notifier.update(filter.copyWith(firstOnly: v)),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
    );
  }
}

class _AwardTile extends ConsumerWidget {
  const _AwardTile({required this.award});
  final Award award;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      minVerticalPadding: 12,
      onTap: () => Navigator.push(context, AwardDetailPage.route(award.id)),
      title: Row(
        children: [
          Expanded(
            child: Text(
              award.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (award.isFirstAuthor)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '一作',
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            LevelBadge(level: award.level),
            if (award.awardRank.isNotEmpty)
              Text(
                award.awardRank,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            if (award.awardDate != null)
              Text(
                dateIso(award.awardDate)!,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            if (award.certificateFiles.isNotEmpty) ...[
              Icon(Icons.attach_file, size: 13, color: scheme.primary),
              Text(
                '${award.certificateFiles.length}',
                style: TextStyle(fontSize: 12, color: scheme.primary),
              ),
            ],
          ],
        ),
      ),
      // 凭证缩略图直接放在列表尾部，点按进查看器
      trailing: award.certificateFiles.isEmpty
          ? null
          : _CertThumb(name: award.certificateFiles.first, awardId: award.id),
    );
  }
}

class _CertThumb extends ConsumerWidget {
  const _CertThumb({required this.name, required this.awardId});
  final String name;
  final String awardId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(repositoryProvider);
    final file = File(repo.certs.path(name));
    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        CertificateViewerPage.route(awardId: awardId, initialIndex: 0),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 56,
          height: 42,
          // 按缩略图尺寸解码，多 MB 原图不整幅进内存（等价旧版预览图的内存收益）
          child: file.existsSync()
              ? Image.file(
                  file,
                  fit: BoxFit.cover,
                  cacheWidth: 112,
                  errorBuilder: (_, _, _) => const _ThumbFallback(),
                )
              : const _ThumbFallback(),
        ),
      ),
    );
  }
}

class _ThumbFallback extends StatelessWidget {
  const _ThumbFallback();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.description_outlined, size: 20, color: scheme.outline),
    );
  }
}
