part of 'household_tools.dart';

extension _Kitchen on _Actions {
  Future<void> imports({Entry? list}) async {
    final method = await choose('Review a receipt', [
      'Camera',
      'Photo or PDF',
      'Paste or type',
      'Receipt history',
    ]);
    if (method == null || !valid) return;
    if (method == 'Receipt history') {
      await records(Section.receipt);
      return;
    }
    var text = '';
    if (method != 'Paste or type') {
      final result = await capture.invokeMethod<String>(
        'read',
        method == 'Camera',
      );
      if (result == null || !valid) return;
      text = result;
    }
    final ok = await edit(
      'Check the text',
      [
        const _Input(
          'text',
          'Receipt',
          max: 24000,
          lines: 7,
          required: true,
          hint: 'Shop\n2 L Milk 30.00\nTotal 30.00',
        ),
      ],
      (v) {
        text = v['text'];
      },
      seed: {'text': text},
      help:
          'Remove addresses and payment details. Check each line and price. Up to 150 lines per import.',
      submit: 'Review delivery',
    );
    if (ok && valid) await reviewReceipt(text, list: list);
  }

  Future<void> reviewReceipt(String text, {Entry? list}) async {
    final draft = ReceiptDraft.parse(text);
    final rows = draft.rows;
    final header = <String, dynamic>{
      'store': draft.retailer,
      'date': draft.date.isEmpty ? _today() : draft.date,
      'reference': draft.reference,
      'total': draft.total,
      'currency': 'ZAR',
      'area': 'Pantry',
      'bill': false,
    };
    bool busy = false, saving = false;
    await page('Review delivery', (ui, redraw) {
      Future<void> changeRow(int i) async {
        final old = i < rows.length ? rows[i] : null;
        final line = old == null ? null : Line.fromJson(old);
        if (await ui.edit(
          'Actual goods',
          [
            _title,
            _amount,
            _unit,
            _pack,
            _expiry,
            const _Input('price', 'Line total'),
            const _Input('excluded', 'Exclude from stock', type: 'check'),
          ],
          (v) {
            final item = Line(
              v['title'],
              amount: fixed(v['amount']),
              unit: parseUnit(v['unit'])!,
              pack: v['pack'],
            );
            final next = {
              ...item.toJson(),
              'price': v['price'],
              'excluded': v['excluded'],
              'expiryDate': v['expiryDate'],
            };
            if (i < rows.length) {
              rows[i] = next;
            } else {
              rows.add(next);
            }
          },
          seed: old == null
              ? {}
              : {
                  ...old,
                  'title': line!.name,
                  'amount': decimal(line.amount),
                  'unit': line.unit.label,
                },
        )) {
          redraw();
        }
      }

      Future<bool> changeHeader() => ui.edit(
        'Purchase details',
        [
          const _Input('store', 'Retailer', required: true),
          _date,
          const _Input('reference', 'Order or receipt reference'),
          _area,
          const _Input('total', 'Actual total including fees', type: 'number'),
          _currency,
          const _Input(
            'bill',
            'Record this total as a paid grocery expense',
            type: 'check',
          ),
        ],
        (v) {
          if (v['total'] != '' || v['bill'] == true) {
            minor(v['total'], v['currency']);
          }
          header.addAll(v);
        },
        seed: header,
        submit: 'Review',
      );
      Future<void> receive() async {
        if (busy) return;
        busy = true;
        try {
          if (!await changeHeader() || !ui.valid) return;
          final retained = rows.where((r) => r['excluded'] != true).toList();
          if (retained.isEmpty) {
            throw const FormatException('Select actual goods received.');
          }
          final id = receiptId(
            header['store'],
            header['reference'],
            header['date'],
            rows,
          );
          if (book.get(id) != null) {
            throw const FormatException(
              'Already imported. Correct the existing batch instead.',
            );
          }
          final basket = Basket(book.all);
          final matches = <String>[];
          final deliveries = <Fields>[];
          final shared = list?.shared == true;
          var target = list;
          for (final r in retained) {
            final l = Line.fromJson(r);
            final info = {
              'price': r['price'],
              'currency': header['currency'],
              'receipt': id,
            };
            final match = target?.lines
                .where(
                  (x) =>
                      x.identity == l.identity &&
                      x.received < x.amount &&
                      (x.waiting > 0 || ['open', 'trolley'].contains(x.state)),
                )
                .firstOrNull;
            if (match != null && target != null) {
              if (l.amount > match.amount - match.received) {
                throw FormatException(
                  'Check the remaining quantity of ${l.name}.',
                );
              }
              if (l.amount > match.waiting &&
                  !['open', 'trolley'].contains(match.state)) {
                throw FormatException(
                  'Check the cancelled or unavailable amount for ${l.name}.',
                );
              }
              final updated = match.change({
                'bought': max(match.bought, match.received + l.amount),
                'received': match.received + l.amount,
                if (l.amount > match.waiting) 'state': 'open',
              });
              target = withLines(
                target,
                target.lines.map((x) => x.id == match.id ? updated : x),
              );
              if (shared) {
                deliveries.add({
                  'line': match.id,
                  'amount': l.amount,
                  'area': header['area'],
                  'expiry': r['expiryDate'] ?? '',
                });
              } else {
                basket.put(target);
              }
              matches.add(l.name);
            } else if (shared) {
              throw FormatException(
                'Match ${l.name} to an open household item with the same unit and pack, or exclude it.',
              );
            }
            if (shared) continue;
            basket.credit(
              l,
              l.amount,
              id,
              area: header['area'],
              expiry: r['expiryDate'] ?? '',
              details: info,
            );
          }
          basket.put(
            Entry(
              Section.receipt,
              header['store'],
              id: id,
              fields: {...header, 'rows': rows},
            ),
          );
          if (header['bill'] == true) {
            final bill = Entry(
              Section.bill,
              header['store'],
              id: 'bill-$id',
              fields: {
                'date': header['date'],
                'amount': minor(header['total'], header['currency']),
                'currency': header['currency'],
                'category': 'Groceries',
                'frequency': 'Once',
                'receipt': id,
              },
            );
            basket.put(bill);
            basket.put(paidEntry(bill, bill.date('date')!));
          }
          if (!await ui.confirm(
                'Confirm actual delivery?',
                '${retained.length} lines into ${header['area']}. ${matches.isEmpty ? '' : 'Update ${matches.join(', ')} on ${list!.title}.'} ${header['bill'] == true ? 'Also record the paid total.' : ''}'
                    '${shared ? '\nThe household sees the items, quantities, storage areas and expiry dates. The receipt, prices and expense stay on this phone. A receipt identifier prevents duplicates.' : ''}',
                'Receive goods',
              ) ||
              !ui.valid) {
            return;
          }
          if (shared && deliveries.length > 100) {
            throw const FormatException('Select up to 100 household lines.');
          }
          saving = true;
          redraw();
          final done = shared
              ? await book.finishTogether(
                  'receipt',
                  list!,
                  {'receipt': id, 'items': deliveries},
                  basket.writes.values.toList(),
                  id,
                )
              : await book.commit(basket.writes.values, operation: id);
          if (!ui.valid) return;
          if (!done) {
            throw const FormatException(
              'This receipt has already been processed.',
            );
          }
          if (ui.context.mounted && ui.valid) Navigator.pop(ui.context);
          toast('Received ${retained.length} lines');
        } finally {
          busy = false;
          saving = false;
          redraw();
        }
      }

      return [
        const Text(
          'Check actual quantities and substitutions. Untick fees, refunded, cancelled or undelivered items. Payment alone does not change stock.',
        ),
        if (list?.shared == true)
          const Text(
            'Household delivery · Only select products on this list. Check names, units and packs.',
          ),
        ui.row(
          '${header['store']} · ${header['date']}',
          '${header['reference']} ${header['currency']} ${header['total']}',
          () async {
            await changeHeader();
            redraw();
          },
          icon: Icons.edit_outlined,
        ),
        for (final (i, r) in rows.indexed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Checkbox(
              value: r['excluded'] != true,
              onChanged: (v) {
                r['excluded'] = v != true;
                redraw();
              },
            ),
            title: Text(r['name']),
            subtitle: Text(
              '${amountLabel(r['amount'], Line.fromJson(r).unit)} · ${r['price']}',
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => ui.run(() => changeRow(i)),
          ),
        ui.link(Icons.add, 'Another item', () => changeRow(rows.length)),
        if (saving)
          const LinearProgressIndicator()
        else
          ui.primary(
            'Confirm received goods',
            receive,
            icon: Icons.move_to_inbox_outlined,
          ),
      ];
    });
  }

  Future<void> editRecipe([Entry? old]) async {
    await edit(
      'Recipe',
      [
        _title,
        const _Input(
          'servings',
          'Servings',
          initial: '2',
          type: 'number',
          required: true,
        ),
        const _Input(
          'ingredients',
          'One ingredient per line',
          hint: '200 g Rice\n2 Eggs',
          lines: 4,
          max: 5000,
          required: true,
        ),
        const _Input(
          'steps',
          'Preparation and cooking',
          lines: 4,
          max: 5000,
          required: true,
        ),
        const _Input('minutes', 'Minutes', type: 'number'),
        const _Input('cuisine', 'Cuisine and dietary tags'),
        const _Input('equipment', 'Equipment'),
        const _Input('cost', 'Estimated total', type: 'number'),
        _currency,
        const _Input('favourite', 'Favourite', type: 'check'),
      ],
      (v) async {
        final count = int.tryParse(v['servings']) ?? 0;
        if (count < 1 || count > 100) {
          throw const FormatException('Enter 1 to 100 servings.');
        }
        final items = parseLines(v.remove('ingredients'));
        v['servings'] = count;
        if (v['cost'] != '') minor(v['cost'], v['currency']);
        final title = v.remove('title');
        await book.save(
          withLines(
            (old ?? Entry(Section.recipe, title)).change(v, name: title),
            items,
          ),
        );
      },
      seed: old == null
          ? {}
          : {
              ...old.fields,
              'title': old.title,
              'ingredients': old.lines
                  .map((l) => '${amountLabel(l.amount, l.unit)} ${l.name}')
                  .join('\n'),
            },
    );
  }

  Future<void> kitchen() async {
    var available = false;
    var fav = false;
    Fields filters = {};
    await page('Cooking', (ui, redraw) {
      final now = DateTime.now();
      final recipes = book.of(Section.recipe).where((r) {
        if (fav && !r.flag('favourite')) return false;
        final tags = normalized(r.text('cuisine'));
        final avoid = (filters['avoid'] ?? '')
            .toString()
            .split(',')
            .map(normalized)
            .where((t) => t.isNotEmpty);
        if (avoid.any(
          (t) => normalized(
            '${r.title} ${r.text('steps')} ${r.lines.map((l) => l.name).join(' ')}',
          ).contains(t),
        )) {
          return false;
        }
        if (!tags.contains(normalized(filters['tags'] ?? ''))) return false;
        if (!normalized(
          r.text('equipment'),
        ).contains(normalized(filters['equipment'] ?? ''))) {
          return false;
        }
        final maxTime = int.tryParse(filters['minutes'] ?? '');
        if (maxTime != null &&
            (int.tryParse(r.text('minutes')) ?? 99999) > maxTime) {
          return false;
        }
        if ((filters['cost'] ?? '') != '' &&
            (r.text('cost') == '' ||
                r.text('currency') != filters['currency'] ||
                minor(r.text('cost'), r.text('currency')) >
                    minor(filters['cost'], filters['currency']))) {
          return false;
        }
        return true;
      }).toList();
      final rank = <String, int>{};
      final stock = IngredientStock(
        recipes.isEmpty
            ? const <Entry>[]
            : book.of(Section.stock).where((e) => !e.shared),
        now,
      );
      for (final r in recipes) {
        final needed = stock.match(
          r,
          int.tryParse(filters['people'] ?? '') ?? r.number('servings'),
        );
        final soon = needed
            .expand((n) => n.deductions.keys)
            .where((id) => book.get(id)!.supply.isExpiringSoon(now))
            .length;
        rank[r.id] =
            needed.where((n) => n.missing != 0).length * 100 - min(99, soon);
      }
      recipes.removeWhere((e) => available && rank[e.id]! > 0);
      recipes.sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
      final plans =
          book
              .of(Section.meal)
              .where(
                (m) =>
                    !m.flag('done') &&
                    m.date('date')!.isBefore(now.add(const Duration(days: 7))),
              )
              .toList()
            ..sort((a, b) => a.text('date').compareTo(b.text('date')));
      Future<void> pick(Entry r) =>
          ui.recipe(r, people: int.tryParse(filters['people'] ?? ''));
      return [
        ui.heading("What's for dinner?"),
        const Text(
          'Ranked by personal stock and dates. Always check labels, allergies and food condition before cooking.',
        ),
        ui.actions([
          ui.link(Icons.tune, 'Preferences', () async {
            if (await ui.edit(
              'Dinner preferences',
              [
                const _Input('people', 'People', type: 'number'),
                const _Input('avoid', 'Avoid ingredients, separated by commas'),
                const _Input('tags', 'Diet or cuisine'),
                const _Input('equipment', 'Equipment keyword'),
                const _Input('minutes', 'Minutes available', type: 'number'),
                const _Input('cost', 'Maximum recipe cost', type: 'number'),
                _currency,
              ],
              (v) {
                if (v['cost'] != '') minor(v['cost'], v['currency']);
                if (v['people'] != '' &&
                    !((int.tryParse(v['people']) ?? 0) >= 1 &&
                        (int.tryParse(v['people']) ?? 0) <= 100)) {
                  throw const FormatException('Use 1 to 100 people.');
                }
                filters = v;
              },
              seed: filters,
              help: 'Keyword matching cannot detect hidden allergens.',
            )) {
              redraw();
            }
          }),
          ui.link(
            Icons.kitchen_outlined,
            available ? 'Show all' : 'Cook with what I have',
            () {
              available = !available;
              redraw();
            },
          ),
          ui.link(
            Icons.favorite_outline,
            fav ? 'All recipes' : 'Favourites',
            () {
              fav = !fav;
              redraw();
            },
          ),
          if (recipes.isNotEmpty)
            ui.link(
              Icons.shuffle,
              'Surprise me',
              () => pick(recipes[Random().nextInt(recipes.length)]),
            ),
        ]),
        ui.heading('Plan my meals · next 7 days'),
        for (final m in plans)
          ui.row(m.title, m.text('date'), () => ui.meal(m)),
        if (plans.isEmpty)
          const Text(
            'Pick a recipe and choose a day to add it to your calendar.',
          ),
        ui.heading('Saved recipes'),
        ui.primary('Add recipe', () => ui.editRecipe()),
        for (final r in recipes)
          ui.row(
            r.title,
            [
              if (r.text('minutes').isNotEmpty) '${r.text('minutes')} min',
              rank[r.id]! <= 0 ? 'Ingredients ready' : 'Review ingredients',
              r.text('cuisine'),
            ].where((s) => s.isNotEmpty).join(' · '),
            () => pick(r),
          ),
      ];
    });
  }

  Future<void> meal(Entry m) async {
    final r = book.get(m.text('recipe'));
    if (r == null) {
      await details(m);
      return;
    }
    await recipe(r, plan: m, people: m.number('servings'));
  }

  Future<void> recipe(Entry initial, {Entry? plan, int? people}) async {
    int count = people ?? initial.number('servings');
    final mealId = plan?.id ?? newId();
    var shared = false;
    await page(initial.title, (ui, redraw) {
      final r = book.get(initial.id)!;
      if (shared && !book.online) {
        return [const Text('Reconnect to check household stock.')];
      }
      final needs = ingredients(
        r,
        count,
        book.of(Section.stock).where((e) => e.shared == shared),
        DateTime.now(),
      );
      final missing = [
        for (final n in needs)
          if (n.missing > 0) n.line.change({'amount': n.missing}),
      ];
      final amounts = <String, int>{};
      for (final n in needs) {
        for (final d in n.deductions.entries) {
          amounts[d.key] = (amounts[d.key] ?? 0) + d.value;
        }
      }
      Entry planned(String id, String date) => Entry(
        Section.meal,
        r.title,
        id: id,
        fields: {'recipe': r.id, 'date': date, 'servings': count},
      );
      final done = book.get(mealId)?.flag('done') == true;
      return [
        if (book.online && !done)
          SwitchListTile(
            title: const Text('Use household stock'),
            value: shared,
            onChanged: (value) {
              shared = value;
              redraw();
            },
          ),
        ui.actions([
          ui.link(Icons.edit, 'Edit recipe', () => ui.editRecipe(r)),
          ui.link(
            Icons.favorite,
            r.flag('favourite') ? 'Unfavourite' : 'Favourite',
            () => book.save(r.change({'favourite': !r.flag('favourite')})),
          ),
        ]),
        Row(
          children: [
            IconButton(
              onPressed: count == 1
                  ? null
                  : () {
                      count--;
                      redraw();
                    },
              icon: const Icon(Icons.remove),
            ),
            Text('$count servings'),
            IconButton(
              onPressed: count >= 100
                  ? null
                  : () {
                      count++;
                      redraw();
                    },
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        for (final n in needs)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              '${n.line.name} · ${amountLabel(n.line.amount, n.line.unit)}',
            ),
            subtitle: Text(
              '${n.status.name}${n.missing > 0 ? ' · ${decimal(n.missing)} unconfirmed' : ''}',
            ),
          ),
        if (missing.isNotEmpty)
          ui.link(
            Icons.add_shopping_cart,
            'Add missing ingredients',
            () => ui.toList(missing),
          ),
        ui.heading('Method'),
        Text(r.text('steps')),
        Text(r.text('equipment')),
        if (plan == null)
          ui.primary(
            'Plan a meal',
            () => ui.edit(
              'Add to calendar',
              [_date],
              (v) => book.save(planned(newId(), v['date'])),
              seed: {'date': _today()},
            ),
          ),
        if (done)
          ui.heading('Cooking recorded')
        else
          ui.primary("I've cooked this", () async {
            await ui.edit(
              'Confirm actual use',
              [
                for (final d in amounts.entries)
                  _Input(
                    d.key,
                    '${book.get(d.key)!.title} · ${book.get(d.key)!.text('area')} (${book.get(d.key)!.supply.unit!.label})',
                    type: 'number',
                    initial: decimal(d.value),
                    required: true,
                  ),
              ],
              (v) async {
                final meal = (plan ?? planned(mealId, _today())).change({
                  'servings': count,
                });
                final usage = {
                  for (final k in amounts.keys) k: fixed(v[k], zero: true),
                };
                if (shared && usage.values.any((n) => n > 0)) {
                  await book.cookShared(meal, usage);
                } else {
                  await book.cook(meal, usage);
                }
              },
              submit: 'Record cooking',
              help: amounts.isEmpty
                  ? 'No measured ingredients to deduct. Record the meal only.'
                  : 'Only the amounts below will be deducted. Enter zero to skip an item.',
            );
          }, icon: Icons.restaurant),
        if (plan != null && !done)
          ui.link(
            Icons.delete_outline,
            'Remove from plan',
            () => ui.remove(plan),
          ),
        if (plan == null)
          ui.link(Icons.delete_outline, 'Delete recipe', () => ui.remove(r)),
      ];
    }, record: initial.id);
  }
}
