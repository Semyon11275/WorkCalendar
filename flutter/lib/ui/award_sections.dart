import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models.dart';
import '../domain/classification.dart';
import '../state/providers.dart';

const awardSectionSize = 20;

/// Preferences shared by classic and compact pages. Temporary search
/// decisions never change the user's normal browsing preferences.
class AwardFolds extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() {
    final settings = readAppSettings(ref.watch(repositoryProvider));
    final saved = settings['award_folds_v2'];
    if (saved is Map) {
      return {
        for (final e in saved.entries)
          if (e.value is bool) '${e.key}': e.value as bool,
      };
    }
    final old = settings['awards_open'];
    return {
      if (old is Map)
        for (final e in old.entries)
          if (e.value is bool)
            foldKey(AwardGrouping.competition, '${e.key}'): e.value as bool,
    };
  }

  Future<void> change(Map<String, bool> updates) async {
    state = {...state, ...updates};
    await writeAppSetting(
      ref.read(repositoryProvider),
      'award_folds_v2',
      state,
    );
  }
}

final awardFoldsProvider = NotifierProvider<AwardFolds, Map<String, bool>>(
  AwardFolds.new,
);
String foldKey(AwardGrouping grouping, String key, [int? start]) =>
    jsonEncode([grouping.name, key, start]);

class AwardSections {
  final Map<String, bool> _temporary = {};
  Object? _lastFilter;
  late AwardGrouping _grouping;
  late Map<String, bool> _current;
  late void Function(Map<String, bool>) _apply;

  void bind(WidgetRef ref, AwardFilter filter, VoidCallback refresh) {
    _grouping = ref.watch(awardGroupingProvider);
    final saved = ref.watch(awardFoldsProvider);
    final scope = (
      _grouping,
      filter.keyword.trim(),
      filter.level,
      filter.firstOnly,
    );
    if (scope != _lastFilter) {
      _lastFilter = scope;
      _temporary.clear();
    }
    _current = filter.hasFilter ? _temporary : saved;
    _apply = (values) {
      if (filter.hasFilter) {
        _temporary.addAll(values);
        refresh();
      } else {
        ref.read(awardFoldsProvider.notifier).change(values);
      }
    };
  }

  bool open(String key, int count) =>
      _current[foldKey(_grouping, key)] ??
      (identical(_current, _temporary) || count <= 1);
  void toggle(String key, bool wasOpen) =>
      _apply({foldKey(_grouping, key): !wasOpen});
  void setAll(Iterable<MapEntry<String, List<Award>>> groups, bool show) {
    _apply({
      for (final group in groups) foldKey(_grouping, group.key): show,
      if (show)
        for (final group in groups)
          if (group.value.length > awardSectionSize)
            for (int i = 0; i < group.value.length; i += awardSectionSize)
              foldKey(_grouping, group.key, i): true,
    });
  }

  Widget rows(
    String key,
    List<Award> items,
    Widget Function(Award) row, {
    Widget? header,
  }) {
    final large = items.length > awardSectionSize;
    final children = <Widget>[];
    if (large) {
      void changeAll(bool value) => _apply({
        for (int i = 0; i < items.length; i += awardSectionSize)
          foldKey(_grouping, key, i): value,
      });
      children.add(
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 6,
          children: [
            TextButton(
              onPressed: () => changeAll(false),
              child: const Text('收起各段'),
            ),
            TextButton(
              onPressed: () => changeAll(true),
              child: const Text('展开各段'),
            ),
          ],
        ),
      );
    }
    for (int i = 0; i < items.length; i += awardSectionSize) {
      final end = (i + awardSectionSize).clamp(0, items.length);
      final id = foldKey(_grouping, key, i);
      final expanded = !large || (_current[id] ?? (i == 0));
      if (large) {
        final dates =
            items
                .getRange(i, end)
                .map((a) => a.awardDate?.year)
                .whereType<int>()
                .toSet()
                .toList()
              ..sort();
        final years = dates.isEmpty
            ? ''
            : dates.length == 1
            ? ' · ${dates.first}年'
            : ' · ${dates.first}–${dates.last}年';
        children.add(
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey(id),
              onTap: () => _apply({id: !expanded}),
              child: Semantics(
                expanded: expanded,
                button: true,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 56),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        expanded ? Icons.expand_more : Icons.chevron_right,
                        size: 20,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '第 ${i + 1}–$end 条$years',
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      Text(
                        expanded ? '收起' : '展开',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      if (expanded) {
        if (header != null) children.add(header);
        children.addAll(items.getRange(i, end).map(row));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
