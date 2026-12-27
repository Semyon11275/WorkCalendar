import 'dart:convert';
import 'dart:io';

import 'package:workcalendar/services/pair_qr.dart';

void main() {
  for (final host in ['192.168.255.251', '10.0.0.1', '172.31.0.9']) {
    final raw = 'WC1|https://$host:65535#${'a1b2c3d4' * 8}|A84Bs2cV';
    parsePairQr(raw);
    stdout.writeln(jsonEncode({'data': raw, 'matrix': pairMatrix(raw)}));
  }
}
