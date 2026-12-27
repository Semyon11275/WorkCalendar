/// 数据交换：旧版三种备份的解析导入 + 新版四类导出。
///
/// 导入源支持：
/// - 桌面完整备份 ZIP（competitions.json / awards.json / certificates/*）
/// - 新版完整备份 ZIP（manifest.json + 上述结构 + SHA-256）
/// - 安卓完整备份 JSON（kind=workcalendar_full_backup，证书为 base64）
/// - 散装 competitions.json / awards.json / 混合 JSON / Markdown 表格文本
/// - 旧版数据目录（直接读取其中两类 JSON 与 certificates/）
///
/// ZIP 安全：拒绝绝对路径与「..」穿越项、符号链接项，限制条目数与
/// 解压后总大小（防解压炸弹）；所有落盘仅限证书目录内的安全化文件名。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';

import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../domain/import_parsers.dart';
import '../domain/rules.dart';
import 'repository.dart';

class CertPayload {
  CertPayload(this.name, this.bytes);
  final String name;
  final List<int> bytes;
}

/// 从一个导入源解析出的内容（尚未写入仓库）。
class ImportBundle {
  final List<RawRecord> comps;
  final List<RawRecord> awards;
  final Map<String, List<int>> certificates;
  final Map<String, File> files;
  final Directory? temporary;
  final String description;
  Future<void> dispose() async {
    final d = temporary;
    if (d != null && await d.exists()) await d.delete(recursive: true);
  }

  final List<String> warnings;

  ImportBundle({
    required this.comps,
    required this.awards,
    required this.certificates,
    this.files = const {},
    this.temporary,
    required this.description,
    this.warnings = const [],
  });

  bool get isEmpty =>
      comps.isEmpty && awards.isEmpty && certificates.isEmpty && files.isEmpty;
}

class ExchangeException implements Exception {
  ExchangeException(this.message);
  final String message;

  @override
  String toString() => message;
}

const int _zipMaxEntries = 5000;
const int _zipMaxTotalUncompressed = 512 * 1024 * 1024; // 512 MB
const int _certMaxBytes = 100 * 1024 * 1024; // 单凭证 100 MB（导入上限）
// 安卓 JSON 备份单凭证上限：base64 放大约 1.37 倍且整包驻留内存，
// 0.5.0 曾因大文件整块编码崩溃（RangeError），超大文件改在桌面 ZIP 中备份。
const int _androidJsonCertMaxBytes = 64 * 1024 * 1024;

// -----------------------------------------------------------------------------
// 解析导入源
// -----------------------------------------------------------------------------

/// 按字节探测：ZIP（PK 头）→ 归档解析；否则按 UTF-8 JSON/Markdown 文本解析。
/// [includeCerts]=false 时解析记录但跳过凭证字节（记录先导入、附件稍后补齐——
/// 手机端改进计划 M0.7），bundle.certificates 为空、warnings 标明跳过的凭证数。
ImportBundle parseSourceBytes(
  List<int> bytes,
  String sourceName, {
  bool includeCerts = true,
}) {
  final bundle = _parseInner(bytes, sourceName);
  if (!includeCerts && bundle.certificates.isNotEmpty) {
    final skipped = bundle.certificates.length;
    return ImportBundle(
      comps: bundle.comps,
      awards: bundle.awards,
      certificates: const {},
      description: '${bundle.description}（已选择「不含凭证」，$skipped 个凭证文件未导入，稍后可再导）',
      warnings: [
        ...bundle.warnings,
        '记录已导入但 $skipped 个凭证文件未复制（选择为「记录先导入」），'
            '稍后请重新导入备份并勾选包含凭证',
      ],
    );
  }
  return bundle;
}

ImportBundle _parseInner(List<int> bytes, String sourceName) {
  if (bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
    return parseZip(bytes, sourceName);
  }
  final text = _decodeUtf8(bytes);
  return parseTextSource(text, sourceName);
}

