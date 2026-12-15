import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:pixora_license/pixora_license.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The public key built into Pixora: an imported signing key must match
/// it, or its codes would not work in the app.
const pixoraPublicKey = 'c0b6CRATOx11f0egwRntD+PHB98wPV7gHWVi7XYkcfI=';

/// One sold code.
class Customer {
  Customer({
    required this.id,
    required this.name,
    required this.contact,
    required this.device,
    required this.model,
    required this.plan,
    required this.days,
    required this.price,
    required this.issued,
    required this.code,
    this.paid = true,
    this.notes = '',
  });

  final String id;
  String name;
  String contact;
  final String device;
  String model;
  final LicensePlan plan;

  /// Days the code lasts (0 = lifetime).
  final int days;
  int price;

  /// When the code was made (UTC day).
  final DateTime issued;
  final String code;
  bool paid;
  String notes;

  bool get lifetime => days == 0;
  DateTime? get expires => lifetime ? null : issued.add(Duration(days: days));

  /// Days used so far (from the issue day).
  int usedDays(DateTime now) {
    final d = now.toUtc().difference(issued).inDays;
    return lifetime ? math.max(0, d) : d.clamp(0, days);
  }

  /// Days left (null = lifetime).
  int? leftDays(DateTime now) {
    final e = expires;
    if (e == null) return null;
    final h = e.difference(now.toUtc()).inHours / 24;
    return h <= 0 ? 0 : h.ceil();
  }

  bool activeAt(DateTime now) => lifetime || (leftDays(now) ?? 1) > 0;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'contact': contact,
    'device': device,
    'model': model,
    'plan': plan.code,
    'days': days,
    'price': price,
    'issued': issued.millisecondsSinceEpoch,
    'code': code,
    'paid': paid,
    'notes': notes,
  };

  static Customer fromJson(Map<String, dynamic> m) => Customer(
    id: m['id'] as String,
    name: m['name'] as String? ?? '',
    contact: m['contact'] as String? ?? '',
    device: m['device'] as String? ?? '',
    model: m['model'] as String? ?? '',
    plan: LicensePlan.of(m['plan'] as int? ?? 1) ?? LicensePlan.monthly,
    days: m['days'] as int? ?? 30,
    price: m['price'] as int? ?? 0,
    issued: DateTime.fromMillisecondsSinceEpoch(
      m['issued'] as int? ?? 0,
      isUtc: true,
    ),
    code: m['code'] as String? ?? '',
    paid: m['paid'] as bool? ?? true,
    notes: m['notes'] as String? ?? '',
  );
}

/// Everything the admin app keeps: the signing key, prices and the
/// customers list (on this phone only).
class AdminStore extends ChangeNotifier {
  AdminStore._(this._prefs) {
    final raw = _prefs.getString('customers');
    if (raw != null) {
      try {
        for (final m in jsonDecode(raw) as List) {
          customers.add(Customer.fromJson(m as Map<String, dynamic>));
        }
      } catch (e) {
        debugPrint('Pixora Admin: customers unreadable: $e');
      }
    }
  }

  static Future<AdminStore> load() async =>
      AdminStore._(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;
  final List<Customer> customers = [];

  // ---------------------------------------------------------------- key

  Uint8List? get seed {
    final s = _prefs.getString('seed');
    if (s == null) return null;
    try {
      return base64Decode(s);
    } catch (_) {
      return null;
    }
  }

  bool get hasKey => seed != null;

  /// Stores a signing key (base64 of the 32-byte seed) if it matches the
  /// key built into Pixora. Returns why not otherwise.
  Future<String?> importKey(String text) async {
    var t = text.trim();
    final i = t.indexOf('PRIVATE');
    if (i >= 0) t = t.substring(i + 7).trim().split(RegExp(r'\s')).first;
    Uint8List bytes;
    try {
      bytes = base64Decode(t);
    } catch (_) {
      return 'bad';
    }
    if (bytes.length != 32) return 'bad';
    final pub = base64Encode(await GiftCode.publicKeyOf(bytes));
    if (pub != pixoraPublicKey) return 'mismatch';
    await _prefs.setString('seed', base64Encode(bytes));
    notifyListeners();
    return null;
  }

  Future<void> removeKey() async {
    await _prefs.remove('seed');
    notifyListeners();
  }

  // ------------------------------------------------------------- prices

  int priceOf(LicensePlan p) =>
      _prefs.getInt('price_${p.name}') ??
      switch (p) {
        LicensePlan.monthly => 200,
        LicensePlan.yearly => 1200,
        LicensePlan.lifetime => 2500,
        LicensePlan.custom => 0,
      };

  Future<void> setPrice(LicensePlan p, int v) async {
    await _prefs.setInt('price_${p.name}', v);
    notifyListeners();
  }

  // ---------------------------------------------------------- customers

  Future<void> _save() =>
      _prefs.setString('customers', jsonEncode([for (final c in customers) c.toJson()]));

  /// Makes a signed code for [device] and records the customer.
  Future<Customer> issue({
    required String name,
    required String contact,
    required String device,
    required String model,
    required LicensePlan plan,
    required int days,
    required int price,
    required bool paid,
    required String notes,
  }) async {
    final key = seed;
    if (key == null) throw StateError('no signing key');
    final now = DateTime.now().toUtc();
    final day = DateTime.utc(now.year, now.month, now.day);
    final serial = math.Random.secure().nextInt(1 << 32);
    final code = await GiftCode.create(
      License(
        plan: plan,
        device: DeviceCode.normalize(device)!,
        issued: day,
        days: plan == LicensePlan.lifetime ? 0 : days,
        serial: serial,
      ),
      key,
    );
    final c = Customer(
      id: '${now.microsecondsSinceEpoch}',
      name: name,
      contact: contact,
      device: DeviceCode.format(device),
      model: model,
      plan: plan,
      days: plan == LicensePlan.lifetime ? 0 : days,
      price: price,
      issued: day,
      code: code,
      paid: paid,
      notes: notes,
    );
    customers.insert(0, c);
    await _save();
    notifyListeners();
    return c;
  }

  Future<void> update(Customer c) async {
    await _save();
    notifyListeners();
  }

  Future<void> remove(Customer c) async {
    customers.remove(c);
    await _save();
    notifyListeners();
  }

  /// All customers as CSV (for a spreadsheet).
  String csv(DateTime now) {
    String q(Object? v) => '"${'$v'.replaceAll('"', '""')}"';
    final rows = [
      [
        'Name',
        'Contact',
        'Device',
        'Model',
        'Plan',
        'Price (AFN)',
        'Issued',
        'Days',
        'Expires',
        'Days used',
        'Days left',
        'Paid',
        'Notes',
        'Code',
      ].map(q).join(','),
      for (final c in customers)
        [
          c.name,
          c.contact,
          c.device,
          c.model,
          c.plan.name,
          c.price,
          c.issued.toIso8601String().substring(0, 10),
          c.lifetime ? 'lifetime' : c.days,
          c.expires?.toIso8601String().substring(0, 10) ?? '—',
          c.usedDays(now),
          c.leftDays(now) ?? '∞',
          c.paid ? 'yes' : 'no',
          c.notes,
          c.code,
        ].map(q).join(','),
    ];
    return rows.join('\n');
  }
}
