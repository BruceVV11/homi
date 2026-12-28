part of 'household_tools.dart';

extension _SelectedAccess on _Actions {
  Future<void> grant(Entry e, String body) async {
    final service = book.cloud!;
    final members = service.names.keys.where((m) => m != book.uid).toList();
    if (members.isEmpty) {
      toast('No other household members are available.');
      return;
    }
    final viewer = await choose(
      'Choose one member',
      members,
      labels: members.map(book.person).toList(),
    );
    if (viewer == null || !valid) return;
    final id = newId();
    if (await edit(
      'Share with ${book.person(viewer)}?',
      [
        const _Input(
          'days',
          'Access in days',
          initial: '1',
          options: ['1', '3', '7', '14', '30'],
        ),
      ],
      (v) async {
        await service.access('grant', e.kind, id, {
          'viewer': viewer,
          'days': int.parse(v['days']),
          'title': e.title,
          'body': body,
        });
      },
      help:
          '${e.title}\n$body\n\nRead-only snapshot. Changes to the original are separate. Revoke access from the selection list. The recipient could retain a copy.',
      submit: 'Allow access',
    )) {
      toast('Access granted');
    }
  }

  Future<void> selections(Section kind) async {
    final service = book.cloud!;
    final data = await service.access('selections', kind, newId());
    final choices = (data['previews'] as List).cast<Map>();
    if (!valid) return;
    if (choices.isEmpty) {
      toast('No active selections');
      return;
    }
    final id = await choose(
      'Read-only selections',
      [for (final p in choices) p['id'] as String],
      labels: [
        for (final p in choices)
          '${p['title']} · ${p['owner'] == book.uid ? 'Revoke for ${book.person(p['viewer'])}' : 'From ${book.person(p['owner'])}'}',
      ],
    );
    if (id == null || !valid) return;
    final p = choices.firstWhere((p) => p['id'] == id);
    if (p['owner'] == book.uid) {
      if (await confirm('Revoke access?', p['title'], 'Revoke')) {
        await service.access('revoke', kind, id);
      }
      return;
    }
    final view = await service.access('preview', kind, id);
    if (!valid || !context.mounted) return;
    final end = DateTime.fromMillisecondsSinceEpoch(view['expires']);
    final seconds = min(60, end.difference(DateTime.now()).inSeconds);
    if (seconds <= 0) return;
    Timer? timer;
    try {
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheet) {
          timer ??= Timer(Duration(seconds: seconds), () {
            if (sheet.mounted && ModalRoute.of(sheet)?.isCurrent == true) {
              Navigator.pop(sheet);
            }
          });
          return ListenableBuilder(
            listenable: book,
            builder: (c, _) => !valid || !book.online || book.cloud != service
                ? const Text('Access ended')
                : SafeArea(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            view['title'],
                            style: Theme.of(c).textTheme.titleLarge,
                          ),
                          Text(view['body']),
                          Text(
                            'Snapshot · available until ${DateFormat.yMMMd().add_Hm().format(end)}',
                          ),
                        ],
                      ),
                    ),
                  ),
          );
        },
      );
    } finally {
      timer?.cancel();
    }
  }
}
