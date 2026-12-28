part of 'household_tools.dart';

extension _Discovery on _Actions {
  Future<void> preferences() async {
    final prefs =
        book.get('briefing') ??
        Entry(Section.preference, 'Overview', id: 'briefing');
    await edit(
      'Suggestions',
      [
        const _Input('enabled', 'Show suggestions', type: 'check'),
        const _Input('stock', 'Replenish and use soon', type: 'check'),
        const _Input('shopping', 'Outstanding shopping', type: 'check'),
        const _Input('agenda', 'Upcoming calendar items', type: 'check'),
        const _Input(
          'from',
          'Quiet from hour (0–23)',
          type: 'number',
          required: true,
        ),
        const _Input(
          'until',
          'Quiet until hour (0–23)',
          type: 'number',
          required: true,
        ),
        const _Input('reset', 'Restore dismissed suggestions', type: 'check'),
        const _Input(
          'export',
          'Preview private records for export',
          type: 'check',
        ),
      ],
      (v) async {
        for (final k in ['from', 'until']) {
          final h = int.tryParse(v[k].toString());
          if (h == null || h < 0 || h > 23) {
            throw const FormatException('Choose an hour between 0 and 23.');
          }
          v[k] = h;
        }
        final export = v.remove('export') == true;
        if (v.remove('reset') == true) v['hidden'] = <String, dynamic>{};
        await book.save(prefs.change(v));
        if (export && valid) {
          final data = jsonEncode(
            book.all
                .where(
                  (e) =>
                      !e.shared &&
                      e.kind != Section.health &&
                      e.kind != Section.preference &&
                      e.kind != Section.reminder,
                )
                .map((e) => e.toJson())
                .toList(),
          );
          await share(data);
        }
      },
      seed: {
        'from': 21,
        'until': 8,
        'enabled': true,
        'stock': true,
        'shopping': true,
        'agenda': true,
        ...prefs.fields,
      },
      help:
          'Quiet hours apply to new personal reminders. The optional export includes private financial records. Photos, health and shared records are excluded.',
    );
  }

  List<Widget> briefing() {
    final now = DateTime.now();
    final prefs =
        book.get('briefing') ??
        Entry(Section.preference, 'Overview', id: 'briefing');
    if (prefs.fields['enabled'] == false) return [];
    final hidden = Fields.from(prefs.fields['hidden'] ?? {});
    final suggestions = <String, (Entry, String)>{};
    void add(Entry e, String reason) {
      final key = '${e.id}-${e.revision}';
      if ((hidden[key] ?? 0) > now.millisecondsSinceEpoch) return;
      suggestions[key] = (e, reason);
    }

    if (prefs.fields['agenda'] != false) {
      for (final a in agenda(
        book,
        midnight(now),
        now.add(const Duration(days: 3)),
      )) {
        if (a.entry != null) add(a.entry!, '${a.source} · ${dayKey(a.date)}');
      }
    }
    for (final e in book.all) {
      if (e.kind == Section.notice &&
          (e.date('date') == null ||
              !e.date('date')!.isBefore(midnight(now)))) {
        add(e, 'Household notice');
      }
      if (e.kind == Section.stock &&
          prefs.fields['stock'] != false &&
          e.supply.effectiveStatus(now) != SupplyStatus.okay) {
        add(e, e.supply.displayStatusLabel(now));
      }
      if (e.kind == Section.list &&
          prefs.fields['shopping'] != false &&
          !e.flag('archived') &&
          e.lines.any((l) => l.outstanding > 0 || l.waiting > 0)) {
        add(e, 'Check shopping');
      }
    }
    return [
      for (final s in suggestions.entries.take(3))
        row(
          s.value.$1.title,
          s.value.$2,
          () => open(s.value.$1),
          trailing: IconButton(
            tooltip: 'Suggestion options',
            icon: const Icon(Icons.more_horiz),
            onPressed: () => run(() async {
              final action = await choose('Suggestion', [
                'Snooze for 4 hours',
                'Dismiss until changed',
                'Preferences',
              ]);
              if (action == null || !valid) return;
              if (action == 'Preferences') {
                await preferences();
                return;
              }
              hidden.removeWhere((k, v) => v < now.millisecondsSinceEpoch);
              hidden[s.key] = action.startsWith('Snooze')
                  ? now.add(const Duration(hours: 4)).millisecondsSinceEpoch
                  : DateTime(2100).millisecondsSinceEpoch;
              await book.save(prefs.change({'hidden': hidden}));
            }),
          ),
        ),
    ];
  }

