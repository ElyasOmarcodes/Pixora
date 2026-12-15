import 'dart:typed_data';

import 'psd_bytes.dart';

/// A typed descriptor value. Every value keeps its OSType so a descriptor read
/// from a file is written back byte-for-byte (ints and doubles are
/// indistinguishable on the web, so the type can't be guessed from the value).
class PsdItem {
  const PsdItem(this.type, this.value);

  /// OSType: `Objc`, `GlbO`, `VlLs`, `doub`, `UntF`, `UnFl`, `TEXT`, `enum`,
  /// `long`, `comp`, `bool`, `type`, `GlbC`, `obj `, `alis`, `tdta`, `ObAr`,
  /// `Pth `.
  final String type;

  /// [PsdDescriptor], `List<PsdItem>`, [double], [PsdUnit], [String],
  /// [PsdEnum], [int], [bool], [PsdClassRef], or [Uint8List] for types kept
  /// raw (`obj `, `alis`, `tdta`, `ObAr`, `Pth `).
  final Object value;

  factory PsdItem.doub(double v) => PsdItem('doub', v);
  factory PsdItem.long(int v) => PsdItem('long', v);
  factory PsdItem.text(String v) => PsdItem('TEXT', v);
  factory PsdItem.boolean(bool v) => PsdItem('bool', v);
  factory PsdItem.unit(String unit, double v) =>
      PsdItem('UntF', PsdUnit(unit, v));
  factory PsdItem.enumv(String type, String v) =>
      PsdItem('enum', PsdEnum(type, v));
  factory PsdItem.obj(PsdDescriptor d) => PsdItem('Objc', d);
  factory PsdItem.list(List<PsdItem> items) => PsdItem('VlLs', items);
  factory PsdItem.raw(Uint8List bytes) => PsdItem('tdta', bytes);

  /// The value as a number, for `doub`, `long`, `comp`, `UntF`, `UnFl`.
  double? get number => switch (value) {
    final double d => d,
    final int i => i.toDouble(),
    final PsdUnit u => u.value,
    _ => null,
  };

  @override
  String toString() => '$type:$value';
}

/// `UntF` / `UnFl` value; [unit] is a 4cc such as `#Pxl`, `#Prc`, `#Ang`,
/// `#Pnt`, `#Rlt`, `#Mlm`, `#Rsl`, `#Nne`.
class PsdUnit {
  const PsdUnit(this.unit, this.value);
  final String unit;
  final double value;
  @override
  String toString() => '$value$unit';
}

class PsdEnum {
  const PsdEnum(this.type, this.value);
  final String type;
  final String value;
  @override
  String toString() => '$type.$value';
}

class PsdClassRef {
  const PsdClassRef(this.name, this.classId);
  final String name;
  final String classId;
}

/// An ordered key → [PsdItem] map with a class.
class PsdDescriptor {
  PsdDescriptor(this.classId, [Map<String, PsdItem>? items, this.name = ''])
    : items = items ?? {};

  String name;
  String classId;
  final Map<String, PsdItem> items;

  PsdItem? operator [](String key) => items[key];
  void operator []=(String key, PsdItem value) => items[key] = value;
  bool has(String key) => items.containsKey(key);

  double? number(String key) => items[key]?.number;
  int? integer(String key) => items[key]?.number?.round();
  String? text(String key) {
    final v = items[key]?.value;
    return v is String ? v : null;
  }

  bool? boolean(String key) {
    final v = items[key]?.value;
    return v is bool ? v : null;
  }

  PsdDescriptor? obj(String key) {
    final v = items[key]?.value;
    return v is PsdDescriptor ? v : null;
  }

  List<PsdItem>? list(String key) {
    final v = items[key]?.value;
    return v is List<PsdItem> ? v : null;
  }

  /// The enum value (`Nrml` of `BlnM.Nrml`).
  String? enumValue(String key) {
    final v = items[key]?.value;
    return v is PsdEnum ? v.value : null;
  }

  PsdUnit? unit(String key) {
    final v = items[key]?.value;
    return v is PsdUnit ? v : null;
  }

  Uint8List? raw(String key) {
    final v = items[key]?.value;
    return v is Uint8List ? v : null;
  }

  @override
  String toString() => '$classId$items';
}

const _maxDepth = 64;

String _idOrString(PsdReader r) {
  final len = r.i32();
  if (len < 0 || len > 0x10000) throw PsdFormatException('bad id length $len');
  return String.fromCharCodes(r.take(len == 0 ? 4 : len));
}

/// Reads `version (16) + descriptor`.
PsdDescriptor readVersionedDescriptor(PsdReader r) {
  final version = r.u32();
  if (version != 16) {
    throw PsdFormatException('descriptor version $version');
  }
  return readDescriptor(r);
}

PsdDescriptor readDescriptor(PsdReader r, [int depth = 0]) {
  if (depth > _maxDepth) throw PsdFormatException('descriptor too deep');
  final name = r.unicode();
  final classId = _idOrString(r);
  final count = r.u32();
  final d = PsdDescriptor(classId, {}, name);
  for (var i = 0; i < count; i++) {
    final key = _idOrString(r);
    final type = r.sig();
    d.items[key] = PsdItem(type, _readValue(r, type, depth + 1));
  }
  return d;
}

