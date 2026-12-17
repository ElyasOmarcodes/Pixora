import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../document/render/text_layout.dart';
import '../../projects/project_fonts.dart';
import '../platform/platform_services.dart';
import '../settings/app_settings.dart';
import 'font_names.dart';

enum FontScript { arabic, latin }

/// A font family shipped with the app.
class BundledFont {
  const BundledFont(this.family, this.script);
  final String family;
  final FontScript script;
}

/// A font the user imported (.ttf / .otf).
class UserFont {
  const UserFont(
    this.family,
    this.fileName, {
    this.group = '',
    this.importedAt,
    this.info,
  });

  /// The name it is listed and drawn under: the font's own name (from
  /// inside the file), not the file's.
  final String family;
  final String fileName;

  /// What the file says about itself (null for unreadable names).
  final FontFaceInfo? info;

  /// The folder it was imported from (or the import's date), so the list
  /// shows each folder's fonts together.
  final String group;
  final DateTime? importedAt;
}

/// The imported fonts of one folder.
class FontGroup {
  const FontGroup(this.name, this.fonts, this.importedAt);
  final String name;
  final List<UserFont> fonts;
  final DateTime? importedAt;
}

/// All fonts available to text layers: bundled, imported by the user,
/// recently used and favourites.
class FontCatalog extends ChangeNotifier {
  FontCatalog(this._platform, this._settings) {
    registerBundled();
  }

  /// The bundled faces, by their real PostScript names (as read from the
  /// files), so a PSD's `Vazirmatn-Bold` or `Lalezar-Regular` is found.
  static void registerBundled() {
    if (FontRegistry.knows('Vazirmatn-Regular')) return;
    for (final e in _bundledFaces.entries) {
      final variable = _variable.contains(e.key);
      FontRegistry.addFamily(e.key, [
        for (final (w, ps) in e.value)
          FontRef(e.key, w, false, ps, variable: variable),
      ]);
    }
  }

  static const Set<String> _variable = {
    'Cairo',
    'Changa',
    'Dancing Script',
    'El Messiri',
    'Lemonada',
    'Markazi Text',
    'Noto Naskh Arabic',
    'Oswald',
    'Playfair Display',
    'Reem Kufi',
  };

  static const Map<String, List<(int, String)>> _bundledFaces = {
    'Vazirmatn': [
      (400, 'Vazirmatn-Regular'),
      (500, 'Vazirmatn-Medium'),
      (700, 'Vazirmatn-Bold'),
      (900, 'Vazirmatn-Black'),
    ],
    'Lalezar': [(400, 'Lalezar-Regular')],
    'Amiri': [(400, 'Amiri-Regular'), (700, 'Amiri-Bold')],
    'Noto Naskh Arabic': [(400, 'NotoNaskhArabic-Regular')],
    'Gulzar': [(400, 'Gulzar-Regular')],
    'Reem Kufi': [(400, 'ReemKufi')],
    'El Messiri': [(400, 'ElMessiri-Regular')],
    'Changa': [(400, 'Changa-Regular')],
    'Cairo': [(400, 'Cairo-Regular')],
    'Tajawal': [(400, 'Tajawal-Regular'), (700, 'Tajawal-Bold')],
    'IBM Plex Sans Arabic': [
      (400, 'IBMPlexSansArabic-Regular'),
      (700, 'IBMPlexSansArabic-Bold'),
    ],
    'Markazi Text': [(400, 'MarkaziText-Regular')],
    'Lateef': [(400, 'Lateef-Regular')],
    'Scheherazade New': [(400, 'ScheherazadeNew-Regular')],
    'Aref Ruqaa': [(400, 'ArefRuqaa-Regular')],
    'Mirza': [(400, 'Mirza-Regular')],
    'Rakkas': [(400, 'Rakkas-Regular')],
    'Jomhuria': [(400, 'Jomhuria-Regular')],
    'Katibeh': [(400, 'Katibeh-Regular')],
    'Blaka': [(400, 'Blaka-Regular')],
    'Vibes': [(400, 'Vibes-Regular')],
    'Lemonada': [(400, 'Lemonada-Regular')],
    'Poppins': [(400, 'Poppins-Regular'), (700, 'Poppins-Bold')],
    'Playfair Display': [(400, 'PlayfairDisplay-Regular')],
    'Oswald': [(400, 'Oswald-Regular')],
    'Bebas Neue': [(400, 'BebasNeue-Regular')],
    'Anton': [(400, 'Anton-Regular')],
    'Abril Fatface': [(400, 'AbrilFatface-Regular')],
    'Righteous': [(400, 'Righteous-Regular')],
    'Luckiest Guy': [(400, 'LuckiestGuy-Regular')],
    'Lobster': [(400, 'Lobster-Regular')],
    'Pacifico': [(400, 'Pacifico-Regular')],
    'Dancing Script': [(400, 'DancingScript-Regular')],
    'Permanent Marker': [(400, 'PermanentMarker-Regular')],
  };

