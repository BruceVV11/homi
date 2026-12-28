part of 'household_tools.dart';

Entry paidEntry(Entry bill, DateTime due) => Entry(
  Section.payment,
  bill.title,
  id: paymentId(bill, due),
  fields: {
    'parent': bill.id,
    'date': dayKey(due),
    'recorded': _today(),
    'amount': billCost(bill, due),
    'currency': bill.text('currency'),
  },
);

typedef Appointment = ({
  String source,
  String title,
  DateTime date,
  Entry? entry,
});
List<Appointment> agenda(
  BookController book,
  DateTime start,
  DateTime end, {
  bool health = false,
}) {
  final rows = <Appointment>[];
  void add(String source, String title, DateTime? time, [Entry? e]) {
    if (time != null && !time.isBefore(start) && time.isBefore(end)) {
      rows.add((source: source, title: title, date: time, entry: e));
    }
  }

  for (final e in book.all) {
    if (e.flag('archived') || e.flag('done')) continue;
    if (e.kind == Section.stock) {
      add('Expiry', e.title, e.supply.expiryDate, e);
      continue;
    }
    if (e.kind == Section.asset) {
      add('Warranty', e.title, e.date('warranty'), e);
      add('Return', e.title, e.date('return'), e);
    }
    if (e.kind == Section.vehicle) {
      add('Licence', e.title, e.date('licence'), e);
    }
    if (e.kind == Section.health && !health) continue;
    if (e.kind == Section.list && e.text('frequency', 'Once') == 'Once') {
      continue;
    }
    if (![
      Section.list,
      Section.saved,
      Section.event,
      Section.meal,
      Section.project,
      Section.bill,
      Section.vehicle,
      Section.asset,
      Section.pet,
      Section.health,
      Section.responsibility,
    ].contains(e.kind)) {
      continue;
    }
    for (final d in occurrences(e, start, end)) {
      if (e.kind == Section.bill && book.get(paymentId(e, d)) != null) continue;
      if (e.kind == Section.list && d == e.date('date')) continue;
      final source = e.kind == Section.event
          ? (e.shared ? 'Household' : 'Personal')
          : _labels[e.kind] ?? e.kind.name;
      add(source, e.title, d, e);
    }
  }
  for (final t in book.app.tasks) {
    if (!t.completed) add('Tasks', t.title, t.dueAt);
  }
  for (final t in book.app.routines) {
    add('Routines', t.title, t.nextDueAt);
  }
  for (final s in book.app.supplies) {
    add('Expiry', s.name, s.expiryDate);
  }
  for (final a in book.app.homeThings) {
    add('Service', a.name, a.nextServiceDate);
    add('Warranty', a.name, a.warrantyUntil);
  }
  rows.sort((a, b) => a.date.compareTo(b.date));
  return rows;
}

List<DateTime> toolReminders(BookController book, DateTime now) {
  if (!book.ready) return [];
  final prefs = book.get('briefing');
  final rules = ShoppingWindow(
    from: prefs?.number('from', 21) ?? 21,
    until: prefs?.number('until', 8) ?? 8,
  );
  final future = agenda(
    book,
    midnight(now),
    DateTime(now.year, now.month, now.day + 45),
    health: true,
  );
  final dates = {
    for (final a in future)
      if (a.entry?.flag('notify') == true && !a.entry!.shared)
        (a.date == midnight(a.date)
            ? a.date.add(const Duration(hours: 9))
            : a.date),
  }.where((date) => date.isAfter(now) && !rules.quiet(date)).toList()..sort();
  return dates.take(20).toList();
}

Future<void> openCalendar(BuildContext context, BookController book) =>
    _Actions(context, book).calendar();

