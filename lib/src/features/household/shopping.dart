part of 'household_tools.dart';

const _amount = _Input(
  'amount',
  'Quantity',
  initial: '1',
  type: 'number',
  required: true,
);
const _area = _Input(
  'area',
  'Storage area',
  initial: 'Pantry',
  required: true,
  max: 80,
);
const _expiry = _Input('expiryDate', 'Expiry or best before', type: 'date');
const _pack = _Input('pack', 'Package size', max: 60, hint: 'e.g. 6 × 250 ml');
const _code = _Input('barcode', 'Retail barcode', max: 14);
final _unit = _Input(
  'unit',
  'Unit',
  initial: 'Item',
  options: SupplyUnit.values.map((u) => u.label).toList(),
);

extension _Shopping on _Actions {
  Future<Entry?> newList({
    Entry? source,
    List<Line> lines = const [],
    String? title,
  }) async {
    Entry? result;
    final name = title ?? source?.title ?? '';
    final ok = await edit(
      source == null ? 'New shopping list' : 'Reuse list',
      [
        _title,
        const _Input('store', 'Preferred shop', max: 80),
        const _Input(
          'repeat',
          'Reuse reminder',
          options: ['Once', 'Weekly', 'Monthly'],
          initial: 'Once',
        ),
        if (book.online) _visibility,
      ],
      (v) async {
        final shared = v['shared'] == true;
        final copy =
            source?.lines
                .map(
                  (l) => Line(
                    l.name,
                    amount: l.amount,
                    unit: l.unit,
                    category: l.category,
                    note: l.note,
                    pack: l.pack,
                    barcode: l.barcode,
                  ),
                )
                .toList() ??
            lines;
        final entry = Entry(
          Section.list,
          v['title'],
          shared: shared,
          fields: {
            'store': v['store'],
            if (!shared) ...{'frequency': v['repeat'], 'date': _today()},
          },
        );
        if (shared && v['repeat'] != 'Once') {
          throw const FormatException(
            'Recurring templates are personal. Choose Once to share this list.',
          );
        }
        result = withLines(entry, copy);
        await book.save(result!);
      },
      seed: {'title': name, 'store': source?.text('store') ?? ''},
    );
    return ok ? result : null;
  }

  Future<void> lists() async {
    bool archived = false;
    await page('Shopping', (ui, redraw) {
      final lists = book
          .of(Section.list)
          .where((l) => l.flag('archived') == archived);
      final low = book
          .of(Section.stock)
          .where(
            (e) => [
              SupplyStatus.runningLow,
              SupplyStatus.needToBuy,
            ].contains(e.supply.effectiveStatus(DateTime.now())),
          );
      return [
        ui.primary('New list', () async {
          final e = await ui.newList();
          if (e != null && ui.valid && book.get(e.id) != null) {
            await ui.shopping(e);
          }
        }),
        ui.actions([
          ui.link(Icons.paste, 'Paste items', () => ui.paste(null)),
          ui.link(
            Icons.archive_outlined,
            archived ? 'Active lists' : 'Archive',
            () {
              archived = !archived;
              redraw();
            },
          ),
        ]),
        if (book.cloud != null)
          Text(
            book.online
                ? 'Household connected · Personal lists stay on this phone'
                : 'Personal lists available · Shared shopping needs a connection',
          ),
        if (lists.isEmpty)
          ui.heading(
            archived ? 'No archived lists' : 'Start with the items you need',
          ),
        for (final e in lists)
          ui.row(
            e.title,
            [
              e.shared ? 'Household' : 'Personal',
              if (e.text('store').isNotEmpty) e.text('store'),
              '${e.lines.where((l) => l.outstanding > 0).length} to buy',
              '${e.lines.where((l) => l.waiting > 0).length} to receive',
              if (e.text('assignee').isNotEmpty)
                book.person(e.text('assignee')),
            ].join(' · '),
            () => ui.shopping(e),
          ),
        if (!archived && low.isNotEmpty) ...[
          ui.heading('Running low'),
          for (final e in low)
            ui.row(
              e.title,
              'Add to a shopping list',
              () => ui.toList([stockLine(e)]),
              icon: Icons.add_shopping_cart,
            ),
        ],
      ];
    });
  }

