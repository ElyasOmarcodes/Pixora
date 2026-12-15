import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/fonts/font_catalog.dart';
import 'package:pixora/core/platform/platform_services.dart';
import 'package:pixora/core/settings/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlatform implements PlatformServices {
  _FakePlatform(this.folder);
  final (String, List<PickedFile>) folder;
  final saved = <String, Uint8List>{};

  @override
  bool get canPickFontFolder => true;
  @override
  Future<(String, List<PickedFile>)?> pickFontFolder() async => folder;
  @override
  Future<void> saveUserFont(String fileName, Uint8List bytes) async =>
      saved[fileName] = bytes;
  @override
  Future<void> deleteUserFont(String fileName) async => saved.remove(fileName);
  @override
  Future<List<PickedFile>> loadUserFonts() async => [
    for (final e in saved.entries) PickedFile(e.key, e.value),
  ];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a picked folder keeps its name; sub-folders and renames', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await AppSettings.load();
    Uint8List font(String f) => File('assets/fonts/$f').readAsBytesSync();
    final platform = _FakePlatform((
      'Pashto Fonts',
      [
        PickedFile('Amiri-Regular.ttf', font('Amiri-Regular.ttf'), folder: ''),
        PickedFile(
          'Amiri-Bold.ttf',
          font('Amiri-Bold.ttf'),
          folder: 'Bold/Extra',
        ),
      ],
    ));
    final c = FontCatalog(platform, settings);
    final added = await c.importFolder();
    expect(added, hasLength(2));
    expect(c.groups.map((g) => g.name).toSet(), {
      'Pashto Fonts',
      'Pashto Fonts › Bold › Extra',
    });

    // Importing again adds nothing and keeps the folders.
    expect(await c.importFolder(), isEmpty);
    expect(c.groups, hasLength(2));

    c.renameGroup('Pashto Fonts › Bold › Extra', 'Pashto Fonts');
    expect(c.groups.single.name, 'Pashto Fonts');
    expect(c.groups.single.fonts, hasLength(2));

    // The names survive a restart.
    final again = FontCatalog(platform, settings);
    await again.init();
    expect(again.groups.single.name, 'Pashto Fonts');
  });
}
