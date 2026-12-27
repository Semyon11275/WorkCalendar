import 'dart:async';

import 'package:flutter/services.dart';

import '../services/pair_qr.dart';
import '../services/preview_cache.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/sync_service.dart';
import '../services/sync_review.dart';
import 'management_page.dart';
import 'widgets.dart';

final syncServiceProvider = Provider<SyncService>((ref) {
  final service = SyncService(ref.watch(agentServiceProvider));
  ref.onDispose(service.stop);
  return service;
});

class SyncPage extends ConsumerStatefulWidget {
  const SyncPage({super.key});
  @override
  ConsumerState<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends ConsumerState<SyncPage> {
  final _address = TextEditingController();
  final _code = TextEditingController();
  SyncClient? _client;
  static const _channel = MethodChannel('workcalendar/pairing');
  late final PreviewCache _cache;
  bool _saved = false;
  bool _caching = false;
  bool _abort = false;
  Future<void> _restore(SyncService server) async {
    final value = await _channel.invokeMethod<String>('loadPair');
    if (!mounted || value == null) return;
    _saved = true;
    final pair = jsonDecode(value) as Map;
    final uri = Uri.parse(pair['address'] as String);
    if (uri.scheme != 'https') throw const FormatException('请重新扫码');
    final peer = SyncClient(server, uri)..token = pair['token'] as String;
    _client = peer;
    _address.text = uri.toString();
    _status = '已记住电脑 ${uri.host}，连接前请确认电脑仍在接收';
  }

  Future<void> _remember() async {
    final peer = _client!;
    if (peer.base.scheme != 'https' || peer.token.isEmpty) {
      throw StateError('请先完成配对');
    }
    await peer.jsonRequest('GET', '/session');
    if (!mounted) return;
    await _channel.invokeMethod<void>(
      'savePair',
      jsonEncode({'address': peer.base.toString(), 'token': peer.token}),
    );
    _saved = true;
    _status = '已记住电脑 ${peer.base.host}，电脑重启或关闭接收后需重新配对';
  }

  Future<void> _forgetSavedOnly() async {
    await _channel.invokeMethod<void>('forgetPair');
    _saved = false;
  }

  Future<void> _forget() async {
    await _forgetSavedOnly();
    _disconnect();
    _address.clear();
    _code.clear();
    _status = '本机已忘记配对。可在电脑上撤销授权。';
  }

  Future<void> _downloadAlbum() async {
    final ok = await confirmDialog(
      context,
      '更新离线凭证相册？',
      '下载电脑上全部图片凭证的压缩预览。成功后替换上次的离线相册，不改变任何记录或原件。',
    );
    if (ok != true || !mounted) return;
    await _run(() async {
      final peer = _client!;
      _caching = true;
      _abort = false;
      try {
        final gallery = await peer.gallery();
        final n = await _cache.refresh(gallery, peer.preview, (done, total) {
          if (mounted) setState(() => _status = '下载离线预览 $done / $total');
        }, cancelled: () => _abort || !mounted);
        _status = n == 0 ? '没有可下载的图片，原相册保留' : '已保存 $n 张离线预览';
      } finally {
        _caching = false;
      }
    });
  }

  String _status = '';
  bool _busy = false;
  bool _transferring = false;
  bool _update = false;
  List<String> _ips = [];
  int _selectedIp = 0;
  Timer? _refresh;
  Timer? _poll;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    final local = ref.read(syncServiceProvider);
    _cache = PreviewCache(local.agent.repo.dataDir);
    if (Platform.isAndroid) unawaited(_run(() => _restore(local)));
    if (Platform.isWindows) {
      final server = ref.read(syncServiceProvider);
      if (server.server != null) unawaited(_run(() => _addresses(server)));
      _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || server.server == null) return;
        server.expireRequests();
        setState(() {});
      });
    }
  }

  Future<void> _addresses(SyncService server) async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    final names = <String, String>{};
    for (final i in interfaces) {
      for (final a in i.addresses) {
        final address = 'https://${a.address}:${server.port}#${server.pin}';
        try {
          parsePairQr('WC1|$address|12345678');
          names[address] = i.name;
        } on FormatException {
          continue;
        }
      }
    }
    int rank(String url) =>
        RegExp(
          r'virtual|vmware|vpn|vethernet|wsl|docker',
          caseSensitive: false,
        ).hasMatch(names[url]!)
        ? 1
        : 0;
    _ips = names.keys.toList()..sort((a, b) => rank(a).compareTo(rank(b)));
    _selectedIp = 0;
  }

  void _disconnect() {
    _poll?.cancel();
    _client?.cancel();
    _client = null;
    _status = '';
  }

  Future<void> _scan(SyncService server) async {
    final raw = await const MethodChannel('workcalendar/pairing')
        .invokeMethod<String>('scan');
    if (raw == null || !mounted) return;
    final (address, code) = parsePairQr(raw);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认配对电脑'),
        content: Text(
          '电脑地址 ${Uri.parse(address).host}\n配对码 $code\n请与电脑核对一致后发送请求。配对后可自行选择同步方向。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('请求配对'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _address.text = address;
    _code.text = code;
    await _request(server);
  }

  Future<void> _request(SyncService server) async {
    if (_saved) await _forgetSavedOnly();
    if (!mounted) return;
    _disconnect();
    final peer = SyncClient(server, Uri.parse(_address.text.trim()));
    _client = peer;
    await peer.requestPair(_code.text.trim());
    if (!mounted || peer != _client) return;
    _status = '请求已发送，请在电脑上允许。等待批准中…';
    _poll = Timer.periodic(const Duration(seconds: 2), (timer) async {
      if (_polling || _busy || !mounted) return;
      _polling = true;
      try {
        if (await peer.finishPair() && mounted && peer == _client) {
          timer.cancel();
          setState(() => _status = '配对成功，请选择合并拉取或合并推送');
        }
      } catch (e) {
        timer.cancel();
        if (mounted && peer == _client) setState(() => _status = '配对未完成：$e');
      } finally {
        _polling = false;
      }
    });
  }

  @override
  void dispose() {
    _abort = true;
    _refresh?.cancel();
    _disconnect();
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() task) async {
    setState(() => _busy = true);
    try {
      await task();
    } catch (e) {
      if (mounted) {
        setState(
          () => _status = _transferring && _client == null
              ? '传输已取消，重新配对后可续传'
              : '未完成：$e',
        );
      }
    } finally {
      _transferring = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reviewDeletes() => _run(() async {
    final client = _client!;
    final response = await client.jsonRequest('GET', '/deleted');
    final repo = client.local.agent.repo;
    final candidates = <Map<String, String>>[];
    int conflicts = 0;
    for (final item in response['items'] as List) {
      final row = Map<String, String>.from(item as Map);
      final record = row['kind'] == 'competition'
          ? repo.getComp(row['id']!)?.toLegacyJson()
          : repo.getAward(row['id']!)?.toLegacyJson();
      if (record == null) continue;
      if (record['name'] != row['name'] ||
          record['updated_at'] != row['previous']) {
        conflicts++;
        continue;
      }
      candidates.add(row);
    }
    if (!mounted) return;
    final selected = <Map<String, String>>{};
    if (candidates.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, rebuild) => AlertDialog(
            title: const Text('核对对端删除的记录'),
            content: SizedBox(
              width: 460,
              child: ListView(
                shrinkWrap: true,
                children: [
                  const Text('仅删除勾选的本地记录，保留附件原件。已修改的记录自动跳过。'),
                  for (final c in candidates)
                    CheckboxListTile(
                      title: Text(c['name']!),
                      subtitle: Text(c['kind'] == 'competition' ? '比赛' : '获奖'),
                      value: selected.contains(c),
                      onChanged: (v) => rebuild(() {
                        if (v == true) {
                          selected.add(c);
                        } else {
                          selected.remove(c);
                        }
                      }),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text('删除选中 ${selected.length} 条'),
              ),
            ],
          ),
        ),
      );
      if (ok != true) return;
    }
    final count = await repo.acceptDeletions(selected.toList());
    client.local.agent.changed();
    if (mounted) {
      setState(() => _status = '已删除 $count 条，存在冲突 $conflicts 条，原件保留');
    }
  });

  Future<bool> _reviewFields(PullReview plan) async {
    if (!mounted) return false;
    const labels = {
      'name': '名称',
      'deadline': '截止日',
      'notes': '备注',
      'level': '级别',
      'tags': '标签',
      'organizer': '主办方',
      'category': '类别',
      'website': '网址',
      'role': '角色',
      'certificate_files': '加入凭证',
      'competition': '比赛',
      'award_date': '获奖日期',
      'award_rank': '奖项',
      'requirements': '要求',
      'milestones': '节点',
      'status_override': '手动状态',
      'reminder_days': '提前提醒天数',
      'signup_start': '报名开始',
      'signup_end': '报名截止',
      'format': '格式',
      'deliverables': '提交材料',
      'submission': '提交方式',
      'is_first_author': '第一作者',
    };
    String value(dynamic v) => v == null || v == ''
        ? '空'
        : v is String
        ? v
        : jsonEncode(v);
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, refresh) {
              final count = plan.changes
                  .where((x) => x.selected.isNotEmpty)
                  .length;
              return AlertDialog(
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 30,
                ),
                title: const Text('核对拉取的修改'),
                content: SizedBox(
                  width: 580,
                  height: 420,
                  child: ListView(
                    children: [
                      Text(
                        '新增比赛 ${plan.additions['competitions']!.length} 条、获奖 ${plan.additions['awards']!.length} 条。以下 ${plan.changes.length} 条已有记录默认保留本机内容。勾选要采用的对端字段，凭证仅追加。',
                      ),
                      for (final change in plan.changes)
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text('${change.local['name']}'),
                          subtitle: Text(
                            '${change.group == 'awards' ? '获奖' : '比赛'} · 已选 ${change.selected.length}/${change.fields.length}',
                          ),
                          children: [
                            Text(
                              '本机 ${change.local['updated_at']}\n对端 ${change.remote['updated_at']}',
                            ),
                            for (final field in change.fields)
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(labels[field] ?? field),
                                subtitle: Text(
                                  '本机　${value(change.local[field])}\n对端　${value(change.remote[field])}',
                                ),
                                value: change.selected.contains(field),
                                onChanged: (v) => refresh(() {
                                  if (v == true) {
                                    change.selected.add(field);
                                  } else {
                                    change.selected.remove(field);
                                  }
                                }),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text('继续新增并更新 $count 条'),
                  ),
                ],
              );
            },
          ),
        ) ??
        false;
  }

  Future<void> _transfer(bool push) async {
    final ok = await confirmDialog(
      context,
      push ? '推送到配对设备' : '从配对设备拉取',
      '将传输全部比赛、获奖和原始凭证。${_update ? '同 ID 记录将合并更新。' : '保留接收端已有记录，只新增缺失记录。'}不会同步删除。',
    );
    if (ok != true || !mounted) return;
    await _run(() async {
      _transferring = true;
      final result = await _client!.transfer(
        push: push,
        update: _update,
        review: _reviewFields,
        status: (s) {
          if (mounted) setState(() => _status = s);
        },
      );
      if (mounted) {
        setState(() => _status = syncSummary(result, push: push));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final server = ref.watch(syncServiceProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('设备配对与数据同步')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            '请连接同一可信局域网。电脑开启接收后，使用手机工作日历扫码，电脑批准后再选择拉取或推送。也可手动复制完整地址和配对码。删除需另行核对。',
          ),
          const SizedBox(height: 16),
          if (Platform.isWindows) ...[
            Text('这台设备作为接收端', style: Theme.of(context).textTheme.titleLarge),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          if (server.server == null) {
                            await server.start();
                            server.begin();
                            await _addresses(server);
                          } else {
                            await server.stop();
                            _ips = [];
                          }
                        }),
                  child: Text(server.server == null ? '开启局域网接收' : '关闭接收并撤销配对'),
                ),
                OutlinedButton(
                  onPressed: server.server == null || _busy
                      ? null
                      : () => setState(server.begin),
                  child: const Text('重新生成配对码'),
                ),
                TextButton(
                  onPressed: server.server == null || _busy
                      ? null
                      : () => _run(() => _addresses(server)),
                  child: const Text('刷新网络地址'),
                ),
              ],
            ),
            if (server.server != null) ...[
              if (_ips.isEmpty)
                const Text('未发现可用的局域网 IPv4 地址，请检查网络并刷新。')
              else ...[
                if (_ips.length > 1)
                  Wrap(
                    spacing: 8,
                    children: [
                      for (int i = 0; i < _ips.length; i++)
                        ChoiceChip(
                          label: Text(Uri.parse(_ips[i]).host),
                          selected: i == _selectedIp,
                          onSelected: (_) => setState(() => _selectedIp = i),
                        ),
                    ],
                  ),
                if (server.code.isNotEmpty &&
                    server.expiry.isAfter(DateTime.now())) ...[
                  Center(
                    child: PairingImage(
                      'WC1|${_ips[_selectedIp]}|${server.code}',
                    ),
                  ),
                  Center(
                    child: SelectableText(
                      '配对码 ${server.code} · ${server.expiry.difference(DateTime.now()).inSeconds.clamp(0, 180)} 秒内有效',
                    ),
                  ),
                ] else if (server.pending.isEmpty &&
                    server.pairedDevices.isEmpty)
                  const Text('配对码已过期，请重新生成。'),
                ExpansionTile(
                  title: const Text('手动配对地址（含指纹）'),
                  children: [SelectableText(_ips[_selectedIp])],
                ),
              ],
              for (final device in server.pairedDevices.entries)
                ListTile(
                  title: Text('已授权 ${device.value}'),
                  trailing: TextButton(
                    onPressed: () => setState(() => server.revoke(device.key)),
                    child: const Text('撤销授权'),
                  ),
                ),
              for (final entry in server.pending.entries.where(
                (e) => e.value['approved'] != true,
              ))
                ListTile(
                  title: Text('设备 ${entry.value['ip']}'),
                  subtitle: Text(
                    entry.value['approved'] == null
                        ? '请核对配对码 ${entry.value['pair_code']}'
                        : entry.value['approved'] == true
                        ? '已批准'
                        : '已拒绝',
                  ),
                  trailing: entry.value['approved'] == null
                      ? Wrap(
                          children: [
                            TextButton(
                              onPressed: () => setState(
                                () => server.approve(entry.key, false),
                              ),
                              child: const Text('拒绝'),
                            ),
                            FilledButton(
                              onPressed: () => setState(
                                () => server.approve(entry.key, true),
                              ),
                              child: const Text('允许'),
                            ),
                          ],
                        )
                      : null,
                ),
            ],
            const Divider(height: 40),
          ],
          if (Platform.isAndroid)
            FilledButton.icon(
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('扫码配对电脑'),
              onPressed: _busy ? null : () => _run(() => _scan(server)),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: SelectableText(_status),
            ),
          ExpansionTile(
            title: const Text('手动配对'),
            tilePadding: EdgeInsets.zero,
            children: [
              TextField(
                controller: _address,
                enabled: !_busy,
                onChanged: (_) => setState(_disconnect),
                decoration: const InputDecoration(
                  labelText: '粘贴电脑的完整 HTTPS 地址（含 # 后指纹）',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _code,
                enabled: !_busy,
                onChanged: (_) => setState(_disconnect),
                decoration: const InputDecoration(labelText: '接收端显示的配对码'),
              ),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _run(() => _request(server)),
                    child: const Text('请求配对'),
                  ),
                  OutlinedButton(
                    onPressed:
                        _busy ||
                            _polling ||
                            _client == null ||
                            _client!.requestId.isEmpty ||
                            _client!.token.isNotEmpty
                        ? null
                        : () => _run(() async {
                            _status = await _client!.finishPair()
                                ? '配对成功，可合并传输'
                                : '接收端尚未批准';
                            if (_client!.token.isNotEmpty) _poll?.cancel();
                          }),
                    child: const Text('已批准，完成配对'),
                  ),
                ],
              ),
            ],
          ),
          if (Platform.isAndroid &&
              (_saved || _client?.token.isNotEmpty == true))
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _run(_saved ? _forget : _remember),
              icon: Icon(_saved ? Icons.link_off : Icons.bookmark_add_outlined),
              label: Text(_saved ? '忘记已保存的配对' : '记住这台电脑'),
            ),
          if (_client?.token.isNotEmpty == true)
            ListTile(
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('下载离线预览'),
              subtitle: const Text('仅缓存图片预览，不替代原件备份'),
              onTap: _busy ? null : _downloadAlbum,
            ),
          if (_caching)
            TextButton(
              onPressed: () => setState(() => _abort = true),
              child: const Text('取消下载'),
            ),
          ListTile(
            leading: const Icon(Icons.collections_outlined),
            title: const Text('离线凭证相册'),
            onTap: _busy
                ? null
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => _Gallery.offline(_cache)),
                  ),
            trailing: IconButton(
              tooltip: '清空离线相册',
              icon: const Icon(Icons.delete_outline),
              onPressed: _busy
                  ? null
                  : () async {
                      final ok = await confirmDialog(
                        context,
                        '清空离线相册？',
                        '只移除下载的预览图。记录和原件保留。',
                      );
                      if (ok == true && mounted) {
                        await _run(() async {
                          await _cache.clear();
                          _status = '已清空离线相册';
                        });
                      }
                    },
            ),
          ),
          if (_client?.token.isNotEmpty == true)
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('查看电脑上的凭证图片'),
              subtitle: const Text('点开时加载预览，无需下载整库，不修改本机数据'),
              onTap: _busy
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => _Gallery(_client!)),
                    ),
            ),
          SwitchListTile(
            value: _update,
            onChanged: _busy ? null : (v) => setState(() => _update = v),
            title: const Text('合并更新接收端已有记录'),
            subtitle: const Text('默认仅新增。开启后拉取时可逐项选择字段，推送遇到更新冲突会中止。'),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: _busy || (_client?.token.isEmpty ?? true)
                    ? null
                    : () => _transfer(false),
                child: const Text('合并拉取'),
              ),
              FilledButton(
                onPressed: _busy || (_client?.token.isEmpty ?? true)
                    ? null
                    : () => _transfer(true),
                child: const Text('合并推送'),
              ),
              OutlinedButton(
                onPressed: _busy || (_client?.token.isEmpty ?? true)
                    ? null
                    : _reviewDeletes,
                child: const Text('核对对端删除'),
              ),
              if (_busy && _transferring && _client != null)
                TextButton(
                  onPressed: () => setState(_disconnect),
                  child: const Text('取消传输'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class PairingImage extends StatelessWidget {
  const PairingImage(this.data, {super.key});
  final String data;
  @override
  Widget build(BuildContext context) => Semantics(
    label: '工作日历一次性配对二维码',
    image: true,
    child: SizedBox.square(
      dimension: 294,
      child: CustomPaint(painter: _QrPainter(data)),
    ),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.data);
  final String data;
  @override
  void paint(Canvas canvas, Size size) {
    final modules = pairMatrix(data);
    final p = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, p);
    p.color = Colors.black;
    final unit = size.shortestSide / (modules.length + 8);
    for (int y = 0; y < modules.length; y++) {
      for (int x = 0; x < modules.length; x++) {
        if (modules[y][x]) {
          canvas.drawRect(
            Rect.fromLTRB(
              (4 + x) * unit,
              (4 + y) * unit,
              (5 + x) * unit,
              (5 + y) * unit,
            ),
            p,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.data != data;
}

class _Gallery extends StatefulWidget {
  const _Gallery(this.client) : cache = null;
  const _Gallery.offline(this.cache) : client = null;
  final SyncClient? client;
  final PreviewCache? cache;
  @override
  State<_Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<_Gallery> {
  Future<List<Map<String, String>>> _load() =>
      widget.cache?.list() ?? widget.client!.gallery();
  late Future<List<Map<String, String>>> _items = _load();
  String _keyword = '';
  void _open(Map<String, String> item) {
    final image =
        widget.cache?.read(item['hash']!) ??
        widget.client!.preview(item['file']!);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: Text(item['title']!)),
          body: Center(
            child: FutureBuilder<List<int>>(
              future: image,
              builder: (ctx, snap) {
                if (snap.hasError) return const Text('预览不可用，请检查配对或同步原件');
                if (!snap.hasData) return const CircularProgressIndicator();
                return InteractiveViewer(
                  maxScale: 8,
                  child: Image.memory(
                    Uint8List.fromList(snap.data!),
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => const Text('无法显示预览'),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.cache == null ? '电脑凭证预览' : '离线凭证相册')),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            decoration: const InputDecoration(
              labelText: '搜索比赛、奖项或文件名',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => _keyword = v.toLowerCase().trim()),
          ),
        ),
        Expanded(
          child: FutureBuilder<List<Map<String, String>>>(
            future: _items,
            builder: (ctx, snap) {
              if (snap.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: () => setState(() => _items = _load()),
                    child: Text(
                      widget.cache == null
                          ? '无法连接，请检查电脑版本与配对，点击重试'
                          : '相册读取失败，点击重试',
                    ),
                  ),
                );
              }
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final items = snap.data!
                  .where(
                    (item) => item.values.any(
                      (s) => s.toLowerCase().contains(_keyword),
                    ),
                  )
                  .toList();
              if (items.isEmpty) return const Center(child: Text('没有找到凭证图片'));
              return ListView.builder(
                itemCount: items.length,
                itemBuilder: (ctx, i) => ListTile(
                  title: Text(items[i]['title']!),
                  subtitle: Text(items[i]['file']!),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _open(items[i]),
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}