  Future<void> toList(List<Line> items, {bool privateOnly = false}) async {
    final lists = book
        .of(Section.list)
        .where((l) => !l.flag('archived') && (!privateOnly || !l.shared))
        .toList();
    final id = await choose(
      'Add to a list',
      [for (final e in lists) e.id, 'new'],
      labels: [
        for (final e in lists)
          '${e.title} · ${e.shared ? 'Household' : 'Personal'}',
        'Create list',
      ],
    );
    if (id == null || !valid) return;
    if (id == 'new') {
      if (await newList(lines: items) == null) return;
    } else {
      final e = book.get(id);
      if (e == null) return;
      if (e.shared &&
          !await confirm(
            'Share these items?',
            items.map((l) => l.name).join(', '),
            'Add to household list',
          )) {
        return;
      }
      if (valid) await book.save(addLines(e, items, topUp: true));
    }
    toast('List updated');
  }

  Future<void> paste(Entry? list, [String raw = '']) async {
    List<Line>? items;
    final ok = await edit(
      'Paste items',
      [
        const _Input(
          'text',
          'One item per line',
          lines: 5,
          max: 6000,
          required: true,
          hint: '2 L Milk\n1 loaf Bread\n6 Eggs',
        ),
      ],
      (v) async {
        items = parseLines(v['text']);
        if (list != null) await book.save(addLines(list, items!));
      },
      seed: {'text': raw},
      submit: list == null ? 'Choose list' : 'Add items',
    );
    if (ok && list == null) await toList(items!);
  }

  Future<void> lineForm(Entry list, {Line? line}) async {
    await edit(
      line == null ? 'Add an item' : 'Edit item',
      [
        _title,
        _amount,
        _unit,
        _pack,
        const _Input('category', 'Category', max: 80),
        _notes,
        _code,
      ],
      (v) async {
        final l = Line(
          v['title'],
          id: line?.id,
          amount: fixed(v['amount']),
          unit: parseUnit(v['unit'])!,
          category: v['category'],
          note: v['notes'],
          barcode: v['barcode'] == '' ? '' : gtin(v['barcode']),
          pack: v['pack'],
          assignee: line?.assignee ?? '',
        );
        await book.save(
          line == null
              ? addLines(list, [l])
              : withLines(
                  list,
                  list.lines.map((item) => item.id == line.id ? l : item),
                ),
        );
      },
      seed: line == null
          ? {}
          : {
              ...line.toJson(),
              'title': line.name,
              'notes': line.note,
              'amount': decimal(line.amount),
              'unit': line.unit.label,
            },
    );
  }

  Future<void> assign(Entry list, [Line? line]) async {
    final cloud = book.cloud!;
    final choices = ['', ...cloud.names.keys];
    final id = await choose(
      'Responsible shopper',
      choices,
      labels: choices.map(book.person).toList(),
    );
    if (id == null || !valid) return;
    if (line == null) {
      await book.save(list.change({'assignee': id}));
    } else {
      await book.updateLine(list, line, 'claim', value: id);
    }
  }

  Future<void> shopping(Entry initial) async {
    bool group = false;
    await page(initial.title, (ui, redraw) {
      final list = book.get(initial.id)!;
      final lines = list.lines;
      final archived = list.flag('archived');
      if (group) lines.sort((a, b) => a.category.compareTo(b.category));
      final assigned = list.text('assignee');
      return [
        Text(
          [
            list.shared
                ? 'Household · ${book.person(assigned)}'
                : 'Personal · on this phone',
            list.text('store'),
          ].where((v) => v.isNotEmpty).join(' · '),
        ),
        if (!archived) ...[
          ui.primary('Add item', () => ui.lineForm(list)),
          ui.actions([
            ui.link(Icons.paste, 'Paste', () => ui.paste(list)),
            ui.link(Icons.sort, group ? 'List order' : 'Group by category', () {
              group = !group;
              redraw();
            }),
            if (list.shared) ...[
              ui.link(Icons.person_add_alt, 'Assign', () => ui.assign(list)),
              if (assigned.isEmpty)
                ui.link(
                  Icons.shopping_bag_outlined,
                  "I'll get it",
                  () => book.save(list.change({'assignee': book.uid})),
                ),
            ],
            ui.link(
              Icons.receipt_long,
              'Receipt',
              () => ui.imports(list: list),
            ),
          ]),
        ],
        if (lines.isEmpty)
          const Text(
            'Add an item or paste a list. Review actual quantities when the shopping arrives.',
          ),
        for (final (i, l) in lines.indexed) ...[
          if (group && (i == 0 || lines[i - 1].category != l.category))
            ui.heading(l.category.isEmpty ? 'Other' : l.category),
          ui.row(
            '${l.name} · ${amountLabel(l.amount, l.unit)}',
            [
              l.summary,
              if (list.shared)
                book.person(l.assignee.isEmpty ? assigned : l.assignee),
              l.pack,
              l.note,
            ].where((s) => s.isNotEmpty).join('\n'),
            () => archived ? null : ui.lineAction(list, l),
            trailing: !archived && l.waiting > 0
                ? IconButton(
                    tooltip: 'Receive ${l.name}',
                    icon: const Icon(Icons.move_to_inbox_outlined),
                    onPressed: () =>
                        ui.run(() => ui.purchase(list, l, 'receive')),
                  )
                : Icon(
                    l.received == l.amount
                        ? Icons.check_circle
                        : Icons.more_horiz,
                  ),
          ),
          const Divider(height: 1),
        ],
        const SizedBox(height: 16),
        ui.actions([
          if (lines.any((l) => l.outstanding > 0)) ...[
            ui.link(Icons.copy, 'Copy', () => ui.copy(shoppingText(list))),
            ui.link(
              Icons.ios_share,
              'Share',
              () => ui.share(shoppingText(list)),
            ),
          ],
          ui.link(Icons.content_copy, 'Reuse', () => ui.newList(source: list)),
          ui.link(
            Icons.archive_outlined,
            archived ? 'Restore' : 'Archive',
            () async {
              if (lines.any((l) => l.waiting > 0)) {
                throw const FormatException(
                  'Review outstanding deliveries first.',
                );
              }
              await book.save(list.change({'archived': !archived}));
              if (ui.context.mounted && ui.valid) Navigator.pop(ui.context);
            },
          ),
          ui.link(Icons.delete_outline, 'Delete', () => ui.remove(list)),
        ]),
      ];
    }, record: initial.id);
  }

