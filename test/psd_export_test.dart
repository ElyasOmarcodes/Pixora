import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/fonts/font_catalog.dart';
import 'package:pixora/core/fonts/font_names.dart';
import 'package:pixora/core/psd/psd_reader.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/model/blend.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/effect.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/psd/psd_exporter.dart';
import 'package:pixora/document/psd/psd_importer.dart';
import 'package:pixora/document/render/blend_shader.dart';
import 'package:pixora/document/render/document_renderer.dart';
import 'package:pixora/editor/editor_controller.dart';

Uint8List _bytes(String name) =>
    File('test/fixtures/psd/$name').readAsBytesSync();

List<Layer> _flat(List<Layer> layers) => [
  for (final l in layers) ...[l, if (l is GroupLayer) ..._flat(l.children)],
];

const _fonts = PsdImportOptions(availableFonts: {'Vazirmatn', 'Lalezar'});

Future<EditorController> _open(PsdImportResult r) async {
  final store = AssetStore()..addAll(r.assets);
  final e = EditorController(document: r.document, assets: store);
  for (final id in r.document.renderAssets) {
    await store.decode(id);
  }
  return e;
}

Future<Uint8List> _render(EditorController e) async {
  var image = await e.renderer.renderImage(e.document);
  image.dispose();
  await Future<void>.delayed(const Duration(milliseconds: 200));
  image = await e.renderer.renderImage(e.document);
  final data = await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  image.dispose();
  return data!.buffer.asUint8List();
}

double _diff(Uint8List a, Uint8List b) {
  var sum = 0.0;
  final n = a.length ~/ 4;
  for (var i = 0; i < n; i++) {
    final aa = a[i * 4 + 3] / 255, ba = b[i * 4 + 3] / 255;
    for (var c = 0; c < 3; c++) {
      final av = a[i * 4 + c] * aa + 255 * (1 - aa);
      final bv = b[i * 4 + c] * ba + 255 * (1 - ba);
      sum += (av - bv).abs();
    }
  }
  return sum / (n * 3);
}

/// Imports [name], exports it, imports the export; returns both.
Future<(EditorController, EditorController, PsdExporter, Uint8List)> _trip(
  String name, [
  PsdImportOptions options = _fonts,
]) async {
  final a = await _open(importPsd(_bytes(name), options));
  final exporter = PsdExporter(a.renderer);
  final bytes = await exporter.export(a.document);
  final b = await _open(importPsd(bytes, options));
  return (a, b, exporter, bytes);
}

