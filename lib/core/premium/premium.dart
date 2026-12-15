import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pixora_license/pixora_license.dart';

import '../settings/app_settings.dart';

/// What Premium unlocks (one list to change: see [Premium.locked]).
enum PremiumFeature {
  extrude3d,
  glitch,
  dispersion,
  selectSubject,
  refineEdge,
  printMode,
  highResExport,
  contourEditor,
}

/// A plan as sold: price in Afghani.
class PremiumPlan {
  const PremiumPlan(this.plan, this.price, this.days);
  final LicensePlan plan;
  final int price;
  final int days;
}

/// Pixora Premium, unlocked with gift codes: the user sends their device
/// code (Telegram / WhatsApp), pays, and receives a code made for that
/// phone in Pixora Admin. Codes are Ed25519-signed (see
/// `package:pixora_license`): checked here with the public key only, so
/// they cannot be forged, and they only work on the phone they were made
/// for. No purchase happens inside the app.
class Premium extends ChangeNotifier {
  Premium(this._settings);

  final AppSettings _settings;

  /// The public half of the signing key (the private half is only in the
  /// admin app).
  static final publicKey = base64Decode(
    'c0b6CRATOx11f0egwRntD+PHB98wPV7gHWVi7XYkcfI=',
  );

  /// Where users ask for a code. Set these to the shop's own accounts.
  static const telegram = 'PixoraSupport';
  static const whatsapp = '93700000000';

  static const plans = [
    PremiumPlan(LicensePlan.monthly, 200, 30),
    PremiumPlan(LicensePlan.yearly, 1200, 365),
    PremiumPlan(LicensePlan.lifetime, 2500, 0),
  ];

  /// The features behind Premium.
  static const locked = {
    PremiumFeature.extrude3d,
    PremiumFeature.glitch,
    PremiumFeature.dispersion,
    PremiumFeature.selectSubject,
    PremiumFeature.refineEdge,
    PremiumFeature.printMode,
    PremiumFeature.highResExport,
    PremiumFeature.contourEditor,
  };

  static const _device = MethodChannel('pixora/device');

  String _deviceCode = '';
  String _model = '';
  License? _license;
  bool _ready = false;

  /// This phone's code (XXXX-XXXX-XXXX), sent to get a gift code.
  String get deviceCode => _deviceCode;
  String get deviceModel => _model;
  License? get license => _license;
  bool get ready => _ready;
  bool get isPremium => _license != null;

  bool allows(PremiumFeature f) => isPremium || !locked.contains(f);

  /// The Premium feature an effect type belongs to, if any.
  static PremiumFeature? featureOfEffect(String type) => switch (type) {
    'glitch' ||
    'rgbSplit' ||
    'vhsGlitch' ||
    'dataMosh' => PremiumFeature.glitch,
    'dispersion' => PremiumFeature.dispersion,
    'extrude' => PremiumFeature.extrude3d,
    _ => null,
  };

  /// The time, never earlier than the latest seen (no clock tricks).
  DateTime get _now {
    final now = DateTime.now().toUtc();
    final seen = DateTime.fromMillisecondsSinceEpoch(
      _settings.premiumLastSeen,
      isUtc: true,
    );
    final t = now.isBefore(seen) ? seen : now;
    _settings.premiumLastSeen = t.millisecondsSinceEpoch;
    return t;
  }

  Future<void> init() async {
    String? raw;
    try {
      raw = await _device.invokeMethod<String>('id');
      _model = await _device.invokeMethod<String>('model') ?? '';
    } catch (_) {}
    if (raw == null || raw.isEmpty) {
      raw = _settings.installId;
      if (raw == null || raw.isEmpty) {
        final r = math.Random.secure();
        raw = List.generate(
          16,
          (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        _settings.installId = raw;
      }
    }
    _deviceCode = await DeviceCode.of(raw);
    final code = _settings.premiumCode;
    if (code != null) {
      final r = await GiftCode.check(code, publicKey, _deviceCode, now: _now);
      _license = r.license;
    }
    _ready = true;
    notifyListeners();
  }

  /// Activates [code]; the result says why when it fails.
  Future<CodeResult> activate(String code) async {
    final r = await GiftCode.check(code, publicKey, _deviceCode, now: _now);
    if (r.ok) {
      _settings.premiumCode = code.trim();
      _license = r.license;
      notifyListeners();
    }
    return r;
  }

  void deactivate() {
    _settings.premiumCode = null;
    _license = null;
    notifyListeners();
  }

  /// Days left now (null = lifetime).
  int? get daysLeft => _license?.daysLeft(_now);

  /// The message a user sends to ask for a code.
  String requestMessage(PremiumPlan? plan, {required String planName}) =>
      'Pixora Premium\n'
      'Device: $_deviceCode\n'
      '${_model.isEmpty ? '' : 'Model: $_model\n'}'
      '${plan == null ? '' : 'Plan: $planName (${plan.price} AFN)\n'}';
}
