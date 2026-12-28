part of 'household_tools.dart';

const _labels = <Section, String>{
  Section.list: 'Shopping',
  Section.stock: 'Storage',
  Section.recipe: 'Recipes',
  Section.meal: 'Meals',
  Section.bill: 'Expenses',
  Section.saved: 'Save for Later',
  Section.asset: 'Assets & Find my things',
  Section.vehicle: 'Vehicles',
  Section.pet: 'Pets',
  Section.contact: 'Directory',
  Section.health: 'Personal health',
  Section.event: 'Events',
  Section.project: 'Projects',
  Section.notice: 'Noticeboard',
  Section.handover: 'Handovers',
  Section.receipt: 'Receipts',
  Section.responsibility: 'Responsibilities',
  Section.document: 'Documents',
};

const _modes = {
  'Holiday': [
    'Pack essentials',
    'Arrange pet care',
    'Check doors and appliances',
  ],
  'Moving': [
    'Label boxes by room',
    'Update addresses',
    'Arrange utility handover',
  ],
  'Hosting': [
    'Confirm guests',
    'Plan the menu',
    'Prepare guest space',
    'Clean up',
  ],
  'Power outage': [
    'Check lights and batteries',
    'Record available backup power',
    'Check water supplies',
  ],
  'Emergency': [
    'Confirm emergency contacts',
    'Review household procedures',
    'Check first aid supplies',
  ],
};
const _photo = _Input('photo', 'Photo', type: 'photo');
const _tag = _Input('tag', 'Price tag photo', type: 'photo');
const _when = _Input('date', 'Next date', type: 'date');
const _time = _Input('time', 'Reminder time', type: 'time');
const _alert = _Input('notify', 'Private reminder', type: 'check');
const _link = _Input('link', 'Web link', max: 1000, hint: 'https://');
const _price = _Input('price', 'Price', type: 'number');
const _shop = _Input('store', 'Store');
const _observed = _Input(
  'observed',
  'Observed on',
  type: 'date',
  required: true,
);

List<_Input> _inputs(Section kind, {bool shared = false}) => switch (kind) {
  Section.asset => [
    _title,
    _photo,
    const _Input('brand', 'Brand and model'),
    const _Input('serial', 'Serial number'),
    const _Input('location', 'Room and cupboard, shelf or container'),
    const _Input('tags', 'Tags'),
    const _Input('borrower', 'Lent to'),
    const _Input('return', 'Return due', type: 'date'),
    const _Input('purchased', 'Purchased', type: 'date'),
    _price,
    _currency,
    _shop,
    const _Input('warranty', 'Warranty ends', type: 'date'),
    const _Input('date', 'Next service', type: 'date'),
    _repeat,
    _alert,
    _link,
    const _Input('proof', 'Proof of purchase', type: 'photo'),
    _notes,
  ],
  Section.saved => [
    if (!shared) _photo,
    _price,
    _currency,
    _title,
    _shop,
    _observed,
    if (!shared) ...[
      _tag,
      const _Input('location', 'Location you choose to record'),
      _link,
      const _Input('target', 'Savings target', type: 'number'),
      const _Input(
        'priority',
        'Priority',
        options: ['Low', 'Normal', 'High'],
        initial: 'Normal',
      ),
    ],
    const _Input('date', 'Desired date', type: 'date'),
    if (!shared) _alert,
    _notes,
  ],
  Section.vehicle => [
    _title,
    _photo,
    const _Input('registration', 'Registration'),
    const _Input('mileage', 'Mileage', type: 'number'),
    const _Input('interval', 'Service interval'),
    const _Input('licence', 'Licence due', type: 'date'),
    const _Input('insurance', 'Insurance'),
    const _Input('date', 'Service due', type: 'date'),
    _alert,
    _link,
    const _Input('notes', 'Service and tyre history', lines: 4, max: 2000),
  ],
  Section.pet => [
    _title,
    _photo,
    const _Input('carer', 'Carer'),
    const _Input('vet', 'Vet contact'),
    const _Input('food', 'Food supply'),
    const _Input('care', 'Care and feeding instructions', lines: 3, max: 1000),
    const _Input(
      'reason',
      'Next care',
      initial: 'Feeding',
      options: ['Feeding', 'Vaccination', 'Vet', 'Grooming', 'Medication'],
    ),
    _when,
    _time,
    _repeat,
    _alert,
    _notes,
  ],
  Section.contact => [
    _title,
    const _Input('category', 'Service'),
    const _Input('phone', 'Phone'),
    const _Input('email', 'Email'),
    _link,
    const _Input('notes', 'Service history', lines: 4, max: 2000),
  ],
  Section.health => [
    _title,
    const _Input(
      'category',
      'Type',
      options: [
        'Medication',
        'Prescription renewal',
        'Appointment',
        'First aid',
      ],
      initial: 'Appointment',
    ),
    _when,
    _time,
    _repeat,
    _alert,
    _notes,
  ],
  Section.project => [
    _title,
    const _Input('date', 'Deadline', type: 'date'),
    const _Input('person', 'Responsible person'),
    const _Input('budget', 'Budget', type: 'number'),
    _currency,
    _alert,
    _link,
    _notes,
  ],
  Section.handover => [
    _title,
    const _Input(
      'instructions',
      'Instructions to share',
      required: true,
      lines: 4,
      max: 1600,
    ),
    const _Input('contacts', 'Selected contact details', lines: 2, max: 400),
  ],
  Section.notice => [
    _title,
    _notes,
    const _Input('choices', 'Poll options, comma separated', max: 300),
    const _Input('date', 'Expires', type: 'date'),
    const _Input('pinned', 'Pin notice', type: 'check'),
  ],
  Section.responsibility => [
    _title,
    const _Input('people', 'Rotation, separated by commas', required: true),
    const _Input('away', 'Temporarily unavailable'),
    _date,
    _time,
    _repeat,
    _alert,
    _notes,
  ],
  Section.document => [_title, _photo, _link, _notes],
  _ => [_title, _notes],
};

