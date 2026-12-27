import 'dart:convert';

// A pairing QR is data only. Never open arbitrary scanned URLs.
(String, String) parsePairQr(String raw) {
  final m = RegExp(
    r'^WC1\|(https://([0-9.]+):([0-9]{1,5})#[0-9a-f]{64})\|([a-zA-Z0-9]{8})$',
  ).firstMatch(raw);
  if (m != null) {
    final parts = m[2]!.split('.');
    final port = int.parse(m[3]!);
    if (parts.length == 4 &&
        parts.every(
          (s) =>
              RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(s) &&
              int.parse(s) <= 255,
        ) &&
        port > 0 &&
        port <= 65535) {
      final a = int.parse(parts[0]), b = int.parse(parts[1]);
      if (a == 10 || a == 192 && b == 168 || a == 172 && b >= 16 && b <= 31) {
        return (m[1]!, m[4]!);
      }
    }
  }
  throw const FormatException('请扫描新版工作日历的局域网配对二维码');
}

// Fixed QR version 6-L, byte mode, mask 0. Two 68-byte blocks.
List<List<bool>> pairMatrix(String payload) {
  final bytes = ascii.encode(payload);
  if (bytes.length > 134) throw ArgumentError('二维码数据过长');
  final words = [0x40 | (bytes.length >> 4), (bytes.length & 15) << 4];
  for (final b in bytes) {
    words.last |= b >> 4;
    words.add((b & 15) << 4);
  }
  for (int i = 0; words.length < 136; i++) {
    words.add(i.isEven ? 236 : 17);
  }
  int mul(int a, int b) {
    int v = 0;
    while (b != 0) {
      if (b.isOdd) v ^= a;
      b >>= 1;
      a = (a << 1) ^ ((a & 128) != 0 ? 285 : 0);
    }
    return v;
  }

  var g = [1];
  for (int i = 0, r = 1; i < 18; i++, r = mul(r, 2)) {
    final h = [...g, 0];
    for (int j = 0; j < g.length; j++) {
      h[j + 1] ^= mul(g[j], r);
    }
    g = h;
  }
  List<int> block(int start) {
    final data = words.sublist(start, start + 68);
    final tmp = [...data, ...List.filled(18, 0)];
    for (int i = 0; i < 68; i++) {
      final v = tmp[i];
      for (int j = 0; j < 19; j++) {
        tmp[i + j] ^= mul(v, g[j]);
      }
    }
    return [...data, ...tmp.skip(68)];
  }

  final blocks = [block(0), block(68)];
  final stream = [
    for (int i = 0; i < 86; i++)
      for (final b in blocks) b[i],
  ];
  const n = 41;
  final a = List.generate(n, (_) => List<int>.filled(n, -1));
  for (int i = 0; i < n; i++) {
    a[6][i] = a[i][6] = 1 - i % 2;
  }
  void square(int x, int y, int radius) {
    for (int j = -radius; j <= radius; j++) {
      for (int i = -radius; i <= radius; i++) {
        if (y + j < 0 || x + i < 0 || y + j >= n || x + i >= n) continue;
        final d = i.abs() > j.abs() ? i.abs() : j.abs();
        a[y + j][x + i] = (d == radius - 1 || d < radius - 2 || d == 0) ? 1 : 0;
      }
    }
  }

  square(3, 3, 4);
  square(37, 3, 4);
  square(3, 37, 4);
  // alignment pattern: outer ring and centre
  for (int j = -2; j <= 2; j++) {
    for (int i = -2; i <= 2; i++) {
      a[34 + j][34 + i] = (i.abs() == 2 || j.abs() == 2 || i == 0 && j == 0)
          ? 1
          : 0;
    }
  }
  for (int i = 0; i < 15; i++) {
    final bit = (0x77c4 >> i) & 1;
    if (i < 8) {
      a[i < 6 ? i : i + 1][8] = a[8][40 - i] = bit;
    } else {
      a[8][i == 8 ? 7 : 14 - i] = a[26 + i][8] = bit;
    }
  }
  a[33][8] = 1;
  int k = 0;
  bool up = true;
  for (int x = 40; x >= 1; x -= 2) {
    if (x == 6) x--;
    for (int j = 0; j < n; j++) {
      final y = up ? 40 - j : j;
      for (int c = x; c >= x - 1; c--) {
        if (a[y][c] != -1) continue;
        final bit = k < 1376 ? (stream[k ~/ 8] >> (7 - k % 8)) & 1 : 0;
        a[y][c] = bit ^ ((c + y).isEven ? 1 : 0);
        k++;
      }
    }
    up = !up;
  }
  assert(k == 1383);
  return [
    for (final row in a) [for (final v in row) v == 1],
  ];
}
