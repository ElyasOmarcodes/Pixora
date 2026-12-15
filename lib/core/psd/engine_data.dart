import 'dart:typed_data';

/// A `/Name` value inside EngineData (as opposed to a `(string)`).
class EdName {
  const EdName(this.name);
  final String name;
  @override
  bool operator ==(Object other) => other is EdName && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => '/$name';
}

/// Parses Photoshop's PostScript-like EngineData (text layer contents and
/// styles). Dictionaries become `Map<String, Object?>`, arrays `List<Object?>`,
/// strings [String], names [EdName], numbers [num], plus [bool] and null.
Map<String, Object?> parseEngineData(Uint8List data) {
  var i = 0;
  var end = data.length;
  while (end > 0 && data[end - 1] == 0) {
    end--;
  }
  bool ws(int c) => c == 32 || c == 10 || c == 13 || c == 9;
  bool numChar(int c) => (c >= 48 && c <= 57) || c == 46 || c == 45;

  final stack = <Object>[]; // Map, List, or String (pending key)
  Map<String, Object?>? root;

  void pushValue(Object? v) {
    if (stack.isEmpty) throw const FormatException('engine data: no container');
    final top = stack.last;
    if (top is String) {
      stack.removeLast();
      (stack.last as Map<String, Object?>)[top] = v;
    } else if (top is List<Object?>) {
      top.add(v);
    } else {
      throw const FormatException('engine data: value without key');
    }
  }

  void pushContainer(Object c) {
    if (stack.isEmpty) {
      root = c as Map<String, Object?>;
      stack.add(c);
    } else {
      pushValue(c);
      stack.add(c);
    }
  }

  int textByte() {
    var b = data[i++];
    if (b == 92 && i < end) b = data[i++];
    return b;
  }

  String text() {
    if (i < end && data[i] == 41) {
      i++;
      return '';
    }
    final units = <int>[];
    if (i + 1 < end && data[i] == 0xfe && data[i + 1] == 0xff) {
      i += 2;
      while (i < end && data[i] != 41) {
        final hi = textByte();
        if (i >= end) break;
        final lo = textByte();
        units.add((hi << 8) | lo);
      }
    } else {
      while (i < end && data[i] != 41) {
        units.add(textByte());
      }
    }
    i++;
    return String.fromCharCodes(units);
  }

  bool at(String word) {
    if (i + word.length > end) return false;
    for (var k = 0; k < word.length; k++) {
      if (data[i + k] != word.codeUnitAt(k)) return false;
    }
    return true;
  }

  while (i < end && ws(data[i])) {
    i++;
  }
  while (i < end) {
    final c = data[i];
    if (c == 60 && i + 1 < end && data[i + 1] == 60) {
      i += 2;
      pushContainer(<String, Object?>{});
    } else if (c == 62 && i + 1 < end && data[i + 1] == 62) {
      i += 2;
      if (stack.isNotEmpty) stack.removeLast();
    } else if (c == 47) {
      i++;
      final s = i;
      while (i < end &&
          !ws(data[i]) &&
          data[i] != 40 &&
          data[i] != 91 &&
          data[i] != 60 &&
          data[i] != 47 &&
          data[i] != 93 &&
          data[i] != 62) {
        i++;
      }
      final name = String.fromCharCodes(data, s, i);
      if (stack.isEmpty) pushContainer(<String, Object?>{});
      final top = stack.last;
      if (top is Map<String, Object?>) {
        stack.add(name);
      } else {
        pushValue(name == 'nil' ? null : EdName(name));
      }
    } else if (c == 40) {
      i++;
      pushValue(text());
    } else if (c == 91) {
      i++;
      pushContainer(<Object?>[]);
    } else if (c == 93) {
      i++;
      if (stack.isNotEmpty) stack.removeLast();
    } else if (at('null')) {
      i += 4;
      pushValue(null);
    } else if (at('true')) {
      i += 4;
      pushValue(true);
    } else if (at('false')) {
      i += 5;
      pushValue(false);
    } else if (numChar(c)) {
      final s = i;
      while (i < end && numChar(data[i])) {
        i++;
      }
      final tok = String.fromCharCodes(data, s, i);
      final num v = tok.contains('.')
          ? (double.tryParse(
                  tok.startsWith('-.')
                      ? '-0${tok.substring(1)}'
                      : tok.startsWith('.')
                      ? '0$tok'
                      : tok,
                ) ??
                0.0)
          : (int.tryParse(tok) ?? 0);
      pushValue(v);
    } else {
      i++; // tolerate junk like Photoshop does
    }
    while (i < end && ws(data[i])) {
      i++;
    }
  }
  return root ?? <String, Object?>{};
}

