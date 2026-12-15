/// Pixora Premium licences, shared by the app and the admin app.
///
/// * A **device code** names one phone (a hash of its Android ID): the
///   user sends it to get a code.
/// * A **gift code** is a small record — plan, the device it is for, when
///   it was made and for how many days — signed with Ed25519. Only the
///   admin app holds the private key; Pixora carries the public key, so
///   it can check a code but nobody can forge one, and a code made for
///   one phone does not work on another.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Premium plans.
enum LicensePlan {
  monthly(1, 30),
  yearly(2, 365),
  lifetime(3, 0),
  custom(4, 0);

  const LicensePlan(this.code, this.defaultDays);

  /// The byte stored in a gift code.
  final int code;

  /// Days a plan lasts by default (0 = forever for [lifetime]).
  final int defaultDays;

  static LicensePlan? of(int code) {
    for (final p in values) {
      if (p.code == code) return p;
    }
    return null;
  }
}

/// Crockford's base 32 (no I, L, O, U): easy to read out and to type.
abstract final class Base32 {
  static const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  static String encode(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | (b & 0xFF);
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(_alphabet[(buffer >> bits) & 31]);
      }
    }
    if (bits > 0) out.write(_alphabet[(buffer << (5 - bits)) & 31]);
    return out.toString();
  }

  /// Decodes, ignoring spaces, dashes and case (and reading O as 0, I and
  /// L as 1). Null on a character that cannot be there.
  static Uint8List? decode(String text) {
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final ch in text.toUpperCase().split('')) {
      if (ch == '-' || ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t') {
        continue;
      }
      final c = switch (ch) {
        'O' => '0',
        'I' || 'L' => '1',
        _ => ch,
      };
      final v = _alphabet.indexOf(c);
      if (v < 0) return null;
      buffer = (buffer << 5) | v;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.add((buffer >> bits) & 0xFF);
      }
    }
    return Uint8List.fromList(out);
  }
}

/// A phone's device code: 12 characters (60 bits) derived from its
/// Android ID, shown as XXXX-XXXX-XXXX.
abstract final class DeviceCode {
  /// The code of a raw device id.
  static Future<String> of(String rawId) async {
    final hash = await Sha256().hash(utf8.encode('pixora-device:$rawId'));
    return format(Base32.encode(hash.bytes.sublist(0, 8)).substring(0, 12));
  }

  /// "PX7K3D9QF2M4" → "PX7K-3D9Q-F2M4".
  static String format(String code) {
    final c = normalize(code) ?? code;
    final parts = <String>[];
    for (var i = 0; i < c.length; i += 4) {
      parts.add(c.substring(i, i + 4 > c.length ? c.length : i + 4));
    }
    return parts.join('-');
  }

  /// The 12 characters of a typed or pasted device code, or null.
  static String? normalize(String text) {
    final buf = StringBuffer();
    for (final ch in text.toUpperCase().split('')) {
      final c = switch (ch) {
        'O' => '0',
        'I' || 'L' => '1',
        _ => ch,
      };
      if (Base32._alphabet.contains(c)) buf.write(c);
    }
    final s = buf.toString();
    return s.length == 12 ? s : null;
  }

  /// Finds a device code in a message the user sent (an activation
  /// request pasted into the admin app).
  static String? find(String message) {
    final m = RegExp(
      r'([0-9A-Za-z]{4})-([0-9A-Za-z]{4})-([0-9A-Za-z]{4})',
    ).firstMatch(message);
    return m == null ? null : normalize(m.group(0)!);
  }

  /// The 8 bytes a gift code stores for a device code.
  static Uint8List bytes(String code) {
    final c = normalize(code)!;
    // 12 characters × 5 bits = 60 bits → 8 bytes (last 4 bits zero).
    return Base32.decode('${c}0')!.sublist(0, 8);
  }
}

/// What a gift code grants.
class License {
  const License({
    required this.plan,
    required this.device,
    required this.issued,
    required this.days,
    required this.serial,
  });

  final LicensePlan plan;

  /// The device code it was made for (12 characters).
  final String device;

  /// The day it was made (UTC midnight).
  final DateTime issued;

  /// How many days it lasts; 0 = forever.
  final int days;

  /// A random number told apart two codes made the same day.
  final int serial;

  bool get lifetime => days == 0;

  /// When it ends (exclusive), or null for a lifetime licence.
  DateTime? get expires => lifetime ? null : issued.add(Duration(days: days));

  bool activeAt(DateTime now) {
    final e = expires;
    return e == null || now.toUtc().isBefore(e);
  }

