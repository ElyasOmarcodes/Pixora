import 'dart:typed_data';

/// The names a font file gives itself (its OpenType `name` table), as
/// Photoshop and every OS use them — never the file's own name, which is
/// often something else (`BNazanin_B.ttf` is the font «B Nazanin Bold»).
class FontFaceInfo {
  const FontFaceInfo({
    required this.family,
    required this.style,
    required this.fullName,
    required this.postScript,
    this.weight = 400,
    this.italic = false,
  });

  /// Typographic family (name 16, else 1): «IBM Plex Sans Arabic».
  final String family;

  /// Typographic style (name 17, else 2): «Bold», «Light Italic».
  final String style;

  /// Full name (name 4): «IBM Plex Sans Arabic Bold».
  final String fullName;

  /// PostScript name (name 6): «IBMPlexSansArabic-Bold» — what a PSD
  /// stores for its text.
  final String postScript;

  /// OS/2 weight class (100…900).
  final int weight;
  final bool italic;

  bool get isRegular {
    final s = style.toLowerCase().replaceAll(' ', '');
    return s.isEmpty ||
        s == 'regular' ||
        s == 'normal' ||
        s == 'book' ||
        s == 'roman' ||
        s == 'plain';
  }

  /// The name the face is listed and drawn under: the family for its
  /// regular style, else the full name («B Nazanin», «B Nazanin Bold»).
  String get faceName {
    if (isRegular) return family;
    final full = fullName.trim();
    if (full.isNotEmpty && full != family) return full;
    return '$family $style'.trim();
  }

  /// Every name the face answers to, the most specific first.
  List<String> get names => {
    faceName,
    postScript,
    fullName,
    '$family $style',
    if (isRegular) family,
  }.where((n) => n.trim().isNotEmpty).toList();

  @override
  String toString() =>
      'FontFaceInfo($family / $style, full: $fullName, ps: $postScript, '
      'w$weight${italic ? ' italic' : ''})';

  /// Reads the first face of a TrueType / OpenType / collection file.
  /// Null when [bytes] is no sfnt font or has no usable names.
  static FontFaceInfo? read(Uint8List bytes) {
    try {
      return _read(ByteData.sublistView(bytes));
    } catch (_) {
      return null;
    }
  }

