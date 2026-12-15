import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../units/units.dart';

/// Accent colors the user can choose from.
const List<Color> kAccentColors = [
  Color(0xFF3D7BFF), // Pixora blue
  Color(0xFF7C5CFF), // violet
  Color(0xFF00B894), // mint
  Color(0xFFFF6B6B), // coral
  Color(0xFFFFA62B), // amber
  Color(0xFFE84393), // pink
  Color(0xFF0FB9B1), // teal
  Color(0xFF576574), // slate
];

/// Languages shipped with the app (code, native name).
const List<(String, String)> kLanguages = [
  ('ps', 'پښتو'),
  ('fa', 'دری / فارسی'),
  ('ar', 'العربية'),
  ('ur', 'اردو'),
  ('en', 'English'),
  ('es', 'Español'),
  ('fr', 'Français'),
  ('tr', 'Türkçe'),
];

/// User preferences, persisted with shared_preferences.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._prefs);

  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppSettings._(prefs);
  }

  final SharedPreferences _prefs;

  static const _kLocale = 'locale';
  static const _kTheme = 'themeMode';
  static const _kAccent = 'accent';
  static const _kAutosave = 'autosave';
  static const _kIntroSeen = 'introSeen';
  static const _kLanguageChosen = 'languageChosen';
  static const _kFavorites = 'favoriteProjects';
  static const _kProjectView = 'projectView';
  static const _kProjectSort = 'projectSort';
  static const _kHaptics = 'haptics';
  static const _kSnap = 'snap';
  static const _kExportFormat = 'exportFormat';
  static const _kExportQuality = 'exportQuality';
  static const _kStorageRoot = 'storageRoot';
  static const _kSnapCanvas = 'snapCanvas';
  static const _kSnapGuides = 'snapGuides';
  static const _kSnapLayers = 'snapLayers';
  static const _kSnapAngles = 'snapAngles';
  static const _kRulers = 'rulers';
  static const _kRulerLayer = 'rulerLayer';
  static const _kPasteboardColor = 'pasteboardColor';
  static const _kPasteboardPattern = 'pasteboardPattern';
  static const _kPasteboardLayers = 'pasteboardLayers';

  /// `null` follows the system language.
  Locale? get locale {
    final code = _prefs.getString(_kLocale);
    return code == null ? null : Locale(code);
  }

  set locale(Locale? value) {
    value == null
        ? _prefs.remove(_kLocale)
        : _prefs.setString(_kLocale, value.languageCode);
    notifyListeners();
  }

  ThemeMode get themeMode => ThemeMode.values.firstWhere(
    (m) => m.name == _prefs.getString(_kTheme),
    orElse: () => ThemeMode.system,
  );

  set themeMode(ThemeMode value) {
    _prefs.setString(_kTheme, value.name);
    notifyListeners();
  }

  int get accentIndex =>
      (_prefs.getInt(_kAccent) ?? 0).clamp(0, kAccentColors.length - 1);

  Color get accent => kAccentColors[accentIndex];

  set accentIndex(int value) {
    _prefs.setInt(_kAccent, value);
    _prefs.setBool(_kSystemColors, false);
    notifyListeners();
  }

  static const _kSystemColors = 'systemColors';

  /// Android 12+'s Material You: the app takes its colour from the
  /// wallpaper, as native apps do (the accent is the fallback).
  bool get useSystemColors => _prefs.getBool(_kSystemColors) ?? false;
  set useSystemColors(bool v) {
    _prefs.setBool(_kSystemColors, v);
    notifyListeners();
  }

  /// The language was picked on first launch (existing installs that saw
  /// the intro already count as done).
  bool get languageChosen => _prefs.getBool(_kLanguageChosen) ?? introSeen;
  set languageChosen(bool v) => _setBool(_kLanguageChosen, v);

  /// The first-launch introduction was shown.
  bool get introSeen => _prefs.getBool(_kIntroSeen) ?? false;
  set introSeen(bool v) => _setBool(_kIntroSeen, v);

  /// Projects starred on the projects page.
  Set<String> get favoriteProjects =>
      (_prefs.getStringList(_kFavorites) ?? const []).toSet();

  void toggleFavorite(String id) {
    final s = favoriteProjects;
    if (!s.remove(id)) s.add(id);
    _prefs.setStringList(_kFavorites, s.toList());
    notifyListeners();
  }

  /// Projects page: grid (false) or list (true).
  bool get projectListView => _prefs.getBool(_kProjectView) ?? false;
  set projectListView(bool v) => _setBool(_kProjectView, v);

  /// My fonts: folders to open one by one (true) or one grouped list.
  bool get fontFolderView => _prefs.getBool('fontFolderView') ?? true;
  set fontFolderView(bool v) => _setBool('fontFolderView', v);

  /// Projects page sort order (index into the page's sort options).
  int get projectSort => _prefs.getInt(_kProjectSort) ?? 0;
  set projectSort(int v) {
    _prefs.setInt(_kProjectSort, v);
    notifyListeners();
  }

  bool get autosave => _prefs.getBool(_kAutosave) ?? true;
  set autosave(bool v) => _setBool(_kAutosave, v);

  bool get haptics => _prefs.getBool(_kHaptics) ?? true;
  set haptics(bool v) => _setBool(_kHaptics, v);

  /// Snap layers to the canvas centre and edges while dragging.
  bool get snapping => _prefs.getBool(_kSnap) ?? true;
  set snapping(bool v) => _setBool(_kSnap, v);

  /// What layers snap to while dragging (when [snapping] is on).
  bool get snapCanvas => _prefs.getBool(_kSnapCanvas) ?? true;
  set snapCanvas(bool v) => _setBool(_kSnapCanvas, v);

  bool get snapGuides => _prefs.getBool(_kSnapGuides) ?? true;
  set snapGuides(bool v) => _setBool(_kSnapGuides, v);

  /// Smart guides: other layers' edges and centres.
  bool get snapLayers => _prefs.getBool(_kSnapLayers) ?? true;
  set snapLayers(bool v) => _setBool(_kSnapLayers, v);

  /// Rotation snaps to 45° steps.
  bool get snapAngles => _prefs.getBool(_kSnapAngles) ?? true;
  set snapAngles(bool v) => _setBool(_kSnapAngles, v);

  bool get showRulers => _prefs.getBool(_kRulers) ?? false;
  set showRulers(bool v) => _setBool(_kRulers, v);

  /// Marks the selected layer's span and size on the rulers.
  bool get rulerLayer => _prefs.getBool(_kRulerLayer) ?? true;
  set rulerLayer(bool v) => _setBool(_kRulerLayer, v);

  /// The area around the canvas: its colour (null: the theme's), pattern
  /// (a [PasteboardPattern] name) and whether layers moved off the canvas
  /// stay visible there (never exported).
  Color? get pasteboardColor {
    final v = _prefs.getInt(_kPasteboardColor);
    return v == null ? null : Color(v);
  }

  set pasteboardColor(Color? c) {
    c == null
        ? _prefs.remove(_kPasteboardColor)
        : _prefs.setInt(_kPasteboardColor, c.toARGB32());
    notifyListeners();
  }

  String get pasteboardPattern =>
      _prefs.getString(_kPasteboardPattern) ?? 'plain';
  set pasteboardPattern(String v) {
    _prefs.setString(_kPasteboardPattern, v);
    notifyListeners();
  }

  bool get pasteboardLayers => _prefs.getBool(_kPasteboardLayers) ?? false;
  set pasteboardLayers(bool v) => _setBool(_kPasteboardLayers, v);

  /// 'png' or 'jpg'.
  String get exportFormat => _prefs.getString(_kExportFormat) ?? 'png';
  set exportFormat(String v) {
    _prefs.setString(_kExportFormat, v);
    notifyListeners();
  }

  /// JPEG quality 50..100.
  int get exportQuality =>
      (_prefs.getInt(_kExportQuality) ?? 92).clamp(50, 100);
  set exportQuality(int v) {
    _prefs.setInt(_kExportQuality, v);
    notifyListeners();
  }

  /// Custom Pixora folder (desktop only); null = default location.
  String? get storageRoot => _prefs.getString(_kStorageRoot);
  set storageRoot(String? v) {
    v == null
        ? _prefs.remove(_kStorageRoot)
        : _prefs.setString(_kStorageRoot, v);
    notifyListeners();
  }

  static const _kRulerUnit = 'rulerUnit';
  static const _kGuideColor = 'guideColor';

  /// Units shown on the rulers.
  MeasureUnit get rulerUnit => MeasureUnit.values.firstWhere(
    (u) => u.name == _prefs.getString(_kRulerUnit),
    orElse: () => MeasureUnit.px,
  );
  set rulerUnit(MeasureUnit v) {
    _prefs.setString(_kRulerUnit, v.name);
    notifyListeners();
  }

  /// Colour of ruler guides.
  Color get guideColor => Color(_prefs.getInt(_kGuideColor) ?? 0xFF00C2FF);
  set guideColor(Color v) {
    _prefs.setInt(_kGuideColor, v.toARGB32());
    notifyListeners();
  }

  // ------------------------------------------------------------ premium

  /// The activated gift code (checked again at every start).
  String? get premiumCode => _prefs.getString('premiumCode');
  set premiumCode(String? v) => v == null
      ? _prefs.remove('premiumCode')
      : _prefs.setString('premiumCode', v);

  /// A random id for phones without an Android ID (web, desktop).
  String? get installId => _prefs.getString('installId');
  set installId(String? v) => _prefs.setString('installId', v ?? '');

  /// The latest time the app has seen, so setting the clock back does
  /// not stretch a plan.
  int get premiumLastSeen => _prefs.getInt('premiumLastSeen') ?? 0;
  set premiumLastSeen(int v) => _prefs.setInt('premiumLastSeen', v);

  static const _kRecentFonts = 'recentFonts';
  static const _kFontIndex = 'fontIndex';

  /// Imported fonts' folder and import time, as JSON
  /// `{fileName: {"g": folder, "t": millis}}`.
  String get fontIndex => _prefs.getString(_kFontIndex) ?? '{}';
  set fontIndex(String v) => _prefs.setString(_kFontIndex, v);
  static const _kFavoriteFonts = 'favoriteFonts';

  /// Most recently used font families, newest first.
  List<String> get recentFonts => _prefs.getStringList(_kRecentFonts) ?? [];
  set recentFonts(List<String> v) {
    _prefs.setStringList(_kRecentFonts, v);
    notifyListeners();
  }

  List<String> get favoriteFonts => _prefs.getStringList(_kFavoriteFonts) ?? [];
  set favoriteFonts(List<String> v) {
    _prefs.setStringList(_kFavoriteFonts, v);
    notifyListeners();
  }

  void _setBool(String key, bool v) {
    _prefs.setBool(key, v);
    notifyListeners();
  }
}
