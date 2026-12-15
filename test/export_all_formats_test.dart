import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/document/model/document.dart';
import 'package:pixora/document/model/fill.dart';
import 'package:pixora/document/model/layer.dart';
import 'package:pixora/document/model/layer_transform.dart';
import 'package:pixora/editor/editor_controller.dart';
import 'package:pixora/features/editor/widgets/export_sheet.dart';

/// Every export format and option, for a project with a non-Latin name
/// (a Pashto title made the PDF export fail without a word). With OUT
/// set, the files are written there to check them with real decoders.
void main() {
  test('every format and option exports a valid file', () async {
    final doc = PixDocument(
      name: 'زما ډیزاین ۱',
      width: 300,
      height: 200,
      background: PixFill.color(const Color(0xFF2050C0)),
      layers: [
        ShapeLayer(
          LayerProps(
            id: 's',
            name: 's',
            transform: const LayerTransform(x: 150, y: 100),
          ),
          shape: ShapeKind.ellipse,
          width: 160,
          height: 120,
          fill: PixFill.color(const Color(0xFFFFC000)),
        ),
      ],
    );
    final editor = EditorController(document: doc);
    final out = Platform.environment['OUT'];
    final cases = <(String, String, Map<String, Object>)>[
      ('png', 'png', {}),
      ('jpg', 'jpg_q92', {'quality': 92}),
      ('jpg', 'jpg_q40', {'quality': 40}),
      ('webp', 'webp_lossless', {'lossless': true}),
      ('webp', 'webp_lossy', {'lossless': false, 'quality': 80}),
      ('pdf', 'pdf_rgb', {'cmyk': false}),
      ('pdf', 'pdf_cmyk', {'cmyk': true}),
      ('svg', 'svg', {}),
      ('tiff', 'tiff', {}),
      ('bmp', 'bmp', {}),
    ];
    for (final (format, name, opts) in cases) {
      for (final size in [(300, 200), (1200, 800)]) {
        final bytes = await encodeDocument(
          editor,
          doc,
          format: format,
          width: size.$1,
          height: size.$2,
          quality: (opts['quality'] as int?) ?? 92,
          lossless: (opts['lossless'] as bool?) ?? true,
          cmyk: (opts['cmyk'] as bool?) ?? false,
        );
        expect(bytes.length, greaterThan(100), reason: '$name ${size.$1}');
        final head = String.fromCharCodes(bytes.sublist(0, 4));
        final magic = switch (format) {
          'png' => '\x89PNG',
          'jpg' => '\xFF\xD8\xFF\xE0',
          'webp' => 'RIFF',
          'pdf' => '%PDF',
          'svg' => '<?xm',
          'bmp' => head.substring(0, 2) == 'BM' ? head : 'BM',
          _ => head,
        };
        if (format == 'jpg') {
          expect(bytes.sublist(0, 2), [0xFF, 0xD8], reason: name);
        } else if (format == 'svg') {
          expect(head == '<?xm' || head.startsWith('<svg'), isTrue);
        } else if (format == 'tiff') {
          expect(head == 'II*\x00' || head == 'MM\x00*', isTrue);
        } else {
          expect(head, magic, reason: name);
        }
        if (out != null) {
          File('$out/${name}_${size.$1}.$format')
              .writeAsBytesSync(Uint8List.fromList(bytes));
        }
      }
    }
  });
}
