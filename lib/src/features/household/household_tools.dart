import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/household_book.dart';
import '../../domain/provisions.dart';
import '../../domain/supply_item.dart';
import '../../services/homi_cloud_actions.dart';
import '../../services/notification_service.dart';
import '../../state/household_book_controller.dart';
import '../../theme/homi_theme.dart';
import '../../widgets/homi_controls.dart';
import '../../widgets/homi_date_time_controls.dart';

part 'shopping.dart';
part 'kitchen.dart';
part 'organiser.dart';
part 'calendar.dart';
part 'discover.dart';
part 'opportunities.dart';
part 'limited_access.dart';

const capture = MethodChannel('homi/capture');

class BookScope extends InheritedNotifier<BookController> {
  const BookScope({required super.notifier, required super.child, super.key});
  static BookController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BookScope>()?.notifier;
}

enum Destination { overview, supplies, home, tasks, people }

class ToolLinks extends StatelessWidget {
  const ToolLinks(this.place, {super.key});
  final Destination place;
  @override
  Widget build(BuildContext context) {
    final book = BookScope.maybeOf(context);
    if (book == null) return const SizedBox.shrink();
    if (book.failed) {
      return const Text(
        'Local tools could not load. Your saved data has been kept.',
      );
    }
    if (!book.ready) return const LinearProgressIndicator();
    final ui = _Actions(context, book);
    final links = switch (place) {
      Destination.overview => [
        ui.link(Icons.search, 'Search', () => ui.discover(false)),
        ui.link(Icons.calendar_month_outlined, 'Calendar', () => ui.calendar()),
        ui.link(Icons.chat_bubble_outline, 'Ask Homi', () => ui.discover(true)),
      ],
      Destination.supplies => [
        ui.link(Icons.shopping_cart_outlined, 'Shopping', ui.lists),
        ui.link(Icons.kitchen_outlined, 'Storage', ui.stock),
        ui.link(Icons.restaurant_menu, 'Cooking', ui.kitchen),
        ui.link(Icons.receipt_long_outlined, 'Import', ui.imports),
        ui.link(Icons.qr_code_scanner, 'Scan', ui.scan),
        if (book.locationEligible)
          ui.link(Icons.location_on_outlined, 'Smart Reminders', ui.places),
      ],
      Destination.home => [
        ui.link(
          Icons.bookmark_border,
          'Save for Later',
          () => ui.records(Section.saved),
        ),
        ui.link(Icons.payments_outlined, 'Expenses', ui.bills),
        ui.link(Icons.home_work_outlined, 'Home records', ui.organiser),
      ],
      Destination.tasks => [
        ui.link(
          Icons.checklist,
          'Projects & modes',
          () => ui.records(Section.project),
        ),
        ui.link(
          Icons.autorenew,
          'Responsibilities',
          () => ui.records(Section.responsibility),
        ),
      ],
      Destination.people => [
        if (book.online)
          ui.link(
            Icons.campaign_outlined,
            'Noticeboard',
            () => ui.records(Section.notice),
          ),
        ui.link(
          Icons.assignment_outlined,
          'Handovers',
          () => ui.records(Section.handover),
        ),
      ],
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: 6, runSpacing: 2, children: links),
          if (place == Destination.overview) ...ui.briefing(),
          if (place == Destination.supplies)
            for (final draft in book.pending)
              ui.row(
                'Pending · ${draft.title}',
                'Household ${draft.text('action') == 'receipt' ? 'receipt' : 'meal'} · Check before trying again',
                () async {
                  final choice = await ui.choose('Review pending change', [
                    if (book.online &&
                        book.cloud?.home?.id == draft.text('home'))
                      'Retry original change',
                    'Discard local draft',
                  ]);
                  if (choice == null || !ui.valid) return;
                  if (choice == 'Retry original change') {
                    if (await book.retry(draft)) ui.toast('Saved');
                  } else if (await ui.confirm(
                        'Discard this draft?',
                        'Check household stock first. Discarding the draft cannot undo an update already accepted by the server.',
                        'Discard',
                      ) &&
                      ui.valid) {
                    await book.delete(draft);
                  }
                },
                icon: Icons.sync_problem_outlined,
              ),
          if (place == Destination.supplies &&
              book.of(Section.stock).isNotEmpty)
            ui.row(
              'Stored batches',
              '${book.of(Section.stock).length} in storage · ${book.of(Section.stock).where((e) => e.supply.effectiveStatus(DateTime.now()) != SupplyStatus.okay).length} need attention',
              ui.stock,
              icon: Icons.inventory_2_outlined,
            ),
        ],
      ),
    );
  }
}

