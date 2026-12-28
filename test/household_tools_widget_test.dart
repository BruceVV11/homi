import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homi/src/domain/household_book.dart';
import 'package:homi/src/features/household/household_tools.dart';
import 'package:homi/src/services/household_book_store.dart';
import 'package:homi/src/state/homi_app_controller.dart';
import 'package:homi/src/state/household_book_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late BookController book;
  late BookStore store;
  setUp(() async {
    book = BookController(HomiAppController());
    store = await BookStore.open(
      null,
      path: inMemoryDatabasePath,
      factory: databaseFactoryFfi,
    );
    await book.connect(null, storage: store);
  });
  tearDown(() async {
    book.app.dispose();
    book.dispose();
    await store.db.close();
  });
  Future<void> host(WidgetTester tester, Destination dest) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BookScope(notifier: book, child: ToolLinks(dest)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(
    WidgetTester tester,
    String text, {
    bool save = false,
  }) async {
    final finder = find.text(text).last;
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    if (save) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
    }
    await tester.pumpAndSettle();
  }

  testWidgets('large text keeps all five sets of tool links reachable', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final destination in Destination.values) {
      await host(tester, destination);
      final controls = find.byType(ActionChip);
      expect(controls, findsWidgets);
      for (var index = 0; index < controls.evaluate().length; index++) {
        final control = controls.at(index);
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        expect(control.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('a nearby action must match the active alert and its errand', (
    tester,
  ) async {
    await host(tester, Destination.supplies);
    final context = tester.element(find.byType(ToolLinks));
    book.locationEligible = true;
    final target = Entry(Section.saved, 'Bag');
    final place = Entry(
      Section.reminder,
      'Shop',
      fields: {'target': target.id, 'enabled': true},
    );
    final alert = Entry(
      Section.preference,
      'Alert',
      id: 'opportunity',
      fields: {'place': place.id, 'token': 'new', 'record': target.id},
    );
    await tester.runAsync(() async {
      await book.commit([target, place, alert]);
      await openOpportunity(context, book, 'old', 'later');
      expect(book.get('opportunity')!.date('until'), isNull);
      await openOpportunity(context, book, 'new', 'later');
      final until = book.get('opportunity')!.date('until');
      expect(until, isNotNull);
      await book.delete(book.get(target.id)!);
      await openOpportunity(context, book, 'new', 'today');
      expect(book.get('opportunity')!.date('until'), until);
    });
    await tester.pumpAndSettle();
  });

  testWidgets(
    'compact shopping flow creates, pastes, buys and separately receives',
    (tester) async {
      await host(tester, Destination.supplies);
      await tap(tester, 'Shopping');
      await tap(tester, 'New list');
      await tester.enterText(find.byType(TextFormField).first, 'Weekly');
      await tap(tester, 'Save', save: true);
      await tap(tester, 'Paste');
      await tester.enterText(
        find.byType(TextFormField).first,
        '2 L Milk\n1 loaf Bread',
      );
      await tap(tester, 'Add items', save: true);
      expect(find.text('Milk · 2 L'), findsOneWidget);
      await tap(tester, 'Milk · 2 L');
      await tap(tester, 'Purchased');
      await tap(tester, 'Confirm purchase', save: true);
      expect(book.of(Section.stock), isEmpty);
      await tap(tester, 'Milk · 2 L');
      await tap(tester, 'Receive into storage');
      await tap(tester, 'Confirm receipt', save: true);
      expect(book.of(Section.stock).single.supply.quantity, 2);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'receipt review excludes fees, adds only confirmed goods and records a private payment',
    (tester) async {
      await host(tester, Destination.supplies);
      await tap(tester, 'Import');
      await tap(tester, 'Paste or type');
      await tester.enterText(
        find.byType(TextFormField).first,
        'Shop\nInvoice #A012\n2 L Milk 30.00\nDelivery fee 5.00\nTotal 35.00',
      );
      await tap(tester, 'Review delivery');
      expect(book.of(Section.stock), isEmpty);
      await tap(tester, 'Confirm received goods');
      await tap(tester, 'Record this total as a paid grocery expense');
      await tap(tester, 'Review');
      expect(book.of(Section.stock), isEmpty);
      await tap(tester, 'Receive goods', save: true);
      expect(book.of(Section.stock).single.supply.quantity, 2);
      expect(book.of(Section.receipt).single.text('reference'), 'A012');
      expect(book.of(Section.bill).single.number('amount'), 3500);
      expect(book.of(Section.payment).single.number('amount'), 3500);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('changing profiles hides the previously open private form', (
    tester,
  ) async {
    await host(tester, Destination.supplies);
    await tap(tester, 'Shopping');
    await tap(tester, 'New list');
    await tester.enterText(find.byType(TextFormField).first, 'Private name');
    await tester.runAsync(
      () => book.connect('next', storage: BookStore(store.db, 'account:next')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private name'), findsNothing);
    expect(find.text('Access changed. Open the record again.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'private health content is excluded from Search, briefing and calendar',
    (tester) async {
      final now = DateTime.now();
      await tester.runAsync(
        () => book.save(
          Entry(
            Section.health,
            'Sensitive detail',
            fields: {'date': dayKey(now), 'notify': true},
          ),
        ),
      );
      expect(
        agenda(book, midnight(now), now.add(const Duration(days: 2))),
        isEmpty,
      );
      await host(tester, Destination.overview);
      expect(find.text('Sensitive detail'), findsNothing);
      await tap(tester, 'Search');
      await tester.enterText(find.byType(TextField).first, 'Sensitive');
      await tester.pumpAndSettle();
      expect(find.text('Sensitive detail'), findsNothing);
    },
  );
  testWidgets('month and agenda project the same private event', (
    tester,
  ) async {
    await tester.runAsync(
      () => book.save(
        Entry(
          Section.event,
          'Exam',
          fields: {'date': dayKey(DateTime.now()), 'allDay': true},
        ),
      ),
    );
    await host(tester, Destination.overview);
    await tap(tester, 'Calendar');
    expect(find.text('Exam'), findsOneWidget);
    await tap(tester, 'Month');
    expect(find.text('Exam'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