extension _Schedule on _Actions {
  Future<void> calendar() async {
    var selected = midnight(DateTime.now());
    var mode = 'Agenda';
    var filter = 'All';
    await page('Calendar', (ui, redraw) {
      final start = switch (mode) {
        'Week' => DateTime(
          selected.year,
          selected.month,
          selected.day - selected.weekday + 1,
        ),
        'Month' => DateTime(selected.year, selected.month),
        _ => selected,
      };
      final days = switch (mode) {
        'Week' => 7,
        'Day' => 1,
        'Month' => DateTime(start.year, start.month + 1, 0).day,
        _ => 30,
      };
      DateTime shifted(int by) => mode == 'Month'
          ? DateTime(start.year, start.month + by)
          : DateTime(start.year, start.month, start.day + days * by);
      final rows = agenda(book, start, shifted(1));
      final visible = rows
          .where((a) => filter == 'All' || filter == a.source)
          .toList();
      return [
        ui.actions([
          ui.link(Icons.add, 'Event', () => ui.eventDraft('', date: selected)),
          ui.link(Icons.file_open_outlined, 'Capture', () async {
            final type = await ui.choose('Add from', [
              'Paste text',
              'Camera',
              'Photo or PDF',
            ]);
            if (type == null) return;
            final text = type == 'Paste text'
                ? ''
                : await capture.invokeMethod<String>('read', type == 'Camera');
            if (text != null && ui.valid) {
              await ui.eventDraft(text, paste: true);
            }
          }),
          ui.link(Icons.filter_list, filter, () async {
            filter =
                await ui.choose(
                  'Show sources',
                  {'All', ...rows.map((a) => a.source)}.toList(),
                ) ??
                filter;
            redraw();
          }),
        ]),
        ui.actions([
          for (final value in ['Agenda', 'Day', 'Week', 'Month'])
            ChoiceChip(
              label: Text(value),
              selected: value == mode,
              onSelected: (_) {
                mode = value;
                redraw();
              },
            ),
        ]),
        Row(
          children: [
            IconButton(
              tooltip: 'Previous',
              onPressed: () {
                selected = shifted(-1);
                redraw();
              },
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: TextButton(
                onPressed: () async {
                  selected =
                      await showHomiDatePicker(
                        ui.context,
                        title: 'Choose date',
                        initialDate: selected,
                      ) ??
                      selected;
                  redraw();
                },
                child: Text(
                  mode == 'Month'
                      ? DateFormat.yMMMM().format(start)
                      : DateFormat.yMMMd().format(start),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Next',
              onPressed: () {
                selected = shifted(1);
                redraw();
              },
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        if (mode == 'Month' || mode == 'Week') ...[
          Row(
            children: [
              for (final letter in ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                Expanded(child: Center(child: Text(letter))),
            ],
          ),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 7,
            children: [
              for (int i = 1; i < start.weekday; i++) const SizedBox.shrink(),
              for (int i = 0; i < days; i++)
                Builder(
                  builder: (c) {
                    final d = DateTime(start.year, start.month, start.day + i);
                    final active = visible.any((a) => midnight(a.date) == d);
                    return Semantics(
                      label: DateFormat.yMMMd().format(d),
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          foregroundColor: HomiColors.slate,
                          backgroundColor: active
                              ? HomiColors.peach.withValues(alpha: 0.45)
                              : null,
                        ),
                        onPressed: () {
                          selected = d;
                          mode = 'Day';
                          redraw();
                        },
                        child: Text('${d.day}'),
                      ),
                    );
                  },
                ),
            ],
          ),
        ],
        if (visible.isEmpty) const Text('No events in this view.'),
        for (final a in visible)
          ui.row(
            a.title,
            '${DateFormat('EEE d MMM').format(a.date)} ${midnight(a.date) == a.date ? '' : DateFormat.Hm().format(a.date)} · ${a.source}',
            () async {
              if (a.entry != null) {
                await ui.open(a.entry!);
              } else {
                await showHomiInfoSheet(
                  ui.context,
                  title: a.title,
                  message:
                      '${a.source} · ${DateFormat.yMMMd().add_Hm().format(a.date)}',
                );
              }
            },
          ),
      ];
    });
  }

  Future<void> eventDraft(
    String text, {
    DateTime? date,
    bool paste = false,
    Entry? existing,
  }) async {
    if (paste && text.isEmpty) {
      if (!await edit(
        'Capture event',
        [
          const _Input(
            'raw',
            'Paste invitation or timetable',
            lines: 5,
            max: 12000,
            required: true,
          ),
        ],
        (v) {
          text = v['raw'];
        },
      )) {
        return;
      }
    }
    final match = RegExp(r'\b(\d{4}-\d\d-\d\d)\b').firstMatch(text);
    final time = RegExp(r'\b([01]\d|2[0-3]):[0-5]\d\b').firstMatch(text);
    final old = existing?.date('date');
    await edit(
      'Event',
      [
        _title,
        _date,
        const _Input('time', 'Start time', type: 'time'),
        _repeat,
        const _Input('place', 'Place'),
        _notes,
        const _Input('notify', 'Private reminder', type: 'check'),
        if (book.online && existing == null) _visibility,
      ],
      (v) async {
        final shared = existing?.shared ?? v.remove('shared') == true;
        if (shared && v['notify'] == true) {
          throw const FormatException(
            'Choose personal visibility for a private reminder.',
          );
        }
        final title = v.remove('title');
        final day = v['date'];
        if (dayKey(DateTime.parse(day)) != day) {
          throw const FormatException('Choose a valid date.');
        }
        final time = v.remove('time');
        v['allDay'] = time == '';
        if (time != '') v['date'] = '${day}T$time:00';
        await book.save(
          (existing ?? Entry(Section.event, title, shared: shared)).change(
            v,
            name: title,
          ),
        );
      },
      seed: {
        'title': existing?.title ?? text.split('\n').first.takeText(120),
        'date': old != null
            ? dayKey(old)
            : match?[1] ?? dayKey(date ?? DateTime.now()),
        'time': old != null
            ? (existing!.flag('allDay') ? '' : DateFormat.Hm().format(old))
            : time?[0] ?? '',
        'notes': existing?.text('notes') ?? '',
        'frequency': existing?.text('frequency', 'Once') ?? 'Once',
        'place': existing?.text('place') ?? '',
        'notify': existing?.flag('notify') ?? false,
      },
      help:
          'Leave time blank for all day. Times follow your device clock. Review the date and audience.${text.isEmpty ? '' : '\n${text.takeText(600)}'}',
    );
  }

  Future<void> bills() async {
    var month = DateTime(DateTime.now().year, DateTime.now().month);
    await page('Expenses', (ui, redraw) {
      final bills = book.of(Section.bill).toList();
      final expected = <String, int>{},
          paid = <String, int>{},
          annual = <String, int>{},
          categories = <String, int>{};
      void sum(Map<String, int> totals, String key, int n) =>
          totals[key] = (totals[key] ?? 0) + n;
      for (final b in bills) {
        final code = b.text('currency');
        for (final d in occurrences(
          b,
          month,
          DateTime(month.year, month.month + 12),
        )) {
          final p = book.get(paymentId(b, d));
          final cost = p?.number('amount') ?? billCost(b, d);
          sum(annual, code, cost);
          if (d.month == month.month) {
            sum(expected, code, cost);
            if (p != null) sum(paid, code, cost);
            sum(categories, '$code · ${b.text('category')}', cost);
          }
        }
      }
      return [
        const Text(
          'Private on this phone · Totals follow due dates. Mark each payment yourself.',
        ),
        ui.primary('Add expense', () => ui.billForm()),
        if (book.online)
          ui.link(
            Icons.lock_outline,
            'Selected expenses',
            () => ui.selections(Section.bill),
          ),
        Row(
          children: [
            IconButton(
              onPressed: () {
                month = DateTime(month.year, month.month - 1);
                redraw();
              },
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Center(child: Text(DateFormat.yMMMM().format(month))),
            ),
            IconButton(
              onPressed: () {
                month = DateTime(month.year, month.month + 1);
                redraw();
              },
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        for (final code in annual.keys) ...[
          ui.heading('${money(expected[code] ?? 0, code)} expected'),
          Text(
            'Marked paid · ${money(paid[code] ?? 0, code)}\nNext 12 months · ${money(annual[code]!, code)}',
          ),
          for (final e in categories.entries.where(
            (e) => e.key.startsWith(code),
          ))
            Text('${e.key.substring(6)} · ${money(e.value, code)}'),
          ui.row(
            'Monthly target',
            book.get('target-$code') == null
                ? 'Set a target'
                : money(book.get('target-$code')!.number('amount'), code),
            () => ui.edit(
              'Monthly target',
              [
                _Input(
                  'amount',
                  'Amount in $code',
                  required: true,
                  type: 'number',
                ),
              ],
              (v) async {
                final e =
                    book.get('target-$code') ??
                    Entry(
                      Section.preference,
                      'Spending target',
                      id: 'target-$code',
                    );
                await book.save(e.change({'amount': minor(v['amount'], code)}));
              },
            ),
          ),
        ],
        for (final e in bills)
          ui.row(
            e.title,
            '${e.text('frequency')} · ${e.text('category')} · ${e.text('person')}',
            () => ui.bill(e, month: month),
          ),
      ];
    });
  }

  Future<void> billForm({
    String title = '',
    String price = '',
    String currency = 'ZAR',
    String parent = '',
  }) async {
    await edit(
      'Expense',
      [
        _title,
        const _Input('amount', 'Amount', type: 'number', required: true),
        _currency,
        const _Input(
          'category',
          'Category',
          required: true,
          initial: 'Household',
        ),
        _date,
        _repeat,
        const _Input('person', 'Responsible person'),
        _notes,
        const _Input('paid', 'First occurrence paid', type: 'check'),
        const _Input('notify', 'Payment reminder', type: 'check'),
      ],
      (v) async {
        v['amount'] = minor(v['amount'], v['currency']);
        final paid = v.remove('paid');
        final name = v.remove('title');
        final e = Entry(Section.bill, name, fields: {...v, 'source': parent});
        await book.commit([e, if (paid) paidEntry(e, e.date('date')!)]);
      },
      seed: {
        'date': _today(),
        'title': title,
        'amount': price,
        'currency': currency,
      },
    );
  }

  Future<void> bill(Entry initial, {DateTime? month}) async {
    final start = month ?? DateTime(DateTime.now().year, DateTime.now().month);
    await page(initial.title, (ui, redraw) {
      final b = book.get(initial.id)!;
      final code = b.text('currency');
      final dates = occurrences(
        b,
        start,
        DateTime(start.year, start.month + 12),
      ).toList();
      return [
        Text(
          '${b.text('frequency')} · ${b.text('person')}\n${b.text('notes')}',
        ),
        if (book.online && dates.isNotEmpty)
          ui.link(
            Icons.lock_outline,
            'Share one due date',
            () => ui.grant(
              b,
              '${dayKey(dates.first)} · ${money(billCost(b, dates.first), code)} · ${book.get(paymentId(b, dates.first)) == null ? 'Unpaid' : 'Paid'}',
            ),
          ),
        ui.actions([
          ui.link(
            Icons.edit,
            'Change amount',
            () => ui.edit(
              'New amount',
              [_Input('amount', code, type: 'number', required: true), _date],
              (v) async {
                final rates = b.rows('rates')
                  ..removeWhere((row) => row['from'] == v['date']);
                await book.save(
                  b.change({
                    'rates': [
                      ...rates,
                      {'from': v['date'], 'amount': minor(v['amount'], code)},
                    ],
                  }),
                );
              },
              seed: {'date': _today()},
              help:
                  'Applies from the chosen date. Recorded payments stay unchanged.',
            ),
          ),
          ui.link(
            Icons.notifications_outlined,
            b.flag('notify') ? 'Disable reminders' : 'Remind me',
            () => book.save(b.change({'notify': !b.flag('notify')})),
          ),
          ui.link(Icons.delete_outline, 'Remove', () => ui.remove(b)),
        ]),
        ui.heading('Payments from ${DateFormat.yMMM().format(start)}'),
        for (final d in dates)
          Builder(
            builder: (c) {
              final paid = book.get(paymentId(b, d));
              return ui.row(
                money(paid?.number('amount') ?? billCost(b, d), code),
                '${dayKey(d)} · ${paid == null ? 'Unpaid' : 'Paid'}',
                () async {
                  if (paid == null) {
                    await book.save(paidEntry(b, d));
                  } else {
                    await book.delete(paid);
                  }
                },
                icon: paid == null
                    ? Icons.radio_button_unchecked
                    : Icons.check_circle,
              );
            },
          ),
        if (dates.isEmpty)
          Text(
            'First due ${b.text('date')}. Change the month in Expenses to see other dates.',
          ),
      ];
    }, record: initial.id);
  }
}

extension _ShortText on String {
  String takeText(int length) => substring(0, min(this.length, length));
}