ImportBundle parseTextSource(String text, String sourceName) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) throw ExchangeException('内容为空');
  Object? data;
  var isJson = false;
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    try {
      data = const JsonDecoder().convert(trimmed);
      isJson = true;
    } on FormatException {
      // 落 Markdown
    }
  }
  if (isJson && data is Map<String, dynamic>) {
    final kind = data['kind'];
    if (kind == 'workcalendar_full_backup' ||
        kind == 'workcalendar_v2_backup') {
      return _androidOrV2Backup(data, sourceName);
    }
    if (data.containsKey('competitions') || data.containsKey('awards')) {
      return _pairJson(data, sourceName);
    }
  }
  // 单条/数组/Markdown 表格 → 统一走 parseText 后按字段分流
  final records = parseText(trimmed);
  final comps = <RawRecord>[];
  final awards = <RawRecord>[];
  for (final r in records) {
    (looksLikeAward(r) ? awards : comps).add(r);
  }
  if (comps.isEmpty && awards.isEmpty) {
    throw ExchangeException('未发现有效记录');
  }
  return ImportBundle(
    comps: comps,
    awards: awards,
    certificates: const {},
    description: '文本导入（$sourceName）：比赛 ${comps.length} 条、获奖 ${awards.length} 条',
  );
}

ImportBundle _pairJson(Map<String, dynamic> data, String sourceName) {
  final comps = <RawRecord>[
    for (final r in (data['competitions'] as List? ?? const []))
      if (r is Map<String, dynamic>) r,
  ];
  final awards = <RawRecord>[
    for (final r in (data['awards'] as List? ?? const []))
      if (r is Map<String, dynamic>) r,
  ];
  final certs = <String, List<int>>{};
  final certField = data['certificates'];
  if (certField is Map<String, dynamic>) {
    certs.addAll(_decodeBase64Certs(certField));
  }
  return ImportBundle(
    comps: comps,
    awards: awards,
    certificates: certs,
    description:
        'JSON 数据（$sourceName）：比赛 ${comps.length} 条、获奖 ${awards.length} 条、凭证 ${certs.length} 个',
  );
}

/// 安卓完整备份：certificates 为 {文件名: base64}；新版 v2 备份亦复用本分支。
ImportBundle _androidOrV2Backup(Map<String, dynamic> data, String sourceName) {
  final comps = <RawRecord>[
    for (final r in (data['competitions'] as List? ?? const []))
      if (r is Map<String, dynamic>) r,
  ];
  final awards = <RawRecord>[
    for (final r in (data['awards'] as List? ?? const []))
      if (r is Map<String, dynamic>) r,
  ];
  var certs = <String, List<int>>{};
  final warnings = <String>[];
  final certField = data['certificates'];
  if (certField is Map<String, dynamic>) {
    certs = _decodeBase64Certs(certField);
  }
  if (certs.isEmpty && (data['note'] ?? '').toString().contains('空')) {
    warnings.add('备份注明证书可能为空：请确认电脑端是否另做了全量备份');
  }
  return ImportBundle(
    comps: comps,
    awards: awards,
    certificates: certs,
    description:
        '完整备份（$sourceName）：比赛 ${comps.length} 条、获奖 ${awards.length} 条、凭证 ${certs.length} 个',
    warnings: warnings,
  );
}

Map<String, List<int>> _decodeBase64Certs(Map<String, dynamic> field) {
  final out = <String, List<int>>{};
  field.forEach((name, b64) {
    if (b64 == null) return;
    try {
      final bytes = base64Decode('$b64');
      if (bytes.length > _certMaxBytes) {
        throw ExchangeException('凭证 $name 超过大小限制');
      }
      out[name] = bytes;
    } on FormatException {
      throw ExchangeException('凭证 $name 不是有效 base64，备份可能已损坏');
    }
  });
  return out;
}

// -----------------------------------------------------------------------------
// ZIP 解析（桌面备份 / 新版备份）
// -----------------------------------------------------------------------------

