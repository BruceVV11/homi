import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../domain/household_book.dart';

/// Adds transactions only for the interconnected tools. Build 22 preferences,
/// local identity and the existing household mutation journal stay untouched.
class BookStore {
  BookStore(this.db, this.scope);
  final Database db;
  final String scope;
  static const name = 'homi-household-v1.db';

  static Future<BookStore> open(
    String? uid, {
    DatabaseFactory? factory,
    String path = name,
  }) async {
    final driver = factory ?? databaseFactory;
    final db = await driver.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE records(owner TEXT, id TEXT, kind TEXT, rev INTEGER, payload TEXT, PRIMARY KEY(owner,id))',
          );
          await db.execute('CREATE INDEX by_kind ON records(owner,kind)');
          await db.execute(
            'CREATE TABLE operations(owner TEXT, id TEXT, PRIMARY KEY(owner,id))',
          );
          await db.execute(
            'CREATE TABLE photos(owner TEXT, id TEXT, slot TEXT, image BLOB, PRIMARY KEY(owner,id,slot))',
          );
        },
      ),
    );
    return BookStore(db, uid == null ? 'device' : 'account:$uid');
  }

  static Entry _read(Map<String, Object?> row) =>
      Entry.fromJson(jsonDecode(row['payload'] as String));
  Future<List<Entry>> load() async => (await db.query(
    'records',
    where: 'owner=? AND kind != ?',
    whereArgs: [scope, Section.movement.name],
    orderBy: 'rowid',
  )).map(_read).toList();
  Future<List<Entry>> history(String stock) async => (await db.query(
    'records',
    where: "owner=? AND kind='movement' AND id LIKE ?",
    whereArgs: [scope, '$stock:%'],
    orderBy: 'rowid DESC',
    limit: 100,
  )).map(_read).toList();

  Future<Uint8List?> photo(String id, String slot) async =>
      (await db.query(
            'photos',
            columns: ['image'],
            where: 'owner=? AND id=? AND slot=?',
            whereArgs: [scope, id, slot],
          )).firstOrNull?['image']
          as Uint8List?;

  Future<bool> commit(
    List<Entry> changes, {
    String? operation,
    List<Entry> remove = const [],
    Map<String, Uint8List> images = const {},
  }) async {
    if (images.isNotEmpty && changes.isEmpty) {
      throw ArgumentError('Missing attachment owner');
    }
    return db.transaction((tx) async {
      for (final row in changes.where(
        (r) => r.kind == Section.preference && r.id.startsWith('pending-'),
      )) {
        if ((await tx.query(
          'operations',
          where: 'owner=? AND id=?',
          whereArgs: [scope, row.text('operation')],
        )).isNotEmpty) {
          throw const FormatException('This change was already processed.');
        }
      }
      if (operation != null) {
        if ((await tx.query(
          'operations',
          where: 'owner=? AND id=?',
          whereArgs: [scope, operation],
        )).isNotEmpty) {
          return false;
        }
        await tx.insert('operations', {'owner': scope, 'id': operation});
      }
      for (final row in [...changes, ...remove]) {
        if (row.shared) {
          throw StateError(
            'Household writes require a confirmed server transaction.',
          );
        }
        final key = row.kind == Section.movement
            ? '${row.text('stock')}:${row.id}'
            : row.id;
        final previous = (await tx.query(
          'records',
          columns: ['rev', 'kind'],
          where: 'owner=? AND id=?',
          whereArgs: [scope, key],
        )).firstOrNull;
        if ((previous?['rev'] ?? 0) != row.revision ||
            (previous != null && previous['kind'] != row.kind.name)) {
          throw const FormatException(
            'This record changed. Open it again to review the latest version.',
          );
        }
        if (remove.contains(row)) {
          for (final table in ['records', 'photos']) {
            await tx.delete(
              table,
              where: 'owner=? AND id=?',
              whereArgs: [scope, key],
            );
          }
          if (row.kind == Section.stock || row.kind == Section.responsibility) {
            await tx.delete(
              'records',
              where: "owner=? AND kind='movement' AND id LIKE ?",
              whereArgs: [scope, '$key:%'],
            );
          }
          continue;
        }
        final version = row.revision + 1;
        final payload = jsonEncode(row.change({}, version: version).toJson());
        if (payload.length > 128000) {
          throw const FormatException('Split this entry into smaller parts.');
        }
        await tx.insert('records', {
          'owner': scope,
          'id': key,
          'kind': row.kind.name,
          'rev': version,
          'payload': payload,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final image in images.entries) {
        if (image.value.length > 2000000) {
          throw const FormatException('Use a smaller photo.');
        }
        await tx.insert('photos', {
          'owner': scope,
          'id': changes.first.id,
          'slot': image.key,
          'image': image.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      return true;
    });
  }

  Future<void> eraseDevice() async {
    await db.transaction((tx) async {
      for (final table in ['records', 'operations', 'photos']) {
        await tx.delete(table);
      }
    });
  }
}
