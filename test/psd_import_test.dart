import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/psd/psd_reader.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/blend.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/psd/psd_importer.dart';
import 'package:pixora/document/psd/psd_mapping.dart';
import 'package:pixora/editor/editor_controller.dart';

Uint8List _bytes(String name) =>
    File('test/fixtures/psd/$name').readAsBytesSync();

List<Layer> _flat(List<Layer> layers) => [
  for (final l in layers) ...[l, if (l is GroupLayer) ..._flat(l.children)],
];

Future<Uint8List> _render(PsdImportResult r) async {
  final store = AssetStore()..addAll(r.assets);
  final e = EditorController(document: r.document, assets: store);
  for (final id in r.document.renderAssets) {
    await store.decode(id);
  }
  // Warm caches (bevels, smart objects) then render for real.
  var image = await e.renderer.renderImage(r.document);
  image.dispose();
  await Future<void>.delayed(const Duration(milliseconds: 200));
  image = await e.renderer.renderImage(r.document);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// Mean absolute difference (0..255) between two RGBA buffers composited
/// on white.
double _diff(Uint8List a, Uint8List b) {
  var sum = 0.0;
  final n = a.length ~/ 4;
  for (var i = 0; i < n; i++) {
    final aa = a[i * 4 + 3] / 255, ba = b[i * 4 + 3] / 255;
    for (var c = 0; c < 3; c++) {
      // Rendered pixels are premultiplied? toByteData rawRgba is
      // straight alpha.
      final av = a[i * 4 + c] * aa + 255 * (1 - aa);
      final bv = b[i * 4 + c] * ba + 255 * (1 - ba);
      sum += (av - bv).abs();
    }
  }
  return sum / (n * 3);
}

void main() {
  group('font names', () {
    test('PostScript names split into family / weight / italic', () {
      var f = PsdMapping.parseFontName('Vazirmatn-Bold');
      expect((f.family, f.weight, f.italic), ('Vazirmatn', 700, false));
      f = PsdMapping.parseFontName('Montserrat-SemiBoldItalic');
      expect((f.family, f.weight, f.italic), ('Montserrat', 600, true));
      f = PsdMapping.parseFontName('TimesNewRomanPS-BoldMT');
      expect((f.family, f.weight), ('Times New Roman', 700));
      f = PsdMapping.parseFontName('ArialMT');
      expect((f.family, f.weight), ('Arial', 400));
      f = PsdMapping.parseFontName('MyriadPro-Regular');
      expect(f.family, 'Myriad Pro');
      expect(
        PsdMapping.matchFont('Noto Naskh Arabic', 'NotoNaskhArabic-Regular', [
          'Vazirmatn',
          'Noto Naskh Arabic',
        ]),
        'Noto Naskh Arabic',
      );
    });
  });

  test('basic.psd: groups, clipping, blend, mask, hidden, dpi', () {
    final r = importPsd(_bytes('basic.psd'));
    final d = r.document;
    expect(d.width, r.report.width);
    expect(d.dpi, 300);
    final names = d.layers.map((l) => l.props.name).toList();
    expect(names, ['Background', 'Red', 'گروپ', 'Hidden']);
    final red = d.layers[1];
    expect(red.props.blendMode, PixBlendMode.multiply);
    expect(red.props.opacity, closeTo(0.5, 0.01));
    final g = d.layers[2] as GroupLayer;
    expect(g.children.map((l) => l.props.name), ['Blue', 'Clip']);
    expect(g.children[1].props.clip, isTrue);
    expect(g.children[0].props.mask, hasLength(1));
    expect(d.layers[3].props.visible, isFalse);
    for (final l in _flat(d.layers)) {
      for (final id in [
        if (l is RasterLayer) l.assetId,
        ...l.props.maskAssets,
      ]) {
        expect(r.assets[id], isNotNull);
      }
    }
  });

  test('text.psd: editable text layers', () {
    final r = importPsd(
      _bytes('text.psd'),
      const PsdImportOptions(availableFonts: {'Vazirmatn', 'Lalezar'}),
    );
    final texts = _flat(r.document.layers).whereType<TextLayer>().toList();
    final title = texts.firstWhere((t) => t.text == 'Hello Pixora');
    expect(title.fontFamily, 'Vazirmatn');
    expect(title.fontWeight, 700);
    expect(title.fontSize, closeTo(40, 0.01));
    expect(title.letterSpacing, closeTo(2, 0.01)); // 50/1000 em
    expect(title.fill.primary.toARGB32() & 0xffffff, 0xcc0000);
    expect(title.align, PixTextAlign.center);
    final body = texts.firstWhere((t) => t.text.startsWith('سلام'));
    expect(body.boxWidth, closeTo(360, 0.5));
    // Right-aligned Pashto = the start of an RTL paragraph.
    expect(body.align, PixTextAlign.start);
    expect(body.spans, isNotEmpty);
    expect(r.report.missingFonts, isEmpty);
  });

  test('text as images keeps Photoshop pixels', () {
    final r = importPsd(
      _bytes('text.psd'),
      const PsdImportOptions(textMode: PsdTextMode.image),
    );
    expect(_flat(r.document.layers).whereType<TextLayer>(), isEmpty);
    expect(
      r.report.notes.where((n) => n.kind == PsdNoteKind.textAsImage),
      isNotEmpty,
    );
  });

  test('smart.psd: linked instances share content, nested PSB imports', () {
    final r = importPsd(_bytes('smart.psd'));
    final so = _flat(r.document.layers).whereType<SmartObjectLayer>().toList();
    expect(so, hasLength(3));
    final ids = so.map((s) => s.contentId).toSet();
    expect(ids, hasLength(2));
    final png = so.firstWhere((s) => s.content.layers.first is RasterLayer);
    expect(png.content.width, 80);
    expect(png.content.height, 60);
    final psb = so.firstWhere((s) => s.contentId != png.contentId);
    expect(psb.sourceAssetId, isNotNull);
    expect(psb.content.layers, isNotEmpty);
    expect(r.document.smartContents, hasLength(2));
    for (final id in r.document.referencedAssets) {
      expect(r.assets.containsKey(id), isTrue, reason: id);
    }
  });

  test('effects.psd maps layer styles', () {
    final r = importPsd(_bytes('effects.psd'));
    final types = {
      for (final l in _flat(r.document.layers))
        ...l.props.effects.map((e) => e.type),
    };
    final strokes = _flat(r.document.layers).where((l) => l.props.stroke != null);
    expect(types.isNotEmpty || strokes.isNotEmpty, isTrue);
  });

  group('looks like Photoshop', () {
    // The generated fixtures carry placeholder composites, so only files
    // saved by Photoshop are compared.
    final cases = <String, double>{
      'real/group.psd': 3,
      'real/mask.psd': 3,
      'real/placedLayer.psd': 6,
      'real/smart-object-v8.psd': 6,
      'real/16bit5x5.psd': 3,
    };
    for (final e in cases.entries) {
      testWidgets(e.key, (t) async {
        await t.runAsync(() async {
          final bytes = _bytes(e.key);
          final psd = readPsd(bytes);
          final comp = psd.composite;
          if (comp == null) return;
          final r = importPsd(
            bytes,
            const PsdImportOptions(textMode: PsdTextMode.image),
          );
          final px = await _render(r);
          final d = _diff(px, comp);
          // ignore: avoid_print
          print('${e.key}: diff ${d.toStringAsFixed(2)} ${r.report.notes}');
          expect(d, lessThan(e.value));
        });
      });
    }
  });

  test('documents with only a composite still open', () {
    final r = importPsd(_bytes('real/4x4_8bit_grayscale.psd'));
    expect(r.document.layers, isNotEmpty);
  });

  test('document round-trips through JSON', () {
    final r = importPsd(_bytes('smart.psd'));
    final back = PixDocument.fromJson(r.document.toJson());
    expect(back.layers.length, r.document.layers.length);
  });
}
