import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/projects/pixora_format.dart';
import 'package:pixora/projects/project_fonts.dart';

void main() {
  final ttf = File('assets/fonts/Anton-Regular.ttf').readAsBytesSync();
  PixDocument doc(List<String> families) => PixDocument(
    name: 't',
    width: 100,
    height: 100,
    layers: [
      for (final f in families)
        TextLayer(
          LayerProps(name: f),
          text: 'Hi',
          fontFamily: f,
        ),
    ],
  );

  test('plain and locked fonts travel with the project', () {
    final d = doc(['Mine', 'Secret']);
    final bytes = PixoraFormat.encode(d, {
      ProjectFonts.key('Mine', locked: false): ttf,
      ProjectFonts.key('Secret', locked: true): ttf,
      // No text uses it: left out.
      ProjectFonts.key('Unused', locked: false): ttf,
    });
    final zip = ZipDecoder().decodeBytes(bytes);
    final files = [for (final f in zip) f.name];
    expect(files.where((n) => n.startsWith('fonts/')).length, 2);
    // No font file inside the zip: every font is sealed.
    for (final f in zip.where((f) => f.name.startsWith('fonts/'))) {
      expect(f.name.endsWith('.pxfont'), isTrue);
      final raw = Uint8List.fromList(f.readBytes()!);
      expect(ProjectFonts.isSealed(raw), isTrue);
      expect(raw.length, ttf.length + 16);
      // No trace of the font's tables in the clear.
      expect(String.fromCharCodes(raw).contains('glyf'), isFalse);
    }

    final (project, _) = PixoraFormat.decode(bytes);
    expect(project.assets[ProjectFonts.key('Mine', locked: false)], ttf);
    expect(project.assets[ProjectFonts.key('Secret', locked: true)], ttf);
    expect(project.assets.keys.any((k) => k.contains('Unused')), isFalse);
  });

  test('fonts used inside smart objects are embedded', () {
    final inner = doc(['Inner']);
    final d = PixDocument(
      name: 'o',
      width: 100,
      height: 100,
      layers: [
        SmartObjectLayer(
          LayerProps(name: 'so'),
          contentId: 'c1',
          content: inner,
        ),
      ],
    );
    expect(ProjectFonts.usedFamilies(d), contains('Inner'));
    final bytes = PixoraFormat.encode(d, {
      ProjectFonts.key('Inner', locked: true): ttf,
    });
    final (project, _) = PixoraFormat.decode(bytes);
    expect(project.assets[ProjectFonts.key('Inner', locked: true)], ttf);
  });

  test('sealed fonts round-trip and older files still open', () {
    final sealed = ProjectFonts.seal(ttf, 'F');
    expect(ProjectFonts.open(sealed, 'F'), ttf);
    expect(ProjectFonts.open(sealed, 'G'), isNot(ttf));
    // A 0.38 locked font (scrambled) inside a project still reads.
    final old = ProjectFonts.scramble(ttf, 'F');
    expect(ProjectFonts.isSealed(old), isFalse);
    expect(ProjectFonts.scramble(old, 'F'), ttf);
  });

  test('keys round-trip', () {
    final k = ProjectFonts.key('My Font', locked: true);
    expect(ProjectFonts.parse(k), ('My Font', true));
    expect(ProjectFonts.parse('as_123'), isNull);
  });
}
