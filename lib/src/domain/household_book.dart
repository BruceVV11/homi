import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import 'supply_item.dart';

typedef Fields = Map<String, dynamic>;
String newId() => const Uuid().v4();
String fingerprint(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();
String normalized(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
String dayKey(DateTime date) => DateFormat('yyyy-MM-dd').format(date);
DateTime midnight(DateTime d) => DateTime(d.year, d.month, d.day);

enum Section {
  list,
  stock,
  movement,
  receipt,
  recipe,
  meal,
  saved,
  price,
  bill,
  payment,
  event,
  vehicle,
  pet,
  contact,
  project,
  asset,
  health,
  handover,
  notice,
  preference,
  responsibility,
  reminder,
  document,
}

class Entry {
  Entry(
    this.kind,
    this.title, {
    String? id,
    Fields fields = const {},
    this.revision = 0,
    this.shared = false,
  }) : id = id ?? newId(),
       fields = Map.unmodifiable(fields) {
    if (title.trim().isEmpty || title.length > 160) {
      throw const FormatException('Enter a shorter name (1–160 characters).');
    }
  }

  final String id;
  final Section kind;
  final String title;
  final Fields fields;
  final int revision;
  final bool shared;
  String text(String key, [String fallback = '']) =>
      fields[key] as String? ?? fallback;
  int number(String key, [int fallback = 0]) => fields[key] as int? ?? fallback;
  bool flag(String key) => fields[key] == true;
  DateTime? date(String key) => DateTime.tryParse(text(key));
  List<Fields> rows(String key) =>
      (fields[key] as List? ?? []).map((r) => Fields.from(r as Map)).toList();
  List<Line> get lines => rows('lines').map(Line.fromJson).toList();
  SupplyItem get supply =>
      SupplyItem.fromJson({...fields, 'name': title, 'id': id});
  Entry change(Fields update, {String? name, int? version}) => Entry(
    kind,
    name ?? title,
    id: id,
    fields: {...fields, ...update},
    revision: version ?? revision,
    shared: shared,
  );
  Fields toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    'fields': fields,
    'revision': revision,
  };
  factory Entry.fromJson(Fields json, {bool shared = false}) => Entry(
    Section.values.byName(json['kind']),
    json['title'],
    id: json['id'],
    fields: Fields.from(json['fields']),
    revision: json['revision'],
    shared: shared,
  );
}

/// Positive amounts are integer thousandths. Counts never silently become mass.
int fixed(String input, {int digits = 3, bool zero = false}) {
  final parts = input.trim().replaceAll(',', '.').split('.');
  if (parts.length > 2 ||
      !RegExp(r'^\d{1,9}$').hasMatch(parts.first) ||
      (parts.length == 2 &&
          (!RegExp(r'^\d+$').hasMatch(parts.last) ||
              parts.last.length > digits))) {
    throw FormatException('Enter a number with up to $digits decimal places.');
  }
  final result = int.parse(
    parts.first + (parts.length == 2 ? parts.last : '').padRight(digits, '0'),
  );
  if (!zero && result == 0) {
    throw const FormatException('Use an amount greater than zero.');
  }
  return result;
}

String decimal(int value, {int digits = 3, bool trim = true}) {
  final raw = value.abs().toString().padLeft(digits + 1, '0');
  final split = raw.length - digits;
  final fraction = trim
      ? raw.substring(split).replaceFirst(RegExp(r'0+$'), '')
      : raw.substring(split);
  return '${value < 0 ? '-' : ''}${raw.substring(0, split)}${fraction.isEmpty ? '' : '.$fraction'}';
}

int currencyDigits(String code) {
  if (!RegExp(r'^[A-Z]{3}$').hasMatch(code)) {
    throw const FormatException('Use a three-letter currency code.');
  }
  return NumberFormat.currency(locale: 'en', name: code).decimalDigits!;
}

int minor(String value, String currency) =>
    fixed(value, digits: currencyDigits(currency), zero: true);
String money(int amount, String currency) =>
    '$currency ${decimal(amount, digits: currencyDigits(currency), trim: false)}';

SupplyUnit? parseUnit(String value) {
  final unit = normalized(value);
  for (final u in SupplyUnit.values) {
    if ([u.name, u.label, u.displayLabel(2)].map(normalized).contains(unit)) {
      return u;
    }
  }
  return null;
}

String amountLabel(int amount, SupplyUnit unit) =>
    '${decimal(amount)} ${unit.displayLabel(amount / 1000)}';

String gtin(String raw) {
  final code = raw.trim();
  if (![8, 12, 13, 14].contains(code.length) ||
      !RegExp(r'^\d+$').hasMatch(code)) {
    throw const FormatException(
      'Use a retail barcode with 8, 12, 13 or 14 digits.',
    );
  }
  var sum = 0;
  for (int i = 0; i < code.length; i++) {
    sum += int.parse(code[code.length - i - 1]) * (i.isEven ? 1 : 3);
  }
  if (sum % 10 != 0) throw const FormatException('Check the barcode digits.');
  return code.padLeft(14, '0');
}

class Line {
  Line(
    this.name, {
    String? id,
    this.amount = 1000,
    this.unit = SupplyUnit.item,
    this.category = '',
    this.note = '',
    this.barcode = '',
    this.pack = '',
    this.bought = 0,
    this.received = 0,
    this.assignee = '',
    this.state = 'open',
    this.replacement = '',
  }) : id = id ?? newId() {
    if (name.trim().isEmpty ||
        name.length > 120 ||
        amount < 1 ||
        amount > 999999999 ||
        bought > amount ||
        received > bought ||
        received < 0) {
      throw const FormatException('Check the item name and quantities.');
    }
  }
  final String id,
      name,
      category,
      note,
      barcode,
      pack,
      assignee,
      state,
      replacement;
  final int amount, bought, received;
  final SupplyUnit unit;
  int get outstanding =>
      state == 'unavailable' || state == 'cancelled' ? 0 : amount - bought;
  int get waiting => bought - received;
  String get product => replacement.isEmpty ? name : replacement;
  String get identity =>
      '${barcode.isEmpty ? normalized(product) : barcode}|${unit.name}|${normalized(pack)}';
  String get summary => [
    if (replacement.isNotEmpty) 'Substituted with $replacement',
    if (state != 'open') state,
    if (outstanding > 0) '${decimal(outstanding)} outstanding',
    if (waiting > 0) '${decimal(waiting)} purchased, awaiting receipt',
    if (received > 0) '${decimal(received)} received',
  ].join(' · ');
  Fields toJson() => {
    'id': id,
    'name': name,
    'amount': amount,
    'unit': unit.name,
    'category': category,
    'note': note,
    'barcode': barcode,
    'pack': pack,
    'bought': bought,
    'received': received,
    'assignee': assignee,
    'state': state,
    'replacement': replacement,
  };
  factory Line.fromJson(Fields m) => Line(
    m['name'],
    id: m['id'],
    amount: m['amount'],
    unit: SupplyUnit.values.byName(m['unit']),
    category: m['category'] ?? '',
    note: m['note'] ?? '',
    barcode: m['barcode'] ?? '',
    pack: m['pack'] ?? '',
    bought: m['bought'] ?? 0,
    received: m['received'] ?? 0,
    state: m['state'] ?? 'open',
    replacement: m['replacement'] ?? '',
    assignee: m['assignee'] ?? '',
  );
  Line change(Fields update) => Line.fromJson({...toJson(), ...update});
  factory Line.parse(String text) {
    final raw = text.trim().replaceFirst(RegExp(r'^[-•]\s*'), '');
    final match = RegExp(
      r'^(\d+(?:[.,]\d+)?)\s*(?:x\s+|\s+)(.+)$',
      caseSensitive: false,
    ).firstMatch(raw);
    if (match == null) {
      // Receipt OCR can join a measure to its unit ("2L Milk"). Require
      // a known unit and separate product so codes like "3M" stay intact.
      final compact = RegExp(
        r'^(\d+(?:[.,]\d+)?)([a-zA-Z]+)\s+(.+)$',
      ).firstMatch(raw);
      if (compact == null) return Line(raw);
      final unit = parseUnit(compact[2]!);
      if (unit == null) return Line(raw);
      return Line(compact[3]!, amount: fixed(compact[1]!), unit: unit);
    }
    final words = match[2]!.split(RegExp(r'\s+'));
    final unit = words.length > 1 ? parseUnit(words.first) : null;
    return Line(
      unit == null ? match[2]! : words.skip(1).join(' '),
      amount: fixed(match[1]!),
      unit: unit ?? SupplyUnit.item,
    );
  }
}

List<Line> parseLines(String raw) {
  final lines = const LineSplitter()
      .convert(raw)
      .where((l) => l.trim().isNotEmpty)
      .map(Line.parse)
      .toList();
  if (lines.isEmpty || lines.length > 100) {
    throw const FormatException('Enter 1 to 100 items, one per line.');
  }
  return lines;
}

Entry withLines(Entry list, Iterable<Line> lines) {
  if (lines.length > 100) {
    throw const FormatException('Use a second list for more than 100 items.');
  }
  return list.change({'lines': lines.map((l) => l.toJson()).toList()});
}

Entry addLines(Entry list, Iterable<Line> additions, {bool topUp = false}) {
  final lines = list.lines;
  for (final item in additions) {
    final i = lines.indexWhere(
      (l) =>
          l.identity == item.identity &&
          l.outstanding > 0 &&
          l.replacement.isEmpty,
    );
    if (i < 0) {
      lines.add(item);
      continue;
    }
    if (!topUp) {
      throw FormatException(
        '${item.name} is already on this list. Edit its amount instead.',
      );
    }
    final delta = item.amount - lines[i].outstanding;
    if (delta > 0) {
      lines[i] = lines[i].change({'amount': lines[i].amount + delta});
    }
  }
  return withLines(list, lines);
}

String shoppingText(Entry list) => [
  list.title,
  for (final l in list.lines)
    if (l.outstanding > 0)
      '• ${l.name} × ${amountLabel(l.outstanding, l.unit)}${l.pack.isEmpty ? '' : ' (${l.pack})'}${l.note.isEmpty ? '' : ' — ${l.note}'}',
].join('\n');

const frequencies = ['Once', 'Daily', 'Weekly', 'Monthly', 'Yearly'];

/// Anchor each occurrence at the original civil day, including after February.
DateTime occurrence(DateTime anchor, String frequency, int index) {
  if (frequency == 'Once') return anchor;
  if (frequency == 'Daily' || frequency == 'Weekly') {
    return DateTime(
      anchor.year,
      anchor.month,
      anchor.day + index * (frequency == 'Weekly' ? 7 : 1),
      anchor.hour,
      anchor.minute,
    );
  }
  final month = anchor.month + index * (frequency == 'Yearly' ? 12 : 1);
  final last = DateTime(anchor.year, month + 1, 0).day;
  return DateTime(
    anchor.year,
    month,
    anchor.day.clamp(1, last),
    anchor.hour,
    anchor.minute,
  );
}

Iterable<DateTime> occurrences(
  Entry record,
  DateTime start,
  DateTime end,
) sync* {
  final anchor = record.date('date');
  if (anchor == null || !end.isAfter(start)) return;
  final freq = record.text('frequency', 'Once');
  final days = DateTime.utc(
    start.year,
    start.month,
    start.day,
  ).difference(DateTime.utc(anchor.year, anchor.month, anchor.day)).inDays;
  var i = switch (freq) {
    'Daily' => days,
    'Weekly' => days ~/ 7,
    'Monthly' => (start.year - anchor.year) * 12 + start.month - anchor.month,
    'Yearly' => start.year - anchor.year,
    _ => 0,
  };
  if (i < 0) i = 0;
  while (true) {
    final d = occurrence(anchor, freq, i++);
    if (!d.isBefore(end)) break;
    if (!d.isBefore(start)) yield d;
    if (freq == 'Once') break;
  }
}

String paymentId(Entry bill, DateTime due) => 'paid-${bill.id}-${dayKey(due)}';
int billCost(Entry bill, DateTime due) {
  final prices = bill.rows('rates')
    ..sort((a, b) => b['from'].compareTo(a['from']));
  return prices
          .where((r) => r['from'].compareTo(dayKey(due)) <= 0)
          .firstOrNull?['amount'] ??
      bill.number('amount');
}

class ShoppingWindow {
  const ShoppingWindow({
    this.from = 21,
    this.until = 8,
    this.limit = 2,
    this.hours = 4,
  });
  final int from, until, limit, hours;
  bool quiet(DateTime t) => from < until
      ? t.hour >= from && t.hour < until
      : from != until && (t.hour >= from || t.hour < until);
  bool permits(
    DateTime now,
    List<DateTime> history, {
    required bool enabled,
    required bool permission,
    required bool dwell,
    required bool fresh,
    required bool eligible,
    DateTime? snooze,
  }) {
    return enabled &&
        permission &&
        dwell &&
        fresh &&
        eligible &&
        !quiet(now) &&
        !(snooze?.isAfter(now) ?? false) &&
        history.where((t) => dayKey(t.toLocal()) == dayKey(now)).length <
            limit.clamp(0, 2) &&
        !history.any(
          (t) => now.difference(t) < Duration(hours: hours.clamp(4, 24)),
        );
  }
}
