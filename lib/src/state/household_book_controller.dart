import 'dart:async';
import 'package:flutter/foundation.dart';
import '../domain/household_book.dart';
import '../domain/provisions.dart';
import '../domain/supply_item.dart';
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
  bool locationEligible = false;
  Future<void> Function()? requestLocation;
  Future<void> Function()? clearOpportunity;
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
  Iterable<Entry> get pending => _private.values.where(
    (e) => e.kind == Section.preference && e.id.startsWith('pending-'),
  );

  // A shared delivery or cooking action also has a private result. Persist
  // that intent before the RPC so a lost response cannot strand the receipt
  // or cause a fresh deduction. Retries require an explicit user action.
  Future<bool> finishTogether(
    String action,
    Entry target,
    Fields args,
    List<Entry> personal,
    String operation,
  ) async {
    final service = cloud;
    final home = service?.home?.id;
    if (!online || home == null || !['consume', 'receipt'].contains(action)) {
      throw const FormatException('Reconnect to your household.');
    }
    final key = 'pending-$operation';
    if (get(key) != null) {
      throw const FormatException('Review the pending change in Supplies.');
    }
    final draft = Entry(
      Section.preference,
      personal.first.title,
      id: key,
      fields: {
        'action': action,
        'operation': operation,
        'home': home,
        'target': target.id,
        'revision': target.revision,
        'args': args,
        'personal': personal.map((e) => e.toJson()).toList(),
      },
    );
    if (!await commit([draft]) || service != cloud) return false;
    return retry(get(key)!);
  }

  Future<bool> retry(Entry draft) async {
    final service = cloud;
    final action = draft.text('action');
    if (!online ||
        service == null ||
        service.home?.id != draft.text('home') ||
        !pending.contains(draft) ||
        !['consume', 'receipt'].contains(action)) {
      throw const FormatException('Reconnect to the original household.');
    }
    final target = Entry(
      action == 'receipt' ? Section.list : Section.meal,
      draft.title,
      id: draft.text('target'),
      revision: draft.number('revision'),
    );
    await service.send(action, target, Fields.from(draft.fields['args']));
    if (service != cloud || service.home?.id != draft.text('home')) {
      return false;
    }
    return settle(draft);
  }

  @visibleForTesting
  Future<bool> settle(Entry draft) async {
    if (!pending.contains(draft)) return false;
    return commit(
      draft.rows('personal').map(Entry.fromJson),
      operation: draft.text('operation'),
      remove: [draft],
    );
  }

  Future<void> moveSupply(SupplyItem original, String area) async {
    if (!app.canMovePersonalSupplies || uid != null || area.trim().isEmpty) {
      throw const FormatException('Only personal device records may be moved.');
    }
    final id = 'legacy-${fingerprint(original.id)}';
    final source = fingerprint(original.toJson());
    final existing = get(id);
    if (existing != null && existing.text('original') != source) {
      throw const FormatException('The original changed. Check both records.');
    }
    final quantity = original.quantity;
    if (quantity != null &&
        (quantity > 999999.999 ||
            (quantity * 1000 - (quantity * 1000).round()).abs() > .000001)) {
      throw const FormatException(
        'This amount needs more precision. Keep it in Supplies.',
      );
    }
    final expiry = original.expiryDate == null
        ? ''
        : dayKey(original.expiryDate!);
    final next = Entry(
      Section.stock,
      original.name,
      id: id,
      fields: {
        ...original.toJson(),
        'area': area.trim(),
        'expiryDate': expiry,
        'original': source,
        if (quantity != null) 'milli': (quantity * 1000).round(),
      },
    );
    if (existing == null) {
      final key = lotKey(stockLine(next), area, expiry);
      if (of(Section.stock).any(
        (e) =>
            lotKey(stockLine(e), e.text('area'), e.text('expiryDate')) == key,
      )) {
        throw const FormatException(
          'Check this batch in Storage before moving it.',
        );
      }
      await commit([next]);
    }
    if (get(id)?.text('original') == source) {
      await app.finishSupplyMove(original);
    }
  }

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
    locationEligible = user != null && verified;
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
    final session = _session;
    final verified = locationEligible;
    final db = store ?? await BookStore.open(uid);
    await db.eraseDevice();
    if (session == _session) {
      await connect(uid, storage: db, verified: verified);
    }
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

  Future<void> cookShared(Entry meal, Map<String, int> amounts) async {
    final service = cloud;
    if (!online || service == null || meal.flag('done')) {
      throw const FormatException('Review the latest stock.');
    }
    final lots = <Fields>[];
    for (final amount in amounts.entries) {
      final item = get(amount.key);
      if (item == null ||
          !item.shared ||
          amount.value < 0 ||
          amount.value > stockAmount(item)) {
        throw const FormatException('Review the household amounts.');
      }
      if (amount.value > 0) {
        lots.add({
          'id': item.id,
          'revision': item.revision,
          'amount': amount.value,
        });
      }
    }
    final record = Entry(Section.meal, meal.title, id: meal.id);
    await finishTogether(
      'consume',
      record,
      {'lots': lots},
      [
        meal.change({'done': true, 'used': amounts}),
      ],
      'cook-${meal.id}',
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
