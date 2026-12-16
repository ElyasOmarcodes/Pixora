import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/fonts/font_catalog.dart';
import 'package:pixora/core/fonts/font_names.dart';
import 'package:pixora/core/platform/platform_services.dart';
import 'package:pixora/core/settings/app_settings.dart';
import 'package:pixora/document/psd/psd_mapping.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlatform implements PlatformServices {
  _FakePlatform(this.picked);
  final List<PickedFile> picked;
  final saved = <String, Uint8List>{};
  @override
  Future<List<PickedFile>> pickFontFiles() async => picked;
  @override
  Future<void> saveUserFont(String fileName, Uint8List bytes) async =>
      saved[fileName] = bytes;
  @override
  Future<List<PickedFile>> loadUserFonts() async => [
    for (final e in saved.entries) PickedFile(e.key, e.value),
  ];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Uint8List _font(String f) => File('assets/fonts/$f').readAsBytesSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reads the names inside the file', () {
    final i = FontFaceInfo.read(_font('IBMPlexSansArabic-Bold.ttf'))!;
    expect(i.family, 'IBM Plex Sans Arabic');
    expect(i.style, 'Bold');
    expect(i.postScript, 'IBMPlexSansArabic-Bold');
    expect(i.weight, 700);
    expect(i.faceName, 'IBM Plex Sans Arabic Bold');
    final r = FontFaceInfo.read(_font('Lalezar-Regular.ttf'))!;
    expect(r.faceName, 'Lalezar');
    expect(FontFaceInfo.read(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('a font is known by its own names, not its file name', () async {
    FontRegistry.clear();
    SharedPreferences.setMockInitialValues({});
    final settings = await AppSettings.load();
    // File names that say nothing about the font inside.
    final platform = _FakePlatform([
      PickedFile('font_01.ttf', _font('IBMPlexSansArabic-Regular.ttf')),
      PickedFile('x-b.ttf', _font('IBMPlexSansArabic-Bold.ttf')),
    ]);
    final c = FontCatalog(platform, settings);
    final added = await c.import();
    expect(added, ['IBM Plex Sans Arabic', 'IBM Plex Sans Arabic Bold']);
    for (final n in [
      'IBMPlexSansArabic-Bold',
      'IBM Plex Sans Arabic Bold',
      'IBM Plex Sans Arabic',
      'ibm_plex_sans_arabic',
      'x-b', // the old file-derived name still works for old projects
      'font 01',
    ]) {
      expect(c.isAvailable(n), isTrue, reason: n);
    }
    // The family at a weight draws its real face.
    expect(
      FontRegistry.resolve('IBM Plex Sans Arabic', weight: 700),
      'IBM Plex Sans Arabic Bold',
    );
    expect(
      FontRegistry.resolve('IBM Plex Sans Arabic', weight: 400),
      'IBM Plex Sans Arabic',
    );
    expect(FontRegistry.resolve('x-b'), 'IBM Plex Sans Arabic Bold');
    expect(FontRegistry.resolve('Vazirmatn', weight: 700), 'Vazirmatn');

    // Restart: the same names come back from the saved files.
    final again = FontCatalog(platform, settings);
    await again.init();
    expect(again.userFonts.map((f) => f.family).toSet(), {
      'IBM Plex Sans Arabic',
      'IBM Plex Sans Arabic Bold',
    });
  });

  test('PSD fonts: PostScript names, faux bold for one-weight fonts', () {
    FontRegistry.clear();
    FontCatalog.registerBundled();
    var f = PsdMapping.psFont('Lalezar', 700, false);
    expect(f.name, 'Lalezar-Regular');
    expect(f.fauxBold, isTrue);
    f = PsdMapping.psFont('Vazirmatn', 700, false);
    expect((f.name, f.fauxBold), ('Vazirmatn-Bold', false));
    f = PsdMapping.psFont('Vazirmatn', 0, false);
    expect(f.name, 'Vazirmatn-Regular');
    f = PsdMapping.psFont('Cairo', 700, false);
    expect((f.name, f.fauxBold), ('Cairo-Bold', false));
    f = PsdMapping.psFont('Unknown Font', 700, true);
    expect(f.name, 'UnknownFont-BoldItalic');
  });

  test('PSD import finds fonts by PostScript name', () async {
    FontRegistry.clear();
    FontCatalog.registerBundled();
    FontRegistry.addFace(
      'B Nazanin Bold',
      const FontFaceInfo(
        family: 'B Nazanin',
        style: 'Bold',
        fullName: 'B Nazanin Bold',
        postScript: 'BNazanin-Bold',
        weight: 700,
      ),
      ['BNazanin_B'],
    );
    final snap = FontRegistry.snapshot();
    expect(snap[FontRegistry.key('BNazanin-Bold')], (
      'B Nazanin Bold',
      700,
      false,
    ));
    expect(snap[FontRegistry.key('BNazanin')]!.$1, 'B Nazanin');
    expect(snap[FontRegistry.key('Vazirmatn-Black')], (
      'Vazirmatn',
      900,
      false,
    ));
  });
}
