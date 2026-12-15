// Robustness sweep over a large corpus of real Photoshop files (the
// psd-tools test suite). Skipped unless PSD_CORPUS points at the folder and
// PSD_CORPUS_REF at a JSON produced by psd-tools with the same layout as
// test/fixtures/psd/expected.json.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/psd/psd_model.dart';
import 'package:pixora/core/psd/psd_reader.dart';

void main() {
  final root = Platform.environment['PSD_CORPUS'];
  final refPath = Platform.environment['PSD_CORPUS_REF'];
  test('corpus', () {
    final ref = (jsonDecode(File(refPath!).readAsStringSync()) as Map)
        .cast<String, Map<String, dynamic>>();
    final problems = <String>[];
    var ok = 0;
    for (final MapEntry(key: name, value: exp) in ref.entries) {
      if (exp.containsKey('error')) continue;
      final PsdFile psd;
      try {
        psd = readPsd(File('$root/$name').readAsBytesSync());
      } on Object catch (e) {
        problems.add('$name: THROWS $e');
        continue;
      }
      final issues = <String>[];
      if (psd.width != exp['w'] || psd.height != exp['h']) issues.add('size');
      final names = _bottomFirst(psd.layers).map((l) => l.name).toList();
      final expNames = [
        for (final l in (exp['layers'] as List).cast<Map<String, dynamic>>())
          l['name'],
      ];
      if (names.join('|') != expNames.join('|')) {
        issues.add('layers ${names.length} vs ${expNames.length}');
      }
      final comp = exp['compMean'] as List?;
      if (comp != null) {
        if (psd.composite == null) {
          issues.add('no composite ${psd.warnings}');
        } else {
          final m = _mean(psd.composite!);
          final tol = psd.depth == 32 ? 6 : 2;
          for (var c = 0; c < 4; c++) {
            if ((m[c] - (comp[c] as num)).abs() > tol) {
              issues.add(
                'comp[$c] ${m[c].toStringAsFixed(1)} vs $comp mode ${psd.colorMode} depth ${psd.depth}',
              );
              break;
            }
          }
        }
      }
      final layers = _bottomFirst(psd.layers);
      final expLayers = (exp['layers'] as List).cast<Map<String, dynamic>>();
      if (layers.length == expLayers.length) {
        for (var i = 0; i < layers.length; i++) {
          final mean = expLayers[i]['mean'] as List?;
          final px = layers[i].rgba;
          if (mean == null ||
              mean.length != 4 ||
              px == null ||
              psd.depth == 32) {
            continue;
          }
          final m = _mean(px);
          for (var c = 0; c < 4; c++) {
            if ((m[c] - (mean[c] as num)).abs() > 2) {
              issues.add(
                'layer "${layers[i].name}"[$c] ${m[c].toStringAsFixed(1)} vs $mean',
              );
              break;
            }
          }
        }
      }
      if (issues.isEmpty) {
        ok++;
      } else {
        problems.add('$name: ${issues.join('; ')}');
      }
    }
    // ignore: avoid_print
    print('ok $ok / ${ref.length}\n${problems.join('\n')}');
  }, skip: root == null || refPath == null);
}

List<PsdLayer> _bottomFirst(List<PsdLayer> list) => [
  for (final l in list.reversed) ...[l, ..._bottomFirst(l.children)],
];

List<double> _mean(Uint8List rgba) {
  final sums = List<double>.filled(4, 0);
  final n = rgba.length ~/ 4;
  for (var i = 0; i < rgba.length; i += 4) {
    for (var c = 0; c < 4; c++) {
      sums[c] += rgba[i + c];
    }
  }
  return [for (final s in sums) n == 0 ? 0 : s / n];
}