  Future<void> lineAction(Entry list, Line l) async {
    final lines = list.lines;
    final index = lines.indexWhere((x) => x.id == l.id);
    final choice = await choose(l.name, [
      if (l.waiting > 0) 'Receive into storage',
      if (l.outstanding > 0) ...[
        if (list.shared && l.assignee.isEmpty) "I'll get it",
        if (list.shared) 'Assign or release',
        if (l.state == 'open') ...[
          'In trolley',
          'Purchased',
          if (l.bought == 0) 'Substituted',
          'Unavailable',
        ],
        if (l.state == 'trolley') ...['Purchased', 'Reopen'],
      ] else if (l.state == 'unavailable')
        'Reopen',
      if (l.bought == 0 && l.assignee.isEmpty) ...['Edit', 'Remove item'],
      if (index > 0) 'Move up',
      if (index < lines.length - 1) 'Move down',
    ]);
    if (!valid || choice == null) return;
    switch (choice) {
      case 'Receive into storage':
        await purchase(list, l, 'receive');
      case 'Purchased':
        await purchase(list, l, 'buy');
      case 'Substituted':
        await purchase(list, l, 'substitute');
      case 'Assign or release':
        await assign(list, l);
      case "I'll get it":
        await book.updateLine(list, l, 'claim', value: book.uid!);
      case 'Edit':
        await lineForm(list, line: l);
      case 'Remove item':
        if (await confirm(
          'Remove ${l.name}?',
          'Remove this item from the list?',
          'Remove',
        )) {
          await book.save(withLines(list, lines..removeAt(index)));
        }
      case 'Move up' || 'Move down':
        lines.removeAt(index);
        lines.insert(index + (choice == 'Move up' ? -1 : 1), l);
        await book.save(withLines(list, lines));
      default:
        await book.updateLine(list, l, switch (choice) {
          'Unavailable' => 'unavailable',
          'In trolley' => 'trolley',
          _ => 'open',
        });
    }
  }

  Future<void> purchase(Entry list, Line l, String action) async {
    final receive = action == 'receive';
    await edit(
      receive ? 'Received ${l.product}' : 'Purchased ${l.name}',
      [
        if (action == 'substitute')
          const _Input('value', 'Actual product', required: true),
        _Input(
          'amount',
          'Actual quantity (${l.unit.label})',
          type: 'number',
          initial: decimal(receive ? l.waiting : l.outstanding),
          required: true,
        ),
        if (receive) ...[
          _area,
          _expiry,
          if (!list.shared) ...[
            const _Input('price', 'Total paid', type: 'number'),
            _currency,
          ],
        ],
      ],
      (v) async {
        final n = fixed(v['amount']);
        if (n > (receive ? l.waiting : l.outstanding)) {
          throw const FormatException('Check the remaining quantity.');
        }
        await book.updateLine(
          list,
          l,
          action,
          amount: n,
          value: v['value'] ?? '',
          area: v['area'] ?? 'Pantry',
          expiry: v['expiryDate'] ?? '',
          details: {
            if ((v['price'] ?? '') != '')
              'paid': money(minor(v['price'], v['currency']), v['currency']),
          },
        );
      },
      help: receive
          ? 'Add only what you have in hand.'
          : 'Buying keeps the item out of stock until you confirm delivery.',
      submit: receive ? 'Confirm receipt' : 'Confirm purchase',
    );
  }

