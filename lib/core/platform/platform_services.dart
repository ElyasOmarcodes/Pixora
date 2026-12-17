import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../projects/project_store.dart';
import 'platform_info.dart';
import 'platform_services_stub.dart'
    if (dart.library.io) 'platform_services_io.dart'
    if (dart.library.js_interop) 'platform_services_web.dart';

/// A file chosen by the user or handed to the app by the OS.
class PickedFile {
  const PickedFile(this.name, this.bytes, {this.folder});
  final String name;
  final Uint8List bytes;

  /// The folder it was picked from, when the system tells (fonts are
  /// grouped by it).
  final String? folder;
}

/// The folder a picked file came from: the parent of a file path, or the
/// path inside an Android document URI ("primary:Fonts/Pashto/x.ttf").
String? pickedFolderOf(Uri uri) {
  List<String> parts;
  if (uri.scheme == 'file') {
    parts = uri.pathSegments;
  } else {
    if (uri.pathSegments.isEmpty) return null;
    final id = Uri.decodeComponent(uri.pathSegments.last);
    final colon = id.indexOf(':');
    final path = colon >= 0 ? id.substring(colon + 1) : id;
    if (!path.contains('/')) return null;
    parts = path.split('/');
  }
  parts = [
    for (final p in parts)
      if (p.isNotEmpty) p,
  ];
  if (parts.length < 2) return null;
  final folder = parts[parts.length - 2];
  // Picker caches say nothing about where the user found the file.
  if (folder == 'file_picker' || RegExp(r'^\d+$').hasMatch(folder)) {
    return null;
  }
  return folder;
}

enum SaveOutcome { saved, cancelled, failed }

enum ExportDestination { gallery, folder, download }

class ExportResult {
  const ExportResult(this.outcome, this.destination, {this.location});
  final SaveOutcome outcome;
  final ExportDestination destination;

  /// Human-readable place the file went (a folder path), if applicable.
  final String? location;
}

/// Where projects and exports live on this device.
class StorageInfo {
  const StorageInfo({
    required this.projectsPath,
    required this.exportDestination,
    this.exportsPath,
    this.canChangeFolder = false,
    this.isDefault = true,
  });

  final String projectsPath;
  final ExportDestination exportDestination;
  final String? exportsPath;

  /// Desktop users can move the Pixora folder anywhere.
  final bool canChangeFolder;
  final bool isDefault;
}

/// Everything that genuinely differs between platforms, behind one API.
///
/// The right implementation is selected at compile time with conditional
/// imports (`dart:io` platforms vs. the web) and, inside it, at runtime via
/// [PlatformInfo] (e.g. gallery album on phones vs. a folder on desktops).
/// Screens only ever talk to this interface.
abstract class PlatformServices {
  PlatformServices(this.info);

  factory PlatformServices.create() =>
      createPlatformServices(PlatformInfo.current());

  final PlatformInfo info;

  /// Opens the persistent project store. [customRoot] overrides the Pixora
  /// folder on desktops.
  Future<ProjectStore> openProjectStore({String? customRoot});

  /// Whether a permission for saving to the photo gallery still has to be
  /// asked (phones only: iOS always asks; Android only up to version 9 —
  /// newer versions save without any permission). Desktops and the web
  /// need none.
  Future<bool> needsGalleryAccess() async => false;

  /// Asks for the gallery permission; true when granted.
  Future<bool> requestGalleryAccess() async => true;

  /// Valid after [openProjectStore].
  StorageInfo get storage;

  /// Lets the user pick a picture. [keepPsd] returns Photoshop files
  /// as they are (to open their layers) instead of their flattened image.
  Future<PickedFile?> pickImage({bool keepPsd = false});

  /// Whether [b] is a Photoshop document (PSD / PSB).
  static bool isPsd(Uint8List b) =>
      b.length > 6 &&
      b[0] == 0x38 &&
      b[1] == 0x42 &&
      b[2] == 0x50 &&
      b[3] == 0x53 &&
      b[4] == 0 &&
      (b[5] == 1 || b[5] == 2);

  /// Lets the user pick a `.pixora` project file.
  Future<PickedFile?> pickProjectFile();

  /// Lets the user pick a Photoshop document (.psd / .psb), unconverted.
  Future<PickedFile?> pickPsdFile();

  /// Lets the user pick an SVG file (phones list every file: galleries
  /// don't show SVGs).
  Future<PickedFile?> pickSvgFile();

