import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homi/src/domain/homi_household.dart';
import 'package:homi/src/domain/household_book.dart';
import 'package:homi/src/domain/provisions.dart';
import 'package:homi/src/domain/supply_item.dart';
import 'package:homi/src/services/household_book_store.dart';
import 'package:homi/src/services/household_cloud.dart';
import 'package:homi/src/state/homi_app_controller.dart';
import 'package:homi/src/state/household_book_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InterruptedHousehold extends HouseholdCloud {
  _InterruptedHousehold(String id) : super('owner', () {}) {
    home = HomiHousehold(
      id: id,
      name: 'Test',
      ownerUid: 'owner',
      memberUids: const ['owner'],
      pendingInviteUids: const [],
      memberLimit: 2,
    );
    active = true;
  }

  final requests = <Fields>[];
  bool dropReply = false;

  @override
  Future<void> send(
    String action,
    Entry target, [
    Fields args = const {},
  ]) async {
    requests.add({
      'action': action,
      'id': target.id,
      'revision': target.revision,
      'args': args,
    });
    if (dropReply) throw const SocketException('Lost connection');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  for (final conflict in [false, true]) {
    test('retry after a lost meal reply preserves the original intent '
        '(concurrent local edit: $conflict)', () async {
      final app = HomiAppController();
      final book = BookController(app);
      final db = await BookStore.open(
        'owner',
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      addTearDown(() async {
        book.dispose();
        app.dispose();
        await db.db.close();
      });
      await book.connect('owner', storage: db);
      final first = _InterruptedHousehold('home')..dropReply = true;
      book.cloud = first;
      final meal = Entry(Section.meal, 'Dinner');
      await book.save(meal);
      final original = book.get(meal.id)!;
      await expectLater(
        book.finishTogether(
          'consume',
          Entry(Section.meal, 'Dinner', id: meal.id),
          {
            'lots': [
              {'id': 'milk', 'revision': 3, 'amount': 500},
            ],
          },
          [
            original.change({'done': true}),
          ],
          'cook-${meal.id}',
        ),
        throwsA(isA<SocketException>()),
      );
      expect(book.get(meal.id)!.flag('done'), isFalse);
      await book.connect('owner', storage: db);
      final pending = book.pending.single;
      final other = _InterruptedHousehold('other');
      book.cloud = other;
      await expectLater(book.retry(pending), throwsFormatException);
      expect(other.requests, isEmpty);
      other.dispose();
      final home = _InterruptedHousehold('home');
      book.cloud = home;
      if (conflict) {
        await book.save(book.get(meal.id)!.change({'servings': 4}));
        await expectLater(book.retry(pending), throwsFormatException);
        expect(book.pending.single.id, pending.id);
        expect(book.get(meal.id)!.number('servings'), 4);
        expect(book.get(meal.id)!.flag('done'), isFalse);
      } else {
        expect(await book.retry(pending), isTrue);
        await expectLater(book.retry(pending), throwsFormatException);
        expect(book.pending, isEmpty);
        expect(book.get(meal.id)!.flag('done'), isTrue);
      }
      expect(home.requests.single, first.requests.single);
    });
  }
  test(
    'a private completion survives restart, is isolated and settles once',
    () async {
      final app = HomiAppController();
      final book = BookController(app);
      final db = await BookStore.open(
        'owner',
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      addTearDown(() async {
        book.dispose();
        app.dispose();
        await db.db.close();
      });
      await book.connect('owner', storage: db);
      final receipt = Entry(Section.receipt, 'Shop');
      final draft = Entry(
        Section.preference,
        'Shop',
        id: 'pending-${receipt.id}',
        fields: {
          'action': 'receipt',
          'operation': receipt.id,
          'home': 'first',
          'personal': [receipt.toJson()],
        },
      );
      await book.commit([draft]);
      final old = book.pending.single;
      final switching = book.connect(
        'another',
        storage: BookStore(db.db, 'account:another'),
      );
      expect(book.all, isEmpty);
      await switching;
      expect(book.pending, isEmpty);
      expect(await book.settle(old), isFalse);
      await book.connect('owner', storage: db);
      expect(book.get(receipt.id), isNull);
      final reloaded = book.pending.single;
      await expectLater(book.retry(reloaded), throwsFormatException);
      expect(await book.settle(reloaded), isTrue);
      expect(await book.settle(reloaded), isFalse);
      expect(book.pending, isEmpty);
      await book.connect('owner', storage: db);
      expect(book.of(Section.receipt).single.id, receipt.id);
      await expectLater(book.commit([draft]), throwsFormatException);
    },
  );
  test(
    'moving personal legacy stock preserves unmeasured status, icon and scope',
    () async {
      SharedPreferences.setMockInitialValues({
        'homi.supplies.items': [
          const SupplyItem(
            id: 'a',
            name: 'Milk',
            category: 'Fridge',
            status: SupplyStatus.runningLow,
            iconKey: 'milk',
          ).encode(),
        ],
      });
      final app = HomiAppController();
      await app.load();
      final book = BookController(app);
      final store = await BookStore.open(
        null,
        path: inMemoryDatabasePath,
        factory: databaseFactoryFfi,
      );
      await book.connect(null, storage: store);
      final original = app.supplies.single;
      await book.moveSupply(original, 'Fridge');
      expect(app.supplies, isEmpty);
      await book.connect(null, storage: store);
      final migrated = book.of(Section.stock).single.supply;
      expect(migrated.quantity, isNull);
      expect(migrated.iconKey, 'milk');
      expect(migrated.status, SupplyStatus.runningLow);
      await app.setLocalOnly(false);
      await expectLater(
        book.moveSupply(original, 'Freezer'),
        throwsFormatException,
      );
      book.dispose();
      app.dispose();
      await store.db.close();
    },
  );
  test('paste, clean export, retail identifier and duplicate detection', () {
    final list = addLines(
      Entry(Section.list, 'Weekly'),
      parseLines('2 L Milk\n1 loaf Bread\nEggs'),
    );
    expect(
      shoppingText(list),
      'Weekly\n• Milk × 2 L\n• Bread × 1 loaf\n• Eggs × 1 item',
    );
    expect(() => addLines(list, parseLines('1 l milk')), throwsFormatException);
    expect(gtin('4006381333931'), '04006381333931');
    expect(() => gtin('4006381333932'), throwsFormatException);
    expect(() => fixed('0.0001'), throwsFormatException);
  });

  test(
    'local purchase, partial receipt, restart, meal, consumption, stale edit and isolation',
    () async {
      final temp = await Directory.systemTemp.createTemp('homi-db');
      final path = '${temp.path}/local.db';
      Future<BookStore> open(String? uid) =>
          BookStore.open(uid, factory: databaseFactoryFfi, path: path);
      final app = HomiAppController();
      final c = BookController(app);
      addTearDown(() async {
        await c.store?.db.close();
        c.dispose();
        app.dispose();
        await databaseFactoryFfi.deleteDatabase(path);
        await temp.delete();
      });
      await c.connect(null, storage: await open(null));
      final list = addLines(
        Entry(Section.list, 'Friday'),
        parseLines('2 L Milk'),
      );
      await c.save(list);
      Entry current() => c.get(list.id)!;
      await c.updateLine(
        current(),
        current().lines.single,
        'buy',
        amount: 1500,
      );
      expect(c.of(Section.stock), isEmpty);
      final checked = current();
      await c.updateLine(
        checked,
        checked.lines.single,
        'receive',
        amount: 1000,
        area: 'Fridge',
      );
      await c.updateLine(
        checked,
        checked.lines.single,
        'receive',
        amount: 1000,
        area: 'Fridge',
      );
      expect(current().lines.single.waiting, 500);
      expect(current().lines.single.outstanding, 500);
      expect(c.of(Section.stock).single.supply.quantity, 1);
      await c.store!.db.close();
      await c.connect(null, storage: await open(null));
      expect(current().lines.single.received, 1000);
      final milk = c.of(Section.stock).single;
      await c.save(milk.change({'minimum': 500}));
      final recipe = withLines(
        Entry(Section.recipe, 'Porridge'),
        parseLines('500 ml Milk\n100 g Oats'),
      );
      final needs = ingredients(recipe, 1, c.all, DateTime.now());
      expect(needs.first.deductions[milk.id], 500);
      expect(needs.last.missing, 100000);
      final meal = Entry(Section.meal, 'Breakfast');
      await c.save(meal);
      final pending = c.get(meal.id)!;
      expect(await c.cook(pending, needs.first.deductions), isTrue);
      expect(await c.cook(pending, needs.first.deductions), isFalse);
      expect(c.get(milk.id)!.supply.status, SupplyStatus.runningLow);
      expect((await c.store!.history(milk.id)).length, 2);
      final other = Entry(Section.event, 'Other');
      await expectLater(c.commit([other, milk]), throwsFormatException);
      await c.connect('other', storage: await open('other'));
      expect(c.all, isEmpty);
      await c.connect(null, storage: await open(null));
      expect(c.get(other.id), isNull);
      expect(stockAmount(c.get(milk.id)!), 500);
      await c.erase();
      expect(c.all, isEmpty);
      expect(await c.store!.history(milk.id), isEmpty);
    },
  );
  test('month ends retain anchor and minor units remain currency specific', () {
    final internet = Entry(
      Section.bill,
      'Internet',
      fields: {'date': '2028-01-31', 'frequency': 'Monthly', 'amount': 50000},
    );
    final dates = occurrences(
      internet,
      DateTime(2028),
      DateTime(2028, 4),
    ).toList();
    expect(dates.map((d) => d.day), [31, 29, 31]);
    expect(billCost(internet, dates[1]) + minor('699', 'ZAR'), 119900);
    expect(minor('450', 'JPY'), 450);
    expect(minor('0.075', 'KWD'), 75);
    expect(() => minor('1.111', 'ZAR'), throwsFormatException);
  });
  test('joined OCR units match typed quantities without stripping brands', () {
    final receipt = ReceiptDraft.parse(
      'Shop\nInvoice #A012\n2L Milk 30.00\nTotal 30.00',
    );
    final item = Line.fromJson(receipt.rows.single);
    expect(item.identity, Line.parse('2 L Milk').identity);
    expect(item.amount, 2000);
    expect(item.unit, SupplyUnit.litre);
    expect(Line.parse('1,5kg Flour').amount, 1500);
    expect(Line.parse('500mL Milk').unit, SupplyUnit.millilitre);
    expect(Line.parse('3M Tape').name, '3M Tape');
    expect(Line.parse('7UP Lemon').name, '7UP Lemon');
    expect(Line.parse('2L').name, '2L');
    expect(Line.parse('2x Bottles').amount, 2000);
  });
  test(
    'receipt exclusions, normalised reference, incompatible units and expiry',
    () {
      final draft = ReceiptDraft.parse(
        'Shop\nOrder 1234\n2 L Milk 30.00\nDelivery 15.00\nRefund -5.00\nTOTAL R40.00',
      );
      expect(draft.rows.where((e) => !e['excluded']), hasLength(1));
      expect(draft.total, '40.00');
      expect(
        receiptId('SHOP', '1234', '', []),
        receiptId('shop', draft.reference, '2026-12-10', draft.rows),
      );
      final stock = Basket([])
        ..credit(Line.parse('2 L Milk'), 2000, 'a', expiry: '2025-01-01')
        ..credit(Line.parse('3 L Milk'), 3000, 'b', expiry: '2028-01-01');
      expect(stock.lots.length, 2);
      final recipe = withLines(
        Entry(Section.recipe, 'Soup'),
        parseLines('4 L Milk\n1 kg Milk'),
      );
      final rows = ingredients(recipe, 1, stock.lots.values, DateTime(2027));
      expect(rows.map((r) => r.missing), [1000, 1000]);
    },
  );
  test(
    'cooldown across stores, daily cap, quiet hours, snooze and revocation',
    () {
      const rules = ShoppingWindow();
      final t = DateTime(2026, 12, 1, 9);
      bool allow(
        DateTime now,
        List<DateTime> past, {
        bool permission = true,
        bool fresh = true,
        DateTime? snooze,
      }) => rules.permits(
        now,
        past,
        enabled: true,
        permission: permission,
        dwell: true,
        fresh: fresh,
        eligible: true,
        snooze: snooze,
      );
      expect(allow(t, []), isTrue);
      expect(allow(t, [t.subtract(const Duration(hours: 3))]), isFalse);
      expect(allow(t, [t.subtract(const Duration(hours: 4))]), isTrue);
      expect(
        allow(t.add(const Duration(hours: 9)), [
          t,
          t.add(const Duration(hours: 4)),
        ]),
        isFalse,
      );
      expect(allow(t.add(const Duration(hours: 12)), []), isFalse);
      expect(allow(t, [], snooze: t.add(const Duration(minutes: 20))), isFalse);
      expect(allow(t, [], permission: false), isFalse);
      expect(allow(t, [], fresh: false), isFalse);
    },
  );
}
