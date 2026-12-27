import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../data/previews.dart';
import 'agent_service.dart';
import 'sync_review.dart';

/// Explicitly enabled, approved-device-only LAN transfer. No remote CRUD/AI access.
class SyncService {
  SyncService(this.agent);
  final AgentService agent;
  HttpServer? server;
  String code = '';
  String pin = '';
  DateTime expiry = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, Map<String, dynamic>> pending = {};
  final Set<String> tokens = {};
  final Map<String, String> pairedDevices = {};

  void revoke(String token) {
    tokens.remove(token);
    pairedDevices.remove(token);
    pending.removeWhere((_, p) => p['token'] == token);
  }

  final Map<String, List<DateTime>> attempts = {};
  int get port => server?.port ?? 0;
  Future<void> start({
    bool loopbackOnly = false,
    bool secureLoopback = false,
  }) async {
    if (server != null) return;
    if (loopbackOnly) {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    } else {
      if (!Platform.isWindows) {
        throw UnsupportedError('请用 Windows 端开启接收，在手机端连接电脑');
      }
      // Generate an ephemeral TLS identity in memory. Never install a CA,
      // persist a private key, or look up executables in the working directory.
      const script = r'''
$ErrorActionPreference='Stop'
$key=[System.Security.Cryptography.RSACng]::new(2048)
try {
  $request=[System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
    'CN=WorkCalendar',$key,[System.Security.Cryptography.HashAlgorithmName]::SHA256,
    [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
  $now=[DateTimeOffset]::UtcNow
  $cert=$request.CreateSelfSigned($now.AddMinutes(-5),$now.AddDays(1))
  try {
    [Console]::WriteLine([Convert]::ToBase64String($cert.RawData))
    [Console]::WriteLine([Convert]::ToBase64String($cert.Export(
      [System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx,$env:WC_SESSION_PASS)))
  } finally { $cert.Dispose() }
} finally { $key.Dispose() }
''';
      final executable =
          '${Platform.environment['SystemRoot']}'
          r'\System32\WindowsPowerShell\v1.0\powershell.exe';
      final password = agent.secret();
      final proc = await Process.run(
        executable,
        ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script],
        environment: {'WC_SESSION_PASS': password},
      ).timeout(const Duration(seconds: 30));
      final lines = const LineSplitter().convert(proc.stdout as String);
      if (proc.exitCode != 0 || lines.length != 2) {
        throw StateError(
          '无法创建本次同步证书，请检查 Windows PowerShell 和 .NET Framework 4.8',
        );
      }
      pin = sha256.convert(base64Decode(lines.first)).toString();
      final identity = base64Decode(lines.last);
      final ctx = SecurityContext()
        ..useCertificateChainBytes(identity, password: password)
        ..usePrivateKeyBytes(identity, password: password);
      server = await HttpServer.bindSecure(
        secureLoopback ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
        0,
        ctx,
      );
    }
    server!.listen((r) {
      unawaited(_handle(r));
    });
  }

  Future<void> stop() async {
    final old = server;
    server = null;
    tokens.clear();
    pairedDevices.clear();
    pending.clear();
    attempts.clear();
    code = '';
    await old?.close(force: true);
  }

  void expireRequests() {
    final now = DateTime.now();
    if (!expiry.isAfter(now)) code = '';
    pending.removeWhere(
      (_, value) => !(value['expires'] as DateTime).isAfter(now),
    );
  }

  void begin() {
    if (server == null) throw StateError('请先开启同步接收');
    code = agent
        .secret()
        .replaceAll(RegExp('[^a-zA-Z0-9]'), '')
        .substring(0, 8);
    expiry = DateTime.now().add(const Duration(minutes: 3));
    pending.clear();
  }

  void approve(String id, bool allow) {
    final p = pending[id];
    if (p == null || DateTime.now().isAfter(p['expires'] as DateTime)) return;
    if (p['approved'] != null) return;
    p['approved'] = allow;
    if (allow) {
      p['token'] = agent.secret();
      tokens.add(p['token'] as String);
      pairedDevices[p['token'] as String] = p['ip'] as String;
    }
  }

  static bool _canPreview(String name) =>
      !name.toLowerCase().endsWith('.preview.jpg') &&
      RegExp(r'\.(png|jpe?g|webp|gif)$', caseSensitive: false).hasMatch(name);

  static bool safeName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains('/') &&
      !name.contains('\\') &&
      !name.contains(':') &&
      !name.contains('\u0000');
  Future<Map<String, dynamic>> manifest() async {
    final data = agent.snapshot();
    final result = <Map<String, dynamic>>[];
    final names = (data['awards'] as List)
        .expand((a) => (a['certificate_files'] as List).cast<String>())
        .toSet();
    for (final name in names) {
      if (!safeName(name)) throw StateError('非法附件引用');
      final file = File(agent.repo.certs.path(name));
      if (!await file.exists()) throw StateError('缺少附件：$name');
      result.add({
        'name': name,
        'size': await file.length(),
        'sha256': '${await sha256.bind(file.openRead()).first}',
      });
    }
    if (jsonEncode(data) != jsonEncode(agent.snapshot())) {
      throw StateError('生成清单期间数据变化，请重试');
    }
    return {...data, 'certificates': result};
  }

  final _uploads = <String>{};
  File _partial(String hash) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('附件摘要格式错误');
    }
    return File('${agent.repo.dataDir}/sync-staging/upload-$hash.part');
  }

  Future<int> uploadOffset(String hash, int length) async {
    if (length < 0 || length > 8 * 1024 * 1024 * 1024) {
      throw const FormatException('附件长度不合法');
    }
    final file = _partial(hash);
    if (!await file.exists()) return 0;
    final position = await file.length();
    return position > length ? 0 : position;
  }

  /// Stream bytes to a private staging file, verify, then install without overwrite.
  Future<String> receive(
    Stream<List<int>> stream,
    String name,
    String hash, {
    int offset = 0,
    int? expected,
  }) async {
    if (!safeName(name) || !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('非法附件清单');
    }
    final resume = expected != null;
    final temp = resume
        ? _partial(hash)
        : File('${agent.repo.dataDir}/sync-staging/${agent.secret()}');
    if (resume && !_uploads.add(hash)) throw StateError('该附件正在上传，请稍后重试');
    try {
      if (expected != null && await uploadOffset(hash, expected) != offset) {
        throw StateError('上传进度已变化，请重试');
      }
      await temp.parent.create(recursive: true);
      final sink = temp.openWrite(
        mode: offset > 0 ? FileMode.append : FileMode.write,
      );
      var size = offset;
      try {
        await for (final chunk in stream.timeout(const Duration(seconds: 90))) {
          size += chunk.length;
          if (expected != null && size > expected) throw StateError('上传超过声明长度');
          if (size > 8 * 1024 * 1024 * 1024) throw StateError('单附件超过 8 GiB');
          sink.add(chunk);
          if (size % (4 * 1024 * 1024) < chunk.length) await sink.flush();
        }
      } finally {
        await sink.close();
      }
      if (expected != null && size != expected) throw StateError('上传中断，可续传');
      if ('${await sha256.bind(temp.openRead()).first}' != hash) {
        await temp.delete();
        throw StateError('附件 SHA256 不一致');
      }
      final installed = await agent.repo.withFiles(() async {
        var saved = name;
        var dest = File(agent.repo.certs.path(saved));
        if (await dest.exists()) {
          if ('${await sha256.bind(dest.openRead()).first}' == hash) {
            return saved;
          }
          final ext = name.contains('.')
              ? name.substring(name.lastIndexOf('.'))
              : '';
          saved = '$hash${ext.length < 16 ? ext : ""}';
          dest = File(agent.repo.certs.path(saved));
          if (await dest.exists()) {
            if ('${await sha256.bind(dest.openRead()).first}' == hash) {
              return saved;
            }
            throw StateError('已有附件内容冲突');
          }
        }
        await temp.rename(dest.path);
        return saved;
      });
      if (await temp.exists()) await temp.delete();
      return installed;
    } finally {
      if (resume) {
        _uploads.remove(hash);
      } else if (await temp.exists()) {
        await temp.delete();
      }
    }
  }

  Future<Map<String, dynamic>> commit(
    Map<String, dynamic> data, {
    bool update = false,
    String? reviewedSnapshot,
  }) async {
    for (final a in data['awards'] as List? ?? []) {
      for (final name in a['certificate_files'] as List? ?? []) {
        if (name is! String ||
            !safeName(name) ||
            !await File(agent.repo.certs.path(name)).exists()) {
          throw StateError('记录引用的附件尚未到齐');
        }
      }
    }
    return agent.importData(
      {
        'competitions': data['competitions'] ?? [],
        'awards': data['awards'] ?? [],
      },
      update: update,
      sync: true,
      reviewedSnapshot: reviewedSnapshot,
    );
  }

  Future<void> _handle(HttpRequest r) async {
    try {
      final path = r.uri.path;
      final ip = r.connectionInfo?.remoteAddress.address ?? '';
      if (r.headers.value('Origin') != null) {
        agent.reply(r, {'error': '拒绝网页请求'}, 403);
        return;
      }
      if (path == '/pair/request' && r.method == 'POST') {
        final now = DateTime.now();
        attempts.removeWhere(
          (_, v) => v.every((t) => now.difference(t).inMinutes >= 1),
        );
        final hits = attempts.putIfAbsent(ip, () => [])
          ..removeWhere((t) => now.difference(t).inMinutes >= 1);
        if (hits.length >= 5) {
          agent.reply(r, {'error': '请求过多'}, 429);
          return;
        }
        hits.add(now);
        final b = await agent.body(r);
        if (code.isEmpty || now.isAfter(expiry) || b['code'] != code) {
          agent.reply(r, {'error': '配对码无效'}, 401);
          return;
        }
        final id = agent.secret();
        final usedCode = code;
        code = '';
        pending[id] = {
          'pair_code': usedCode,
          'ip': ip,
          'approved': null,
          'expires': now.add(const Duration(minutes: 3)),
        };
        agent.reply(r, {'request_id': id}, 202);
        return;
      }
      if (path == '/pair/result' && r.method == 'POST') {
        final b = await agent.body(r);
        final p = pending[b['request_id']];
        if (p == null ||
            p['ip'] != ip ||
            DateTime.now().isAfter(p['expires'] as DateTime)) {
          agent.reply(r, {'error': '配对失效'}, 403);
          return;
        }
        if (p['approved'] == null) {
          agent.reply(r, {'pending': true}, 202);
          return;
        }
        if (p['approved'] != true) {
          agent.reply(r, {'error': '接收端拒绝'}, 403);
          return;
        }
        agent.reply(r, {'token': p['token']});
        return;
      }
      if (!tokens.contains(r.headers.value('X-Sync-Token'))) {
        agent.reply(r, {'error': '尚未配对'}, 401);
        return;
      }
      if (path == '/session' && r.method == 'GET') {
        agent.reply(r, {'ok': true});
        return;
      }
      if (path == '/gallery' && r.method == 'GET') {
        agent.reply(r, {
          'images': [
            for (final a in agent.repo.allAwards())
              for (final name in a.certificateFiles)
                if (safeName(name) && _canPreview(name))
                  {'title': a.name, 'file': name, 'competition': a.competition},
          ],
        });
        return;
      }
      if (path == '/preview' && r.method == 'GET') {
        final name = r.uri.queryParameters['name'] ?? '';
        final refs = agent.repo
            .allAwards()
            .expand((a) => a.certificateFiles)
            .toSet();
        if (!safeName(name) ||
            !_canPreview(name) ||
            !refs.contains(name) ||
            refs.any(
              (s) => s.toLowerCase() == '$name.preview.jpg'.toLowerCase(),
            )) {
          agent.reply(r, {'error': '未找到可用的图片预览'}, 404);
          return;
        }
        final source = File(agent.repo.certs.path(name));
        final thumbnail = File('${source.path}.preview.jpg');
        if (await source.exists()) await ensureCertificatePreview(source.path);
        if (!await source.exists() ||
            !await thumbnail.exists() ||
            (await thumbnail.lastModified()).isBefore(
              await source.lastModified(),
            ) ||
            await thumbnail.length() > 8 * 1024 * 1024) {
          agent.reply(r, {'error': '预览不可用，请同步原件'}, 404);
          return;
        }
        agent.reply(r, {'jpeg': base64Encode(await thumbnail.readAsBytes())});
        return;
      }
      if (path == '/deleted' && r.method == 'GET') {
        agent.reply(r, {'items': agent.repo.deleted});
        return;
      }
      if (path == '/manifest' && r.method == 'GET') {
        agent.reply(r, await manifest());
        return;
      }
      if (path == '/present' && r.method == 'POST') {
        final b = await agent.body(r);
        final name = '${b['name']}';
        if (!safeName(name)) throw FormatException('非法名称');
        final f = File(agent.repo.certs.path(name));
        final referenced = agent.repo.allAwards().any(
          (a) => a.certificateFiles.contains(name),
        );
        agent.reply(r, {
          if (b['size'] is int)
            'offset': await uploadOffset('${b['sha256']}', b['size'] as int),
          'present':
              referenced &&
              await f.exists() &&
              '${await sha256.bind(f.openRead()).first}' == b['sha256'],
        });
        return;
      }
      if (path == '/file') {
        final name = r.uri.queryParameters['name'] ?? '';
        if (!safeName(name)) throw const FormatException('非法文件名');
        if (r.method == 'GET') {
          if (!agent.repo.allAwards().any(
            (a) => a.certificateFiles.contains(name),
          )) {
            throw StateError('附件未被库引用');
          }
          final file = File(agent.repo.certs.path(name));
          if (!await file.exists()) {
            agent.reply(r, {'error': '附件不存在'}, 404);
            return;
          }
          r.response.headers.contentType = ContentType.binary;
          final offset =
              int.tryParse(r.uri.queryParameters['offset'] ?? '0') ?? 0;
          final length = await file.length();
          if (offset < 0 || offset > length) throw FormatException('偏移量无效');
          r.response.contentLength = length - offset;
          await r.response.addStream(file.openRead(offset));
          return;
        }
        if (r.method == 'POST') {
          final q = r.uri.queryParameters;
          final size = q.containsKey('size') ? int.parse(q['size']!) : null;
          final offset = int.parse(q['offset'] ?? '0');
          if (offset < 0 ||
              (size == null && offset != 0) ||
              (size != null &&
                  (offset > size || size - offset != r.contentLength))) {
            throw const FormatException('续传长度不匹配');
          }
          final saved = await receive(
            r,
            name,
            q['sha256'] ?? '',
            offset: offset,
            expected: size,
          );
          agent.reply(r, {'name': saved});
          return;
        }
      }
      if (path == '/records' && r.method == 'POST') {
        final b = await agent.body(r);
        agent.reply(r, await commit(b, update: b['update_existing'] == true));
        return;
      }
      agent.reply(r, {'error': '不支持的同步接口'}, 404);
    } catch (e) {
      agent.reply(r, {'error': '$e'}, 400);
    } finally {
      await r.response.close();
    }
  }
}

