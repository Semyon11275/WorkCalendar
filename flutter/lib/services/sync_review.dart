import 'dart:convert';

import '../data/repository.dart';
import '../domain/models.dart';

/// A pull can update fields only after explicit selection. Never clear a value
/// or drop an attachment during a merge. Collections are selected as a unit.
class PullChange {
  PullChange(this.group, this.local, this.remote) {
    for (final entry in remote.entries) {
      final k = entry.key, v = entry.value;
      if ({'id', 'updated_at', 'created_at'}.contains(k) ||
          (k == 'status_override' && local[k] != null) ||
          v == null ||
          v == '' ||
          (v is List && v.isEmpty) ||
          (v is Map && v.isEmpty)) {
        continue;
      }
      if (k == 'certificate_files' &&
          (v as List).every((name) => (local[k] as List).contains(name))) {
        continue;
      }
      if (jsonEncode(local[k]) != jsonEncode(v)) fields.add(k);
    }
  }
  final String group;
  final Map<String, dynamic> local, remote;
  final fields = <String>[];
  final selected = <String>{};
  Map<String, dynamic> merged() {
    final row = {...local}..remove('updated_at');
    if (group == 'awards') row['certificate_files'] = <String>[];
    for (final k in fields.where(selected.contains)) {
      row[k] = remote[k];
    }
    return row;
  }
}

class PullReview {
  final changes = <PullChange>[];
  final additions = <String, List<Map<String, dynamic>>>{
    'competitions': [],
    'awards': [],
  };
  final Map<String, dynamic> source;
  final String baseline;
  PullReview(
    WcRepository repo,
    this.source, {
    Set<String> changedFiles = const {},
  }) : baseline = repo.reviewBaseline() {
    final keys = {for (final c in repo.allComps()) repo.compKey(c): c};
    final seen = <String>{};
    for (final group in additions.keys) {
      for (final data in source[group] as List) {
        final remote = Map<String, dynamic>.from(data as Map);
        final id = remote['id'] as String;
        final comp = group == 'competitions';
        if (repo.deleted.any(
          (d) => d['kind'] == (comp ? 'competition' : 'award') && d['id'] == id,
        )) {
          continue;
        }
        final local = comp
            ? (repo.getComp(id) ??
                      keys[repo.compKey(Competition.fromLegacyJson(remote))])
                  ?.toLegacyJson()
            : repo.getAward(id)?.toLegacyJson();
        if (!seen.add('$group:${local?['id'] ?? id}')) {
          throw const FormatException('同步清单重复');
        }
        if (local == null) {
          additions[group]!.add(remote);
          continue;
        }
        final change = PullChange(group, local, remote);
        if (!comp &&
            !change.fields.contains('certificate_files') &&
            (remote['certificate_files'] as List).any(changedFiles.contains)) {
          change.fields.add('certificate_files');
        }
        if (change.fields.isNotEmpty) changes.add(change);
      }
    }
  }
  Map<String, dynamic> materialize() {
    final rows = {
      for (final group in additions.keys)
        group: [
          ...additions[group]!,
          for (final c in changes)
            if (c.group == group && c.selected.isNotEmpty) c.merged(),
        ],
    };
    final refs = rows['awards']!
        .expand((row) => (row['certificate_files'] as List).cast<String>())
        .toSet();
    final files = [
      for (final f in source['certificates'] as List)
        if (refs.contains(f['name'])) f,
    ];
    if (files.length != refs.length ||
        files.map((f) => f['name']).toSet().length != refs.length) {
      throw const FormatException('附件清单缺失或重复');
    }
    return {...rows, 'certificates': files};
  }
}