Object _readValue(PsdReader r, String type, int depth) {
  switch (type) {
    case 'Objc':
    case 'GlbO':
      return readDescriptor(r, depth);
    case 'VlLs':
      final n = r.i32();
      final out = <PsdItem>[];
      for (var i = 0; i < n; i++) {
        final t = r.sig();
        out.add(PsdItem(t, _readValue(r, t, depth + 1)));
      }
      return out;
    case 'doub':
      return r.f64();
    case 'UntF':
      final u = r.sig();
      return PsdUnit(u, r.f64());
    case 'UnFl':
      final u = r.sig();
      return PsdUnit(u, r.f32());
    case 'TEXT':
      return r.unicode();
    case 'enum':
      final t = _idOrString(r);
      return PsdEnum(t, _idOrString(r));
    case 'long':
      return r.i32();
    case 'comp':
      final hi = r.i32();
      return hi * 0x100000000 + r.u32();
    case 'bool':
      return r.u8() != 0;
    case 'type':
    case 'GlbC':
      final n = r.unicode();
      return PsdClassRef(n, _idOrString(r));
    case 'alis':
    case 'tdta':
      return Uint8List.fromList(r.take(r.i32()));
    case 'obj ':
      final start = r.offset;
      _skipReference(r);
      return Uint8List.fromList(r.bytes.sublist(start, r.offset));
    case 'ObAr':
      final start = r.offset;
      r.i32();
      r.unicode();
      _idOrString(r);
      final n = r.i32();
      for (var i = 0; i < n; i++) {
        _idOrString(r);
        r.sig();
        r.sig();
        r.skip(r.i32() * 8);
      }
      return Uint8List.fromList(r.bytes.sublist(start, r.offset));
    case 'Pth ':
      final start = r.offset;
      r.skip(r.i32());
      return Uint8List.fromList(r.bytes.sublist(start, r.offset));
    default:
      throw PsdFormatException('unknown descriptor type "$type"');
  }
}

void _skipReference(PsdReader r) {
  final n = r.i32();
  for (var i = 0; i < n; i++) {
    final t = r.sig();
    switch (t) {
      case 'prop':
        r.unicode();
        _idOrString(r);
        _idOrString(r);
      case 'Clss':
        r.unicode();
        _idOrString(r);
      case 'Enmr':
        r.unicode();
        _idOrString(r);
        _idOrString(r);
        _idOrString(r);
      case 'rele':
        r.unicode();
        _idOrString(r);
        r.u32();
      case 'Idnt':
      case 'indx':
        r.i32();
      case 'name':
        r.unicode();
        _idOrString(r);
        r.unicode();
      default:
        throw PsdFormatException('unknown reference type "$t"');
    }
  }
}

void _writeId(PsdWriter w, String id) {
  if (id.length == 4 &&
      !const {'warp', 'time', 'hold', 'list', 'json'}.contains(id)) {
    w.u32(0);
    w.sig(id);
  } else {
    w.u32(id.length);
    w.bytes(id.codeUnits.map((c) => c & 0xff).toList());
  }
}

void writeVersionedDescriptor(PsdWriter w, PsdDescriptor d) {
  w.u32(16);
  writeDescriptor(w, d);
}

void writeDescriptor(PsdWriter w, PsdDescriptor d) {
  w.unicode(d.name);
  _writeId(w, d.classId);
  w.u32(d.items.length);
  for (final e in d.items.entries) {
    _writeId(w, e.key);
    w.sig(e.value.type);
    _writeValue(w, e.value);
  }
}

void _writeValue(PsdWriter w, PsdItem item) {
  final v = item.value;
  switch (item.type) {
    case 'Objc':
    case 'GlbO':
      writeDescriptor(w, v as PsdDescriptor);
    case 'VlLs':
      final list = v as List<PsdItem>;
      w.i32(list.length);
      for (final it in list) {
        w.sig(it.type);
        _writeValue(w, it);
      }
    case 'doub':
      w.f64((v as num).toDouble());
    case 'UntF':
      final u = v as PsdUnit;
      w.sig(u.unit);
      w.f64(u.value);
    case 'UnFl':
      final u = v as PsdUnit;
      w.sig(u.unit);
      w.f32(u.value);
    case 'TEXT':
      w.unicode(v as String);
    case 'enum':
      final e = v as PsdEnum;
      _writeId(w, e.type);
      _writeId(w, e.value);
    case 'long':
      w.i32((v as num).toInt());
    case 'comp':
      final n = (v as num).toInt();
      w.i32(n ~/ 0x100000000);
      w.u32(n % 0x100000000);
    case 'bool':
      w.u8(v == true ? 1 : 0);
    case 'type':
    case 'GlbC':
      final c = v as PsdClassRef;
      w.unicode(c.name);
      _writeId(w, c.classId);
    case 'alis':
    case 'tdta':
      final b = v as Uint8List;
      w.u32(b.length);
      w.bytes(b);
    case 'obj ':
    case 'ObAr':
    case 'Pth ':
      w.bytes(v as Uint8List);
    default:
      throw PsdFormatException('cannot write descriptor type ${item.type}');
  }
}

/// Decodes an `ObAr` value (kept raw by [readDescriptor]): Photoshop's
/// "rational point" arrays such as a custom warp's `meshPoints`, as
/// `{'Hrzn': [...], 'Vrtc': [...]}`.
Map<String, List<double>> readObjectArray(Uint8List raw) {
  final r = PsdReader(raw);
  final out = <String, List<double>>{};
  try {
    r.i32(); // version 16
    r.unicode();
    _idOrString(r);
    final n = r.i32();
    for (var i = 0; i < n; i++) {
      final key = _idOrString(r);
      r.sig(); // UnFl
      r.sig(); // #Pxl
      final count = r.i32();
      out[key] = [for (var j = 0; j < count; j++) r.f64()];
    }
  } on PsdFormatException {
    // Truncated: keep what was read.
  }
  return out;
}
