/// SQLite 成对版本快照、事务日志与旧版 JSON 交换文件。
///
/// 设计对齐旧版 storage.py：
/// - 原子写：先写 .tmp 再 rename，断电不损坏主文件；
/// - 每次保存前自动备份（各保留 20 份），启动时自检，主文件损坏则回滚最近可用备份；
/// - 坏记录跳过不拖垮整库，跳过原因进入加载报告；
/// - Dart 单线程事件循环内用 Future 链实现单写者语义，所有写操作串行。
library;

import 'dart:async';

import 'package:crypto/crypto.dart';

import 'ledger.dart';

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'previews.dart';
import '../domain/import_parsers.dart';
import '../domain/models.dart';
import '../domain/rules.dart';

/// 启动加载报告（UI 在「设置 → 关于」展示）。
class LoadReport {
  bool mainRecovered = false;
  bool awardsRecovered = false;
  int skippedComps = 0;
  int skippedAwards = 0;
  final List<String> notes = [];

  Map<String, dynamic> toDisplay() => {
    '比赛库自备份恢复': mainRecovered,
    '获奖库自备份恢复': awardsRecovered,
    '跳过的坏比赛记录': skippedComps,
    '跳过的坏获奖记录': skippedAwards,
    '备注': notes,
  };
}

/// 主文件读取结果。
class _RawRead {
  const _RawRead(this.content, {this.readError = false});
  final String? content; // 不存在 → null；存在 → 文本
  final bool readError; // 存在但读取失败
}

/// 恢复尝试结果。[preserveFailed] 为 true 表示连损坏原文件都无法复制保全，
/// 此时调用方必须中止（对齐 0.5.0「无法保全就停止启动」的修复，
/// 绝不在未保全的情况下用备份/空数据覆盖原文件）。
class _RecoveryResult {
  const _RecoveryResult(this.value, {this.preserveFailed = false});
  final String? value;
  final bool preserveFailed;
}

/// 导入阶段（供 UI 显示真实进度，不伪造百分比）。
enum ImportStage { parse, certs, records, verify, done }

/// 单写者互斥：串行执行异步写任务。
class WriteMutex {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

class WcRepository {
  WcRepository(this.dataDir);

  final String dataDir;
  bool updatePending = false;
  Future<void> prepareForUpdate() => _mutex.run(() async {
    updatePending = true;
  });
  static final _queues = <String, WriteMutex>{};
  WriteMutex get _mutex =>
      _queues.putIfAbsent(p.canonicalize(dataDir), WriteMutex.new);
  String get _db => p.join(dataDir, 'workcalendar.sqlite');
  String get _journal => p.join(dataDir, '.pending-transaction');
  late List<String?> _baseline;
  List<Map<String, String>> _deleted = [];
  List<Map<String, String>> get deleted =>
      _deleted.map((e) => Map<String, String>.from(e)).toList();
  Future<void> _readDeleted() async {
    final raw = _baseline.first;
    if (raw == null) return;
    final doc = jsonDecode(raw);
    if (doc is Map && doc['removed'] is List) {
      _deleted = [
        for (final x in doc['removed']) Map<String, String>.from(x as Map),
      ];
    }
  }

