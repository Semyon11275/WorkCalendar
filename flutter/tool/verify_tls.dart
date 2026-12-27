import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'package:workcalendar/data/repository.dart';
import 'package:workcalendar/data/previews.dart';
import 'package:workcalendar/services/agent_service.dart';
import 'package:workcalendar/services/sync_service.dart';

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('wc_tls_');
  final repo = await WcRepository.open('${dir.path}/a');
  final b = await WcRepository.open('${dir.path}/b');
  final source = SyncService(AgentService(repo, changed: () {}));
  final dest = SyncService(AgentService(b, changed: () {}));
  try {
    await repo.applyImport(
      awardRecords: [
        {
          'name': 'test',
          'id': 'a_1',
          'certificate_files': ['test.pdf'],
        },
      ],
      certificates: {
        'test.pdf': [1, 2, 3],
      },
    );
    await source.start(secureLoopback: true);
    source.begin();
    final addr = 'https://127.0.0.1:${source.port}#';
    final bad = SyncClient(dest, Uri.parse('$addr${'0' * 64}'));
    var refused = false;
    try {
      await bad.requestPair(source.code);
    } on HandshakeException {
      refused = true;
    } finally {
      bad.cancel();
    }
    if (!refused) throw StateError('invalid pin accepted');
    final client = SyncClient(dest, Uri.parse('$addr${source.pin}'));
    try {
      final code = source.code;
      await client.requestPair(code);
      if (await client.finishPair()) throw StateError('approval bypass');
      final duplicate = SyncClient(dest, Uri.parse('$addr${source.pin}'));
      try {
        await duplicate.requestPair(code);
        throw StateError('accepted reused code');
      } on StateError catch (e) {
        if (!e.toString().contains('无效')) rethrow;
      } finally {
        duplicate.cancel();
      }
      source.approve(client.requestId, true);
      if (!await client.finishPair()) throw StateError('pairing failed');
      final resumed = SyncClient(dest, client.base)..token = client.token;
      try {
        if ((await resumed.jsonRequest('GET', '/session'))['ok'] != true) {
          throw StateError('session restore');
        }
      } finally {
        resumed.cancel();
      }
      final item = ((await source.manifest())['certificates'] as List).first;
      final part = File('${b.dataDir}/sync-staging/${item['sha256']}.part');
      await part.parent.create(recursive: true);
      await part.writeAsBytes([1]);
      final r = await client.transfer(
        push: false,
        update: false,
        status: (_) {},
      );
      final repeated = await client.transfer(
        push: false,
        update: false,
        status: (_) {},
      );
      if (r['ok'] != true ||
          r['sent_files'] != 1 ||
          repeated['reused_files'] != 1 ||
          repeated['sent_files'] != 0 ||
          b.awardCount != 1 ||
          await part.exists() ||
          (await b.certs.read('test.pdf')).join() != '123') {
        throw StateError('pull');
      }
      await b.applyImport(
        awardRecords: [
          {
            'id': 'a_2',
            'name': 'upload',
            'certificate_files': ['second.pdf'],
          },
        ],
        certificates: {
          'second.pdf': [4, 5, 6, 7],
        },
      );
      final newItem = ((await dest.manifest())['certificates'] as List)
          .singleWhere((x) => x['name'] == 'second.pdf');
      final hash = newItem['sha256'] as String;
      try {
        await source.receive(
          Stream.value([4, 5]),
          'second.pdf',
          hash,
          expected: 4,
        );
      } on StateError catch (_) {}
      if (await source.uploadOffset(hash, 4) != 2) {
        throw StateError('partial missing');
      }
      final events = <String>[];
      final push = await client.transfer(
        push: true,
        update: false,
        status: events.add,
      );
      if (!events.contains('断点续传 2/4 字节') ||
          await source.uploadOffset(hash, 4) != 0 ||
          (await repo.certs.read('second.pdf')).join() != '4567') {
        throw StateError('upload resume failed');
      }
      if (push['ok'] != true || repo.awardCount != 2) throw StateError('push');
      await repo.applyImport(
        awardRecords: [
          {'id': 'a_1', 'name': 'different', 'notes': 'new notes'},
        ],
      );
      final result = await client.transfer(
        push: false,
        update: true,
        status: events.add,
        review: (plan) async {
          plan.changes
              .firstWhere((row) => row.local['id'] == 'a_1')
              .selected
              .add('notes');
          return true;
        },
      );
      if (result['ok'] != true ||
          b.getAward('a_1')!.notes != 'new notes' ||
          b.getAward('a_1')!.name != 'test' ||
          b.getAward('a_1')!.certificateFiles.single != 'test.pdf') {
        throw StateError('selected fields mismatch');
      }
      final png = img.encodePng(img.Image(width: 48, height: 32));
      const name = '测试图 + 1.png';
      await repo.applyImport(
        awardRecords: [
          {
            'name': 'gallery',
            'id': 'a_img',
            'certificate_files': [name],
          },
        ],
        certificates: {name: png},
      );
      final stored = repo.getAward('a_img')!.certificateFiles.single;
      await ensureCertificatePreview(repo.certs.path(stored));
      final gallery = await client.gallery();
      if (gallery.single['file'] != stored ||
          img.decodeJpg(Uint8List.fromList(await client.preview(stored))) ==
              null ||
          (await repo.certs.read(stored)).join() != png.join() ||
          b.getAward('a_img') != null) {
        throw StateError('preview isolation');
      }
      try {
        await client.preview('unused.png');
        throw StateError('unreferenced image read');
      } on StateError catch (e) {
        if (!e.toString().contains('未找到')) rethrow;
      }
      source.revoke(client.token);
      try {
        await client.gallery();
        throw StateError('revoked client accepted');
      } on StateError catch (e) {
        if (!e.toString().contains('尚未配对')) rethrow;
      }
      stdout.writeln(
        'Single-use code, pre-approval, preview isolation and revocation passed',
      );
      stdout.writeln(
        'PIN rejection, pairing, upload and download resume, pull, push and field review passed',
      );
    } finally {
      client.cancel();
    }
  } finally {
    await source.stop();
    await dir.delete(recursive: true);
  }
}