Future<void> reviewIncoming(BuildContext context, BookController book) async {
  final ui = _Actions(context, book);
  await ui.run(() async {
    final yes = await ui.confirm(
      'Review shared content?',
      'Read text, a photo or up to five PDF pages on this phone. Nothing is saved until you confirm.',
      'Review',
    );
    if (!yes) {
      await capture.invokeMethod('discard');
      return;
    }
    final text = await capture.invokeMethod<String>('take');
    if (text == null || !ui.valid) return;
    final use = await ui.choose('What did you share?', [
      'Shopping receipt',
      'Shopping list',
      'Appointment or timetable',
    ]);
    if (use == 'Shopping receipt') await ui.reviewReceipt(text);
    if (use == 'Shopping list') await ui.paste(null, text);
    if (use == 'Appointment or timetable') await ui.eventDraft(text);
  });
}

String _error(Object e) => switch (e) {
  FormatException f => f.message,
  HomiCloudActionException _ =>
    'The household record could not be confirmed. Check your connection and the latest version.',
  PlatformException p =>
    p.message ?? 'Try another image or enter the information by hand.',
  _ => 'Could not finish that change. Review your information and try again.',
};

class _Input {
  const _Input(
    this.key,
    this.label, {
    this.initial = '',
    this.required = false,
    this.options,
    this.lines = 1,
    this.type = 'text',
    this.hint,
    this.max = 120,
  });
  final String key, label, initial, type;
  final String? hint;
  final int lines, max;
  final bool required;
  final List<String>? options;
}

const _title = _Input('title', 'Name', required: true);
const _notes = _Input('notes', 'Notes', lines: 3, max: 400);
const _currency = _Input(
  'currency',
  'Currency',
  initial: 'ZAR',
  max: 3,
  required: true,
);
const _date = _Input('date', 'Date', type: 'date', required: true);
const _repeat = _Input(
  'frequency',
  'Repeat',
  options: frequencies,
  initial: 'Once',
);
const _visibility = _Input(
  'shared',
  'Share with every current household member',
  type: 'check',
);
String _today() => dayKey(DateTime.now());

class _Actions {
  _Actions(this.context, this.book)
    : session = book.session,
      household = book.online ? book.cloud?.home?.id : null;
  final BuildContext context;
  final BookController book;
  final int session;
  final String? household;
  bool get valid => context.mounted && session == book.session;