  Future<void> stock() async {
    String filter = 'All';
    await page('Storage', (ui, redraw) {
      final batches = book.of(Section.stock).toList();
      final zones = {...areas, ...batches.map((e) => e.text('area'))};
      return [
        ui.actions([
          ui.link(Icons.add, 'Add stock', () => ui.stockForm()),
          if (book.app.canMovePersonalSupplies && book.app.supplies.isNotEmpty)
            ui.link(
              Icons.drive_file_move_outline,
              'Move from Supplies',
              () async {
                final supplies = book.app.supplies;
                final id = await ui.choose(
                  'Choose a supply',
                  supplies.map((s) => s.id).toList(),
                  labels: supplies
                      .map(
                        (s) =>
                            '${s.name} · ${s.quantityLabel ?? s.status.label}',
                      )
                      .toList(),
                );
                if (id == null || !ui.valid) return;
                final source = supplies.firstWhere((s) => s.id == id);
                await ui.edit(
                  'Move ${source.name}',
                  [_area],
                  (v) => book.moveSupply(source, v['area']),
                  seed: {'area': source.category},
                  submit: 'Move to storage',
                  help:
                      'Move this entry into Storage on this phone for cooking and batch tracking. Its original amount and status are preserved.',
                );
              },
            ),
          ui.link(Icons.qr_code_scanner, 'Scan', ui.scan),
          ui.link(Icons.receipt_long, 'Import', ui.imports),
        ]),
        ui.row('Storage area', filter, () async {
          filter = await ui.choose('Storage area', ['All', ...zones]) ?? filter;
          redraw();
        }, icon: Icons.filter_list),
        if (batches.isEmpty)
          const Text(
            'Receive a purchase or add a batch. Leave quantity blank to track just the stock status.',
          ),
        for (final e in batches)
          if (filter == 'All' || e.text('area') == filter)
            ui.row(
              e.title,
              '${e.shared ? 'Household' : 'Personal'} · ${e.text('area')} · ${e.flag('approximate') ? 'about ' : ''}${e.supply.quantityLabel ?? 'unmeasured'}\n${e.supply.displayStatusLabel(DateTime.now())} ${e.text('expiryDate')}',
              () => ui.lot(e),
            ),
      ];
    });
  }

  Future<void> stockForm({Entry? existing, Fields seed = const {}}) async {
    await edit(
      existing == null ? 'Add stock' : 'Batch details',
      [
        _title,
        _area,
        const _Input('category', 'Category'),
        const _Input('brand', 'Brand'),
        _pack,
        _code,
        const _Input('amount', 'Quantity', type: 'number'),
        _unit,
        const _Input('minimum', 'Low at or below', type: 'number'),
        _expiry,
        const _Input('approximate', 'Estimated amount', type: 'check'),
        const _Input('photo', 'Product photo', type: 'photo'),
      ],
      (v) async {
        final image = v.remove('photo');
        final title = v.remove('title');
        final n = v['amount'] == ''
            ? null
            : fixed(v.remove('amount'), zero: true);
        v.remove('amount');
        final unit = parseUnit(v['unit'])!;
        v['unit'] = unit.name;
        if (v['barcode'] != '') v['barcode'] = gtin(v['barcode']);
        v['minimum'] = v['minimum'] == '' ? 0 : fixed(v['minimum'], zero: true);
        var next = (existing ?? Entry(Section.stock, title)).change({
          ...v,
          'quantity': null,
          'milli': 0,
          'status': existing?.text('status') ?? 'okay',
        }, name: title);
        if (n != null) next = reviseStock(next, n);
        String key(Entry i) =>
            lotKey(stockLine(i), i.text('area'), i.text('expiryDate'));
        if (book
            .of(Section.stock)
            .any((e) => !e.shared && e.id != next.id && key(e) == key(next))) {
          throw const FormatException(
            'This batch already exists. Use Bought more on that batch.',
          );
        }
        await book.commit(
          [
            next,
            if (n != null)
              movement(
                next,
                existing == null ? 0 : stockAmount(existing),
                'Corrected',
                next.id,
              ),
          ],
          images: {if (image is Uint8List) 'photo': image},
        );
      },
      seed: {
        if (existing != null) ...{
          ...existing.fields,
          'title': existing.title,
          'unit': existing.supply.unit?.label ?? 'Item',
          'amount': existing.supply.tracksQuantity
              ? decimal(stockAmount(existing))
              : '',
          'minimum': decimal(existing.number('minimum')),
        },
        ...seed,
      },
      help:
          'Choose a familiar area such as Pantry, Fridge or Garage, or type your own.',
    );
  }