ImportBundle parseZip(List<int> bytes, String sourceName) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } on Exception {
    throw ExchangeException('ZIP 解析失败：文件可能已损坏');
  }
  if (archive.length > _zipMaxEntries) {
    throw ExchangeException('ZIP 条目数超过安全限制');
  }
  // 防解压炸弹与路径穿越：先全量校验再读取
  var total = 0;
  for (final entry in archive) {
    if (entry.isSymbolicLink) continue;
    final name = entry.name.replaceAll('\\', '/');
    if (name.startsWith('/') || name.contains('..')) {
      throw ExchangeException('ZIP 含不安全路径项 $name，已拒绝导入');
    }
    total += entry.size;
    if (total > _zipMaxTotalUncompressed) {
      throw ExchangeException('ZIP 解压后总大小超过安全限制（512MB）');
    }
  }
  // 识别布局：manifest.json → 新版 v2；否则旧版桌面布局
  final names = <String>{for (final e in archive) e.name.replaceAll('\\', '/')};
  final comps = <RawRecord>[];
  final awards = <RawRecord>[];
  final certs = <String, List<int>>{};
  final warnings = <String>[];
  var missingComps = false, missingAwards = false;

  String? entryText(String n) {
    for (final e in archive) {
      if (e.name.replaceAll('\\', '/') == n && e.isFile) {
        return utf8.decode(e.content as List<int>);
      }
    }
    return null;
  }

  if (names.contains('manifest.json')) {
    final manifestText = entryText('manifest.json');
    if (manifestText != null) {
      try {
        final m =
            const JsonDecoder().convert(manifestText) as Map<String, dynamic>;
        if (m['kind'] != 'workcalendar_v2_backup') {
          warnings.add('manifest 类型无法识别（${m['kind']}），仍按内容尝试导入');
        }
        // v2 备份含逐文件哈希：能对上就校验，对不上给警告（不硬拒，便于抢救）
        final files = m['files'];
        if (files is Map<String, dynamic>) {
          files.forEach((fname, expect) {
            final actual = _entryBytes(archive, fname);
            if (actual == null) throw ExchangeException('清单文件缺失 $fname');
            final got = crypto.sha256.convert(actual).toString();
            if ('$expect' != got) {
              warnings.add('$fname 哈希与清单不符（可能损坏），已按可读内容导入');
            }
          });
        }
      } on FormatException {
        warnings.add('manifest.json 无法解析，按旧版布局处理');
      }
    }
  }

  final compsText = entryText('competitions.json');
  if (compsText == null) {
    missingComps = true;
  } else {
    comps.addAll(_recordsFromTextJson(compsText, 'competitions'));
  }
  final awardsText = entryText('awards.json');
  if (awardsText == null) {
    missingAwards = true;
  } else {
    awards.addAll(_recordsFromTextJson(awardsText, 'awards'));
  }
  for (final e in archive) {
    if (!e.isFile) continue;
    final name = e.name.replaceAll('\\', '/');
    if (name.startsWith('certificates/')) {
      final base = name.substring('certificates/'.length);
      if (base.isEmpty || base.contains('/')) continue;
      final bytes2 = e.content as List<int>;
      if (bytes2.length > _certMaxBytes) {
        warnings.add('凭证 $base 超过大小限制，已跳过');
        continue;
      }
      certs[base] = bytes2;
    }
  }
  if (missingComps && missingAwards && certs.isEmpty) {
    throw ExchangeException(
      'ZIP 中未找到 competitions.json / awards.json / certificates/，不是可识别的备份',
    );
  }
  if (missingComps) warnings.add('ZIP 中缺少 competitions.json，比赛数据未导入');
  if (missingAwards) warnings.add('ZIP 中缺少 awards.json，获奖数据未导入');
  return ImportBundle(
    comps: comps,
    awards: awards,
    certificates: certs,
    description:
        '备份 ZIP（$sourceName）：比赛 ${comps.length} 条、获奖 ${awards.length} 条、凭证 ${certs.length} 个',
    warnings: warnings,
  );
}

List<int>? _entryBytes(Archive archive, String name) {
  for (final e in archive) {
    if (e.name.replaceAll('\\', '/') == name && e.isFile) {
      return e.content as List<int>;
    }
  }
  return null;
}

List<RawRecord> _recordsFromTextJson(String text, String field) {
  Object? data;
  try {
    data = const JsonDecoder().convert(text);
  } on FormatException {
    throw ExchangeException('$field 不是有效 JSON，备份可能已损坏');
  }
  final list = data is Map<String, dynamic> ? data[field] : data;
  if (list is! List) throw ExchangeException('$field 结构异常（应为数组）');
  if (list.any((r) => r is! Map<String, dynamic>)) {
    throw ExchangeException('记录格式错误，已停止导入');
  }
  return list.cast<Map<String, dynamic>>();
}

// -----------------------------------------------------------------------------
// 旧版数据目录直接读取（桌面目录 / Android 原地升级的 wc_data）
// -----------------------------------------------------------------------------

