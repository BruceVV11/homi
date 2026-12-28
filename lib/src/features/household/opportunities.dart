part of 'household_tools.dart';

List<Entry> _errands(BookController book, Entry place) {
  final target = place.text('target');
  if (target != '') {
    final saved = book.get(target);
    if (saved != null && saved.kind == Section.saved && !saved.flag('done')) {
      return [saved];
    }
    final task = book.app.tasks
        .where((t) => t.id == target && !t.completed)
        .firstOrNull;
    return task == null
        ? []
        : [Entry(Section.responsibility, task.title, id: task.id)];
  }
  return book.of(Section.list).where((e) {
    if (e.flag('archived')) return false;
    final shop = normalized(e.text('store'));
    if (shop != '' && !normalized(place.title).contains(shop)) return false;
    return e.lines.any((l) {
      final shopper = l.assignee.isEmpty ? e.text('assignee') : l.assignee;
      return l.outstanding > 0 &&
          l.state == 'open' &&
          (shopper == '' || shopper == book.uid);
    });
  }).toList();
}

Future<void> clearPlaces(HomiNotificationService service) async {
  await service.clearOpportunity();
  try {
    await capture.invokeMethod('fences', []);
  } on PlatformException {
    // Old IDs are also rejected against the currently authorized profile.
  }
}

Future<void> _register(Iterable<Entry> places) async {
  final fences = [
    for (final p in places)
      if (p.flag('enabled'))
        {'id': p.id, 'lat': p.fields['lat'], 'lon': p.fields['lon']},
  ];
  if (fences.length > 20) throw const FormatException('Use up to 20 places.');
  await capture.invokeMethod<void>('fences', fences);
}

Future<void> restorePlaces(BookController book) async {
  if (!book.locationEligible || book.of(Section.reminder).isEmpty) return;
  final session = book.session;
  try {
    if (await Geolocator.checkPermission() == LocationPermission.always &&
        session == book.session &&
        book.locationEligible) {
      await _register(book.of(Section.reminder));
    }
  } on Exception {
    return;
  }
}

Future<void> handleDwell(
  BookController book,
  HomiNotificationService service,
  List<String> ids,
) async {
  final session = book.session;
  if (!book.locationEligible ||
      !book.ready ||
      !service.preferences.allowsCategory('nearby')) {
    return;
  }
  try {
    if (await Geolocator.checkPermission() != LocationPermission.always ||
        await capture.invokeMethod<bool>('canNotify') != true) {
      return;
    }
    await service.refreshPermissionState(register: false);
    if (session != book.session) return;
    final now = DateTime.now();
    final prefs = book.get('briefing');
    final history =
        book.get('opportunity') ??
        Entry(Section.preference, 'Opportunities', id: 'opportunity');
    final dates = (history.fields['dates'] as List? ?? [])
        .map((d) => DateTime.parse(d).toLocal())
        .where((d) => d.isAfter(now.subtract(const Duration(days: 2))))
        .toList();
    final window = ShoppingWindow(
      from: prefs?.number('from', 21) ?? 21,
      until: prefs?.number('until', 8) ?? 8,
      hours: history.number('hours', 4),
      limit: history.number('limit', 2),
    );
    final place = book
        .of(Section.reminder)
        .where(
          (p) =>
              p.flag('enabled') &&
              ids.contains(p.id) &&
              _errands(book, p).isNotEmpty,
        )
        .firstOrNull;
    if (place == null ||
        !window.permits(
          now,
          dates,
          enabled: service.preferences.enabled,
          permission: service.osPermissionGranted,
          dwell: true,
          fresh: true,
          eligible: true,
          snooze: history.date('until'),
        )) {
      return;
    }
    final token = newId();
    final first = _errands(book, place).first;
    final reservation = history.change({
      'place': place.id,
      'token': token,
      'record': first.id,
      'dates': [...dates, now].map((t) => t.toUtc().toIso8601String()).toList(),
    });
    if (await book.commit([reservation]) &&
        session == book.session &&
        _errands(book, place).any((e) => e.id == first.id)) {
      await service.showOpportunity(
        token: token,
        shopping:
            first.shared &&
            first.kind == Section.list &&
            first.text('assignee').isEmpty,
      );
    }
  } on Exception {
    // A race, missing permission or inaccessible state suppresses this alert.
  }
}