  Future<void> lot(Entry initial) async {
    await page(initial.title, (ui, redraw) {
      final e = book.get(initial.id)!;
      final item = e.supply;
      final n = stockAmount(e);
      Future<void> adjust(String reason) async {
        Future<void> apply(int next) async {
          if (e.shared) {
            await book.cloud!.send('adjust', e, {'delta': next - n});
            return;
          }
          final basket = Basket(book.all)..adjust(e, next, reason, e.id);
          await book.commit(basket.writes.values);
        }

        if (reason == 'Finished' || reason == 'Discarded') {
          if (await ui.confirm(
            '$reason?',
            'Set remaining stock to zero?',
            'Confirm',
          )) {
            await apply(0);
          }
        } else {
          await ui.edit(reason, [_amount], (v) async {
            final delta = fixed(v['amount']);
            await apply(reason == 'Bought more' ? n + delta : n - delta);
          }, help: 'Enter the amount in ${item.unit?.label}.');
        }
      }

      return [
        if (!e.shared) ui.image(e, 'photo'),
        ui.heading('${item.quantityLabel ?? 'Unmeasured'} · ${e.text('area')}'),
        Text(
          [
            e.text('brand'),
            e.text('pack'),
            e.text('barcode'),
            item.displayStatusLabel(DateTime.now()),
            e.text('expiryDate'),
          ].where((s) => s.isNotEmpty).join(' · '),
        ),
        ui.actions([
          if (item.tracksQuantity)
            for (final action in [
              'Bought more',
              'Used some',
              'Finished',
              'Discarded',
            ])
              ui.link(Icons.inventory_2_outlined, action, () => adjust(action)),
          if (!e.shared) ...[
            ui.link(
              Icons.trending_down,
              'Running low',
              () => book.save(e.change({'status': 'runningLow'})),
            ),
            ui.link(
              Icons.edit_outlined,
              'Move or correct',
              () => ui.stockForm(existing: e),
            ),
          ],
          ui.link(
            Icons.add_shopping_cart,
            'Replenish',
            () => ui.toList([stockLine(e)]),
          ),
          if (!e.shared)
            ui.link(Icons.delete_outline, 'Remove', () => ui.remove(e)),
        ]),
        if (!e.shared)
          FutureBuilder<List<Entry>>(
            future: book.store!.history(e.id),
            builder: (c, s) => Column(
              children: [
                for (final m in s.data ?? <Entry>[])
                  ListTile(
                    title: Text('${m.text('reason')} · ${m.text('paid')}'),
                    subtitle: Text(
                      '${dayKey(m.date('at')!)} · ${decimal(m.number('before'))} → ${decimal(m.number('after'))} ${m.text('unit')}',
                    ),
                  ),
              ],
            ),
          ),
      ];
    }, record: initial.id);
  }

  Future<void> scan() async {
    final method = await choose('Retail barcode', [
      'Camera',
      'Gallery',
      'Enter digits',
    ]);
    if (method == null || !valid) return;
    String? raw = method == 'Enter digits'
        ? ''
        : await capture.invokeMethod<String>('scan', method == 'Camera');
    if (!valid || raw == null) return;
    String? code;
    if (!await edit(
      'Confirm barcode',
      [_code],
      (v) {
        code = gtin(v['barcode']);
      },
      seed: {'barcode': raw},
      submit: 'Look up on this phone',
    )) {
      return;
    }
    final found = book
        .of(Section.stock)
        .where((s) => !s.shared && s.text('barcode') == code)
        .firstOrNull;
    final option = await choose(found?.title ?? 'Unknown product', [
      'Shopping list',
      'Storage',
      if (found != null) 'Open existing batch',
    ]);
    if (!valid || option == null) return;
    if (option == 'Open existing batch') {
      await lot(found!);
      return;
    }
    final values = {
      'barcode': code,
      'title': found?.title ?? '',
      'unit': found?.supply.unit?.label ?? 'Item',
      'pack': found?.text('pack') ?? '',
    };
    if (option == 'Storage') {
      await stockForm(seed: values);
      return;
    }
    Line? line;
    if (await edit('Confirm product', [_title, _amount, _unit, _pack], (v) {
      line = Line(
        v['title'],
        barcode: code!,
        unit: parseUnit(v['unit'])!,
        amount: fixed(v['amount']),
        pack: v['pack'],
      );
    }, seed: values)) {
      await toList([line!]);
    }
  }
}