class SyncClient {
  SyncClient(this.local, this.base) {
    final ip = InternetAddress.tryParse(base.host);
    final bytes = ip?.rawAddress;
    final private =
        ip?.isLoopback == true ||
        (bytes != null &&
            bytes.length == 4 &&
            (bytes[0] == 10 ||
                (bytes[0] == 192 && bytes[1] == 168) ||
                (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31)));
    if (!private ||
        base.userInfo.isNotEmpty ||
        !((ip!.isLoopback && base.scheme == 'http') ||
            (base.scheme == 'https' &&
                RegExp(r'^[a-f0-9]{64}$').hasMatch(base.fragment)))) {
      throw ArgumentError('请完整复制电脑显示的 HTTPS 地址和证书指纹');
    }
    client.findProxy = (_) => 'DIRECT';
    client.badCertificateCallback = (cert, host, port) =>
        base.scheme == 'https' &&
        host == base.host &&
        port == base.port &&
        sha256.convert(cert.der).toString() == base.fragment;
  }
  final SyncService local;
  final Uri base;
  final HttpClient client = HttpClient(
    context: SecurityContext(withTrustedRoots: false),
  )..connectionTimeout = const Duration(seconds: 15);
  String token = '';
  String requestId = '';
  bool cancelled = false;
  void cancel() {
    cancelled = true;
    client.close(force: true);
  }

