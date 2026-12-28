import 'package:flutter_test/flutter_test.dart';
import 'package:homi/src/domain/household_book.dart';
import 'package:homi/src/domain/provisions.dart';
import 'package:homi/src/features/household/household_tools.dart';
import 'package:homi/src/services/household_book_store.dart';
import 'package:homi/src/state/homi_app_controller.dart';
import 'package:homi/src/state/household_book_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late BookStore store;
  late BookController book;
  setUp(() async {
    store = await BookStore.open(
      'owner',
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    book = BookController(HomiAppController());
    await book.connect('owner', storage: store);
  });
  tearDown(() async {
    book.app.dispose();
    book.dispose();
    await store.db.close();
  });

  test(
    'bills project once, payment and reversal affect just one occurrence',
    () async {
      final start = DateTime(2028, 1);
      final end = DateTime(2028, 4);
      final bills = [
        for (final amount in ['500', '699'])
          Entry(
            Section.bill,
            'Example $amount',
            fields: {
              'date': '2028-01-31',
              'frequency': 'Monthly',
              'amount': minor(amount, 'ZAR'),
              'currency': 'ZAR',
              'notify': true,
            },
          ),
      ];
      await book.commit(bills);
      final rows = agenda(book, start, end);
      expect(rows.length, 6);
      expect(rows.where((r) => r.date.month == 2).map((r) => r.date.day), [
        29,
        29,
      ]);
      expect(
        rows
            .where((r) => r.date.month == 1)
            .fold<int>(0, (sum, row) => sum + billCost(row.entry!, row.date)),
        119900,
      );
      final paid = paidEntry(bills.first, DateTime(2028, 2, 29));
      await book.save(paid);
      expect(agenda(book, start, end).length, 5);
      await expectLater(book.save(paid), throwsFormatException);
      await book.delete(book.get(paid.id)!);
      expect(agenda(book, start, end).length, 6);
    },
  );

  test('reminders combine matching times before keeping the next 20', () async {
    final start = DateTime(2028, 4, 1, 9);
    await book.commit([
      for (int i = 24; i >= 0; i--)
        Entry(
          Section.event,
          'Event $i',
          fields: {
            'date': start.add(Duration(days: i == 1 ? 0 : i)).toIso8601String(),
            'notify': true,
          },
        ),
    ]);
    final schedule = toolReminders(
      book,
      start.subtract(const Duration(hours: 1)),
    );
    expect(schedule.length, 20);
    expect(schedule.first, start);
    expect(schedule.last, DateTime(2028, 4, 21, 9));
  });

  test(
    'the scheduler removes quiet and inaccessible reminders on a scope change',
    () async {
      final now = DateTime(2028, 4, 1, 7);
      await book.commit([
        for (final hour in ['07', '09', '21'])
          Entry(
            Section.event,
            'Event $hour',
            fields: {'date': '2028-04-01T$hour:30:00', 'notify': true},
          ),
      ]);
      expect(toolReminders(book, now), [DateTime(2028, 4, 1, 9, 30)]);
      await book.connect(
        'another',
        storage: BookStore(store.db, 'account:another'),
      );
      expect(toolReminders(book, now), isEmpty);
    },
  );

  test(
    'ranked recipes use oldest compatible batches once and independently',
    () {
      Entry batch(String expiry) => Entry(
        Section.stock,
        'Milk',
        fields: {
          'unit': 'litre',
          'quantity': 1.0,
          'milli': 1000,
          'status': 'okay',
          'expiryDate': expiry,
        },
      );
      final first = batch('2028-04-01'), last = batch('');
      final stock = IngredientStock([
        last,
        batch('2028-03-31'),
        first,
      ], DateTime(2028, 4, 1));
      final recipe = withLines(
        Entry(Section.recipe, 'Pudding'),
        parseLines('750 ml milk\n1.5 L MILK'),
      );
      for (var i = 0; i < 2; i++) {
        final portions = stock.match(recipe, 1);
        expect(portions.first.deductions, {first.id: 750});
        expect(portions.last.deductions, {first.id: 250, last.id: 1000});
        expect(portions.last.missing, 250);
      }
    },
  );

  test(
    'large personal inventory keeps history out of the initial projection',
    () async {
      final lots = [
        for (var i = 0; i < 500; i++)
          Entry(
            Section.stock,
            'Rice $i',
            fields: {
              'unit': 'gram',
              'quantity': 200,
              'milli': 200000,
              'area': 'Pantry',
              'status': 'okay',
              'expiryDate': '2028-04-12',
            },
          ),
      ];
      final history = [
        for (final e in lots) movement(e, 0, 'Received', 'review'),
      ];
      await store.commit([...lots, ...history]);
      final clock = Stopwatch()..start();
      await book.connect('owner', storage: store);
      final loaded = clock.elapsedMicroseconds;
      expect(book.all.length, 500);
      expect(book.of(Section.movement), isEmpty);
      final day = DateTime(2028, 4, 1);
      final rows = agenda(book, day, DateTime(2028, 5));
      final projected = clock.elapsedMicroseconds;
      expect(rows.length, 500);
      final recipe = withLines(
        Entry(Section.recipe, 'Rice'),
        parseLines('100 g Rice 499'),
      );
      final match = ingredients(recipe, 1, book.of(Section.stock), day).single;
      expect(match.missing, 0);
      expect(match.deductions.keys.single, lots.last.id);
      final matched = clock.elapsedMicroseconds;
      expect((await store.history(lots.last.id)).length, 1);
      // Measurements are diagnostic. Machine speed is not a correctness gate.
      // ignore: avoid_print
      print(
        '500 lots + 500 movements, in-memory FFI. Load ${loaded}us, '
        'agenda ${projected - loaded}us, matching ${matched - projected}us.',
      );
    },
  );
}