String _rotation(Entry e) {
  final names = e
      .text('people')
      .split(',')
      .map((n) => n.trim())
      .where((n) => n.isNotEmpty)
      .toList();
  final away = e.text('away').split(',').map(normalized);
  for (int i = 0; i < names.length; i++) {
    final name = names[(e.number('turn') + i) % names.length];
    if (!away.contains(normalized(name))) return name;
  }
  return 'No one available';
}

extension _Organiser on _Actions {
  Widget image(Entry e, String slot) {
    if (e.shared) return const SizedBox.shrink();
    return FutureBuilder<Uint8List?>(
      future: book.store!.photo(e.id, slot),
      builder: (c, s) => s.data == null
          ? const SizedBox.shrink()
          : InkWell(
              onTap: () => showDialog<void>(
                context: c,
                builder: (_) => Dialog(
                  child: InteractiveViewer(child: Image.memory(s.data!)),
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: Image.memory(
                  s.data!,
                  height: 190,
                  fit: BoxFit.contain,
                  cacheWidth: 560,
                ),
              ),
            ),
    );
  }

  Future<void> organiser() => page(
    'Home records',
    (ui, _) => [
      for (final kind in [
        Section.asset,
        Section.vehicle,
        Section.pet,
        Section.document,
        Section.contact,
        Section.health,
        Section.handover,
      ])
        ui.row(
          _labels[kind]!,
          '${book.of(kind).length} on this phone',
          () => ui.records(kind),
        ),
      ui.row(
        'Preferences',
        'Suggestions, quiet hours and export',
        ui.preferences,
        icon: Icons.settings_outlined,
      ),
    ],
  );
  Future<void> records(Section kind) async {
    String query = '';
    await page(_labels[kind]!, (ui, redraw) {
      final rows = book
          .of(kind)
          .where(
            (e) =>
                normalized('${e.title} ${e.fields}').contains(query) &&
                (kind != Section.notice ||
                    e.date('date') == null ||
                    !e.date('date')!.isBefore(midnight(DateTime.now()))),
          )
          .toList();
      if (kind == Section.notice) {
        rows.sort(
          (a, b) => a.flag('pinned') == b.flag('pinned')
              ? 0
              : a.flag('pinned')
              ? -1
              : 1,
        );
      }
      return [
        if (kind == Section.health)
          const Text(
            'Private on this phone. For your own reminders only. Check your care instructions independently.',
          ),
        if (kind == Section.saved)
          const Text(
            'Photograph, price, save. Observations show what you saw on that date.',
          ),
        if (kind == Section.notice)
          const Text(
            'Visible to your household. Poll responses are identified.',
          ),
        if (kind != Section.receipt)
          ui.primary(
            kind == Section.saved ? 'Save an item' : 'Add record',
            () => ui.recordForm(kind),
          ),
        if (kind == Section.handover && book.online)
          ui.link(
            Icons.lock_outline,
            'Temporary access',
            () => ui.selections(kind),
          ),
        if (kind == Section.project)
          ui.link(Icons.checklist, 'Start a household mode', () async {
            final mode = await ui.choose(
              'Choose a template',
              _modes.keys.toList(),
            );
            if (mode == null) return;
            await ui.recordForm(
              kind,
              seed: {
                'title': mode,
                'mode': mode,
                'notes': mode == 'Emergency'
                    ? 'Use emergency services when needed.'
                    : '',
              },
            );
          }),
        if (kind == Section.asset)
          ui.actions([
            if (book.app.homeThings.isNotEmpty)
              ui.link(Icons.link, 'Link a Home item', () async {
                final things = book.app.homeThings;
                final id = await ui.choose(
                  'Home item',
                  things.map((t) => t.id).toList(),
                  labels: things.map((t) => t.name).toList(),
                );
                if (id == null) return;
                final t = things.firstWhere((t) => t.id == id);
                final existing = book
                    .of(kind)
                    .where((e) => e.text('homeId') == id)
                    .firstOrNull;
                if (existing != null) {
                  await ui.details(existing);
                  return;
                }
                await ui.recordForm(
                  kind,
                  seed: {
                    'title': t.name,
                    'location': t.location,
                    'brand': t.brandModel ?? '',
                    'homeId': id,
                  },
                );
              }),
            ui.link(Icons.ios_share, 'Export selection', () async {
              final selected = <String>[];
              if (await ui.edit(
                'Choose assets',
                [for (final r in rows) _Input(r.id, r.title, type: 'check')],
                (data) {
                  for (final r in rows) {
                    if (data[r.id] == true) {
                      selected.add(
                        [
                          r.title,
                          r.text('brand'),
                          r.text('serial'),
                          r.text('purchased'),
                          r.text('price'),
                          r.text('currency'),
                        ].join(' · '),
                      );
                    }
                  }
                  if (selected.isEmpty) {
                    throw const FormatException('Select at least one asset.');
                  }
                },
                submit: 'Preview',
              )) {
                await ui.share(selected.join('\n'));
              }
            }),
          ]),
        if (rows.isNotEmpty || query.isNotEmpty)
          TextField(
            decoration: const InputDecoration(
              labelText: 'Find a record',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (s) {
              query = normalized(s);
              redraw();
            },
          ),
        if (rows.isEmpty) const Text('No matching records yet.'),
        for (final e in rows)
          ui.row(
            e.title,
            [
              if (e.shared) 'Household',
              if (e.flag('pinned')) 'Pinned',
              if (e.flag('done')) 'Done',
              if (e.text('price').isNotEmpty)
                '${e.text('currency')} ${e.text('price')} · ${e.text('observed')}',
              if (e.kind == Section.responsibility) _rotation(e),
              e.text('location'),
              e.text('store'),
              e.text('date'),
              e.text('reason'),
            ].where((s) => s.isNotEmpty).join(' · '),
            () => ui.open(e),
          ),
      ];
    });
  }

  Future<void> recordForm(
    Section kind, {
    Entry? existing,
    Fields seed = const {},
  }) async {
    var shared = existing?.shared ?? kind == Section.notice;
    if (kind == Section.saved && existing == null && book.online) {
      final scope = await choose('Who can see this?', [
        'Personal · including photos',
        'Household · price and description only',
      ]);
      if (scope == null) return;
      shared = scope.startsWith('Household');
    }
    final old = existing?.date('date');
    await edit(
      _labels[kind]!,
      _inputs(kind, shared: shared),
      (v) async {
        final images = <String, Uint8List>{};
        final data = Fields.from(v);
        for (final key in ['photo', 'proof', 'tag']) {
          final photo = data.remove(key);
          if (photo is Uint8List) images[key] = photo;
        }
        if (kind == Section.saved && data['price'] == '') {
          throw const FormatException('Enter the price you saw.');
        }
        for (final key in ['price', 'target', 'budget']) {
          if ((data[key] ?? '') != '') minor(data[key], data['currency']);
        }
        if ((data['link'] ?? '') != '') {
          final url = Uri.tryParse(data['link']);
          if (url == null || url.scheme != 'https' || url.host.isEmpty) {
            throw const FormatException('Use an https link.');
          }
        }
        final time = data.remove('time');
        if (time != null && time != '' && data['date'] != '') {
          data['date'] = '${data['date']}T$time:00';
        }
        if (kind == Section.responsibility &&
            normalized(data['people']).replaceAll(',', '').trim().isEmpty) {
          throw const FormatException('Enter at least one person.');
        }
        final title = data.remove('title');
        final e =
            (existing ??
                    Entry(
                      kind,
                      title,
                      shared: shared,
                      fields: {
                        for (final key in ['mode', 'homeId', 'source'])
                          if (seed[key] != null) key: seed[key],
                      },
                    ))
                .change(data, name: title);
        if (!shared && kind == Section.saved) {
          final price = Entry(
            Section.price,
            title,
            fields: {
              'parent': e.id,
              for (final key in ['price', 'currency', 'store', 'observed'])
                key: data[key],
            },
          );
          await book.commit([
            e,
            if (existing == null ||
                [
                  'price',
                  'currency',
                  'store',
                  'observed',
                ].any((k) => existing.text(k) != data[k]))
              price,
          ], images: images);
        } else {
          await book.save(e, images: images);
        }
      },
      seed: {
        'observed': _today(),
        if (existing != null) ...{
          ...existing.fields,
          'title': existing.title,
          if (old != null) 'date': dayKey(old),
          if (old != null && midnight(old) != old)
            'time': DateFormat.Hm().format(old),
        },
        ...seed,
      },
      help: shared
          ? 'Shared with the entire household.'
          : kind == Section.handover
          ? 'Include only details the recipient needs. Do not include passwords or private records.'
          : 'Private on this phone.',
    );
  }

  Future<void> _complete(Entry e, {bool skip = false}) async {
    final name = skip
        ? await choose(
            'Choose a replacement',
            e
                .text('people')
                .split(',')
                .map((p) => p.trim())
                .where((p) => p.isNotEmpty)
                .toList(),
          )
        : _rotation(e);
    if (name == null || name == 'No one available') return;
    final people = e.text('people').split(',').map((p) => p.trim()).toList();
    final date = e.date('date')!;
    final index = e.number('iteration') + 1;
    final history = Entry(
      Section.movement,
      e.title,
      fields: {
        'stock': e.id,
        'reason': name,
        'at': DateTime.now().toIso8601String(),
        'due': dayKey(date),
      },
    );
    final anchor = e.date('anchor') ?? date;
    await book.commit([
      history,
      e.change({
        'turn': people.indexOf(name) + 1,
        'done': e.text('frequency') == 'Once',
        'iteration': index,
        'anchor': anchor.toIso8601String(),
        'date': occurrence(
          anchor,
          e.text('frequency'),
          index,
        ).toIso8601String(),
      }),
    ]);
  }

  Future<void> details(Entry initial) async {
    await page(initial.title, (ui, redraw) {
      final e = book.get(initial.id)!;
      final kind = e.kind;
      final children = book.all.where((r) => r.text('parent') == e.id);
      final tasks = book.app.tasks.where(
        (t) => (e.fields['tasks'] as List? ?? []).contains(t.id),
      );
      return [
        if (!e.shared)
          for (final slot in ['photo', 'tag', 'proof']) ui.image(e, slot),
        ui.heading(e.title),
        if (kind == Section.event)
          Text(
            '${e.text('date')} · ${e.text('frequency')}\n${e.text('place')}\n${e.text('notes')}',
          ),
        for (final f in _inputs(kind, shared: e.shared))
          if (e.fields[f.key] != null &&
              e.fields[f.key] != '' &&
              e.fields[f.key] != false)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(f.label),
              subtitle: Text(e.fields[f.key].toString()),
            ),
        if (kind == Section.receipt) ...[
          Text(
            '${e.text('date')} · ${e.text('reference')} · ${e.text('currency')} ${e.text('total')}',
          ),
          for (final r in e.rows('rows'))
            ui.row(
              r['name'],
              '${r['excluded'] == true ? 'Excluded' : 'Received'} · ${r['price']}',
              () => ui.recordForm(
                Section.asset,
                seed: {
                  'source': e.id,
                  'title': r['name'],
                  'price': r['price'],
                  'store': e.title,
                  'currency': e.text('currency'),
                  'purchased': e.text('date'),
                },
              ),
              icon: Icons.home_outlined,
            ),
        ],
        if (kind == Section.notice) ...[
          ui.heading('Responses'),
          ui.actions([
            for (final choice
                in (e.text('choices').isEmpty ? 'Seen' : e.text('choices'))
                    .split(',')
                    .map((v) => v.trim())
                    .where((s) => s.isNotEmpty))
              ui.link(
                Icons.how_to_vote,
                choice,
                () => book.cloud!.send('respond', e, {'choice': choice}),
              ),
          ]),
          for (final r in e.rows('responses'))
            Text('${book.person(r['uid'])} · ${r['choice']}'),
        ],
        if (kind == Section.project) ...[
          ui.heading('Tasks'),
          for (final t in tasks)
            CheckboxListTile(
              title: Text(t.title),
              value: t.completed,
              onChanged: (_) async {
                await book.app.toggleTask(
                  t.id,
                  actorName: 'You',
                  actorUid: book.uid,
                );
                redraw();
              },
            ),
          ui.actions([
            ui.link(Icons.add, 'Add task', () => ui.projectTasks(e, [])),
            if (e.text('mode').isNotEmpty && e.fields['tasks'] == null)
              ui.link(
                Icons.checklist,
                'Use checklist',
                () => ui.projectTasks(e, _modes[e.text('mode')]!),
              ),
            if (e.text('list').isEmpty)
              ui.link(Icons.shopping_cart, 'Create shopping list', () async {
                final l = await ui.newList(title: e.title);
                if (l != null) await book.save(e.change({'list': l.id}));
              })
            else if (book.get(e.text('list')) != null)
              ui.link(
                Icons.shopping_cart,
                'Shop',
                () => ui.shopping(book.get(e.text('list'))!),
              ),
          ]),
        ],
        if (kind == Section.responsibility) ...[
          ui.heading('Next · ${_rotation(e)}'),
          if (!e.flag('done'))
            ui.actions([
              ui.link(Icons.check, 'Completed', () => ui._complete(e)),
              ui.link(
                Icons.swap_horiz,
                'Someone else did it',
                () => ui._complete(e, skip: true),
              ),
            ]),
          FutureBuilder<List<Entry>>(
            future: book.store!.history(e.id),
            builder: (c, s) => Column(
              children: [
                for (final r in s.data ?? <Entry>[])
                  Text('${r.text('due')} · ${r.text('reason')}'),
              ],
            ),
          ),
        ],
        if (kind == Section.saved && !e.shared) ...[
          ui.heading('Price observations'),
          for (final r in children.where((p) => p.kind == Section.price))
            Text(
              '${r.text('observed')} · ${r.text('store')} · ${r.text('currency')} ${r.text('price')}',
            ),
          ui.link(
            Icons.add,
            'Compare another price',
            () =>
                ui.recordForm(kind, existing: e, seed: {'observed': _today()}),
          ),
        ],
        ui.actions([
          if (kind == Section.saved) ...[
            ui.link(
              Icons.shopping_cart_outlined,
              'Add to list',
              () => ui.toList([Line(e.title)]),
            ),
            ui.link(
              Icons.inventory_2_outlined,
              'Received into storage',
              () => ui.stockForm(seed: {'title': e.title}),
            ),
            ui.link(
              Icons.home_outlined,
              'Add as asset',
              () => ui.recordForm(
                Section.asset,
                seed: {
                  'title': e.title,
                  'price': e.text('price'),
                  'currency': e.text('currency'),
                  'store': e.text('store'),
                  'purchased': _today(),
                  'source': e.id,
                },
              ),
            ),
          ],
          if ([
            Section.saved,
            Section.vehicle,
            Section.project,
            Section.asset,
          ].contains(kind))
            ui.link(
              Icons.payments_outlined,
              'Record expense',
              () => ui.billForm(
                title: e.title,
                price: e.text('price'),
                currency: e.text('currency', 'ZAR'),
                parent: e.id,
              ),
            ),
          if (kind == Section.pet) ...[
            if (e.text('food').isNotEmpty)
              ui.link(
                Icons.add_shopping_cart,
                'Buy food',
                () => ui.toList([Line(e.text('food'))]),
              ),
            ui.link(
              Icons.assignment_outlined,
              'Sitter preview',
              () => ui.recordForm(
                Section.handover,
                seed: {
                  'title': e.title,
                  'instructions': e.text('care'),
                  'contacts': e.text('vet'),
                },
              ),
            ),
          ],
          if (e.text('borrower').isNotEmpty)
            ui.link(
              Icons.assignment_return,
              'Returned',
              () => book.save(e.change({'borrower': '', 'return': ''})),
            ),
          if (kind == Section.handover && book.online)
            ui.link(
              Icons.lock_outline,
              'Temporary access',
              () => ui.grant(
                e,
                [e.text('instructions'), e.text('contacts')].join('\n'),
              ),
            ),
          if (kind == Section.handover)
            ui.link(
              Icons.share,
              'Preview and share',
              () => ui.share(
                [
                  e.title,
                  e.text('instructions'),
                  e.text('contacts'),
                ].join('\n'),
              ),
            ),
          if (e.text('link').isNotEmpty)
            ui.link(
              Icons.open_in_new,
              'Open link',
              () => ui.external(Uri.parse(e.text('link'))),
            ),
          if (e.text('phone').isNotEmpty)
            ui.link(
              Icons.call_outlined,
              'Call',
              () => ui.external(Uri(scheme: 'tel', path: e.text('phone'))),
            ),
          if (e.text('email').isNotEmpty)
            ui.link(
              Icons.mail_outline,
              'Email',
              () => ui.external(Uri(scheme: 'mailto', path: e.text('email'))),
            ),
          if (kind == Section.event)
            ui.link(
              Icons.edit,
              'Edit event',
              () => ui.eventDraft('', existing: e),
            )
          else if (![Section.receipt, Section.meal].contains(kind))
            ui.link(Icons.edit, 'Edit', () => ui.recordForm(kind, existing: e)),
          if (kind != Section.receipt)
            ui.link(Icons.delete_outline, 'Delete', () => ui.remove(e)),
        ]),
      ];
    }, record: initial.id);
  }

  Future<void> projectTasks(Entry e, List<String> titles) async {
    if (!await edit(
      'Create project tasks',
      [
        const _Input(
          'tasks',
          'One task per line',
          lines: 4,
          required: true,
          max: 1200,
        ),
      ],
      (v) async {
        final ids = <String>[...?(e.fields['tasks'] as List?)?.cast<String>()];
        for (final line
            in (v['tasks'] as String)
                .split('\n')
                .where((s) => s.trim().isNotEmpty)) {
          final id = newId();
          await book.app.addTask(
            title: line,
            createdByName: 'You',
            createdByUid: book.uid,
            dueAt: e.date('date'),
            taskId: id,
          );
          ids.add(id);
        }
        await book.save(e.change({'tasks': ids}));
      },
      seed: {'tasks': titles.join('\n')},
    )) {
      return;
    }
  }

  Future<void> external(Uri uri) async {
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      toast('No app is available to open this.');
    }
  }
}
