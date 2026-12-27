import 'package:flutter/material.dart';

import '../../domain/models.dart';
import '../../domain/rules.dart';
import 'widgets.dart';
import 'overview.dart';

class LegacyList extends StatefulWidget {
  const LegacyList({
    super.key,
    required this.p,
    required this.visible,
    required this.onOpenDrawer,
    required this.onEdit,
    required this.filter,
    required this.onFilter,
    required this.query,
    required this.category,
    required this.onClear,
  });
  final LegacyPalette p;
  final List<Competition> visible;
  final ValueChanged<String> onOpenDrawer, onFilter;
  final ValueChanged<Competition> onEdit;
  final String filter, query, category;
  final VoidCallback onClear;
  @override
  State<LegacyList> createState() => _LegacyListState();
}

class _LegacyListState extends State<LegacyList> {
  String _sort = '官方截止';
  bool _asc = true;
  LegacyPalette get p => widget.p;
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(LegacyList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter ||
        oldWidget.query != widget.query ||
        oldWidget.category != widget.category) {
      _reset();
    }
  }

  void _reset() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.visible.toList()
      ..sort((a, b) {
        final diff = switch (_sort) {
          '名称' => a.name.compareTo(b.name),
          '添加时间' => a.createdAt.compareTo(b.createdAt),
          _ => a.deadline.compareTo(b.deadline),
        };
        return diff == 0
            ? a.name.compareTo(b.name)
            : _asc
            ? diff
            : -diff;
      });
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final filters = [
      if (widget.query.isNotEmpty) '搜索“${widget.query}”',
      if (widget.category.isNotEmpty) widget.category,
      if (widget.filter.isNotEmpty)
        classicFilters[widget.filter] ??
            statusLabels[widget.filter] ??
            '全览（含过期）',
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final table = box.maxWidth >= 780 * scale;
        final short = box.maxHeight < 340 * scale || box.maxWidth < 460 * scale;
        final toolbar = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Text(
                  '全部比赛',
                  style: TextStyle(
                    fontSize: 17,
                    color: p.text,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  '${rows.length} 条',
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
                for (final key in ['', 'active', 'expired'])
                  ChoiceChip(
                    shape: const StadiumBorder(),
                    label: Text(classicFilters[key] ?? '全部'),
                    showCheckmark: false,
                    selected: widget.filter == key,
                    onSelected: (_) => widget.onFilter(key),
                  ),
                PopupMenuButton<String>(
                  tooltip: '排序',
                  initialValue: _sort,
                  itemBuilder: (_) => [
                    for (final mode in ['官方截止', '名称', '添加时间'])
                      PopupMenuItem(value: mode, child: Text(mode)),
                  ],
                  onSelected: (mode) {
                    setState(() {
                      _sort = mode;
                      _asc = mode != '添加时间';
                    });
                    _reset();
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            '按$_sort',
                            style: TextStyle(color: p.primary, fontSize: 13),
                          ),
                        ),
                        Icon(Icons.expand_more, size: 18, color: p.primary),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  tooltip: _asc ? '改为降序' : '改为升序',
                  onPressed: () {
                    setState(() => _asc = !_asc);
                    _reset();
                  },
                  icon: Icon(
                    _asc ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 18,
                  ),
                ),
              ],
            ),
            if (filters.isNotEmpty)
              Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: filters.join(' · '),
                      child: Text(
                        filters.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.primary, fontSize: 13),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: widget.onClear,
                    child: const Text('清除筛选'),
                  ),
                ],
              ),
            const SizedBox(height: 10),
            if (table)
              Container(
                decoration: BoxDecoration(
                  color: p.portInfo,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(14),
                  ),
                ),
                child: _tableRow(null, scale),
              ),
          ],
        );
        return Column(
          children: [
            if (!short) toolbar,
            Expanded(
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  if (short) SliverToBoxAdapter(child: toolbar),
                  if (rows.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Center(
                          child: Text(
                            '没有符合条件的比赛',
                            style: TextStyle(color: p.muted),
                          ),
                        ),
                      ),
                    )
                  else
                    SliverList.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, i) {
                        final c = rows[i];
                        if (!table) {
                          return Padding(
                            key: ValueKey(c.id),
                            padding: const EdgeInsets.only(bottom: 8),
                            child: ClassicEntry(
                              comp: c,
                              p: p,
                              onOpen: () => widget.onOpenDrawer(c.id),
                              onEdit: () => widget.onEdit(c),
                            ),
                          );
                        }
                        return Material(
                          key: ValueKey(c.id),
                          color: p.card,
                          child: InkWell(
                            onTap: () => widget.onOpenDrawer(c.id),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(
                                    width: 4,
                                    color: p.barColor(c),
                                  ),
                                  bottom: BorderSide(color: p.hairline),
                                ),
                              ),
                              child: _tableRow(c, scale),
                            ),
                          ),
                        );
                      },
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 24)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _tableRow(Competition? c, double scale) {
    final ms = c == null
        ? ''
        : c.milestones.isEmpty
        ? c.organizer
        : c.milestones.map((m) => m.name).join(' · ');
    Widget title(String s) => Text(
      s,
      style: TextStyle(
        color: p.muted,
        fontWeight: FontWeight.w600,
        fontSize: 12,
      ),
    );
    Widget cell(double w, Widget child) => SizedBox(
      width: w * scale,
      child: Padding(
        padding: const EdgeInsets.only(right: 10),
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 10, 11),
      child: Row(
        children: [
          Expanded(
            child: c == null
                ? title('名称')
                : Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: c.name,
                          child: Text(
                            c.name,
                            style: TextStyle(
                              color: p.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              height: 1.5,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (ms.isNotEmpty)
                          Tooltip(
                            message: ms,
                            child: Text(
                              ms,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.5,
                                color: p.muted,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
          cell(
            110,
            c == null ? title('类别') : LCatChip(p: p, category: c.category),
          ),
          cell(
            104,
            c == null
                ? title('官方截止')
                : Text(
                    classicDate(c.deadline),
                    style: lMono(13, color: lDeadlineColor(c.countdown(), p)),
                  ),
          ),
          cell(144, c == null ? title('倒计时') : LCountdownBadge(p: p, comp: c)),
          cell(
            98,
            c == null ? title('状态') : LStatusBadge(p: p, status: c.status()),
          ),
          cell(
            126,
            c == null
                ? title('操作')
                : Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      LButton(
                        label: '详情',
                        dense: true,
                        onPressed: () => widget.onOpenDrawer(c.id),
                      ),
                      LButton(
                        label: '编辑',
                        dense: true,
                        onPressed: () => widget.onEdit(c),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
