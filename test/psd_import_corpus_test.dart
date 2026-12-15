import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pixora/core/psd/psd_reader.dart';
import 'package:pixora/document/assets/asset_store.dart';
import 'package:pixora/document/psd/psd_importer.dart';
import 'package:pixora/editor/editor_controller.dart';

/// Imports every file of a PSD corpus (`PSD_CORPUS=dir`) and compares the
/// rendered result with Photoshop's composite. Skipped without the env
/// variable; prints one line per file.
void main() {
  final dir = Platform.environment['PSD_CORPUS'];
  testWidgets('PSD import corpus', (t) async {
    if (dir == null) return;
    await t.runAsync(() async {
      final files = Directory(dir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => RegExp(r'\.ps[db]$').hasMatch(f.path))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      var ok = 0, bad = 0, failed = 0;
      final out = StringBuffer();
      for (final f in files) {
        final name = f.path.substring(dir.length + 1);
        try {
          final bytes = f.readAsBytesSync();
          final psd = readPsd(bytes);
          final r = importPsd(
            bytes,
            const PsdImportOptions(textMode: PsdTextMode.image),
          );
          final comp = psd.composite;
          if (comp == null || psd.width * psd.height > 4000000) {
            out.writeln('SKIP $name');
            continue;
          }
          final store = AssetStore()..addAll(r.assets);
          final e = EditorController(document: r.document, assets: store);
          for (final id in r.document.renderAssets) {
            await store.decode(id);
          }
          var image = await e.renderer.renderImage(r.document);
          image.dispose();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          image = await e.renderer.renderImage(r.document);
          final px = (await image.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          ))!.buffer.asUint8List();
          image.dispose();
          double diff(Uint8List ref) {
            var sum = 0.0;
            final n = px.length ~/ 4;
            if (ref.length != px.length) return 255;
            for (var i = 0; i < n; i++) {
              final aa = px[i * 4 + 3] / 255, ba = ref[i * 4 + 3] / 255;
              for (var c = 0; c < 3; c++) {
                sum += (px[i * 4 + c] * aa + 255 * (1 - aa) -
                        ref[i * 4 + c] * ba - 255 * (1 - ba))
                    .abs();
              }
            }
            return sum / (n * 3);
          }

          var d = diff(comp);
          // psd-tools' own compositing of the layers (files saved without a
          // real composite image).
          final refDir = Platform.environment['PSD_REF_PNG'];
          final refFile = File('$refDir/$name.png');
          if (refDir != null && refFile.existsSync()) {
            final ref = img.decodePng(refFile.readAsBytesSync());
            if (ref != null && ref.width == psd.width) {
              final rgba = ref.convert(numChannels: 4).getBytes(
                order: img.ChannelOrder.rgba,
              );
              d = math.min(d, diff(rgba));
            }
          }
          d < 4 ? ok++ : bad++;
          out.writeln(
            '${d < 4 ? 'OK  ' : 'DIFF'} ${d.toStringAsFixed(1).padLeft(5)} '
            '$name ${r.report.notes.map((n) => n.kind.name).toSet().join(',')}',
          );
          e.dispose();
          store.dispose();
        } on Object catch (e) {
          failed++;
          out.writeln('FAIL $name $e');
        }
      }
      out.writeln('ok $ok, diff $bad, failed $failed of ${files.length}');
      File(Platform.environment['PSD_REPORT'] ?? '/dev/stdout')
          .writeAsStringSync(out.toString());
    });
  }, timeout: const Timeout(Duration(minutes: 60)));
}