Future<ImportBundle> parseLegacyDirectory(String dirPath) async {
  final dir = Directory(dirPath);
  if (!await dir.exists()) throw ExchangeException('目录不存在：$dirPath');
  final compsFile = File('$dirPath${Platform.pathSeparator}competitions.json');
  final awardsFile = File('$dirPath${Platform.pathSeparator}awards.json');
  final comps = <RawRecord>[];
  final awards = <RawRecord>[];
  final certs = <String, File>{};
  final warnings = <String>[];
  if (await compsFile.exists()) {
    comps.addAll(
      _recordsFromTextJson(await compsFile.readAsString(), 'competitions'),
    );
  } else {
    warnings.add('目录中缺少 competitions.json');
  }
  if (await awardsFile.exists()) {
    awards.addAll(
      _recordsFromTextJson(await awardsFile.readAsString(), 'awards'),
    );
  } else {
    warnings.add('目录中缺少 awards.json');
  }
  final certDir = Directory('$dirPath${Platform.pathSeparator}certificates');
  if (await certDir.exists()) {
    await for (final e in certDir.list(followLinks: false)) {
      if (e is! File) continue;
      final st = await e.stat();
      if (st.size > 8 * 1024 * 1024 * 1024) {
        warnings.add('凭证 ${p.basename(e.path)} 超过大小限制，已跳过');
        continue;
      }
      try {
        if (!e.path.endsWith('.preview.jpg')) certs[p.basename(e.path)] = e;
      } on FileSystemException catch (err) {
        warnings.add(
          '读取凭证 ${p.basename(e.path)} 失败：${err.osError?.message ?? err.message}',
        );
      }
    }
  }
  if (comps.isEmpty && awards.isEmpty) {
    throw ExchangeException('目录中未找到旧版数据文件（competitions.json / awards.json）');
  }
  return ImportBundle(
    comps: comps,
    awards: awards,
    certificates: const {},
    files: certs,
    description:
        '旧版数据目录：比赛 ${comps.length} 条、获奖 ${awards.length} 条、凭证 ${certs.length} 个',
    warnings: warnings,
  );
}

String _decodeUtf8(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw ExchangeException('文件不是 UTF-8 文本，也不是 ZIP 备份');
  }
}

// -----------------------------------------------------------------------------
// 导出
// -----------------------------------------------------------------------------

class ExportResult {
  ExportResult(this.path, this.detail);
  final String path;
  final String detail;
}

/// 新版完整备份 ZIP：manifest.json（含逐文件 SHA-256）+ 两类 JSON + certificates/。

Future<ExportResult> exportV2Backup(WcRepository repo) =>
    _streamBackup(repo, true);
Future<ExportResult> exportLegacyDesktopZip(WcRepository repo) =>
    _streamBackup(repo, false);
Future<ExportResult> _streamBackup(
  WcRepository repo,
  bool v2,
) => repo.withFiles(() async {
  final names = repo.allAwards().expand((a) => a.certificateFiles).toSet();
  final docs = {
    'competitions.json': _compsJson(repo),
    'awards.json': _awardsJson(repo),
  };
  final paths = <String, String>{};
  int total = 0;
  for (final name in names) {
    if (!_validName(name) || !await repo.certs.exists(name)) {
      throw ExchangeException('缺少原件，未生成不完整备份：$name');
    }
    final f = File(repo.certs.path(name));
    total += await f.length();
    paths[name] = f.path;
  }
  final out = p.join(
    repo.exportsDir,
    '工作日历_${v2 ? 'v2' : '兼容'}_${DateTime.now().microsecondsSinceEpoch}.zip',
  );
  final stamp = nowIso();
  await Isolate.run(() => _encode(out, docs, paths, stamp, v2));
  return ExportResult(
    out,
    '比赛 ${repo.compCount} · 获奖 ${repo.awardCount} · 原件 ${names.length} · ${total ~/ 1048576} MiB',
  );
});
bool _validName(String n) =>
    n.isNotEmpty && n != '.' && n != '..' && !RegExp(r'[\\/:\x00]').hasMatch(n);
