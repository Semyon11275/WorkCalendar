import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../../domain/rules.dart';

import 'widgets.dart';

const classicFilters = {
  'active': '进行中',
  'week': '7 天内截止',
  'month': '本月截止',
  'finished': '已提交 / 完成',
  'expired': '已过期',
};
bool classicMatches(Competition c, String filter, DateTime now) {
  final status = c.status(now);
  final active = const {
    'submitting',
    'open',
    'urgent',
    'not_started',
  }.contains(status);
  final day = c.deadline;
  final d = c.countdown(now);
  return switch (filter) {
    'active' => active,
    'week' => active && d >= 0 && d <= urgentDays,
    'month' =>
      active && d >= 0 && day.year == now.year && day.month == now.month,
    'finished' => status == 'submitted' || status == 'done',
    'expired' => status == 'overdue',
    'all' => true,
    '' => !c.isStaleHidden(now),
    _ => status == filter,
  };
}

String classicDate(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

class LegacyOverview extends StatelessWidget {
  const LegacyOverview({
    super.key,
    required this.p,
    required this.visible,
    required this.dismissed,
    required this.onDismiss,
    required this.onOpenComp,
    required this.onFilter,
    required this.onAdd,
    required this.onImport,
    required this.recent,
    required this.now,
  });
  final LegacyPalette p;
  final List<Competition> visible;
  final DateTime now;
  final String dismissed;
  final ValueChanged<String> onDismiss, onOpenComp, onFilter;
  final VoidCallback onAdd, onImport;
  final List<Map> recent;
  @override
  Widget build(BuildContext context) {
    final counts = {
      for (final k in ['active', 'week', 'month', 'finished']) k: 0,
    };
    final buckets = List.filled(12, 0);
    final urgent = <Competition>[];
    for (final c in visible) {
      if (classicMatches(c, 'finished', now)) {
        counts['finished'] = counts['finished']! + 1;
        continue;
      }
      if (!classicMatches(c, 'active', now)) continue;
      counts['active'] = counts['active']! + 1;
      if (classicMatches(c, 'week', now)) urgent.add(c);
      if (classicMatches(c, 'month', now)) {
        counts['month'] = counts['month']! + 1;
      }
      final d = c.countdown(now);
      if (d >= 1 && d <= 84) buckets[(d - 1) ~/ 7]++;
    }
    counts['week'] = urgent.length;
    urgent.sort((a, b) {
      final n = a.countdown(now).compareTo(b.countdown(now));
      return n != 0 ? n : a.name.compareTo(b.name);
    });
    final signature = '${classicDate(now)}/${urgent.length}';
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final gap = width < 550 ? 10.0 : 16.0;
        final columns = width >= 4 * (106 + 86 * scale) + 3 * gap
            ? 4
            : width >= 2 * (60 + 68 * scale) + gap
            ? 2
            : 1;
        final wide = width >= 810 * scale;
        final chart = _chart(
          context,
          buckets,
          wide ? (width - gap) * 2 / 3 - 38 : width - 38,
        );
        final imports = _recent();
        final items = counts.keys.take(4).toList();
        return SingleChildScrollView(
          key: const PageStorageKey('classic-overview'),
          padding: EdgeInsets.only(bottom: gap + 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (urgent.isNotEmpty &&
                  dismissed != signature &&
                  width >= 490 * scale) ...[
                Container(
                  padding: EdgeInsets.fromLTRB(width < 500 ? 12 : 18, 8, 6, 8),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xffd91d4d), Color(0xffdd343d)],
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      if (width > 460) ...[
                        const Icon(
                          Icons.notifications_active_outlined,
                          color: Colors.white,
                          size: 21,
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Text(
                          '${urgent.length} 个比赛将在 7 天内截止',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                            height: 1.5,
                          ),
                        ),
                      ),
                      if (width >= 400 * scale)
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: Colors.white.withValues(
                              alpha: .17,
                            ),
                          ),
                          onPressed: () => onFilter('week'),
                          child: const Text('查看'),
                        ),
                      IconButton(
                        tooltip: '今天不再提醒',
                        onPressed: () => onDismiss(signature),
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: gap),
              ],
              for (int start = 0; start < 4; start += columns) ...[
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = start; i < start + columns; i++) ...[
                        if (i != start) SizedBox(width: gap),
                        Expanded(
                          child: _stat(
                            i,
                            items[i],
                            counts[items[i]]!,
                            width / columns < 195 * scale,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(height: gap),
              ],
              LCard(
                padding: EdgeInsets.all(width < 500 ? 12 : 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(child: _heading('截止提醒（7 天内）')),
                        if (urgent.isNotEmpty && width > 460 * scale)
                          _showAll(urgent.length),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (urgent.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Column(
                          children: [
                            Icon(
                              visible.isEmpty
                                  ? Icons.calendar_month_outlined
                                  : Icons.task_alt_rounded,
                              size: 36,
                              color: visible.isEmpty
                                  ? p.primary
                                  : const Color(0xff13956d),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              visible.isEmpty ? '还没有比赛安排' : '未来 7 天没有要交的比赛',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15,
                                color: p.text,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (visible.isEmpty)
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 10,
                                runSpacing: 6,
                                children: [
                                  FilledButton.icon(
                                    onPressed: onAdd,
                                    icon: const Icon(Icons.add),
                                    label: const Text('添加比赛'),
                                  ),
                                  OutlinedButton(
                                    onPressed: onImport,
                                    child: const Text('导入数据'),
                                  ),
                                ],
                              )
                            else
                              Text(
                                '比赛进入截止前 7 天时会在这里提醒你',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: p.muted, fontSize: 13),
                              ),
                          ],
                        ),
                      ),
                    for (final c in urgent.take(8))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: ClassicEntry(
                          comp: c,
                          p: p,
                          onOpen: () => onOpenComp(c.id),
                        ),
                      ),
                    if (urgent.isNotEmpty && width <= 460 * scale)
                      _showAll(urgent.length),
                  ],
                ),
              ),
              SizedBox(height: gap),
              if (wide)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 2, child: chart),
                      SizedBox(width: gap),
                      Expanded(child: imports),
                    ],
                  ),
                )
              else ...[
                chart,
                SizedBox(height: gap),
                imports,
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _heading(String text) => Row(
    children: [
      Container(
        width: 5,
        height: 17,
        decoration: BoxDecoration(
          color: p.primary,
          borderRadius: BorderRadius.circular(6),
        ),
      ),
      const SizedBox(width: 9),
      Expanded(
        child: Text(
          text,
          style: TextStyle(
            color: p.text,
            fontWeight: FontWeight.bold,
            fontSize: 16,
            height: 1.5,
          ),
        ),
      ),
    ],
  );
  Widget _showAll(int n) =>
      TextButton(onPressed: () => onFilter('week'), child: Text('查看全部 $n 条 →'));
  Widget _stat(int i, String filter, int count, bool compact) {
    const icons = [
      Icons.track_changes,
      Icons.schedule,
      Icons.calendar_month_outlined,
      Icons.task_alt,
    ];
    final bg = (p.dark
        ? const [0xff2e2f52, 0xff4a2320, 0xff4a3315, 0xff173b31]
        : const [0xffe5e7fc, 0xfffce3e1, 0xfffdefd9, 0xffdcf3ea])[i];
    final fg = (p.dark
        ? const [0xffc7ccf9, 0xfffca5a5, 0xfffbd38d, 0xff6ee7b7]
        : const [0xff4338ca, 0xffbe123c, 0xffb45309, 0xff047857])[i];
    final label = classicFilters[filter]!;
    final icon = CircleAvatar(
      radius: compact ? 15 : 22,
      backgroundColor: Color(bg),
      child: Icon(icons[i], size: compact ? 18 : 23, color: Color(fg)),
    );
    final number = Text(
      '$count',
      style: TextStyle(
        fontFamily: 'Segoe UI',
        fontFamilyFallback: const ['Roboto', 'SourceHanSerifCN'],
        fontSize: compact ? 21 : 25,
        fontWeight: FontWeight.bold,
        height: 1.22,
        color: p.text,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    final caption = Text(
      label,
      style: TextStyle(color: p.muted, fontSize: 13, height: 1.45),
    );
    return Semantics(
      button: true,
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: p.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('summary-$filter'),
          hoverColor: p.primary.withValues(alpha: .065),
          onTap: () => onFilter(filter),
          child: Padding(
            padding: EdgeInsets.all(compact ? 12 : 16),
            child: compact
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          icon,
                          const SizedBox(width: 8),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: number,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      caption,
                    ],
                  )
                : Row(
                    children: [
                      icon,
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [number, caption],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _recent() => LCard(
    padding: const EdgeInsets.all(18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('最近导入'),
        const SizedBox(height: 16),
        if (recent.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 26),
            child: Column(
              children: [
                Icon(Icons.file_download_outlined, size: 30, color: p.muted),
                const SizedBox(height: 8),
                Text('暂无导入记录', style: TextStyle(color: p.muted, fontSize: 13)),
                if (visible.isNotEmpty)
                  TextButton(onPressed: onImport, child: const Text('导入数据')),
              ],
            ),
          ),
        for (final row in recent) ...[
          Text(
            '${row['date']}'.replaceFirst('T', ' ').split('.').first,
            style: TextStyle(
              fontSize: 12,
              color: p.muted,
              fontFamily: 'Segoe UI',
              fontFamilyFallback: const ['Roboto', 'SourceHanSerifCN'],
            ),
          ),
          Text(
            "新增 ${row['added']} · 更新 ${row['updated']} · 凭证 ${row['files']}",
            style: TextStyle(color: p.text, fontSize: 13),
          ),
          Divider(height: 18, color: p.hairline),
        ],
      ],
    ),
  );
  Widget _chart(BuildContext context, List<int> data, double chartWidth) {
    final maxValue = data.reduce(math.max);
    final steps = math.max(1, (maxValue / 4).ceil());
    final scale = MediaQuery.textScalerOf(context).scale(11) / 11;
    final axis = TextStyle(
      color: p.muted,
      fontSize: 11,
      fontFamily: 'Segoe UI',
      height: 1.25,
      fontFamilyFallback: const ['Roboto', 'SourceHanSerifCN'],
    );
    return LCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _heading('未来 12 周截止分布'),
          const SizedBox(height: 18),
          if (maxValue == 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 52),
              child: Text(
                '未来 12 周暂无到期安排',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
            )
          else
            Builder(
              builder: (context) {
                final axisWidth = math.min(chartWidth * .28, 40 * scale);
                final step = (chartWidth - axisWidth) / scale >= 440
                    ? 2
                    : (chartWidth - axisWidth) / scale >= 240
                    ? 3
                    : 6;
                return Column(
                  children: [
                    SizedBox(
                      height: 172 + 16 * scale,
                      child: Stack(
                        children: [
                          for (int i = 0; i <= 4; i++)
                            Positioned(
                              top: 172.0 - i * 43,
                              left: 0,
                              right: 0,
                              height: 16 * scale,
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: axisWidth - 8,
                                    child: Text(
                                      '${steps * i}',
                                      textAlign: TextAlign.right,
                                      style: axis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Divider(
                                      color: p.hairline,
                                      height: 1,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          Positioned(
                            top: 8 * scale,
                            bottom: 8 * scale,
                            left: axisWidth,
                            right: 0,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (int i = 0; i < 12; i++)
                                  Expanded(
                                    child: Tooltip(
                                      message:
                                          '第 ${7 * i + 1}–${7 * i + 7} 天 · ${data[i]} 个比赛',
                                      child: FractionallySizedBox(
                                        alignment: Alignment.bottomCenter,
                                        widthFactor: .56,
                                        heightFactor: data[i] / (steps * 4),
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            gradient: const LinearGradient(
                                              begin: Alignment.topCenter,
                                              end: Alignment.bottomCenter,
                                              colors: [
                                                Color(0xff8b5cf6),
                                                Color(0xff6366f1),
                                              ],
                                            ),
                                            borderRadius:
                                                const BorderRadius.vertical(
                                                  top: Radius.circular(5),
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(left: axisWidth),
                      child: Row(
                        children: [
                          for (int i = 0; i < 12; i += step)
                            Expanded(
                              child: Text(
                                '${i * 7 + 1}–${(i + step) * 7}天',
                                textAlign: TextAlign.center,
                                style: axis,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}

class ClassicEntry extends StatelessWidget {
  const ClassicEntry({
    super.key,
    required this.comp,
    required this.p,
    required this.onOpen,
    this.onEdit,
  });
  final Competition comp;
  final LegacyPalette p;
  final VoidCallback onOpen;
  final VoidCallback? onEdit;
  @override
  Widget build(BuildContext context) {
    final c = comp;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Material(
      color: p.dark ? const Color(0xff232834) : const Color(0xfff6f8fc),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(width: 4, color: p.barColor(c))),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 11, 12, 11),
            child: LayoutBuilder(
              builder: (context, box) {
                final stacked = box.maxWidth < 480 * scale;
                final inline =
                    stacked && box.maxWidth >= 252 * scale && onEdit == null;
                final badge = LCountdownBadge(p: p, comp: c);
                final body = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Tooltip(
                            message: c.name,
                            child: Text(
                              c.name,
                              maxLines: stacked ? 3 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.text,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                height: 1.45,
                              ),
                            ),
                          ),
                        ),
                        if (inline) ...[const SizedBox(width: 8), badge],
                      ],
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 10,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '官方截止 ${classicDate(c.deadline)}',
                          style: TextStyle(
                            fontSize: stacked ? 13 : 12,
                            color: stacked ? p.text : p.muted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 220),
                          child: LCatChip(
                            p: p,
                            category: c.category,
                            small: true,
                          ),
                        ),
                      ],
                    ),
                    if (c.deadlineNote.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Tooltip(
                          message: c.deadlineNote,
                          child: Text(
                            c.deadlineNote,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, color: p.muted),
                          ),
                        ),
                      ),
                    if ((stacked && !inline) || onEdit != null) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (stacked) badge,
                          if (onEdit != null) ...[
                            LStatusBadge(p: p, status: c.status()),
                            TextButton(
                              onPressed: onEdit,
                              child: const Text('编辑'),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ],
                );
                return stacked
                    ? body
                    : Row(
                        children: [
                          Expanded(child: body),
                          const SizedBox(width: 16),
                          badge,
                        ],
                      );
              },
            ),
          ),
        ),
      ),
    );
  }
}