const _floatKeys = {
  'Axis',
  'XY',
  'Zone',
  'WordSpacing',
  'FirstLineIndent',
  'GlyphSpacing',
  'StartIndent',
  'EndIndent',
  'SpaceBefore',
  'SpaceAfter',
  'LetterSpacing',
  'Values',
  'GridSize',
  'GridLeading',
  'PointBase',
  'BoxBounds',
  'TransformPoint0',
  'TransformPoint1',
  'TransformPoint2',
  'FontSize',
  'Leading',
  'HorizontalScale',
  'VerticalScale',
  'BaselineShift',
  'Tsume',
  'OutlineWidth',
  'AutoLeading',
};

/// Serialises [data] (as produced by [parseEngineData]) in Photoshop's layout.
Uint8List serializeEngineData(Map<String, Object?> data) {
  final out = BytesBuilder(copy: false);
  var indent = 0;
  void str(String s) => out.add(s.codeUnits);
  void tabs() => str('\t' * indent);

  String fmtFloat(num v) {
    final d = v.toDouble();
    if (!d.isFinite) return '0.0';
    var s = d.toStringAsFixed(5);
    s = s.replaceFirstMapped(RegExp(r'(\d)0+$'), (m) => m[1]!);
    s = s.replaceFirstMapped(RegExp(r'^0+\.([1-9])'), (m) => '.${m[1]}');
    s = s.replaceFirstMapped(RegExp(r'^-0+\.0(\d)'), (m) => '-.0${m[1]}');
    return s;
  }

  String fmtNum(num v, String? key) {
    final d = v.toDouble();
    if (!d.isFinite) return '0';
    final isFloat =
        (key != null && _floatKeys.contains(key)) || d != d.truncateToDouble();
    return isFloat ? fmtFloat(d) : d.toInt().toString();
  }

  void strByte(int b) {
    if (b == 40 || b == 41 || b == 92) out.addByte(92);
    out.addByte(b);
  }

  late void Function(Object? v, String? key, bool inProp) value;

  void prop(String key, Object? v) {
    tabs();
    str('/$key');
    value(v, key, true);
    str('\n');
  }

  value = (v, key, inProp) {
    void prefix() => inProp ? str(' ') : tabs();
    if (v == null) {
      prefix();
      str('null');
    } else if (v is bool) {
      prefix();
      str(v ? 'true' : 'false');
    } else if (v is num) {
      prefix();
      str(fmtNum(v, key));
    } else if (v is EdName) {
      prefix();
      str('/${v.name}');
    } else if (v is String) {
      prefix();
      str('(');
      out.addByte(0xfe);
      out.addByte(0xff);
      for (final c in v.codeUnits) {
        strByte((c >> 8) & 0xff);
        strByte(c & 0xff);
      }
      str(')');
    } else if (v is List) {
      prefix();
      if (v.every((x) => x is num)) {
        str('[');
        final ints = key == 'RunLengthArray';
        for (final x in v) {
          str(' ');
          str(ints ? fmtNum(x as num, null) : fmtFloat(x as num));
        }
        str(' ]');
      } else {
        str('[\n');
        for (final x in v) {
          value(x, key, false);
          str('\n');
        }
        tabs();
        str(']');
      }
    } else if (v is Map) {
      if (inProp) str('\n');
      tabs();
      str('<<\n');
      indent++;
      for (final e in v.entries) {
        prop(e.key as String, e.value);
      }
      indent--;
      tabs();
      str('>>');
    }
  };

  str('\n\n');
  value(data, null, false);
  return out.toBytes();
}

/// Path lookup helper: `edGet(root, ['EngineDict', 'Editor', 'Text'])`.
Object? edGet(Object? node, List<Object> path) {
  var cur = node;
  for (final p in path) {
    if (p is String && cur is Map) {
      cur = cur[p];
    } else if (p is int && cur is List && p >= 0 && p < cur.length) {
      cur = cur[p];
    } else {
      return null;
    }
  }
  return cur;
}