Future<void> openOpportunity(
  BuildContext context,
  BookController book,
  String token,
  String action,
) async {
  if (!book.locationEligible) return;
  final ui = _Actions(context, book);
  final history = book.get('opportunity');
  final place = book.get(history?.text('place') ?? '');
  if (history == null ||
      token.isEmpty ||
      token != history.text('token') ||
      place == null ||
      !place.flag('enabled')) {
    return;
  }
  await ui.run(() async {
    final first = _errands(
      book,
      place,
    ).where((e) => e.id == history.text('record')).firstOrNull;
    if (first == null) return;
    if (action == 'today' || action == 'later') {
      final now = DateTime.now();
      final until = action == 'today'
          ? DateTime(now.year, now.month, now.day + 1)
          : now.add(const Duration(hours: 4));
      await book.save(history.change({'until': until.toIso8601String()}));
      ui.toast('Reminders snoozed');
      return;
    }
    if (first.kind == Section.saved) {
      await ui.details(first);
      return;
    }
    if (first.kind == Section.responsibility) {
      await showHomiInfoSheet(
        ui.context,
        title: first.title,
        message: 'Open Tasks to complete this reminder.',
      );
      return;
    }
    if (action == 'claim' &&
        first.shared &&
        first.text('assignee').isEmpty &&
        await ui.confirm(
          'Claim ${first.title}?',
          'Take responsibility for the unassigned items on this household list?',
          "I'll get it",
        ) &&
        ui.valid) {
      await book.save(first.change({'assignee': book.uid}));
    }
    if (ui.valid) await ui.shopping(first);
  });
}

extension _Places on _Actions {
  Future<void> places() async {
    await page('Smart Reminders', (ui, redraw) {
      final saved = book.of(Section.reminder).toList();
      final policy =
          book.get('opportunity') ??
          Entry(Section.preference, 'Opportunities', id: 'opportunity');
      return [
        const Text(
          'Android checks for about two minutes near a saved point within 200 m. Alerts can be delayed or missed, especially if Homi is stopped. Check only when safe.',
        ),
        ui.row(
          'Limits',
          'Every ${policy.number('hours', 4)} h at most · ${policy.number('limit', 2)} per local day',
          () => ui.edit(
            'Reminder limits',
            [
              const _Input(
                'hours',
                'Minimum hours',
                initial: '4',
                options: ['4', '6', '8', '12', '24'],
              ),
              const _Input(
                'limit',
                'Daily limit',
                initial: '2',
                options: ['1', '2'],
              ),
            ],
            (v) => book.save(
              policy.change({
                'hours': int.parse(v['hours']),
                'limit': int.parse(v['limit']),
              }),
            ),
            seed: {
              'hours': '${policy.number('hours', 4)}',
              'limit': '${policy.number('limit', 2)}',
            },
          ),
        ),
        ui.link(Icons.bedtime_outlined, 'Quiet hours', ui.preferences),
        ui.primary('Save this place', () async {
          final consent = await ui.confirm(
            'Use background location for reminders?',
            'Homi uses your location even when the app is closed or not in use to detect a stop near a place you save. This saves the current point on this phone only. It does not turn on live sharing. You can remove places here.',
            'Continue',
          );
          if (!consent || !ui.valid) return;
          try {
            await book.requestLocation!();
          } on StateError catch (e) {
            ui.toast(e.message);
            return;
          }
          final choices = [
            for (final t in book.app.tasks)
              if (!t.completed) (t.id, 'Task · ${t.title}'),
            for (final s in book.of(Section.saved))
              if (!s.shared) (s.id, 'Saved · ${s.title}'),
          ];
          final target = await ui.choose(
            'Remind me about',
            ['', ...choices.map((t) => t.$1)],
            labels: ['Shopping', ...choices.map((t) => t.$2)],
          );
          if (target == null || !ui.valid) return;
          await ui.edit(
            'Name this place',
            [_title],
            (v) async {
              final pos = await Geolocator.getCurrentPosition(
                locationSettings: const LocationSettings(
                  accuracy: LocationAccuracy.high,
                  timeLimit: Duration(seconds: 18),
                ),
              );
              if (!ui.valid) return;
              final e = Entry(
                Section.reminder,
                v['title'],
                fields: {
                  'enabled': true,
                  'target': target,
                  'lat': pos.latitude,
                  'lon': pos.longitude,
                },
              );
              await _register([...saved, e]);
              if (ui.valid) await book.save(e);
            },
            help:
                'Only save a place while you are there, for example a regular supermarket.',
            submit: 'Enable here',
          );
        }),
        for (final p in saved)
          ui.row(
            p.title,
            'Remove reminder and saved location',
            () async {
              if (!await ui.confirm('Remove this place?', p.title, 'Remove')) {
                return;
              }
              await book.delete(p);
              await book.clearOpportunity?.call();
              await _register(book.of(Section.reminder));
            },
            icon: Icons.location_off_outlined,
          ),
      ];
    });
  }
}