  Future<Map<String, dynamic>> jsonRequest(
    String method,
    String path, [
    Object? data,
  ]) async {
    final r = await client
        .openUrl(method, base.resolve(path))
        .timeout(const Duration(seconds: 30));
    r.followRedirects = false;
    r.headers.set('X-Sync-Token', token);
    r.headers.contentType = ContentType.json;
    if (data != null) r.write(jsonEncode(data));
    final response = await r.close().timeout(const Duration(minutes: 5));
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(minutes: 2))) {
      if (bytes.length + chunk.length > 16 * 1024 * 1024) {
        throw StateError('记录清单过大');
      }
      bytes.addAll(chunk);
    }
    final body = Map<String, dynamic>.from(
      jsonDecode(utf8.decode(bytes)) as Map,
    );
    if (response.statusCode >= 300) {
      throw StateError('${body['error'] ?? response.statusCode}');
    }
    return body;
  }

  Future<List<Map<String, String>>> gallery() async {
    final response = await jsonRequest('GET', '/gallery');
    return [
      for (final item in response['images'] as List)
        Map<String, String>.from(item as Map),
    ];
  }

  Future<List<int>> preview(String name) async {
    if (!SyncService.safeName(name)) throw const FormatException('凭证名称无效');
    final response = await jsonRequest(
      'GET',
      Uri(path: '/preview', queryParameters: {'name': name}).toString(),
    );
    return base64Decode(response['jpeg'] as String);
  }

  Future<void> requestPair(String code) async {
    requestId =
        '${(await jsonRequest('POST', '/pair/request', {'code': code}))['request_id']}';
  }

  Future<bool> finishPair() async {
    final b = await jsonRequest('POST', '/pair/result', {
      'request_id': requestId,
    });
    if (b['pending'] == true) return false;
    token = '${b['token']}';
    return true;
  }

  Future<Map<String, dynamic>> transfer({
    required bool push,
    required bool update,
    required void Function(String) status,
    Future<bool> Function(PullReview)? review,
  }) async {
    var data = push
        ? await local.manifest()
        : await jsonRequest('GET', '/manifest');
    String? reviewedSnapshot;
    if (!push && update && review != null) {
      final changed = <String>{};
      status('对照本机凭证，准备核对修改');
      final refs = local.agent.repo
          .allAwards()
          .expand((a) => a.certificateFiles)
          .toSet();
      for (final f in data['certificates'] as List) {
        if (cancelled) throw StateError('已取消');
        final name = f['name'] as String;
        if (!SyncService.safeName(name)) throw const FormatException('附件名称无效');
        if (!refs.contains(name)) continue;
        final old = File(local.agent.repo.certs.path(name));
        if (!await old.exists() ||
            '${await sha256.bind(old.openRead()).first}' != f['sha256']) {
          changed.add(name);
        }
      }
      final plan = PullReview(local.agent.repo, data, changedFiles: changed);
      if (plan.changes.isNotEmpty && !await review(plan)) {
        throw StateError('已取消核对');
      }
      data = plan.materialize();
      reviewedSnapshot = plan.baseline;
      if ((data['competitions'] as List).isEmpty &&
          (data['awards'] as List).isEmpty) {
        return {'ok': true, 'added': 0, 'updated': 0};
      }
    }
    int reused = 0;
    final mapping = <String, String>{};
    final certs = data['certificates'] as List;
    for (var i = 0; i < certs.length; i++) {
      if (cancelled) throw StateError('已取消');
      final item = certs[i] as Map;
      final name = '${item['name']}';
      final hash = '${item['sha256']}';
      if (!SyncService.safeName(name) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        throw const FormatException('附件清单异常');
      }
      final size = item['size'] as int;
      if (size < 0 || size > 8 * 1024 * 1024 * 1024) throw StateError('附件大小异常');
      status('传输凭证 ${i + 1}/${certs.length}：$name');
      final uri = base
          .resolve('/file')
          .replace(queryParameters: {'name': name, 'sha256': hash});
      if (push) {
        final present = await jsonRequest('POST', '/present', {
          'name': name,
          'sha256': hash,
          'size': size,
        });
        if (present['present'] == true) {
          mapping[name] = name;
          reused++;
          continue;
        }
        final offset = present['offset'] as int? ?? 0;
        if (offset < 0 || offset > size) throw StateError('上传位置异常');
        if (offset > 0) status('断点续传 $offset/$size 字节');
        final r = await client.postUrl(
          uri.replace(
            queryParameters: {
              ...uri.queryParameters,
              'size': '$size',
              'offset': '$offset',
            },
          ),
        );
        r.followRedirects = false;
        r.headers.set('X-Sync-Token', token);
        final f = File(local.agent.repo.certs.path(name));
        if (await f.length() != size) throw StateError('附件已变化，请重新同步');
        r.contentLength = size - offset;
        await r.addStream(f.openRead(offset));
        final response = await r.close();
        final b = jsonDecode(await utf8.decoder.bind(response).join()) as Map;
        if (response.statusCode != 200) throw StateError('${b['error']}');
        if (b['name'] is! String ||
            !SyncService.safeName(b['name'] as String)) {
          throw StateError('对端返回异常附件名');
        }
        mapping[name] = '${b['name']}';
      } else {
        final existing = File(local.agent.repo.certs.path(name));
        if (await existing.exists() &&
            '${await sha256.bind(existing.openRead()).first}' == hash) {
          mapping[name] = name;
          reused++;
          continue;
        }

        final part = File(
          '${local.agent.repo.dataDir}/sync-staging/$hash.part',
        );
        await part.parent.create(recursive: true);
        var offset = await part.exists() ? await part.length() : 0;
        if (offset > size) {
          await part.delete();
          offset = 0;
        }
        final r = await client.getUrl(
          uri.replace(
            queryParameters: {...uri.queryParameters, 'offset': '$offset'},
          ),
        );
        r.followRedirects = false;
        r.headers.set('X-Sync-Token', token);
        final response = await r.close();
        if (response.statusCode != 200) {
          await response.drain<void>();
          throw StateError('附件下载失败');
        }
        if (response.contentLength != size - offset) {
          await response.drain<void>();
          throw StateError('附件长度不匹配');
        }
        await response
            .timeout(const Duration(seconds: 90))
            .pipe(part.openWrite(mode: FileMode.append));
        if ('${await sha256.bind(part.openRead()).first}' != hash) {
          await part.delete();
          throw StateError('附件校验不通过，请重试');
        }
        mapping[name] = await local.receive(part.openRead(), name, hash);
        await part.delete();
      }
    }
    if (cancelled) throw StateError('已取消');
    final awards = (data['awards'] as List)
        .map(
          (a) => {
            ...Map<String, dynamic>.from(a as Map),
            'certificate_files': (a['certificate_files'] as List)
                .map((n) => mapping[n] ?? n)
                .toList(),
          },
        )
        .toList();
    final payload = {
      'competitions': data['competitions'],
      'awards': awards,
      'update_existing': update,
    };
    status('附件校验完成，合并记录');
    final result = push
        ? await jsonRequest('POST', '/records', payload)
        : await local.commit(
            payload,
            update: update,
            reviewedSnapshot: reviewedSnapshot,
          );
    return {
      ...result,
      'sent_files': certs.length - reused,
      'reused_files': reused,
    };
  }
}

String syncSummary(Map<String, dynamic> report, {required bool push}) {
  final messages = <String>[
    report['ok'] == true ? (push ? '推送完成' : '拉取完成') : '同步未全部完成，请核对冲突',
    '记录新增 ${report['added'] ?? 0}，更新 ${report['updated'] ?? 0}，跳过 ${report['skipped'] ?? 0}',
    '凭证${push ? '上传' : '下载'} ${report['sent_files'] ?? 0}，复用 ${report['reused_files'] ?? 0}',
    for (final key in ['errors', 'warnings', 'conflicts', 'error'])
      if (report[key] != null &&
          report[key].toString() != '[]' &&
          report[key].toString().isNotEmpty)
        report[key] is List
            ? (report[key] as List).take(5).join('、')
            : report[key].toString(),
  ];
  return messages.join('\n');
}
