import 'household_book.dart';
import 'supply_item.dart';

const areas = [
  'Pantry',
  'Fridge',
  'Freezer',
  'Cleaning supplies',
  'Toiletries',
  'Pet supplies',
  'Garage',
];

int stockAmount(Entry e) =>
    e.fields['milli'] as int? ?? ((e.supply.quantity ?? 0) * 1000).round();
String lotKey(Line line, String zone, String expiry) =>
    fingerprint([line.identity, normalized(zone), expiry]);
Line stockLine(Entry item) => Line(
  item.title,
  unit: item.supply.unit ?? SupplyUnit.item,
  barcode: item.text('barcode'),
  pack: item.text('pack'),
  category: item.text('category'),
);

Entry reviseStock(Entry item, int amount, {String? status}) {
  if (amount < 0 || amount > 999999999) {
    throw const FormatException('Check the amount against available stock.');
  }
  return item.change({
    'quantity': amount / 1000,
    'milli': amount,
    'status':
        status ??
        (amount == 0
            ? 'needToBuy'
            : amount <= item.number('minimum')
            ? 'runningLow'
            : 'okay'),
  });
}

Entry movement(
  Entry item,
  int before,
  String reason,
  String source, {
  Fields details = const {},
}) => Entry(
  Section.movement,
  item.title,
  fields: {
    'stock': item.id,
    'source': source,
    'reason': reason,
    'before': before,
    'after': stockAmount(item),
    'unit': item.text('unit'),
    'at': DateTime.now().toIso8601String(),
    ...details,
  },
);

class Basket {
  Basket(Iterable<Entry> stock)
    : lots = {
        for (final e in stock)
          if (e.kind == Section.stock && !e.shared) e.id: e,
      };
  final Map<String, Entry> lots;
  final Map<String, Entry> writes = {};
  void put(Entry e) {
    writes[e.id] = e;
  }

  void credit(
    Line line,
    int amount,
    String source, {
    String area = 'Pantry',
    String expiry = '',
    Fields details = const {},
  }) {
    if (amount <= 0 || area.trim().isEmpty) {
      throw const FormatException('Confirm the storage area and amount.');
    }
    final key = lotKey(line, area, expiry);
    final existing = lots.values
        .where(
          (s) =>
              lotKey(stockLine(s), s.text('area'), s.text('expiryDate')) == key,
        )
        .firstOrNull;
    if (existing != null && !existing.supply.tracksQuantity) {
      throw const FormatException('Confirm the existing batch amount first.');
    }
    final item =
        existing ??
        Entry(
          Section.stock,
          line.product,
          fields: {
            'unit': line.unit.name,
            'category': line.category.isEmpty ? 'Household' : line.category,
            'area': area.trim(),
            'barcode': line.barcode,
            'pack': line.pack,
            'expiryDate': expiry,
          },
        );
    adjust(
      item,
      stockAmount(item) + amount,
      'Received',
      source,
      details: details,
    );
  }

  void adjust(
    Entry item,
    int next,
    String reason,
    String source, {
    Fields details = const {},
  }) {
    final before = stockAmount(item);
    final result = reviseStock(item, next);
    lots[result.id] = result;
    put(result);
    put(movement(result, before, reason, source, details: details));
  }

  void receive(
    Entry list,
    String lineId,
    int amount, {
    String area = 'Pantry',
    String expiry = '',
    Fields details = const {},
  }) {
    final lines = (writes[list.id] ?? list).lines;
    final i = lines.indexWhere((l) => l.id == lineId);
    if (i < 0 || amount <= 0 || amount > lines[i].waiting) {
      throw const FormatException(
        'Receive only goods purchased and still outstanding.',
      );
    }
    final line = lines[i];
    credit(line, amount, line.id, area: area, expiry: expiry, details: details);
    lines[i] = line.change({'received': line.received + amount});
    put(withLines(list, lines));
  }
}

enum Availability { available, estimated, unknown, missing }

class Ingredient {
  Ingredient(this.line, this.missing, this.status, this.deductions);
  final Line line;
  final int missing;
  final Availability status;
  final Map<String, int> deductions;
}

int _factor(SupplyUnit unit) => switch (unit) {
  SupplyUnit.litre || SupplyUnit.kilogram => 1000,
  _ => 1,
};
SupplyUnit _base(SupplyUnit unit) => switch (unit) {
  SupplyUnit.kilogram => SupplyUnit.gram,
  SupplyUnit.litre => SupplyUnit.millilitre,
  _ => unit,
};

List<Ingredient> ingredients(
  Entry recipe,
  int servings,
  Iterable<Entry> stock,
  DateTime now,
) => IngredientStock(stock, now).match(recipe, servings);