  final PlatformServices _platform;
  final AppSettings _settings;

  static const String defaultFamily = 'Vazirmatn';

  /// Used for letters a font lacks (e.g. Pashto ګ ښ ځ in Arabic fonts).
  static const List<String> fallback = ['Vazirmatn', 'Noto Naskh Arabic'];

  static const List<BundledFont> bundled = [
    BundledFont('Vazirmatn', FontScript.arabic),
    BundledFont('Lalezar', FontScript.arabic),
    BundledFont('Amiri', FontScript.arabic),
    BundledFont('Noto Naskh Arabic', FontScript.arabic),
    BundledFont('Gulzar', FontScript.arabic),
    BundledFont('Reem Kufi', FontScript.arabic),
    BundledFont('El Messiri', FontScript.arabic),
    BundledFont('Changa', FontScript.arabic),
    BundledFont('Cairo', FontScript.arabic),
    BundledFont('Tajawal', FontScript.arabic),
    BundledFont('IBM Plex Sans Arabic', FontScript.arabic),
    BundledFont('Markazi Text', FontScript.arabic),
    BundledFont('Lateef', FontScript.arabic),
    BundledFont('Scheherazade New', FontScript.arabic),
    BundledFont('Aref Ruqaa', FontScript.arabic),
    BundledFont('Mirza', FontScript.arabic),
    BundledFont('Rakkas', FontScript.arabic),
    BundledFont('Jomhuria', FontScript.arabic),
    BundledFont('Katibeh', FontScript.arabic),
    BundledFont('Blaka', FontScript.arabic),
    BundledFont('Vibes', FontScript.arabic),
    BundledFont('Lemonada', FontScript.arabic),
    BundledFont('Poppins', FontScript.latin),
    BundledFont('Playfair Display', FontScript.latin),
    BundledFont('Oswald', FontScript.latin),
    BundledFont('Bebas Neue', FontScript.latin),
    BundledFont('Anton', FontScript.latin),
    BundledFont('Abril Fatface', FontScript.latin),
    BundledFont('Righteous', FontScript.latin),
    BundledFont('Luckiest Guy', FontScript.latin),
    BundledFont('Lobster', FontScript.latin),
    BundledFont('Pacifico', FontScript.latin),
    BundledFont('Dancing Script', FontScript.latin),
    BundledFont('Permanent Marker', FontScript.latin),
    BundledFont('System', FontScript.latin),
  ];

  final List<UserFont> _user = [];
  List<UserFont> get userFonts => List.unmodifiable(_user);

  List<String> get recent => _settings.recentFonts;
  List<String> get favorites => _settings.favoriteFonts;

  bool isFavorite(String family) => favorites.contains(family);

  /// Whether [family] can be drawn (bundled, imported or from a project).
  bool isAvailable(String family) =>
      isBundled(family) ||
      _user.any((f) => f.family == family) ||
      _locked.contains(family) ||
      FontRegistry.knows(family);

  bool isBundled(String family) => bundled.any((f) => f.family == family);

  /// Fonts a project brought in locked: usable here, never saved as files.
  final Set<String> _locked = {};
  bool isLocked(String family) => _locked.contains(family);