Future<void> _encode(
  String out,
  Map<String, String> docs,
  Map<String, String> paths,
  String stamp,
  bool v2,
) async {
  final part = File('$out.part');
  final encoder = ZipFileEncoder();
  final hashes = <String, String>{};
  try {
    encoder.create(part.path);
    try {
      for (final e in docs.entries) {
        final bytes = utf8.encode(e.value);
        hashes[e.key] = crypto.sha256.convert(bytes).toString();
        encoder.addArchiveFile(ArchiveFile.bytes(e.key, bytes));
      }
      for (final e in paths.entries) {
        final f = File(e.value);
        final key = 'certificates/${e.key}';
        hashes[key] = (await crypto.sha256.bind(f.openRead()).first).toString();
        final input = InputFileStream(f.path);
        try {
          encoder.addArchiveFile(
            ArchiveFile.stream(key, input)..compression = CompressionType.none,
          );
        } finally {
          await input.close();
        }
      }
      if (v2) {
        encoder.addArchiveFile(
          ArchiveFile.bytes(
            'manifest.json',
            utf8.encode(
              jsonEncode({
                'kind': 'workcalendar_v2_backup',
                'schema_version': 2,
                'app_version': '1.0.0-alpha.11',
                'exported_at': stamp,
                'files': hashes,
                'counts': {
                  'competitions': jsonDecode(
                    docs['competitions.json']!,
                  )['competitions'].length,
                  'awards': jsonDecode(docs['awards.json']!)['awards'].length,
                  'certificates': paths.length,
                },
              }),
            ),
          ),
        );
      }
    } finally {
      await encoder.close();
    }
    await part.rename(out);
  } finally {
    if (await part.exists()) await part.delete();
  }
}

Future<ImportBundle> loadBackup(String path, {bool recordsOnly = false}) async {
  final f = File(path);
  final first = await f
      .openRead(0, 2)
      .fold<List<int>>([], (a, b) => a..addAll(b));
  if (first.length != 2 || first.first != 80 || first.last != 75) {
    if (await f.length() > 128 * 1024 * 1024) {
      throw ExchangeException('文本备份过大，请使用 ZIP 或目录迁移');
    }
    return parseSourceBytes(
      await f.readAsBytes(),
      p.basename(path),
      includeCerts: !recordsOnly,
    );
  }
  final d = await Directory.systemTemp.createTemp('wc_restore_');
  try {
    return await Isolate.run(() => _decode(path, d, recordsOnly));
  } catch (_) {
    await d.delete(recursive: true);
    rethrow;
  }
}

Future<ImportBundle> _decode(String path, Directory d, bool recordsOnly) async {
  final input = InputFileStream(path);
  try {
    final archive = ZipDecoder().decodeStream(input);
    final seen = <String>{};
    var total = 0;
    final staged = <String, File>{};
    if (archive.length > 20000) throw ExchangeException('文件过多');
    for (final e in archive) {
      if (e.isSymbolicLink) throw ExchangeException('不能还原链接');
      if (!e.isFile) continue;
      final name = e.name.replaceAll('\\', '/');
      if (!seen.add(name.toLowerCase()) ||
          name.split('/').any((n) => !_validName(n))) {
        throw ExchangeException('备份路径重复或非法');
      }
      total += e.size;
      if (total > 16 * 1024 * 1024 * 1024 || e.size > 8 * 1024 * 1024 * 1024) {
        throw ExchangeException('备份超过 16 GiB 或单文件超过 8 GiB');
      }
      final cert =
          name.startsWith('certificates/') && name.split('/').length == 2;
      if (!cert &&
          !{'competitions.json', 'awards.json', 'manifest.json'}.contains(name)) {
        continue;
      }
      if (cert && recordsOnly) continue;
      if (!cert && e.size > 64 * 1024 * 1024) throw ExchangeException('记录文件过大');
      final f = File(p.join(d.path, staged.length.toString()));
      final output = OutputFileStream(f.path);
      try {
        e.writeContent(output);
      } finally {
        await output.close();
      }
      if (await f.length() != e.size) throw ExchangeException('内容长度不符 $name');
      staged[name] = f;
    }
    final mf = staged.remove('manifest.json');
    if (mf != null) {
      final manifest = jsonDecode(await mf.readAsString());
      if (manifest['kind'] != 'workcalendar_v2_backup' ||
          manifest['files'] is! Map) {
        throw ExchangeException('清单格式错误');
      }
      final expected = manifest['files'] as Map;
      for (final key in expected.keys) {
        if (recordsOnly && key.toString().startsWith('certificates/')) continue;
        if (!staged.containsKey(key)) throw ExchangeException('清单文件缺失 $key');
      }
      for (final e in staged.entries) {
        if (expected[e.key] !=
            (await crypto.sha256.bind(e.value.openRead()).first).toString()) {
          throw ExchangeException('校验未通过 ${e.key}，未写入');
        }
      }
    }
    final c = staged.remove('competitions.json'),
        a = staged.remove('awards.json');
    if (c == null && a == null) throw ExchangeException('未找到工作日历数据');
    final comps = c == null
        ? <RawRecord>[]
        : _recordsFromTextJson(await c.readAsString(), 'competitions');
    final awards = a == null
        ? <RawRecord>[]
        : _recordsFromTextJson(await a.readAsString(), 'awards');
    final files = {
      for (final e in staged.entries) p.posix.basename(e.key): e.value,
    };
    if (mf != null && !recordsOnly) {
      for (final raw in awards) {
        for (final n in raw['certificate_files'] as List? ?? []) {
          if (!files.containsKey(n)) throw ExchangeException('缺失引用凭证 $n');
        }
      }
    }
    return ImportBundle(
      comps: comps,
      awards: awards,
      certificates: const {},
      files: files,
      temporary: d,
      warnings: [
        if (recordsOnly) '仅导入记录，原件不会复制',
        if (mf == null) '旧版备份没有哈希清单，需核对原件',
      ],
      description:
          '比赛 ${comps.length} · 获奖 ${awards.length} · 原件 ${files.length}',
    );
  } finally {
    await input.close();
  }
}

