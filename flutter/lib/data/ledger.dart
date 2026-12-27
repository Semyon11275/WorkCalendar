import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'android_ledger_stub.dart' if (dart.library.ui) 'android_ledger.dart';

// Each revision is a consistent pair of JSON documents. SQLite is the durable
// commit point. Legacy JSON files remain available for offline interchange.
Future<List<String>?> ledger(String path, [List<String>? write]) async {
  if (Platform.isAndroid) return androidLedger(path, write);
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA synchronous=FULL');
    db.execute(
      'CREATE TABLE IF NOT EXISTS revisions(id INTEGER PRIMARY KEY, competitions TEXT NOT NULL, awards TEXT NOT NULL)',
    );
    if (write != null) {
      db.execute('BEGIN IMMEDIATE');
      try {
        db.execute(
          'INSERT INTO revisions(competitions,awards) VALUES (?,?)',
          write,
        );
        db.execute(
          'DELETE FROM revisions WHERE id <= (SELECT max(id)-20 FROM revisions)',
        );
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
      return write;
    }
    final rows = db.select(
      'SELECT competitions, awards FROM revisions ORDER BY id DESC LIMIT 1',
    );
    return rows.isEmpty
        ? null
        : [
            rows.first['competitions'] as String,
            rows.first['awards'] as String,
          ];
  } finally {
    db.dispose();
  }
}
