import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:image/image.dart' as img;

Future<void> _tail = Future<void>.value();
Future<void> ensureCertificatePreview(String path) {
  if (!RegExp(
        r'\.(png|jpe?g|webp|gif)$',
        caseSensitive: false,
      ).hasMatch(path) ||
      path.endsWith('.preview.jpg')) {
    return Future.value();
  }
  final task = _tail.then(
    (_) => Isolate.run(() {
      final source = File(path);
      final target = File('$path.preview.jpg');
      if (!source.existsSync()) return;
      if (target.existsSync() &&
          !target.lastModifiedSync().isBefore(source.lastModifiedSync())) {
        return;
      }
      final decoded = img.decodeImage(source.readAsBytesSync());
      if (decoded == null) throw const FormatException('凭证图片无法解码');
      final oriented = img.bakeOrientation(decoded);
      final preview = oriented.width > 1600 || oriented.height > 1600
          ? img.copyResize(
              oriented,
              width: oriented.width >= oriented.height ? 1600 : null,
              height: oriented.height > oriented.width ? 1600 : null,
            )
          : oriented;
      final tmp = File('$path.preview.jpg.tmp');
      tmp.writeAsBytesSync(img.encodeJpg(preview, quality: 78), flush: true);
      tmp.renameSync(target.path);
    }),
  );
  _tail = task.catchError((Object e) {
    stderr.writeln('凭证预览生成失败：$path：$e');
  });
  return _tail;
}