  Future<void> discover(bool assistant) async {
    var query = '', prior = '', draft = '';
    final turns = <String>[];
    final excluded = <String>{};
    await page(assistant ? 'Ask Homi' : 'Search', (ui, redraw) {
      final now = DateTime.now();
      final cooking =
          assistant &&
          (query.contains('cook') ||
              query.contains('dinner') ||
              query.startsWith('alternative') ||
              query.startsWith('without') ||
              query.contains('feel like'));
      final billsOnly =
          assistant && (query.contains('bill') || query.contains('expense'));
      final today =
          assistant &&
          (query.contains('today') || query.contains('due') || billsOnly);
      final shopping =
          assistant && query.startsWith('add ') && query.contains('shopping');
      final terms = query
          .split(RegExp(r'\W+'))
          .where(
            (s) =>
                s.length > 2 &&
                ![
                  'what',
                  'where',
                  'did',
                  'put',
                  'have',
                  'the',
                  'when',
                  'was',
                  'last',
                  'service',
                  'serviced',
                  'stored',
                  'store',
                  'find',
                  'please',
                  'can',
                  'about',
                ].contains(s),
          )
          .toList();
      bool hit(String text) => terms.isEmpty
          ? normalized(text).contains(query)
          : terms.every((w) => normalized(text).contains(w));
      final found = book.all
          .where(
            (e) =>
                _labels.containsKey(e.kind) &&
                ![
                  Section.health,
                  Section.handover,
                  Section.document,
                  Section.receipt,
                ].contains(e.kind) &&
                (cooking
                    ? e.kind == Section.recipe &&
                          !excluded.any(
                            (word) => normalized(
                              '${e.title} ${e.lines.map((l) => l.name)}',
                            ).contains(word),
                          )
                    : hit(
                        [
                          e.title,
                          e.text('location'),
                          e.text('area'),
                          e.text('category'),
                          e.text('tags'),
                          e.text('brand'),
                          e.text('store'),
                          if (e.kind == Section.list)
                            e.lines.map((l) => l.name).join(' '),
                        ].join(' '),
                      )),
          )
          .take(40)
          .toList();
      void ask(String raw) {
        if (raw.trim().isEmpty) return;
        prior = query;
        query = normalized(raw);
        if (assistant) {
          turns.add(raw.trim());
          if (turns.length > 5) turns.removeAt(0);
          final avoid = RegExp(
            r'(?:without |feel like |exclude )(.+)$',
          ).firstMatch(query);
          if (avoid != null) {
            excluded.add(avoid[1]!.replaceAll(RegExp(r'[.?]'), ''));
          }
        }
        redraw();
      }

      final due = agenda(
        book,
        midnight(now),
        DateTime(now.year, now.month, now.day + (billsOnly ? 7 : 1)),
      ).where((a) => !billsOnly || a.entry?.kind == Section.bill).toList();
      final tasks = book.app.tasks.where(
        (t) => today ? !t.completed && t.dueAt == null : hit(t.title),
      );
      final supplies = book.app.supplies.where((s) => hit(s.name));
      final assets = book.app.homeThings.where(
        (t) => hit('${t.name} ${t.location}'),
      );
      final stock = cooking && found.isNotEmpty
          ? IngredientStock(book.of(Section.stock).where((s) => !s.shared), now)
          : null;
      final gaps = <String, int>{};
      if (stock != null) {
        for (final recipe in found) {
          gaps[recipe.id] = stock
              .match(recipe, recipe.number('servings', 1))
              .where((r) => r.missing > 0)
              .length;
        }
        found.sort((a, b) => gaps[a.id]!.compareTo(gaps[b.id]!));
      }
      return [
        if (assistant)
          const Text(
            'On this phone · Simple requests use saved records. Nothing is sent to an AI service.',
          ),
        TextField(
          decoration: InputDecoration(
            labelText: assistant
                ? 'Ask about your home'
                : 'Search by name, item or place',
            suffixIcon: IconButton(
              icon: Icon(assistant ? Icons.send_outlined : Icons.search),
              onPressed: () => ask(draft),
            ),
          ),
          onSubmitted: ask,
          onChanged: (v) {
            draft = v;
            if (!assistant) {
              query = normalized(v);
              redraw();
            }
          },
        ),
        if (assistant)
          ui.actions([
            for (final s in [
              'Dinner',
              'Today',
              'Bills due',
              'Prepare for holiday',
            ])
              ui.link(Icons.arrow_forward, s, () => ask(s)),
          ]),
        if (query.isEmpty)
          const Text('Try a product, a storage location or a task.')
        else ...[
          if (assistant)
            for (final t in turns)
              Text(t, style: Theme.of(ui.context).textTheme.titleMedium),
          if (shopping)
            ui.primary(
              'Review shopping items',
              () => ui.paste(
                null,
                query
                    .substring(4)
                    .split(RegExp(r'\s+to\s+'))
                    .first
                    .replaceAll(RegExp(r',\s*| and '), '\n'),
              ),
            )
          else if (assistant && query.startsWith('add task '))
            ui.primary(
              'Review task',
              () => ui.edit(
                'Personal task',
                [_title],
                (v) => book.app.addTask(
                  title: v['title'],
                  createdByName: 'You',
                  createdByUid: book.uid,
                ),
                seed: {'title': query.substring(9)},
              ),
            )
          else if (assistant && query.contains('holiday'))
            ui.primary(
              'Review holiday checklist',
              () => ui.recordForm(
                Section.project,
                seed: {'title': 'Holiday', 'mode': 'Holiday'},
              ),
            )
          else if (today) ...[
            for (final a in due)
              ui.row(a.title, '${a.source} · ${dayKey(a.date)}', () async {
                if (a.entry != null) {
                  await ui.open(a.entry!);
                } else {
                  await ui.calendar();
                }
              }),
            if (due.isEmpty) const Text('Nothing scheduled for this period.'),
          ] else ...[
            if (cooking && prior.isNotEmpty && excluded.isNotEmpty)
              Text(
                'Excluding ${excluded.join(', ')} by name. Check all ingredients.',
              ),
            for (final e in found)
              ui.row(
                e.title,
                cooking
                    ? '${gaps[e.id]} ingredients to check'
                    : [
                        _labels[e.kind]!,
                        e.shared ? 'Household' : 'Personal',
                        e.text('location'),
                        e.text('area'),
                      ].where((s) => s.isNotEmpty).join(' · '),
                () => ui.open(e),
              ),
            if (!cooking) ...[
              for (final e in assets)
                ui.row(
                  e.name,
                  'Home · ${e.location}',
                  () => showHomiInfoSheet(
                    ui.context,
                    title: e.name,
                    message: [
                      e.location,
                      for (final h in book.app.homeEvents.where(
                        (h) => h.thingId == e.id,
                      ))
                        '${dayKey(h.date)} · ${h.title}',
                    ].join('\n'),
                  ),
                ),
              for (final e in supplies)
                ui.row(
                  e.name,
                  'Supplies · ${e.quantityLabel ?? e.status.label}',
                  () => ui.toList([
                    Line(e.name, unit: e.unit ?? SupplyUnit.item),
                  ]),
                ),
            ],
            if (found.isEmpty &&
                (cooking ||
                    (assets.isEmpty && supplies.isEmpty && tasks.isEmpty)))
              const Text('No matches. Try a shorter description.'),
          ],
          if (!shopping && !cooking && !billsOnly)
            for (final task in tasks)
              ui.row(
                task.title,
                task.completed ? 'Task · done' : 'Task · open',
                () async {
                  if (await ui.confirm(
                    task.title,
                    task.notes ?? 'Change the task status?',
                    task.completed ? 'Reopen' : 'Complete',
                  )) {
                    await book.app.toggleTask(
                      task.id,
                      actorName: 'You',
                      actorUid: book.uid,
                    );
                    redraw();
                  }
                },
              ),
        ],
      ];
    });
  }
}