  Future<int> acceptDeletions(List<Map<String, String>> entries) =>
      withFiles(() async {
        final comps = {..._comps}, awards = {..._awards};
        int count = 0;
        for (final entry in entries) {
          if (!{'competition', 'award'}.contains(entry['kind'])) {
            throw const FormatException('未知删除类型');
          }
          final isComp = entry['kind'] == 'competition';
          final id = entry['id'];
          final item = isComp
              ? comps[id]?.toLegacyJson()
              : awards[id]?.toLegacyJson();
          if (item == null) continue;
          if (item['name'] != entry['name'] ||
              item['updated_at'] != entry['previous']) {
            throw StateError('本地记录已变化，请人工核对');
          }
          if (isComp) {
            comps.remove(id);
          } else {
            awards.remove(id);
          }
          count++;
        }
        if (count > 0) await _commit(comps, awards);
        return count;
      });
  Future<File> diagnostics() => withFiles(() async {
    final dir = Directory(p.join(dataDir, 'logs'));
    await dir.create(recursive: true);
    final f = File(p.join(dir.path, 'report.json'));
    await f.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'version': '1.0.0-alpha.11+37',
        'os': Platform.operatingSystem,
        'at': nowIso(),
        'competitions': compCount,
        'awards': awardCount,
        'skipped': loadReport.skippedComps + loadReport.skippedAwards,
        'recovered': loadReport.mainRecovered || loadReport.awardsRecovered,
        'notes_count': loadReport.notes.length,
        'references': _awards.values
            .expand((a) => a.certificateFiles)
            .toSet()
            .length,
      }),
      flush: true,
    );
    return f;
  });

  List<String?> _disk() => [
    for (final path in [compsPath, awardsPath])
      File(path).existsSync() ? File(path).readAsStringSync() : null,
  ];
  Future<T> _lock<T>(Future<T> Function() body) => _mutex.run(() async {
    final f = await File(p.join(dataDir, '.write.lock'))
        .open(mode: FileMode.append);
    try {
      await f.lock(FileLock.exclusive);
      return await body();
    } finally {
      await f.close();
    }
  });
  void _check() {
    if (updatePending) throw StateError('正在安装更新，暂停写入');
    _guardExistingRecords(compsPath, 'competitions');
    _guardExistingRecords(awardsPath, 'awards');
    final disk = _disk();
    if (File(_journal).existsSync() ||
        disk[0] != _baseline[0] ||
        disk[1] != _baseline[1]) {
      throw StateError('其他窗口已修改数据，请重启并核对后再保存');
    }
  }

  Future<T> withFiles<T>(Future<T> Function() body) => _lock(() async {
    _check();
    return body();
  });
  Future<void> _repairInterrupted() async {
    final pending = File(_journal);
    if (!pending.existsSync()) return;
    final current = await ledger(_db);
    if (current == null) throw StateError('未完成的事务缺少 SQLite 快照，已停止写入');
    await _atomicWrite(compsPath, current[0]);
    await _atomicWrite(awardsPath, current[1]);
    await pending.delete();
  }

  Future<void> _commit(
    Map<String, Competition> comps,
    Map<String, Award> awards,
  ) async {
    _check();
    final stamp = nowIso();
    List<Map<String, dynamic>> checked(Iterable<dynamic> rows, bool comp) {
      final out = <Map<String, dynamic>>[];
      for (final row in rows) {
        final raw = row.toLegacyJson() as Map<String, dynamic>;
        if (comp) {
          Competition.fromLegacyJson(raw);
        } else {
          Award.fromLegacyJson(raw);
        }
        out.add(raw);
      }
      return out;
    }

    final removed = [
      for (final x in _deleted)
        if (!(x['kind'] == 'competition'
            ? comps.containsKey(x['id'])
            : awards.containsKey(x['id'])))
          x,
      for (final c in _comps.values)
        if (!comps.containsKey(c.id))
          {
            'kind': 'competition',
            'id': c.id,
            'name': c.name,
            'previous': c.updatedAt,
            'at': stamp,
          },
      for (final a in _awards.values)
        if (!awards.containsKey(a.id))
          {
            'kind': 'award',
            'id': a.id,
            'name': a.name,
            'previous': a.updatedAt,
            'at': stamp,
          },
    ].reversed.take(2000).toList().reversed.toList();
    String doc(String key, Object rows) => const JsonEncoder.withIndent('  ')
        .convert({
          'schema_version': 1,
          'updated_at': stamp,
          if (key == 'competitions') 'removed': removed,
          key: rows,
        });
    final next = [
      doc('competitions', checked(comps.values, true)),
      doc('awards', checked(awards.values, false)),
    ];
    final before = [
      _baseline[0] ?? doc('competitions', []),
      _baseline[1] ?? doc('awards', []),
    ];
    final old = await ledger(_db);
    if (old == null || old[0] != before[0] || old[1] != before[1]) {
      await ledger(_db, before);
    }
    final pending = File(_journal);
    for (final path in [compsPath, awardsPath]) {
      if (await Directory('$path.tmp').exists()) {
        throw FileSystemException('临时文件路径被占用', path);
      }
    }
    await pending.writeAsString(stamp, flush: true);
    try {
      await _atomicWrite(compsPath, next[0]);
      await _atomicWrite(awardsPath, next[1]);
      await ledger(_db, next);
    } catch (_) {
      await _repairInterrupted();
      _baseline = _disk();
      rethrow;
    }
    _baseline = next;
    _deleted = removed;
    _comps
      ..clear()
      ..addAll(comps);
    _awards
      ..clear()
      ..addAll(awards);
    _compKeyToId
      ..clear()
      ..addEntries(comps.values.map((c) => MapEntry(compKey(c), c.id)));
    try {
      await pending.delete();
      await _snapshotBackup('competitions', next[0]);
      await _snapshotBackup('awards', next[1]);
    } on FileSystemException catch (e) {
      loadReport.notes.add('事务已提交，快照清理失败 $e');
    }
  }

  final Map<String, Competition> _comps = {};
  final Map<String, Award> _awards = {};
  final Map<String, String> _compKeyToId = {}; // dedupKey → id
  LoadReport loadReport = LoadReport();

  String get compsPath => p.join(dataDir, 'competitions.json');
  String get awardsPath => p.join(dataDir, 'awards.json');
  String get backupDir => p.join(dataDir, 'backups');
  String get certificatesDir => p.join(dataDir, 'certificates');
  String get exportsDir => p.join(dataDir, 'exports');

  /// 凭证存储便捷入口。
  CertificateStore get certs => CertificateStore(certificatesDir, owner: this);

  static const int backupKeep = 20;

  // -------------------------------------------------------------------------
  // 打开与自愈
  // -------------------------------------------------------------------------

  static Future<WcRepository> open(String dir) async {
    final repo = WcRepository(dir);
    for (final d in [
      dir,
      repo.backupDir,
      repo.certificatesDir,
      repo.exportsDir,
    ]) {
      await Directory(d).create(recursive: true);
    }
    await repo._lock(() async {
      await repo._repairInterrupted();
      await repo._loadAll();
      repo._baseline = repo._disk();
      await repo._readDeleted();
    });
    return repo;
  }

  Future<void> _loadAll() async {
    loadReport = LoadReport();
    // ---- 比赛（必需：不可恢复即中止启动，绝不以空库覆盖） ----
    final compsRead = _readMain(compsPath);
    var comps = compsRead.readError ? null : _tryParseComps(compsRead.content);
    if (compsRead.content == null ||
        comps == null ||
        (_lastParseSkips > 0 && comps.isEmpty)) {
      final rec = await _restoreFromBackup(compsPath, _validateCompsText);
      if (rec.preserveFailed) {
        throw FileSystemException(
          'competitions.json 损坏且无法保全现场（文件可能被占用），已停止启动以保护数据；'
          '请关闭占用程序后重试',
          compsPath,
        );
      }
      if (rec.value != null) {
        comps = _tryParseComps(rec.value);
        loadReport.mainRecovered = true;
        loadReport.notes.add(
          'competitions.json 曾损坏，已从最近备份恢复，损坏原文件保留为 .corrupt',
        );
      }
    }
    if (comps == null) {
      if (compsRead.content != null || compsRead.readError) {
        throw FileSystemException(
          'competitions.json 已损坏且无可用备份，原文件已保留（.corrupt），未清空数据；'
          '请从导出备份恢复后再启动',
          compsPath,
        );
      }
      comps = [];
    }
    for (final c in comps) {
      _comps[c.id] = c;
      _compKeyToId[compKey(c)] = c.id;
    }
    loadReport.skippedComps = _lastParseSkips;

    // ---- 获奖（可降级：以空库继续，但必须保全现场并显著提示） ----
    final awardsRead = _readMain(awardsPath);
    var awards = awardsRead.readError
        ? null
        : _tryParseAwards(awardsRead.content);
    if (awardsRead.content == null ||
        awards == null ||
        (_lastParseSkips > 0 && awards.isEmpty)) {
      final rec = await _restoreFromBackup(awardsPath, _validateAwardsText);
      if (rec.preserveFailed) {
        throw FileSystemException(
          'awards.json 损坏且无法保全现场（文件可能被占用），已停止启动以保护数据',
          awardsPath,
        );
      }
      if (rec.value != null) {
        awards = _tryParseAwards(rec.value);
        loadReport.awardsRecovered = true;
        loadReport.notes.add('awards.json 曾损坏，已从最近备份恢复，损坏原文件保留为 .corrupt');
      } else if (awardsRead.content != null || awardsRead.readError) {
        loadReport.notes.add(
          '⚠ awards.json 损坏且无可用备份，损坏文件已保留为 .corrupt；获奖库暂以空数据启动，'
          '请先检查 .corrupt 文件或恢复导出备份，再进行增删操作',
        );
      }
    }
    _awards
      ..clear()
      ..addEntries([
        for (final a in awards ?? const <Award>[]) MapEntry(a.id, a),
      ]);
    loadReport.skippedAwards = _lastParseSkips;
  }

  /// 读取结果：严格区分「文件不存在」（可安全以空库起步）与
  /// 「存在但读不出来」（必须走保全-恢复流程，对齐 0.5.0
  /// 「读取失败即停止写入以保护数据」的修复，不得静默当空库）。
  _RawRead _readMain(String path) {
    final f = File(path);
    var exists = true;
    try {
      exists = f.existsSync();
    } on FileSystemException {
      exists = true; // 状态未知按存在处理，走保护路径
    }
    if (!exists) return const _RawRead(null);
    try {
      return _RawRead(f.readAsStringSync());
    } on FileSystemException {
      return const _RawRead(null, readError: true);
    }
  }

  /// 备份文件读取（失败跳过该备份即可，不参与主文件保护语义）。
  String? _readOrNull(String path) {
    try {
      return File(path).readAsStringSync();
    } on FileSystemException {
      return null;
    }
  }

  int _lastParseSkips = 0;

  List<Competition>? _tryParseComps(String? raw) {
    _lastParseSkips = 0;
    if (raw == null) return [];
    Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return null; // 视为文件级损坏 → 走恢复
    }
    final list = _recordsListOf(data, 'competitions');
    if (list == null) return null;
    final seen = <String>{};
    final out = <Competition>[];
    for (final item in list) {
      if (item is! Map<String, dynamic>) {
        _lastParseSkips++;
        continue;
      }
      try {
        final row = Competition.fromLegacyJson(item);
        if (!seen.add(row.id)) {
          _lastParseSkips++;
          continue;
        }
        out.add(row);
      } catch (_) {
        _lastParseSkips++;
      }
    }
    return out;
  }

  List<Award>? _tryParseAwards(String? raw) {
    _lastParseSkips = 0;
    if (raw == null) return [];
    Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    final list = _recordsListOf(data, 'awards');
    if (list == null) return null;
    final seen = <String>{};
    final out = <Award>[];
    for (final item in list) {
      if (item is! Map<String, dynamic>) {
        _lastParseSkips++;
        continue;
      }
      try {
        final row = Award.fromLegacyJson(item);
        if (!seen.add(row.id)) {
          _lastParseSkips++;
          continue;
        }
        out.add(row);
      } catch (_) {
        _lastParseSkips++;
      }
    }
    return out;
  }

  List<dynamic>? _recordsListOf(Object? data, String field) {
    if (data is Map<String, dynamic>) {
      final v = data[field];
      return v is List ? v : null;
    }
    if (data is List) return data;
    return null;
  }

  String? _validateCompsText(String raw) =>
      jsonOkShape(raw, 'competitions') ? raw : null;
  String? _validateAwardsText(String raw) =>
      jsonOkShape(raw, 'awards') ? raw : null;

  bool jsonOkShape(String raw, String field) {
    Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      return false;
    }
    final list = _recordsListOf(data, field);
    if (list == null) return false;
    final ids = <String>{};
    try {
      for (final item in list) {
        if (item is! Map<String, dynamic>) return false;
        final id = field == 'competitions'
            ? Competition.fromLegacyJson(item).id
            : Award.fromLegacyJson(item).id;
        if (!ids.add(id)) return false;
      }
    } catch (_) {
      return false;
    }
    return true;
  }

  /// 从备份目录按文件名倒序（时间戳命名）找最近可解析备份，恢复主文件。
  /// 恢复前先把损坏原文件复制为 .corrupt 保全；无法保全时返回
  /// preserveFailed=true，由调用方中止（绝不未保全就覆盖）。
  Future<_RecoveryResult> _restoreFromBackup(
    String mainPath,
    String? Function(String) validate,
  ) async {
    final f = File(mainPath);
    if (await f.exists()) {
      try {
        await f.copy(
          File('$mainPath.corrupt').existsSync()
              ? '$mainPath.${DateTime.now().microsecondsSinceEpoch}.corrupt'
              : '$mainPath.corrupt',
        );
      } on FileSystemException {
        return const _RecoveryResult(null, preserveFailed: true);
      }
    }
    if (File(_db).existsSync()) {
      final pair = await ledger(_db);
      final sql = pair?[mainPath == compsPath ? 0 : 1];
      if (sql != null && validate(sql) != null) {
        await _atomicWrite(mainPath, sql);
        return _RecoveryResult(sql);
      }
    }
    final dir = Directory(backupDir);
    if (!await dir.exists()) return const _RecoveryResult(null);
    final prefix = p.basename(mainPath).replaceAll('.json', '_');
    final files =
        (await dir.list().toList())
            .whereType<File>()
            .where(
              (f) =>
                  p.basename(f.path).startsWith(prefix) &&
                  p.basename(f.path).endsWith('.json'),
            )
            .toList()
          ..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    for (final f in files) {
      final text = _readOrNull(f.path);
      if (text == null) continue;
      if (validate(text) != null) {
        await _atomicWrite(mainPath, text);
        return _RecoveryResult(text);
      }
    }
    return const _RecoveryResult(null);
  }

  // -------------------------------------------------------------------------
  // 读
  // -------------------------------------------------------------------------

  /// 全部比赛（按截止日排序）——完整取数，不受界面筛选/过期隐藏影响。
  List<Competition> allComps() {
    final list = _comps.values.map((v) => v.copyWith()).toList()
      ..sort((a, b) {
        final c = a.deadline.compareTo(b.deadline);
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    return list;
  }

  /// 全部获奖（按日期倒序，无日期排最后）。
  List<Award> allAwards() {
    final list = _awards.values.map((v) => v.copyWith()).toList()
      ..sort((a, b) {
        final da = a.awardDate, db = b.awardDate;
        if (da == null && db == null) return a.name.compareTo(b.name);
        if (da == null) return 1;
        if (db == null) return -1;
        final c = db.compareTo(da);
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    return list;
  }

  Competition? getComp(String id) => _comps[id]?.copyWith();
  Award? getAward(String id) => _awards[id]?.copyWith();
  int get compCount => _comps.length;
  int get awardCount => _awards.length;

  String compKey(Competition c) => dedupKey(c.name, c.deadline);

  // -------------------------------------------------------------------------
  // 写（全部经单写者互斥；保存顺序：先主文件后备份）
  // -------------------------------------------------------------------------

  Future<void> upsertComp(Competition comp) => upsertComps([comp]);

  Future<void> upsertComps(List<Competition> comps) => withFiles(() async {
    final next = {..._comps};
    for (final original in comps) {
      if (original.id.trim().isEmpty) throw ValidationError('比赛 ID 不能为空');
      final c = original.copyWith(updatedAt: nowIso());
      if (c.createdAt.isEmpty) c.createdAt = c.updatedAt;
      if (!validSources.contains(c.source)) c.source = 'manual';
      if (next[c.id] != null &&
          next[c.id]!.updatedAt != original.updatedAt &&
          original.updatedAt.isNotEmpty) {
        throw StateError('比赛已被修改，请重新打开');
      }
      next[c.id] = c;
    }
    await _commit(next, {..._awards});
  });
  Future<bool> deleteComp(String id) => withFiles(() async {
    if (!_comps.containsKey(id)) return false;
    await _commit({..._comps}..remove(id), {..._awards});
    return true;
  });
  Future<void> upsertAward(Award award) => upsertAwards([award]);
  Future<void> upsertAwards(List<Award> awards) => withFiles(() async {
    final next = {..._awards};
    for (final original in awards) {
      if (original.id.trim().isEmpty) throw ValidationError('获奖 ID 不能为空');
      if (original.updatedAt.isNotEmpty &&
          next[original.id]?.updatedAt != original.updatedAt &&
          next.containsKey(original.id)) {
        throw StateError('获奖已被修改，请重新打开');
      }
      final a = original.copyWith(updatedAt: nowIso());
      if (a.createdAt.isEmpty) a.createdAt = a.updatedAt;
      if (!validSources.contains(a.source)) a.source = 'manual';
      for (final name in a.certificateFiles) {
        certs.path(name);
      }
      next[a.id] = a;
    }
    await _commit({..._comps}, next);
    for (final a in awards) {
      for (final name in a.certificateFiles) {
        unawaited(ensureCertificatePreview(certs.path(name)));
      }
    }
  });
  Future<bool> deleteAward(String id) => withFiles(() async {
    if (!_awards.containsKey(id)) return false;
    await _commit({..._comps}, {..._awards}..remove(id));
    return true;
  });

  void _guardExistingRecords(String path, String field) {
    if (updatePending) throw StateError('正在安装更新，暂不可写入数据');
    final file = File(path);
    if (!file.existsSync()) return;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      final list = _recordsListOf(raw, field);
      if (list == null) throw const FormatException('记录列表格式错误');
      final ids = <String>{};
      for (final item in list) {
        final record = item as Map<String, dynamic>;
        final id = field == 'competitions'
            ? Competition.fromLegacyJson(record).id
            : Award.fromLegacyJson(record).id;
        if (!ids.add(id)) throw FormatException('重复 ID: $id');
      }
    } catch (e) {
      throw FileSystemException('原数据含无法加载的记录，已阻止覆盖，请先修复：$e', path);
    }
  }

  Future<void> _atomicWrite(String path, String content) async {
    final tmp = '$path.tmp';
    final f = File(tmp);
    await f.writeAsString(content, encoding: utf8, flush: true);
    await f.rename(path);
  }

  Future<void> _snapshotBackup(String field, String content) async {
    final ts = DateTime.now();
    final name =
        '${field}_'
        '${ts.year}${_p2(ts.month)}${_p2(ts.day)}_${_p2(ts.hour)}${_p2(ts.minute)}${_p2(ts.second)}'
        '_${ts.millisecondsSinceEpoch % 100000}.json';
    try {
      await File(p.join(backupDir, name))
          .writeAsString(content, encoding: utf8);
    } on FileSystemException {
      loadReport.notes.add('写入备份失败 $name');
      return;
    }
    await _rotateBackups(field);
  }

  Future<void> _rotateBackups(String field) async {
    final dir = Directory(backupDir);
    if (!await dir.exists()) return;
    final files =
        (await dir.list().toList())
            .whereType<File>()
            .where(
              (f) =>
                  p.basename(f.path).startsWith('${field}_') &&
                  p.basename(f.path).endsWith('.json'),
            )
            .toList()
          ..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    for (final f in files.skip(backupKeep)) {
      try {
        await f.delete();
      } on FileSystemException {
        break;
      }
    }
  }

  /// 立即备份（设置页手动触发）。
  Future<void> backupNow() =>
      withFiles(() => _commit({..._comps}, {..._awards}));
  String _p2(int n) => n.toString().padLeft(2, '0');
}

// -----------------------------------------------------------------------------
// 凭证（证书）文件存储
// -----------------------------------------------------------------------------

final RegExp _unsafeChars = RegExp(r'[^0-9A-Za-z_.\-\u4e00-\u9fff]');

class CertificateStore {
  CertificateStore(this.dir, {this.owner});
  final WcRepository? owner;
  final String dir;

  /// 保存凭证字节，返回安全化后的文件名（路径穿越天然免疫：只取安全字符、
  /// 落盘固定在证书目录内；重名不再像旧版那样静默覆盖，而是追加序号）。
  Future<String> save(String originalName, List<int> bytes) =>
      owner?.withFiles(() => _save(originalName, bytes)) ??
      _save(originalName, bytes);
  Future<String> _save(String originalName, List<int> bytes) async {
    await Directory(dir).create(recursive: true);
    final base = p.basename(originalName).replaceAll(_unsafeChars, '_');
    var safe = base.isEmpty || base == '.' || base == '..' ? 'cert' : base;
    var i = 1;
    while (await File(p.join(dir, safe)).exists()) {
      final ext = p.extension(base);
      final stem = ext.isEmpty
          ? base
          : base.substring(0, base.length - ext.length);
      safe = '${stem}_${i++}$ext';
    }
    final f = File(p.join(dir, safe));
    await f.writeAsBytes(bytes, flush: true);
    await ensureCertificatePreview(f.path);
    return safe;
  }

  Future<List<String>> list() async {
    final d = Directory(dir);
    if (!await d.exists()) return [];
    final out = <String>[];
    await for (final e in d.list()) {
      if (e is File) out.add(p.basename(e.path));
    }
    out.sort();
    return out;
  }

  String path(String name) {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        RegExp(r'[\\/:\x00]').hasMatch(name)) {
      throw FormatException('无效凭证路径');
    }
    return p.join(dir, name);
  }

  Future<bool> exists(String name) async => File(path(name)).exists();

  Future<List<int>> read(String name) => File(path(name)).readAsBytes();

  Future<void> delete(String name) async {
    if (owner != null) throw StateError("请移除关联后通过独立的归档流程处理原件");
    final f = File(path(name));
    if (await f.exists()) await f.delete();
  }
}

// -----------------------------------------------------------------------------
// 导入应用（对齐 importer.import_records：按 id/去重键匹配、字段级合并）
// -----------------------------------------------------------------------------

class ImportRecordReport {
  int added = 0;
  int updated = 0;
  int skipped = 0;
  int certsImported = 0;
  final List<Map<String, String>> errors = []; // {name, reason}
  final List<String> warnings = [];

  String summary() =>
      '新增 $added · 更新 $updated · 跳过 $skipped · 凭证 $certsImported';
}

extension RepoImport on WcRepository {
  String reviewBaseline() => jsonEncode([_baseline, _deleted]);

  /// 应用解析好的记录（比赛或获奖），返回报告。证书字节先落证书库。

  Future<ImportRecordReport> applyImport({
    List<RawRecord> compRecords = const [],
    List<RawRecord> awardRecords = const [],
    Map<String, List<int>> certificates = const {},
    Map<String, File> files = const {},
    bool updateExisting = true,
    bool sync = false,
    bool preview = false,
    bool generatePreviews = true,
    String? reviewedSnapshot,
    void Function(ImportStage, int, int)? onProgress,
  }) => withFiles(() async {
    if (reviewedSnapshot != null && reviewedSnapshot != reviewBaseline()) {
      throw StateError('核对期间本地数据发生变化，请重新预览或拉取');
    }
    final report = ImportRecordReport();
    final comps = {..._comps}, awards = {..._awards};
    final keys = {..._compKeyToId};
    final touched = <String>{}, newIds = <String>{};
    void progress(ImportStage stage, int n, int count) {
      try {
        onProgress?.call(stage, n, count);
      } catch (_) {}
    }

    void reject(RawRecord raw, Object e) {
      report.skipped++;
      report.errors.add({'name': '${raw['name'] ?? '未命名'}', 'reason': '$e'});
    }

    final ts = nowIso();
    progress(ImportStage.parse, 0, compRecords.length + awardRecords.length);
    for (final raw in compRecords) {
      try {
        var c = Competition.fromLegacyJson(raw);
        if (sync &&
            _deleted.any(
              (d) => d['kind'] == 'competition' && d['id'] == c.id,
            )) {
          report.skipped++;
          report.warnings.add('本地已删除，跳过 ${c.name}');
          continue;
        }
        final key = compKey(c);
        final id = sync && comps.containsKey(c.id) ? c.id : keys[key];
        if (id != null) {
          final existing = comps[id]!;
          if (!updateExisting) {
            report.skipped++;
            continue;
          }
          if (keys[key] != null && keys[key] != id) {
            throw StateError('名称和日期已被另一条比赛占用');
          }
          if (sync &&
              reviewedSnapshot == null &&
              _conflict(existing.toLegacyJson(), raw)) {
            throw StateError('本地修改较新或时间相同，保留本地，请核对后重试');
          }
          c = existing.mergedWith(raw);
          keys.removeWhere((_, v) => v == id);
          if (!newIds.contains(id)) report.updated++;
        } else {
          final base = c.id;
          int i = 1;
          while (comps.containsKey(c.id)) {
            c.id = '${base}_${i++}';
          }
          if (c.id != base) {
            report.warnings.add('比赛 ID 冲突，已为 ${c.name} 分配 ${c.id}');
          }
          report.added++;
          newIds.add(c.id);
        }
        if (c.createdAt.isEmpty) c.createdAt = ts;
        c.updatedAt =
            (sync || id == null) &&
                DateTime.tryParse('${raw['updated_at']}') != null
            ? '${raw['updated_at']}'
            : ts;
        comps[c.id] = c;
        keys[key] = c.id;
      } catch (e) {
        reject(raw, e);
      }
    }
    final incoming = <String, List<String>>{};
    for (final raw in awardRecords) {
      try {
        var a = Award.fromLegacyJson(raw);
        if (sync &&
            _deleted.any((d) => d['kind'] == 'award' && d['id'] == a.id)) {
          report.skipped++;
          report.warnings.add('本地已删除，跳过 ${a.name}');
          continue;
        }
        final old = awards[a.id];
        final add = List<String>.from(a.certificateFiles);
        if (add.any(
          (n) =>
              n.isEmpty ||
              n.contains('/') ||
              n.contains('\\') ||
              n.contains(':') ||
              n == '.' ||
              n == '..',
        )) {
          throw FormatException('凭证名称无效');
        }
        if (old != null) {
          if (!updateExisting) {
            report.skipped++;
            continue;
          }
          if (sync &&
              reviewedSnapshot == null &&
              _conflict(old.toLegacyJson(), raw)) {
            throw StateError('获奖存在更新冲突，保留本地');
          }
          final map = old.toLegacyJson();
          for (final e in raw.entries) {
            final v = e.value;
            if (v == null ||
                v == '' ||
                (v is List && v.isEmpty) ||
                (v is Map && v.isEmpty)) {
              continue;
            }
            map[e.key] = v;
          }
          map['id'] = old.id;
          map['created_at'] = old.createdAt;
          map['certificate_files'] = old.certificateFiles;
          a = Award.fromLegacyJson(map);
          if (!touched.contains(a.id)) report.updated++;
        } else {
          report.added++;
          a.certificateFiles = [];
        }
        if (a.createdAt.isEmpty) a.createdAt = ts;
        a.updatedAt =
            (sync || old == null) &&
                DateTime.tryParse('${raw['updated_at']}') != null
            ? '${raw['updated_at']}'
            : ts;
        (incoming[a.id] ??= []).addAll(add);
        awards[a.id] = a;
        touched.add(a.id);
      } catch (e) {
        reject(raw, e);
      }
    }
    if (report.errors.isNotEmpty) {
      report.added = 0;
      report.updated = 0;
      report.warnings.add('校验未通过，本批记录和附件均未写入');
      return report;
    }
    final refs = incoming.values.expand((v) => v).toSet();
    final staged = <String, String>{};
    final installed = <File>[];
    try {
      for (final name in refs) {
        final src = files[name];
        final bytes = certificates[name];
        if (src == null && bytes == null) {
          if (!await certs.exists(name)) {
            report.warnings.add('凭证仅有记录、无原件：$name');
          }
          continue;
        }
        if (preview) continue;
        progress(ImportStage.certs, staged.length + 1, refs.length);
        final sum = src == null
            ? sha256.convert(bytes!)
            : await sha256.bind(src.openRead()).first;
        String safe = p.basename(name).replaceAll(_unsafeChars, '_');
        if (safe.endsWith('.preview.jpg')) safe = 'original_$sum.jpg';
        var dest = File(certs.path(safe));
        if (await dest.exists() &&
            '${await sha256.bind(dest.openRead()).first}' != '$sum') {
          safe = '$sum${p.extension(safe)}';
          dest = File(certs.path(safe));
        }
        if (await dest.exists()) {
          if ('${await sha256.bind(dest.openRead()).first}' != '$sum') {
            throw StateError('凭证内容冲突');
          }
        } else {
          final tmp = File(
            '${dest.path}.part-${DateTime.now().microsecondsSinceEpoch}',
          );
          try {
            if (src != null) {
              await src.copy(tmp.path);
            } else {
              await tmp.writeAsBytes(bytes!, flush: true);
            }
            if ('${await sha256.bind(tmp.openRead()).first}' != '$sum') {
              throw StateError('复制期间文件改变');
            }
            await tmp.rename(dest.path);
            installed.add(dest);
            report.certsImported++;
          } finally {
            if (await tmp.exists()) await tmp.delete();
          }
        }
        staged[name] = safe;
      }
      for (final entry in incoming.entries) {
        final a = awards[entry.key]!;
        a.certificateFiles = {
          ...a.certificateFiles,
          ...entry.value.map((n) => staged[n] ?? n),
        }.toList();
      }
      if (!preview && report.added + report.updated > 0) {
        progress(ImportStage.records, 0, report.added + report.updated);
        await _commit(comps, awards);
      }
    } catch (_) {
      if (!File(_journal).existsSync()) {
        for (final f in installed) {
          if (await f.exists()) await f.delete();
        }
      }
      rethrow;
    }
    if (generatePreviews) {
      for (final f in installed) {
        unawaited(ensureCertificatePreview(f.path));
      }
    }
    progress(ImportStage.done, 1, 1);
    return report;
  });
  bool _conflict(RawRecord local, RawRecord remote) {
    final a = DateTime.tryParse('${local['updated_at']}'),
        b = DateTime.tryParse('${remote['updated_at']}');
    if (a == null || b == null || a.isBefore(b)) return false;
    return remote.entries.any(
      (e) =>
          !{'updated_at', 'created_at'}.contains(e.key) &&
          jsonEncode(local[e.key]) != jsonEncode(e.value),
    );
  }
}