  /// Whole days left at [now] (null = forever).
  int? daysLeft(DateTime now) {
    final e = expires;
    if (e == null) return null;
    final left = e.difference(now.toUtc()).inHours / 24;
    return left <= 0 ? 0 : left.ceil();
  }
}

/// Why a code was refused.
enum CodeError { malformed, badSignature, otherDevice, expired }

class CodeResult {
  const CodeResult.ok(License this.license) : error = null;
  const CodeResult.failed(CodeError this.error) : license = null;
  final License? license;
  final CodeError? error;
  bool get ok => license != null;
}

/// Gift codes: `PXR1` + base 32 of an 18-byte record and its 64-byte
/// Ed25519 signature.
abstract final class GiftCode {
  static const prefix = 'PXR1';
  static final _epoch = DateTime.utc(2025);
  static final _ed = Ed25519();

  static Uint8List _record(License l) {
    final b = ByteData(18);
    b.setUint8(0, 1); // format version
    b.setUint8(1, l.plan.code);
    final dev = DeviceCode.bytes(l.device);
    for (var i = 0; i < 8; i++) {
      b.setUint8(2 + i, dev[i]);
    }
    b.setUint16(10, l.issued.toUtc().difference(_epoch).inDays);
    b.setUint16(12, l.days);
    b.setUint32(14, l.serial);
    return b.buffer.asUint8List();
  }

  /// A signed code for [license] (admin app only: needs the private key,
  /// 32 bytes of seed).
  static Future<String> create(License license, List<int> privateSeed) async {
    final record = _record(license);
    final key = await _ed.newKeyPairFromSeed(privateSeed);
    final sig = await _ed.sign(record, keyPair: key);
    final raw = Base32.encode([...record, ...sig.bytes]);
    final groups = <String>[prefix];
    for (var i = 0; i < raw.length; i += 6) {
      groups.add(raw.substring(i, i + 6 > raw.length ? raw.length : i + 6));
    }
    return groups.join('-');
  }

  /// Checks [text] (spaces, dashes and line breaks allowed) against the
  /// [publicKey] and the phone's own [deviceCode].
  static Future<CodeResult> check(
    String text,
    List<int> publicKey,
    String deviceCode, {
    DateTime? now,
  }) async {
    var t = text.trim().toUpperCase();
    // An activation link (pixora://activate?code=…) works too.
    final q = t.indexOf('CODE=');
    if (q >= 0) t = t.substring(q + 5);
    t = t.replaceAll(RegExp(r'[\s-]'), '');
    if (!t.startsWith(prefix)) return const CodeResult.failed(CodeError.malformed);
    final bytes = Base32.decode(t.substring(prefix.length));
    if (bytes == null || bytes.length < 82) {
      return const CodeResult.failed(CodeError.malformed);
    }
    final record = bytes.sublist(0, 18), sig = bytes.sublist(18, 82);
    final good = await _ed.verify(
      record,
      signature: Signature(sig, publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519)),
    );
    if (!good) return const CodeResult.failed(CodeError.badSignature);
    final b = ByteData.sublistView(record);
    final plan = LicensePlan.of(b.getUint8(1));
    if (b.getUint8(0) != 1 || plan == null) {
      return const CodeResult.failed(CodeError.malformed);
    }
    final dev = Base32.encode(record.sublist(2, 10)).substring(0, 12);
    final license = License(
      plan: plan,
      device: dev,
      issued: _epoch.add(Duration(days: b.getUint16(10))),
      days: b.getUint16(12),
      serial: b.getUint32(14),
    );
    if (DeviceCode.normalize(deviceCode) != dev) {
      return const CodeResult.failed(CodeError.otherDevice);
    }
    if (!license.activeAt(now ?? DateTime.now())) {
      return const CodeResult.failed(CodeError.expired);
    }
    return CodeResult.ok(license);
  }

  /// A new signing key: (private seed, public key), 32 bytes each.
  static Future<(Uint8List, Uint8List)> newKey() async {
    final kp = await _ed.newKeyPair();
    final seed = await kp.extractPrivateKeyBytes();
    final pub = await kp.extractPublicKey();
    return (Uint8List.fromList(seed), Uint8List.fromList(pub.bytes));
  }

  /// The public key of a private seed.
  static Future<Uint8List> publicKeyOf(List<int> seed) async {
    final kp = await _ed.newKeyPairFromSeed(seed);
    return Uint8List.fromList((await kp.extractPublicKey()).bytes);
  }
}