  /// Lets the user pick font files (.ttf / .otf).
  Future<List<PickedFile>> pickFontFiles();

  /// Whether [pickFontFolder] works here (Android, desktops).
  bool get canPickFontFolder => false;

  /// Lets the user pick a whole folder of fonts: its name and the .ttf /
  /// .otf files in it (sub-folders included, each file's [PickedFile.folder]
  /// is its path inside). Null when cancelled or unsupported.
  Future<(String, List<PickedFile>)?> pickFontFolder() async => null;

  /// Keeps an imported font so it is available next launch. The default
  /// (web) keeps fonts for the current session only.
  Future<void> saveUserFont(String fileName, Uint8List bytes) async {}

  /// Fonts saved with [saveUserFont].
  Future<List<PickedFile>> loadUserFonts() async => const [];

  Future<void> deleteUserFont(String fileName) async {}

  /// Lets the user pick a folder (desktop only; null elsewhere).
  Future<String?> pickFolder() async => null;

  /// Saves an exported image to the platform's natural place: the gallery
  /// (Pixora album) on phones, `Pixora/Exports` on desktops, a download on
  /// the web.
  Future<ExportResult> exportImage(
    Uint8List bytes,
    String fileName,
    String mimeType,
  );

  /// [image] encoded as 'webp' or 'jpg' by the platform's own codec
  /// (Android, browsers) — much faster and lighter on memory than encoding
  /// in Dart — or null when there is none.
  Future<Uint8List?> encodeNative(
    ui.Image image,
    String format, {
    int quality = 92,
    bool lossless = false,
  }) async => null;

  /// Select Subject with the system's on-device model (Android: Google
  /// ML Kit): a confidence byte per pixel of the [width] × [height] RGBA
  /// picture, or null where there is none (or it is still downloading).
  Future<Uint8List?> segmentSubject(
    Uint8List rgba,
    int width,
    int height,
  ) async => null;

  /// Lets the user choose where to save a file (save dialog / document
  /// picker / download).
  Future<SaveOutcome> saveFileAs(
    Uint8List bytes,
    String fileName,
    String mimeType,
  );

  /// Opens the system share sheet (or the closest equivalent).
  Future<void> share(Uint8List bytes, String fileName, String mimeType);

  /// Files the app was launched with (command line on desktop).
  Future<List<PickedFile>> launchFiles(List<String> args) async => const [];

  /// Whether a native share sheet is the natural way to hand off files.
  bool get prefersShare => info.isMobile;

  // ------------------------------------------------------------- open-with

  static const MethodChannel _openChannel = MethodChannel('pixora/open_file');
  final StreamController<PickedFile> _opened = StreamController.broadcast();
  final List<PickedFile> _pendingOpened = [];

  /// Files opened with Pixora from the OS ("Open with", double-click,
  /// share-to) while the app runs.
  Stream<PickedFile> get openedFiles => _opened.stream;

  /// Takes files that arrived before anyone listened (e.g. during launch).
  List<PickedFile> takePendingOpenedFiles() {
    final out = [..._pendingOpened];
    _pendingOpened.clear();
    return out;
  }

  /// Wires the native "open file" channel (Android, iOS, macOS) and reads
  /// command-line files (Windows, Linux).
  Future<void> initFileOpening(List<String> args) async {
    _pendingOpened.addAll(await launchFiles(args));
    if (!(info.isAndroid || info.isApple)) return;
    _openChannel.setMethodCallHandler((call) async {
      if (call.method == 'openFile') {
        final f = _decode(call.arguments);
        if (f != null) _deliver(f);
      }
    });
    try {
      final initial = await _openChannel.invokeMethod<List<Object?>>(
        'getInitialFiles',
      );
      for (final item in initial ?? const []) {
        final f = _decode(item);
        if (f != null) _pendingOpened.add(f);
      }
    } on MissingPluginException {
      // Older native shell without the channel.
    } catch (e) {
      debugPrint('Pixora: could not read launch files: $e');
    }
  }

  void _deliver(PickedFile f) {
    if (_opened.hasListener) {
      _opened.add(f);
    } else {
      _pendingOpened.add(f);
    }
  }

  static PickedFile? _decode(Object? v) {
    if (v is! Map) return null;
    final bytes = v['bytes'];
    final name = v['name'];
    if (bytes is! Uint8List) return null;
    return PickedFile(name is String ? name : 'project.pixora', bytes);
  }
}
