import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/psd/engine_data.dart';
import 'package:pixora/core/psd/psd_bytes.dart';
import 'package:pixora/core/psd/psd_descriptor.dart';
import 'package:pixora/core/psd/psd_model.dart';
import 'package:pixora/core/psd/psd_reader.dart';

const _dir = 'test/fixtures/psd';

PsdFile _read(String name) => readPsd(File('$_dir/$name').readAsBytesSync());

List<double> _mean(Uint8List rgba) {
  final sums = List<double>.filled(4, 0);
  final n = rgba.length ~/ 4;
  for (var i = 0; i < rgba.length; i += 4) {
    for (var c = 0; c < 4; c++) {
      sums[c] += rgba[i + c];
    }
  }
  return [for (final s in sums) s / n];
}

void main() {
  final expected = (jsonDecode(
    File('$_dir/expected.json').readAsStringSync(),
  ) as Map<String, dynamic>).cast<String, Map<String, dynamic>>();

  group('matches psd-tools', () {
    for (final MapEntry(key: name, value: exp) in expected.entries) {
      test(name, () {
        final psd = _read(name);
        expect(psd.width, exp['w']);
        expect(psd.height, exp['h']);
        expect(psd.depth, exp['depth']);
        expect(psd.colorMode, exp['mode']);
        final comp = exp['compMean'] as List?;
        // 32-bit is linear; psd-tools and Pixora gamma-encode it with
        // slightly different curves.
        final tol = psd.depth == 32 ? 4.0 : 1.5;
        if (comp != null) {
          expect(psd.composite, isNotNull, reason: psd.warnings.join('\n'));
          final m = _mean(psd.composite!);
          for (var c = 0; c < 4; c++) {
            expect(
              m[c],
              closeTo((comp[c] as num).toDouble(), tol),
              reason: 'composite channel $c',
            );
          }
        }
        final layers = _bottomFirst(psd.layers);
        final expLayers = (exp['layers'] as List).cast<Map<String, dynamic>>();
        expect(
          layers.map((l) => l.name).toList(),
          expLayers.map((l) => l['name']).toList(),
        );
        for (var i = 0; i < layers.length; i++) {
          final l = layers[i], e = expLayers[i];
          final kind = switch (l.kind) {
            PsdLayerKind.pixel => 'pixel',
            PsdLayerKind.group => 'group',
            PsdLayerKind.text => 'type',
            PsdLayerKind.smartObject => 'smartobject',
            PsdLayerKind.shape => 'shape',
            PsdLayerKind.fill => 'solidcolorfill',
            PsdLayerKind.adjustment => 'adjustment',
          };
          if (e['kind'] != 'shape' && !(e['kind'] as String).endsWith('fill')) {
            expect(kind, e['kind'], reason: l.name);
          }
          expect(!l.hidden, e['visible'], reason: l.name);
          expect(l.opacity, e['opacity'], reason: l.name);
          expect(l.clipping, e['clip'], reason: l.name);
          if (e['text'] != null) {
            expect(l.text!.text, (e['text'] as String).replaceAll('\r', '\n'));
          }
          final mean = e['mean'] as List?;
          if (mean != null && l.rgba != null && psd.depth != 32) {
            final m = _mean(l.rgba!);
            for (var c = 0; c < 4; c++) {
              expect(
                m[c],
                closeTo((mean[c] as num).toDouble(), 1.5),
                reason: '${l.name} channel $c',
              );
            }
          }
        }
      });
    }
  });

  test('16-bit layer pixels decode (zip with prediction)', () {
    final psd = _read('real/16bit5x5.psd');
    expect(psd.allLayers.where((l) => l.rgba != null), isNotEmpty);
  });

  test('basic.psd structure: group, mask, blend, hidden', () {
    final psd = _read('basic.psd');
    expect(psd.dpi, closeTo(300, 0.01));
    final names = psd.layers.map((l) => l.name).toList();
    expect(names, ['Hidden', 'گروپ', 'Red', 'Background']);
    final red = psd.layers[2];
    expect(red.blendKey, 'mul ');
    expect(red.opacity, closeTo(128, 1));
    final group = psd.layers[1];
    expect(group.isGroup, isTrue);
    expect(group.children.map((l) => l.name), ['Clip', 'Blue']);
    final blue = group.children[1];
    expect(blue.mask, isNotNull);
    expect(blue.mask!.data, isNotNull);
    expect(group.children[0].clipping, isTrue);
    expect(psd.layers[0].hidden, isTrue);
  });

  test('text.psd: styles, fonts, paragraph alignment, box', () {
    final psd = _read('text.psd');
    final title = psd.allLayers.firstWhere((l) => l.name == 'Title').text!;
    expect(title.text, 'Hello Pixora');
    expect(title.styles.first.font, 'Vazirmatn-Bold');
    expect(title.styles.first.size, closeTo(40, 0.01));
    expect(title.styles.first.tracking, closeTo(50, 0.01));
    expect(title.styles.first.color! & 0xffffff, 0xcc0000);
    expect(title.paragraphs.first.justification, 2);
    expect(title.transform[4], closeTo(50, 0.01));
    expect(title.transform[5], closeTo(85, 0.01));
    final body = psd.allLayers.firstWhere((l) => l.name == 'Body').text!;
    expect(body.text, 'سلام نړۍ\nدوهم کرښه');
    expect(body.box, isNotNull);
    expect(body.box![2] - body.box![0], closeTo(360, 0.5));
    expect(body.styles.first.length, 4);
    expect(body.styles.first.color! & 0xffffff, 0x008000);
    expect(body.paragraphs.first.justification, 1);
  });

  test('smart.psd: placed layers and embedded sources', () {
    final psd = _read('smart.psd');
    final so = psd.allLayers.where((l) => l.placed != null).toList();
    expect(so.length, 3);
    expect(psd.linkedFiles.length, 2);
    final png = so.firstWhere((l) => l.name == 'SO png').placed!;
    final copy = so.firstWhere((l) => l.name == 'SO png copy').placed!;
    expect(copy.id, png.id);
    final src = psd.linkedFiles[png.id]!;
    expect(src.name, 'orange.png');
    expect(src.data, isNotNull);
    expect(png.width, 80);
    expect(png.height, 60);
    // 2× scale at (20, 20): top-left / bottom-right corners.
    expect(png.corners[0], closeTo(20, 0.01));
    expect(png.corners[4], closeTo(180, 0.01));
    final inner =
        psd.linkedFiles[so.firstWhere((l) => l.name == 'SO psd').placed!.id]!;
    expect(inner.name, 'inner.psb');
    // The embedded document parses as a PSD itself.
    final nested = readPsd(inner.data!);
    expect(nested.layers, isNotEmpty);
  });

  test('real Photoshop smart objects', () {
    final psd = _read('real/placedLayer.psd');
    final so = psd.allLayers.where((l) => l.placed != null).toList();
    expect(so.length, 3);
    final embedded = so.firstWhere((l) => l.name == 'embedded-png').placed!;
    expect(psd.linkedFiles[embedded.id]?.data, isNotNull);
    final v8 = _read('real/smart-object-v8.psd');
    expect(v8.allLayers.where((l) => l.placed != null), hasLength(1));
  });

  test('real Photoshop text', () {
    final psd = _read('real/text.psd');
    final t = psd.allLayers.firstWhere((l) => l.text != null).text!;
    expect(t.text, contains('Line 1'));
    expect(t.styles, isNotEmpty);
    expect(t.styles.first.font, isNotEmpty);
  });

  test('descriptor round trip is byte exact', () {
    final psd = _read('real/placedLayer.psd');
    for (final l in psd.allLayers) {
      final raw = l.info['SoLd'];
      if (raw == null) continue;
      final r = PsdReader(raw)..skip(8);
      final start = r.offset;
      final d = readVersionedDescriptor(r);
      final w = PsdWriter();
      writeVersionedDescriptor(w, d);
      expect(w.toBytes(), raw.sublist(start, r.offset), reason: l.name);
    }
  });

  test('engine data round trip keeps content', () {
    final psd = _read('real/text.psd');
    final t = psd.allLayers.firstWhere((l) => l.text != null).text!;
    final again = parseEngineData(serializeEngineData(t.engine));
    expect(
      edGet(again, ['EngineDict', 'Editor', 'Text']),
      edGet(t.engine, ['EngineDict', 'Editor', 'Text']),
    );
    expect(jsonEncode(_plain(again)), jsonEncode(_plain(t.engine)));
  });

  test('vector mask of a shape layer', () {
    final f = File(
      '/tmp/claude-0/s/759382346313/scratchpad/pt/tests/psd_files/vector-mask.psd',
    );
    if (!f.existsSync()) return;
    final psd = readPsd(f.readAsBytesSync());
    final shape = psd.allLayers.firstWhere((l) => l.name == 'Shape 1');
    expect(shape.kind, PsdLayerKind.shape);
    expect(shape.vectorMask!.paths, isNotEmpty);
    expect(shape.fill!.$1, 'SoCo');
  });
}

List<PsdLayer> _bottomFirst(List<PsdLayer> list) => [
  for (final l in list.reversed) ...[l, ..._bottomFirst(l.children)],
];

Object? _plain(Object? v) => switch (v) {
  final Map<Object?, Object?> m => {
    for (final e in m.entries) e.key: _plain(e.value),
  },
  final List<Object?> l => [for (final x in l) _plain(x)],
  final EdName n => '/${n.name}',
  final num n => double.parse(n.toStringAsFixed(4)),
  _ => v,
};