Future<ExportResult> exportAndroidBackup(WcRepository repo) async {
  final certs = <String, String>{};

  for (final n in repo.allAwards().expand((a) => a.certificateFiles).toSet()) {
    if (await File(repo.certs.path(n)).length() > _androidJsonCertMaxBytes ||
        certs.values.fold<int>(0, (n, v) => n + v.length) > 32 * 1024 * 1024) {
      throw ExchangeException('附件超过文本备份容量，请用完整 ZIP');
    }
    final bytes = await repo.certs.read(n);
    if (bytes.length > _androidJsonCertMaxBytes) {
      throw ExchangeException('超过文本备份上限，请改用 ZIP');
    }
    certs[n] = base64Encode(bytes);
  }
  final payload = {
    'schema_version': 1,
    'exported_at': nowIso(),
    'kind': 'workcalendar_full_backup',
    'competitions': [for (final c in repo.allComps()) c.toLegacyJson()],
    'awards': [for (final a in repo.allAwards()) a.toLegacyJson()],
    'certificates': certs,
    'note': '证书文件若为空，请在电脑端做全量备份。',
  };
  final text = jsonEncode(payload);
  final path = await _writeExport(
    repo,
    '工作日历备份_${_stamp()}.json',
    utf8.encode(text),
  );
  final detail = '单文件 JSON，可导入本版或留存';
  return ExportResult(path, detail);
}

/// Markdown 表格导出（列与旧版别名一致）。
/// 含「|」或换行的单元格用全角竖线替换：旧版解析器不认识 \| 转义，
/// 直接拼接会错列；全角替换可保证导出被旧版/新版解析器无损读回。
Future<ExportResult> exportMarkdown(WcRepository repo) async {
  final buf = StringBuffer(
    '| 名称 | 截止 | 截止说明 | 类别 | 主办方 | 官网 | 要求 | 备注 |\n'
    '| --- | --- | --- | --- | --- | --- | --- | --- |\n',
  );
  for (final c in repo.allComps()) {
    String cell(String s) => s.replaceAll('|', '｜').replaceAll('\n', ' ');
    buf.writeln(
      '| ${cell(c.name)} | ${cell(dateIso(c.deadline) ?? '')} '
      '| ${cell(c.deadlineNote)} | ${cell(c.category)} '
      '| ${cell(c.organizer)} | ${cell(c.website)} | ${cell(c.requirements)} '
      '| ${cell(c.notes)} |',
    );
  }
  final path = await _writeExport(
    repo,
    '比赛表格_${_stamp()}.md',
    utf8.encode(buf.toString()),
  );
  return ExportResult(path, '共 ${repo.compCount} 行');
}

String _compsJson(WcRepository repo) =>
    const JsonEncoder.withIndent('  ').convert({
      'schema_version': 1,
      'updated_at': nowIso(),
      'competitions': [for (final c in repo.allComps()) c.toLegacyJson()],
    });
String _awardsJson(WcRepository repo) =>
    const JsonEncoder.withIndent('  ').convert({
      'schema_version': 1,
      'updated_at': nowIso(),
      'awards': [for (final a in repo.allAwards()) a.toLegacyJson()],
    });

Future<String> _writeExport(
  WcRepository repo,
  String name,
  List<int> bytes,
) async {
  await Directory(repo.exportsDir).create(recursive: true);
  final file = File('${repo.exportsDir}${Platform.pathSeparator}$name');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

String _stamp() {
  final n = DateTime.now();
  String p2(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${p2(n.month)}${p2(n.day)}_${p2(n.hour)}${p2(n.minute)}${p2(n.second)}';
}
