import 'dart:async';
import 'package:flutter/foundation.dart';
import '../domain/household_book.dart';
import '../domain/provisions.dart';
import '../services/household_book_store.dart';
import '../services/household_cloud.dart';
import 'homi_app_controller.dart';

const toolsEnabled = bool.fromEnvironment('HOMI_HOUSEHOLD_OS');
const collaborationEnabled = bool.fromEnvironment('HOMI_HOUSEHOLD_CLOUD');

class BookController extends ChangeNotifier {
  BookController(this.app);
  final HomiAppController app;
  BookStore? store;
  HouseholdCloud? cloud;
  String? uid;
  bool ready = false, failed = false;
  int _session = 0;
  int get session => _session;
  final Map<String, Entry> _private = {};
  Iterable<Entry> get all sync* {
    yield* _private.values;
    if (cloud?.active == true) yield* cloud!.entries;
  }

  Entry? get(String id) =>
      _private[id] ?? cloud?.entries.where((e) => e.id == id).firstOrNull;
  Iterable<Entry> of(Section kind) => all.where((e) => e.kind == kind);
  bool get online => cloud?.active == true;
  String person(String id) => id.isEmpty
      ? 'Unassigned'
      : id == uid
      ? 'You'
      : cloud?.names[id] ?? 'Household member';

  Future<void> connect(
    String? user, {
    BookStore? storage,
    bool verified = false,
  }) async {
    final session = ++_session;
    uid = user;
    cloud?.dispose();
    cloud = null;
    store = null;
    ready = false;
    failed = false;
    _private.clear();
    notifyListeners();
    try {
      final db = storage ?? await BookStore.open(user);
      final rows = await db.load();
      if (session != _session) return;
      store = db;
      _private.addEntries(rows.map((e) => MapEntry(e.id, e)));
      if (collaborationEnabled && user != null && verified) {
        cloud = HouseholdCloud(user, notifyListeners)..start();
      }
      ready = true;
    } catch (_) {
      if (session == _session) failed = true;
    }
    if (session == _session) notifyListeners();
  }

  Future<void> erase() async {
    final before = uid;
    final db = store ?? await BookStore.open(uid);
    await db.eraseDevice();
    if (uid == before) await connect(before, storage: db);
  }

  Future<bool> commit(
    Iterable<Entry> changed, {
    String? operation,
    List<Entry> remove = const [],
    Map<String, Uint8List> images = const {},
  }) async {
    final db = store;
    if (db == null || !ready) {
      throw const FormatException('Wait for your records to load.');
    }
    final rows = changed.toList();
    final applied = await db.commit(
      rows,
      operation: operation,
      remove: remove,
      images: images,
    );
    if (!identical(db, store)) return false;
    if (applied) {
      for (final row in remove) {
        _private.remove(row.id);
      }
      for (final row in rows) {
        if (row.kind != Section.movement) {
          _private[row.id] = row.change({}, version: row.revision + 1);
        }
      }
      notifyListeners();
    }
    return applied;
  }

  Future<void> save(
    Entry entry, {
    Map<String, Uint8List> images = const {},
  }) async {
    if (entry.shared) {
      if (!online) throw const FormatException('Reconnect before sharing.');
      await cloud!.send('save', entry, {
        'title': entry.title,
        'kind': entry.kind.name,
        'fields': entry.fields,
      });
    } else {
      await commit([entry], images: images);
    }
  }

  Future<void> delete(Entry entry) async {
    if (entry.shared) {
      await cloud!.send('delete', entry);
      return;
    }
    await commit(
      [],
      remove: [
        entry,
        ..._private.values.where((e) => e.text('parent') == entry.id),
      ],
    );
  }

  Future<void> updateLine(
    Entry list,
    Line line,
    String action, {
    int amount = 0,
    String value = '',
    String area = 'Pantry',
    String expiry = '',
    Fields details = const {},
  }) async {
    if (list.shared) {
      await cloud!.send(action, list, {
        'line': line.id,
        'amount': amount,
        'value': value,
        'area': area,
        'expiry': expiry,
      });
      return;
    }
    if (action == 'receive') {
      final basket = Basket(all)
        ..receive(
          list,
          line.id,
          amount,
          area: area,
          expiry: expiry,
          details: details,
        );
      await commit(
        basket.writes.values,
        operation: 'receive-${list.id}-${list.revision}-${line.id}',
      );
      return;
    }
    final updated = switch (action) {
      'buy' => line.change({'bought': line.bought + amount, 'state': 'open'}),
      'substitute' => line.change({
        'replacement': value,
        'barcode': '',
        'bought': line.bought + amount,
        'state': 'open',
      }),
      'claim' => line.change({'assignee': value}),
      _ => line.change({'state': action}),
    };
    await save(
      withLines(list, list.lines.map((l) => l.id == line.id ? updated : l)),
    );
  }

  Future<bool> cook(Entry meal, Map<String, int> amounts) async {
    if (meal.flag('done')) return false;
    final basket = Basket(all);
    for (final e in amounts.entries) {
      final item = basket.lots[e.key];
      if (item == null || e.value < 0 || !item.supply.tracksQuantity) {
        throw const FormatException('Check the stock amounts.');
      }
      if (e.value > 0) {
        basket.adjust(item, stockAmount(item) - e.value, 'Cooked', meal.id);
      }
    }
    basket.put(meal.change({'done': true, 'used': amounts}));
    return commit(basket.writes.values, operation: 'cook-${meal.id}');
  }

  @override
  void dispose() {
    _session++;
    store = null;
    cloud?.dispose();
    super.dispose();
  }
}