void main() {
  test('basic.psd survives export: structure, blend, clip, mask', () async {
    final (a, b, _, bytes) = await _trip('basic.psd');
    final psd = readPsd(bytes);
    expect(psd.width, a.document.width.round());
    final d = b.document;
    expect(
      d.layers.map((l) => l.props.name),
      a.document.layers.map((l) => l.props.name),
    );
    final red = d.layers.firstWhere((l) => l.props.name == 'Red');
    expect(red.props.blendMode, PixBlendMode.multiply);
    expect(red.props.opacity, closeTo(0.5, 0.01));
    final g = d.layers.whereType<GroupLayer>().single;
    expect(g.children.map((l) => l.props.name), ['Blue', 'Clip']);
    expect(g.children[1].props.clip, isTrue);
    expect(g.children[0].props.mask, isNotEmpty);
    expect(d.layers.last.props.visible, isFalse);
    expect(_diff(await _render(a), await _render(b)), lessThan(1.5));
  });

  test('text stays editable after export', () async {
    final (a, b, exporter, _) = await _trip('text.psd');
    final before = _flat(a.document.layers).whereType<TextLayer>().toList();
    final after = _flat(b.document.layers).whereType<TextLayer>().toList();
    expect(after.map((t) => t.text), before.map((t) => t.text));
    for (var i = 0; i < before.length; i++) {
      final x = before[i], y = after[i];
      expect(y.fontFamily, x.fontFamily, reason: x.text);
      expect(y.fontWeight, x.fontWeight, reason: x.text);
      expect(y.fontSize, closeTo(x.fontSize, 0.05), reason: x.text);
      expect(y.letterSpacing, closeTo(x.letterSpacing, 0.05));
      expect(y.align, x.align, reason: x.text);
      expect(
        y.fill.primary.toARGB32(),
        x.fill.primary.toARGB32(),
        reason: x.text,
      );
      expect(y.props.transform.x, closeTo(x.props.transform.x, 1));
      expect(
        y.props.transform.rotation,
        closeTo(x.props.transform.rotation, 1e-3),
      );
    }
    expect(exporter.report.fonts, contains('Vazirmatn-Bold'));
    expect(_diff(await _render(a), await _render(b)), lessThan(2));
  });

  test('smart objects keep shared, editable contents', () async {
    final (a, b, _, bytes) = await _trip('smart.psd');
    final psd = readPsd(bytes);
    expect(psd.linkedFiles, hasLength(2));
    final so = _flat(b.document.layers).whereType<SmartObjectLayer>().toList();
    expect(so, hasLength(3));
    expect(so.map((s) => s.contentId).toSet(), hasLength(2));
    final orig = _flat(a.document.layers).whereType<SmartObjectLayer>();
    for (final (x, y) in [for (final (i, s) in orig.indexed) (s, so[i])]) {
      expect(y.content.width, x.content.width);
      expect(y.props.transform.x, closeTo(x.props.transform.x, 0.5));
      expect(y.props.transform.y, closeTo(x.props.transform.y, 0.5));
      expect(
        y.props.transform.rotation,
        closeTo(x.props.transform.rotation, 1e-3),
      );
    }
    expect(_diff(await _render(a), await _render(b)), lessThan(1.5));
  });

  test('layer styles are written as Photoshop styles', () async {
    final (a, b, exporter, _) = await _trip('effects.psd');
    Set<String> types(EditorController e) => {
      for (final l in _flat(e.document.layers))
        ...l.props.effects.map((x) => x.type),
    };
    expect(types(b), containsAll(types(a).where((t) => t != 'gradientFill')));
    expect(_diff(await _render(a), await _render(b)), lessThan(3));
    expect(exporter.report.textAsPixels, isEmpty);
  });

  test('real Photoshop files re-export with the same look', () async {
    for (final name in [
      'real/group.psd',
      'real/mask.psd',
      'real/placedLayer.psd',
      'real/smart-object-v8.psd',
    ]) {
      if (!File('test/fixtures/psd/$name').existsSync()) continue;
      final (a, b, _, _) = await _trip(name);
      expect(
        _diff(await _render(a), await _render(b)),
        lessThan(1.5),
        reason: name,
      );
    }
  });

  test('a Pixora document: rotated text, warped smart object, path', () async {
    final content = PixDocument(
      name: 'badge.png',
      width: 120,
      height: 80,
      layers: [
        ShapeLayer(
          LayerProps(
            name: 'disc',
            transform: const LayerTransform(x: 60, y: 40),
          ),
          shape: ShapeKind.ellipse,
          width: 110,
          height: 70,
          fill: PixFill.color(const ui.Color(0xFF2563EB)),
        ),
      ],
    );
    final doc = PixDocument(
      name: 'scratch',
      width: 400,
      height: 300,
      background: PixFill.color(const ui.Color(0xFFFFFFFF)),
      layers: [
        PathLayer(
          LayerProps(
            name: 'triangle',
            transform: const LayerTransform(x: 300, y: 200),
          ),
          contours: [
            PathContour(
              closed: true,
              nodes: const [
                PathNode(ui.Offset(0, -50)),
                PathNode(ui.Offset(50, 40)),
                PathNode(ui.Offset(-50, 40)),
              ],
            ),
          ],
          fill: PixFill.color(const ui.Color(0xFF16A34A)),
          strokeWidth: 0,
        ),
        SmartObjectLayer(
          LayerProps(
            name: 'badge',
            transform: const LayerTransform(
              x: 120,
              y: 110,
              rotation: 0.3,
              scaleX: 1.4,
              scaleY: 1.4,
            ),
          ),
          contentId: 'c1',
          content: content,
        ),
        SmartObjectLayer(
          LayerProps(
            name: 'badge warped',
            transform: const LayerTransform(x: 300, y: 80),
            effects: [
              LayerEffect(
                type: 'warp',
                params: const {'mode': 1, 'q1x': -0.2, 'q2y': 0.25},
              ),
            ],
          ),
          contentId: 'c1',
          content: content,
        ),
        TextLayer(
          LayerProps(
            name: 'title',
            transform: const LayerTransform(x: 200, y: 250, rotation: -0.1),
          ),
          text: 'Pixora PSD',
          fontFamily: 'Vazirmatn',
          fontSize: 36,
          fill: PixFill.color(const ui.Color(0xFFDC2626)),
        ),
        TextLayer(
          LayerProps(
            name: 'soft',
            transform: const LayerTransform(x: 100, y: 40),
            effects: [
              LayerEffect(type: 'gaussianBlur', params: const {'radius': 2}),
            ],
          ),
          text: 'blur',
          fontFamily: 'Vazirmatn',
          fontSize: 24,
        ),
      ],
    );
    final store = AssetStore();
    final a = EditorController(document: doc, assets: store);
    final exporter = PsdExporter(a.renderer);
    final bytes = await exporter.export(doc);
    final dump = Platform.environment['PSD_DUMP'];
    if (dump != null) File('$dump/scratch.psd').writeAsBytesSync(bytes);
    final psd = readPsd(bytes);
    expect(psd.linkedFiles, hasLength(1));
    expect(psd.linkedFiles.values.single.fileType, '8BPS');
    final r = importPsd(bytes, _fonts);
    final b = await _open(r);
    final names = b.document.layers.map((l) => l.props.name).toList();
    expect(names, [
      'Background',
      'triangle',
      'badge',
      'badge warped',
      'title',
      'soft',
    ]);
    final layers = b.document.layers;
    expect(layers[1], isA<PathLayer>());
    final so = layers[2] as SmartObjectLayer;
    expect(so.props.transform.rotation, closeTo(0.3, 1e-3));
    expect(so.props.transform.scaleX, closeTo(1.4, 1e-3));
    expect((layers[3] as SmartObjectLayer).contentId, so.contentId);
    expect(layers[3].props.effects.map((e) => e.type), contains('warp'));
    final title = layers[4] as TextLayer;
    expect(title.text, 'Pixora PSD');
    expect(title.props.transform.rotation, closeTo(-0.1, 1e-3));
    expect(title.props.transform.x, closeTo(200, 0.5));
    expect(title.props.transform.y, closeTo(250, 0.5));
    // Pixora-only effects are baked, the text itself stays editable.
    expect(layers[5], isA<TextLayer>());
    expect(exporter.report.bakedEffects, ['soft']);
    final before = await _render(a);
    expect(_diff(before, await _render(b)), lessThan(2));
  });

  test('fonts go out by real PostScript name, faux bold kept', () async {
    FontRegistry.clear();
    FontCatalog.registerBundled();
    TextLayer text(String family, int weight) => TextLayer(
      LayerProps(name: family, transform: const LayerTransform(x: 100, y: 50)),
      text: 'سلام',
      fontFamily: family,
      fontWeight: weight,
      fontSize: 30,
    );
    final doc = PixDocument(
      name: 'fonts',
      width: 200,
      height: 100,
      layers: [text('Lalezar', 700), text('Vazirmatn', 700), text('Amiri', 0)],
    );
    final a = EditorController(document: doc, assets: AssetStore());
    final bytes = await PsdExporter(a.renderer).export(doc);
    final byName = {
      for (final l in readPsd(bytes).allLayers)
        if (l.text != null) l.name: l.text!.styles.first,
    };
    final runs = [
      for (final n in ['Lalezar', 'Vazirmatn', 'Amiri']) byName[n]!,
    ];
    expect(runs.map((r) => r.font), [
      'Lalezar-Regular',
      'Vazirmatn-Bold',
      'Amiri-Regular',
    ]);
    expect(runs.map((r) => r.fauxBold), [true, false, false]);
    final back = importPsd(
      bytes,
      PsdImportOptions(fontNames: FontRegistry.snapshot()),
    );
    expect(back.report.missingFonts, isEmpty);
    final texts = back.document.allLayers.whereType<TextLayer>().toList()
      ..sort((a, b) => a.props.name.compareTo(b.props.name));
    expect(texts.map((t) => (t.fontFamily, t.fontWeight)), [
      ('Amiri', 400),
      ('Lalezar', 700),
      ('Vazirmatn', 700),
    ]);
  });

  test('look cache: Photoshop pixels until edited, raw text kept', () async {
    // No fonts installed: every text keeps Photoshop's letters.
    const missing = PsdImportOptions(availableFonts: {});
    final src = _bytes('text.psd');
    final r = importPsd(src, missing);
    final texts = _flat(r.document.layers).whereType<TextLayer>().toList();
    expect(texts, isNotEmpty);
    for (final t in texts) {
      expect(t.props.look, isNotNull, reason: t.props.name);
      expect(liveLook(t), isNotNull);
    }
    // Looks exactly like the "as images" import.
    final a = await _open(r);
    final img = await _open(
      importPsd(src, const PsdImportOptions(textMode: PsdTextMode.image)),
    );
    expect(_diff(await _render(a), await _render(img)), lessThan(0.5));

    // Moving keeps the look; new words drop it.
    final t = texts.first;
    final moved = t.withProps(
      t.props.copyWith(
        transform: t.props.transform.copyWith(x: t.props.transform.x + 5),
      ),
    );
    expect(liveLook(moved), isNotNull);
    expect(liveLook(t.copyWith(text: 'new words')), isNull);

    // Saved and reopened as a project: still valid.
    final back = TextLayer.fromJson(
      LayerProps.fromJson(t.toJson()),
      t.toJson(),
    );
    expect(back.props.look, t.props.look);
    expect(liveLook(back), isNotNull);

    // Exported untouched: Photoshop's own text block goes back as it was.
    final bytes = await PsdExporter(a.renderer).export(a.document);
    final inSrc = {
      for (final l in readPsd(src).allLayers)
        if (l.info['TySh'] != null) l.name: l.info['TySh']!,
    };
    final inOut = {
      for (final l in readPsd(bytes).allLayers)
        if (l.info['TySh'] != null) l.name: l.info['TySh']!,
    };
    for (final e in inSrc.entries) {
      expect(inOut[e.key], e.value, reason: e.key);
    }
  });

  test('gradient overlay in a blend mode: like Photoshop, and back', () async {
    const name = 'real/grad-overlay-multiply.psd';
    final psd = readPsd(_bytes(name));
    final (a, b, _, bytes) = await _trip(name);
    final base = _flat(a.document.layers)
        .firstWhere((l) => l.props.name == 'base');
    final fx = base.props.effects.single;
    expect(fx.type, 'colorFill');
    expect(DocumentRenderer.colorFillBlend(fx), PixBlendMode.multiply);
    expect(DocumentRenderer.colorFillOverlay(fx)?.isGradient, isTrue);
    // Matches the composite Photoshop saved.
    final comp = psd.composite!;
    final mine = await _render(a);
    expect(_diff(mine, comp), lessThan(1.5));
    // Exported as a real Gradient Overlay, in its mode.
    final back = _flat(b.document.layers)
        .firstWhere((l) => l.props.name == 'base');
    final fx2 = back.props.effects.single;
    expect(DocumentRenderer.colorFillBlend(fx2), PixBlendMode.multiply);
    expect(DocumentRenderer.colorFillOverlay(fx2)?.isGradient, isTrue);
    expect(readPsd(bytes).layers.length, psd.layers.length);
    expect(_diff(await _render(b), comp), lessThan(1.5));
  });

  test('pattern fill layers use the pattern saved in the file', () async {
    const name = 'real/pattern-fill.psd';
    final psd = readPsd(_bytes(name));
    expect(psd.patterns, isNotEmpty);
    final r = importPsd(_bytes(name), _fonts);
    final fills = _flat(r.document.layers).whereType<ShapeLayer>().toList();
    expect(fills.single.fill.isPattern, isTrue);
    final e = await _open(r);
    expect(_diff(await _render(e), psd.composite!), lessThan(1));
  });

  test('adjustment layers open, look like Photoshop and save back', () async {
    await BlendShader.load();
    for (final (name, types) in [
      ('real/adjust-curves.psd', {'curves'}),
      ('real/adjust-huesat.psd', {'hueSaturation'}),
      ('real/adjust-nested.psd', {'curves', 'exposure'}),
    ]) {
      final psd = readPsd(_bytes(name));
      final (a, b, _, bytes) = await _trip(name);
      final adj = _flat(a.document.layers).whereType<AdjustmentLayer>();
      expect({for (final x in adj) x.adjustment}, types, reason: name);
      final comp = psd.composite!;
      expect(_diff(await _render(a), comp), lessThan(1.5), reason: name);
      // Written back as Photoshop adjustment layers, same settings.
      final back = _flat(b.document.layers).whereType<AdjustmentLayer>();
      expect(
        [for (final x in back) x.props.effects.single.params],
        [for (final x in adj) x.props.effects.single.params],
        reason: name,
      );
      expect(readPsd(bytes).layers.length, psd.layers.length, reason: name);
      expect(_diff(await _render(b), comp), lessThan(1.5), reason: name);
    }
  });
}