  static FontFaceInfo? _read(ByteData b) {
    if (b.lengthInBytes < 12) return null;
    var base = 0;
    final tag = b.getUint32(0);
    if (tag == 0x74746366) {
      // 'ttcf': the first font of the collection (the one engines load).
      if (b.getUint32(8) == 0) return null;
      base = b.getUint32(12);
    }
    final version = b.getUint32(base);
    if (version != 0x00010000 &&
        version != 0x4F54544F && // 'OTTO'
        version != 0x74727565) {
      // 'true'
      return null;
    }
    final count = b.getUint16(base + 4);
    int? nameAt, os2At, headAt;
    for (var i = 0; i < count; i++) {
      final r = base + 12 + i * 16;
      final t = b.getUint32(r);
      final off = b.getUint32(r + 8);
      switch (t) {
        case 0x6E616D65: // 'name'
          nameAt = off;
        case 0x4F532F32: // 'OS/2'
          os2At = off;
        case 0x68656164: // 'head'
          headAt = off;
      }
    }
    if (nameAt == null) return null;
    final names = _names(b, nameAt);
    String pick(List<int> ids) {
      for (final id in ids) {
        final v = names[id];
        if (v != null && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final family = pick([16, 1]);
    if (family.isEmpty) return null;
    var weight = 400;
    var italic = false;
    if (os2At != null && b.lengthInBytes >= os2At + 64) {
      weight = b.getUint16(os2At + 4);
      italic = b.getUint16(os2At + 62) & 1 != 0;
    } else if (headAt != null && b.lengthInBytes >= headAt + 46) {
      final mac = b.getUint16(headAt + 44);
      weight = mac & 1 != 0 ? 700 : 400;
      italic = mac & 2 != 0;
    }
    if (weight < 1 || weight > 1000) weight = 400;
    final style = pick([17, 2]);
    return FontFaceInfo(
      family: family,
      style: style.isEmpty ? 'Regular' : style,
      fullName: pick([4]),
      postScript: pick([6]).replaceAll(' ', ''),
      weight: weight,
      italic: italic || style.toLowerCase().contains('italic'),
    );
  }

  /// nameID → string, preferring Windows Unicode US-English records, then
  /// any Windows / Unicode record, then Macintosh Roman.
  static Map<int, String> _names(ByteData b, int at) {
    final count = b.getUint16(at + 2);
    final strings = at + b.getUint16(at + 4);
    final best = <int, (int, String)>{};
    for (var i = 0; i < count; i++) {
      final r = at + 6 + i * 12;
      final platform = b.getUint16(r);
      final encoding = b.getUint16(r + 2);
      final language = b.getUint16(r + 4);
      final id = b.getUint16(r + 6);
      final len = b.getUint16(r + 8);
      final off = strings + b.getUint16(r + 10);
      if (off + len > b.lengthInBytes) continue;
      int rank;
      String text;
      if (platform == 3 && (encoding == 1 || encoding == 10)) {
        rank = language == 0x409 ? 4 : 3;
        text = _utf16(b, off, len);
      } else if (platform == 0) {
        rank = 2;
        text = _utf16(b, off, len);
      } else if (platform == 1 && encoding == 0) {
        rank = language == 0 ? 1 : 0;
        text = String.fromCharCodes(Uint8List.sublistView(b, off, off + len));
      } else {
        continue;
      }
      final have = best[id];
      if (have == null || rank > have.$1) best[id] = (rank, text);
    }
    return {for (final e in best.entries) e.key: e.value.$2};
  }

  static String _utf16(ByteData b, int off, int len) {
    final units = <int>[];
    for (var i = 0; i + 1 < len; i += 2) {
      units.add(b.getUint16(off + i));
    }
    return String.fromCharCodes(units).replaceAll('\u0000', '');
  }
}

/// One drawable face: the engine family it is registered under, and what
/// it is (weight, italic, PostScript name).
class FontRef {
  const FontRef(
    this.family,
    this.weight,
    this.italic,
    this.postScript, {
    this.variable = false,
  });
  final String family;
  final int weight;
  final bool italic;
  final String postScript;

  /// A variable font: every weight is a real instance, never faux bold.
  final bool variable;

  @override
  String toString() =>
      'FontRef($family w$weight${italic ? ' i' : ''} '
      '$postScript)';
}

/// Every font the app can draw, findable by any of its names — family,
/// style, full or PostScript name, or (for fonts imported before names
/// were read) the old file-derived name — the way Photoshop finds the
/// font a PSD asks for.
abstract final class FontRegistry {
  /// Name key: case, spaces and punctuation don't matter
  /// («B Nazanin» = «BNazanin» = «b_nazanin»).
  static String key(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9؀-ۿ]'), '');

  /// Faces by family key («ibmplexsansarabic» → Regular, Bold), with the
  /// family's own spelling.
  static final Map<String, (String, List<FontRef>)> _families = {};

  /// One face by one of its own names (PostScript, full, file…).
  static final Map<String, FontRef> _names = {};

  /// Engine families that draw as they are.
  static final Set<String> _engine = {};

  static void clear() {
    _families.clear();
    _names.clear();
    _engine.clear();
  }

  /// A family whose faces are all registered under [family] itself
  /// (bundled fonts: the engine picks the weight).
  static void addFamily(String family, List<FontRef> faces) {
    _engine.add(family);
    final list = _families.putIfAbsent(key(family), () => (family, [])).$2;
    for (final f in faces) {
      list.add(f);
      if (f.postScript.isNotEmpty) {
        _names.putIfAbsent(key(f.postScript), () => f);
      }
    }
  }

  /// An imported face, registered under its own [face] family, known by
  /// its typographic family [info] and every one of [aliases].
  static void addFace(
    String face,
    FontFaceInfo? info,
    Iterable<String> aliases,
  ) {
    _engine.add(face);
    final ref = FontRef(
      face,
      info?.weight ?? 400,
      info?.italic ?? false,
      info?.postScript ?? '',
    );
    if (info != null) {
      final list = _families
          .putIfAbsent(key(info.family), () => (info.family, []))
          .$2;
      // The newest face of a weight wins (an imported newer version of a
      // bundled font, or the same font imported again).
      list.removeWhere((f) => f.weight == ref.weight && f.italic == ref.italic);
      list.add(ref);
    }
    for (final a in {face, ...?info?.names, ...aliases}) {
      final k = key(a);
      if (k.isEmpty) continue;
      _names[k] = ref;
    }
  }

  /// The face [name] means at [weight] (≤ 0: as designed) / [italic], or
  /// null when no installed font answers to it.
  static FontRef? face(String name, {int weight = 400, bool italic = false}) {
    final k = key(name);
    if (k.isEmpty) return null;
    final list = _families[k]?.$2;
    if (list != null && list.isNotEmpty) {
      final w = weight <= 0 ? 400 : weight;
      FontRef? best;
      var score = 1 << 30;
      for (final f in list) {
        var s = (f.weight - w).abs() + (f.italic != italic ? 1000 : 0);
        // Between two equally near weights, the bolder one for bold text
        // and the lighter one for light text (as CSS does).
        if (f.weight > w && w < 400) s += 1;
        if (f.weight < w && w >= 400) s += 1;
        if (s < score) {
          score = s;
          best = f;
        }
      }
      return best;
    }
    return _names[k];
  }

  /// The engine family to draw [name] with (itself if nothing better).
  static String resolve(String name, {int weight = 400, bool italic = false}) {
    if (_engine.contains(name) && !_families.containsKey(key(name))) {
      return name;
    }
    return face(name, weight: weight, italic: italic)?.family ?? name;
  }

  /// Whether some installed font answers to [name].
  static bool knows(String name) =>
      _engine.contains(name) || face(name) != null;

  /// Every name key → (name to store, weight, italic), for work on
  /// another isolate (PSD import). A family's entry has weight 0: the
  /// text keeps its own weight and [resolve] picks the face.
  static Map<String, (String, int, bool)> snapshot() => {
    for (final e in _names.entries)
      e.key: (e.value.family, e.value.weight, e.value.italic),
    for (final e in _families.entries) e.key: (e.value.$1, 0, false),
  };

  /// The faces of the family [name] (empty if it is none).
  static List<FontRef> facesOf(String name) =>
      List.unmodifiable(_families[key(name)]?.$2 ?? const []);
}