/// One snapshot per recipe ranking. Never carry deductions between candidate
/// meals, but consume a batch only once across repeated lines in one recipe.
class IngredientStock {
  final Map<String, List<Entry>> _byName = {};
  IngredientStock(Iterable<Entry> stock, DateTime now) {
    final today = dayKey(now);
    for (final item in stock) {
      if (item.kind != Section.stock) continue;
      // Stored expiry dates are civil days. Keep the original SupplyItem
      // parser for older rows with timestamps instead of day strings.
      final expiry = item.text('expiryDate');
      if (expiry.isNotEmpty &&
          (expiry.length == 10
              ? expiry.compareTo(today) < 0
              : item.supply.isExpired(now))) {
        continue;
      }
      (_byName[normalized(item.title)] ??= []).add(item);
    }
    for (final batches in _byName.values) {
      if (batches.length < 2) continue;
      batches.sort((a, b) {
        final left = a.text('expiryDate'), right = b.text('expiryDate');
        if (left == right) return a.id.compareTo(b.id);
        if (left.isEmpty) return 1;
        if (right.isEmpty) return -1;
        return left.compareTo(right);
      });
    }
  }

  List<Ingredient> match(Entry recipe, int servings) {
    if (servings < 1 || servings > 100) {
      throw const FormatException('Use 1 to 100 servings.');
    }
    final portions = recipe.number('servings', 1);
    final remaining = <String, int>{};
    final result = <Ingredient>[];
    for (final line in recipe.lines) {
      final scaled = (line.amount * servings + portions - 1) ~/ portions;
      final factor = _factor(line.unit);
      var needed = scaled * factor;
      final deductions = <String, int>{};
      var uncertain = Availability.missing;
      for (final item in _byName[normalized(line.name)] ?? const <Entry>[]) {
        if (needed == 0) break;
        final supply = item.supply;
        if (supply.status == SupplyStatus.needToBuy) continue;
        if (!supply.tracksQuantity) {
          uncertain = Availability.unknown;
          continue;
        }
        final unit = supply.unit!;
        if (_base(unit) != _base(line.unit)) continue;
        if (item.flag('approximate')) {
          uncertain = Availability.estimated;
          continue;
        }
        final available = remaining[item.id] ?? stockAmount(item);
        final take = (needed ~/ _factor(unit)).clamp(0, available);
        if (take == 0) continue;
        remaining[item.id] = available - take;
        deductions[item.id] = take;
        needed -= take * _factor(unit);
      }
      result.add(
        Ingredient(
          line.change({'amount': scaled}),
          (needed + factor - 1) ~/ factor,
          needed == 0 ? Availability.available : uncertain,
          deductions,
        ),
      );
    }
    return result;
  }
}

/// An explicit review is required. Only lines with actual retained amounts
/// get here. A reference deduplicates corrections independent of their text.
String receiptId(
  String shop,
  String reference,
  String date,
  List<Fields> lines,
) {
  final ordered =
      lines
          .map(
            (l) => [
              normalized(l['name']),
              l['amount'],
              l['unit'],
              l['price'],
            ].join('|'),
          )
          .toList()
        ..sort();
  return 'receipt-${fingerprint([
    normalized(shop),
    reference.trim().isEmpty ? [date, ordered] : normalized(reference),
  ])}';
}

class ReceiptDraft {
  ReceiptDraft(this.rows, this.total, this.date, this.reference, this.retailer);
  final List<Fields> rows;
  final String total, date, reference, retailer;
  factory ReceiptDraft.parse(String input) {
    var total = '', date = '', reference = '', retailer = '';
    final rows = <Fields>[];
    for (final raw in input.split('\n').take(150)) {
      final text = raw.trim();
      if (text.isEmpty) continue;
      final ref = RegExp(
        r'^(?:order|invoice|receipt)\s*(?:no\.?)?[: #]+([\w-]+)',
        caseSensitive: false,
      ).firstMatch(text);
      if (ref != null) {
        reference = ref[1]!;
        continue;
      }
      final d = RegExp(r'\b(\d{4}-\d\d-\d\d)\b').firstMatch(text);
      if (d != null) {
        date = d[1]!;
        continue;
      }
      final match = RegExp(
        r'^(.*?)\s+(?:R|\$|ZAR)?\s*(-?\d+[.,]\d{2})$',
        caseSensitive: false,
      ).firstMatch(text);
      if (match == null &&
          retailer.isEmpty &&
          rows.isEmpty &&
          !RegExp(r'\d').hasMatch(text)) {
        retailer = text;
        continue;
      }
      final label = match?[1] ?? text;
      final price = match?[2]?.replaceAll(',', '.') ?? '';
      if (RegExp(r'^(grand )?total\b', caseSensitive: false).hasMatch(label)) {
        total = price;
        continue;
      }
      final excluded =
          match == null ||
          price.startsWith('-') ||
          RegExp(
            r'\b(delivery|fee|refund|cancelled|discount|vat|tax|subtotal|unavailable|change|cash|card|balance|saving|substitution|substituted)\b',
            caseSensitive: false,
          ).hasMatch(label);
      try {
        final line = Line.parse(label);
        rows.add({...line.toJson(), 'price': price, 'excluded': excluded});
      } on FormatException {
        continue;
      }
    }
    return ReceiptDraft(rows, total, date, reference, retailer);
  }
}

abstract interface class DeliverySource {
  Future<ReceiptDraft> review(String orderReference);
}