  // Modal routes live above the shell. Drop their contents immediately on
  // account changes and never restore an old form after a membership lapse.
  WidgetBuilder guarded(WidgetBuilder builder) {
    var invalidated = false;
    return (route) => ListenableBuilder(
      listenable: book,
      builder: (context, _) {
        if (!valid ||
            (household != null &&
                (!book.online || book.cloud?.home?.id != household))) {
          invalidated = true;
        }
        return invalidated
            ? const SafeArea(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Access changed. Open the record again.'),
                ),
              )
            : builder(route);
      },
    );
  }

  void toast(String message) {
    if (valid) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> run(FutureOr<void> Function() work) async {
    if (!valid) return;
    try {
      await work();
    } catch (e) {
      toast(_error(e));
    }
  }

  Widget link(IconData icon, String label, FutureOr<void> Function() tap) =>
      ActionChip(
        backgroundColor: HomiColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        side: const BorderSide(color: HomiColors.border),
        labelStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: HomiColors.slate,
          fontWeight: FontWeight.w700,
        ),
        avatar: Icon(icon, size: 19, color: HomiColors.coral),
        label: Text(label),
        onPressed: () => run(tap),
      );
  Widget row(
    String title,
    String sub,
    FutureOr<void> Function() tap, {
    IconData icon = Icons.chevron_right,
    Widget? trailing,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
    title: Text(title, style: Theme.of(context).textTheme.titleMedium),
    subtitle: sub.isEmpty ? null : Text(sub),
    onTap: () => run(tap),
    trailing: trailing ?? Icon(icon, color: HomiColors.slate),
  );
  Widget heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 6),
    child: Text(title, style: Theme.of(context).textTheme.titleLarge),
  );
  Widget primary(
    String title,
    FutureOr<void> Function() tap, {
    IconData icon = Icons.add_rounded,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: FilledButton.icon(
      onPressed: () => run(tap),
      icon: Icon(icon),
      label: Text(title),
    ),
  );
  Widget actions(List<Widget> widgets) =>
      Wrap(spacing: 6, runSpacing: 3, children: widgets);
  Future<bool> confirm(String title, String message, String action) =>
      showHomiConfirmSheet(
        context,
        title: title,
        message: message,
        confirmLabel: action,
        cancelLabel: 'Cancel',
        icon: Icons.check_circle_outline,
      );
  Future<String?> choose(
    String title,
    List<String> choices, {
    List<String>? labels,
  }) async {
    if (!valid) return null;
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: guarded(
        (c) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: Theme.of(c).textTheme.headlineSmall),
                for (int i = 0; i < choices.length; i++)
                  ListTile(
                    title: Text(labels?[i] ?? choices[i]),
                    onTap: () => Navigator.pop(c, choices[i]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> copy(String value) async {
    if (!valid) return;
    await Clipboard.setData(ClipboardData(text: value));
    toast('Copied');
  }

  Future<void> share(String text) async {
    if (!valid) return;
    if (text.length > 120000) {
      throw const FormatException('This export is too large for text sharing.');
    }
    final accepted = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: guarded(
        (c) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Share a copy?',
                  style: Theme.of(c).textTheme.headlineSmall,
                ),
                const Text(
                  'Recipients can keep this copy even after you change or delete the original.',
                ),
                const SizedBox(height: 12),
                Flexible(child: SingleChildScrollView(child: Text(text))),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('Choose app'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (accepted == true && valid) {
      await capture.invokeMethod('share', text);
    }
  }

  Future<void> page(
    String name,
    List<Widget> Function(_Actions ui, void Function() redraw) build, {
    String? record,
  }) async {
    if (!valid) return;
    final home = book.cloud?.home?.id;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (c) => Scaffold(
          appBar: AppBar(
            title: ListenableBuilder(
              listenable: book,
              builder: (_, _) => Text(
                valid && (record == null || book.get(record) != null)
                    ? name
                    : 'Unavailable',
              ),
            ),
          ),
          body: SafeArea(
            child: ListenableBuilder(
              listenable: book,
              builder: (context, _) => StatefulBuilder(
                builder: (c, refresh) {
                  if (!valid ||
                      (record != null &&
                          (book.get(record) == null ||
                              (book.get(record)!.shared &&
                                  book.cloud?.home?.id != home)))) {
                    return const Center(
                      child: Text('This record is no longer available.'),
                    );
                  }
                  final children = build(_Actions(c, book), () {
                    if (c.mounted) refresh(() {});
                  });
                  return Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                        itemCount: children.length,
                        itemBuilder: (_, i) => children[i],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> edit(
    String title,
    List<_Input> inputs,
    FutureOr<void> Function(Fields) save, {
    Fields seed = const {},
    String submit = 'Save',
    String? help,
  }) async {
    if (!valid) return false;
    final data = <String, dynamic>{
      for (final f in inputs)
        f.key: seed[f.key] ?? (f.type == 'check' ? false : f.initial),
    };
    var saving = false;
    String? error;
    return await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: guarded(
            (sheet) => StatefulBuilder(
              builder: (c, refresh) {
                Future<void> finish() async {
                  if (!valid || saving) return;
                  refresh(() {
                    saving = true;
                    error = null;
                  });
                  try {
                    for (final f in inputs) {
                      if (data[f.key] is String) {
                        data[f.key] = (data[f.key] as String).trim();
                      }
                      if (f.required && data[f.key] == '') {
                        throw FormatException(
                          'Enter ${f.label.toLowerCase()}.',
                        );
                      }
                    }
                    await save(data);
                    if (c.mounted) Navigator.pop(c, true);
                  } catch (e) {
                    if (c.mounted) {
                      refresh(() {
                        error = _error(e);
                        saving = false;
                      });
                    }
                  }
                }

                Widget field(_Input f) {
                  final value = data[f.key];
                  void update(dynamic v) => refresh(() {
                    data[f.key] = v;
                  });
                  if (f.type == 'check') {
                    return SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(f.label),
                      value: value == true,
                      onChanged: update,
                    );
                  }
                  if (f.type == 'date' || f.type == 'time') {
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(f.label),
                      subtitle: Text(value == '' ? 'Choose ${f.type}' : value),
                      trailing: value == ''
                          ? Icon(
                              f.type == 'date'
                                  ? Icons.calendar_month_outlined
                                  : Icons.schedule,
                            )
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.clear),
                              onPressed: () => update(''),
                            ),
                      onTap: () async {
                        if (f.type == 'date') {
                          final date = await showHomiDatePicker(
                            c,
                            title: f.label,
                            initialDate: DateTime.tryParse(value),
                            firstDate: DateTime(1900),
                            lastDate: DateTime(2150),
                          );
                          if (date != null && c.mounted) update(dayKey(date));
                        } else {
                          final time = await showHomiTimePicker(
                            c,
                            title: f.label,
                          );
                          if (time != null && c.mounted) {
                            update(
                              '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
                            );
                          }
                        }
                      },
                    );
                  }
                  if (f.type == 'photo') {
                    return OutlinedButton.icon(
                      icon: const Icon(Icons.add_a_photo_outlined),
                      label: Text(
                        value is Uint8List
                            ? 'Replace ${f.label.toLowerCase()}'
                            : f.label,
                      ),
                      onPressed: () async {
                        final mode = await choose(f.label, [
                          'Camera',
                          'Gallery',
                        ]);
                        if (mode != null && valid) {
                          try {
                            final bytes = await capture.invokeMethod<Uint8List>(
                              'photo',
                              mode == 'Camera',
                            );
                            if (bytes != null && c.mounted) update(bytes);
                          } catch (e) {
                            if (c.mounted) {
                              refresh(() {
                                error = _error(e);
                              });
                            }
                          }
                        }
                      },
                    );
                  }
                  if (f.options != null) {
                    return DropdownButtonFormField<String>(
                      decoration: InputDecoration(labelText: f.label),
                      isExpanded: true,
                      initialValue: f.options!.contains(value) ? value : null,
                      items: [
                        for (final choice in f.options!)
                          DropdownMenuItem(
                            value: choice,
                            child: Text(
                              choice,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: update,
                    );
                  }
                  return TextFormField(
                    initialValue: value.toString(),
                    minLines: f.lines,
                    maxLines: f.lines > 1 ? max(f.lines, 8) : 1,
                    maxLength: f.max,
                    decoration: InputDecoration(
                      labelText: f.label,
                      hintText: f.hint,
                      counterText: '',
                      alignLabelWithHint: true,
                    ),
                    keyboardType: f.type == 'number'
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : f.lines > 1
                        ? TextInputType.multiline
                        : TextInputType.text,
                    onChanged: (v) => data[f.key] = v,
                  );
                }

                return SafeArea(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      0,
                      20,
                      MediaQuery.viewInsetsOf(c).bottom + 12,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(title, style: Theme.of(c).textTheme.headlineSmall),
                        Flexible(
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (help != null)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                    ),
                                    child: Text(help),
                                  ),
                                for (final f in inputs)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                    child: field(f),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (error != null)
                          Text(
                            error!,
                            style: TextStyle(
                              color: Theme.of(c).colorScheme.error,
                            ),
                          ),
                        FilledButton(
                          onPressed: saving ? null : finish,
                          child: saving
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(submit),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ) ??
        false;
  }

  Future<void> open(Entry e) => switch (e.kind) {
    Section.stock => lot(e),
    Section.list => shopping(e),
    Section.recipe => recipe(e),
    Section.bill => bill(e),
    Section.meal => meal(e),
    _ => details(e),
  };
  Future<void> remove(Entry e) async {
    if (await confirm(
          'Delete ${e.title}?',
          'This removes the record and its linked history.',
          'Delete',
        ) &&
        valid) {
      await book.delete(e);
      if (context.mounted && valid) Navigator.pop(context);
    }
  }
}