  /// Makes the fonts embedded in a project's [assets] usable: plain ones
  /// are added to the user's fonts, locked ones only for this session.
  Future<void> useProjectFonts(Map<String, Uint8List> assets) async {
    var changed = false;
    for (final e in assets.entries) {
      final p = ProjectFonts.parse(e.key);
      if (p == null) continue;
      final (family, locked) = p;
      if (isAvailable(family)) continue;
      try {
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.sublistView(e.value)));
        await loader.load();
      } catch (err) {
        debugPrint('Pixora: embedded font $family failed: $err');
        continue;
      }
      FontRegistry.addFace(family, FontFaceInfo.read(e.value), [family]);
      if (locked) {
        _locked.add(family);
      } else {
        final fileName = '$family.ttf';
        _user.add(UserFont(family, fileName));
        await _platform.saveUserFont(fileName, e.value);
      }
      changed = true;
    }
    if (changed) {
      TextLayoutCache.instance.clear();
      notifyListeners();
    }
  }

  /// The file bytes of an imported font, for embedding in a project.
  Future<Uint8List?> userFontBytes(String family, {int weight = 400}) async {
    final drawn = FontRegistry.resolve(family, weight: weight);
    final font =
        _user.where((f) => f.family == family).firstOrNull ??
        _user.where((f) => f.family == drawn).firstOrNull;
    if (font == null) return null;
    for (final f in await _platform.loadUserFonts()) {
      if (f.name == font.fileName) return f.bytes;
    }
    return null;
  }

  Future<void>? _ready;

  /// Completes once the imported fonts are loaded and known by their own
  /// names: a PSD opened right at launch was matched against an empty list
  /// and reported fonts the user had already added as missing.
  Future<void> get ready => _ready ?? Future.value();

  /// Loads previously imported fonts. Call once at startup.
  Future<void> init() => _ready ??= _init();

  Future<void> _init() async {
    for (final f in await _platform.loadUserFonts()) {
      await _register(f.name, f.bytes);
    }
    // Recent / favourite fonts saved under their old file-derived names
    // now go by the font's own name.
    final renamed = {
      for (final f in _user)
        if (familyFromFile(f.fileName) != f.family)
          familyFromFile(f.fileName): f.family,
    };
    if (renamed.isNotEmpty) {
      List<String> fix(List<String> l) =>
          {for (final f in l) renamed[f] ?? f}.toList();
      _settings.recentFonts = fix(recent);
      _settings.favoriteFonts = fix(favorites);
    }
    notifyListeners();
  }

  Map<String, dynamic> get _index {
    try {
      final m = jsonDecode(_settings.fontIndex);
      return m is Map<String, dynamic> ? m : {};
    } catch (_) {
      return {};
    }
  }

  void _setIndex(Map<String, dynamic> m) => _settings.fontIndex = jsonEncode(m);

  /// Imported fonts by folder, newest import first; fonts imported before
  /// folders were kept go under an unnamed group.
  List<FontGroup> get groups {
    final byName = <String, List<UserFont>>{};
    for (final f in _user) {
      (byName[f.group] ??= []).add(f);
    }
    DateTime? newest(List<UserFont> l) => l
        .map((f) => f.importedAt)
        .whereType<DateTime>()
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final out = [
      for (final e in byName.entries)
        FontGroup(
          e.key,
          [...e.value]..sort((a, b) => a.family.compareTo(b.family)),
          newest(e.value),
        ),
    ];
    out.sort((a, b) {
      final ta = a.importedAt, tb = b.importedAt;
      if (ta == null || tb == null) return ta == null ? 1 : -1;
      return tb.compareTo(ta);
    });
    return out;
  }

  /// Removes every font of [group].
  Future<void> removeGroup(String group) async {
    final gone = _user.where((f) => f.group == group).toList();
    _user.removeWhere((f) => f.group == group);
    final index = _index;
    for (final f in gone) {
      index.remove(f.fileName);
      await _platform.deleteUserFont(f.fileName);
    }
    _setIndex(index);
    notifyListeners();
  }

  /// Lets the user pick font files and adds them. Returns the families
  /// that were added.
  Future<List<String>> import() async {
    final picked = await _platform.pickFontFiles();
    final now = DateTime.now();
    // One group per source folder; without one, per import (its date).
    return _add(
      picked,
      (f) =>
          f.folder ??
          '${now.year}-${_two(now.month)}-${_two(now.day)} '
              '${_two(now.hour)}:${_two(now.minute)}',
    );
  }

  bool get canImportFolder => _platform.canPickFontFolder;

  /// Lets the user pick a folder and imports every font in it, grouped
  /// under the folder's own name (sub-folders as "Folder › Sub").
  Future<List<String>> importFolder() async {
    final r = await _platform.pickFontFolder();
    if (r == null) return const [];
    final (folder, files) = r;
    final root = folder.trim().isEmpty ? 'Fonts' : folder.trim();
    return _add(files, (f) {
      final sub = f.folder ?? '';
      return sub.isEmpty ? root : '$root › ${sub.split('/').join(' › ')}';
    });
  }

  Future<List<String>> _add(
    List<PickedFile> picked,
    String Function(PickedFile) groupOf,
  ) async {
    final added = <String>[];
    final now = DateTime.now();
    for (final f in picked) {
      final index = _index;
      final before = index[f.name];
      index[f.name] = {'g': groupOf(f), 't': now.millisecondsSinceEpoch};
      _setIndex(index);
      final family = await _register(f.name, f.bytes);
      if (family == null) {
        // Already imported (or unreadable): keep its old folder.
        final again = _index;
        if (before == null) {
          again.remove(f.name);
        } else {
          again[f.name] = before;
        }
        _setIndex(again);
        continue;
      }
      await _platform.saveUserFont(f.name, f.bytes);
      added.add(family);
    }
    if (added.isNotEmpty) notifyListeners();
    return added;
  }

  /// Renames a folder of imported fonts (merging into [to] if it exists).
  void renameGroup(String from, String to) {
    final name = to.trim();
    if (name.isEmpty || name == from) return;
    final index = _index;
    for (var i = 0; i < _user.length; i++) {
      final f = _user[i];
      if (f.group != from) continue;
      _user[i] = UserFont(
        f.family,
        f.fileName,
        group: name,
        importedAt: f.importedAt,
        info: f.info,
      );
      final meta = index[f.fileName];
      index[f.fileName] = {if (meta is Map) ...meta, 'g': name};
    }
    _setIndex(index);
    notifyListeners();
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  Future<void> remove(UserFont font) async {
    _user.removeWhere((f) => f.fileName == font.fileName);
    _setIndex(_index..remove(font.fileName));
    await _platform.deleteUserFont(font.fileName);
    // The family stays registered with the engine for this session.
    notifyListeners();
  }

  /// Family name from a file name: "IBMPlexSansArabic-Bold.ttf" →
  /// "IBMPlexSansArabic-Bold".
  static String familyFromFile(String fileName) {
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    return base.replaceAll(RegExp(r'[_]+'), ' ').trim();
  }

  /// Loads a font file under the font's own name (read from inside the
  /// file, as Photoshop and the OS do); the file name is only a fallback,
  /// and stays an alias so projects that used it still find the font.
  Future<String?> _register(String fileName, Uint8List bytes) async {
    final info = FontFaceInfo.read(bytes);
    final legacy = familyFromFile(fileName);
    final family = info?.faceName ?? legacy;
    if (family.isEmpty || _user.any((f) => f.family == family)) return null;
    try {
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      final meta = _index[fileName];
      final t = meta is Map ? meta['t'] : null;
      _user.add(
        UserFont(
          family,
          fileName,
          group: meta is Map ? (meta['g'] as String? ?? '') : '',
          importedAt: t is int ? DateTime.fromMillisecondsSinceEpoch(t) : null,
          info: info,
        ),
      );
      FontRegistry.addFace(family, info, [legacy]);
      TextLayoutCache.instance.clear();
      return family;
    } catch (e) {
      debugPrint('Pixora: could not load font $fileName: $e');
      return null;
    }
  }

  void markUsed(String family) {
    final r = [family, ...recent.where((f) => f != family)];
    _settings.recentFonts = r.take(16).toList();
    notifyListeners();
  }

  void toggleFavorite(String family) {
    final f = favorites;
    _settings.favoriteFonts = f.contains(family)
        ? (f..remove(family))
        : [...f, family];
    notifyListeners();
  }
}
