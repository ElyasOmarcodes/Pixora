import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color, Offset;

import '../../core/psd/psd_bytes.dart';
import '../../core/psd/psd_descriptor.dart';
import '../effects/adjust.dart';
import '../effects/tone.dart';
import '../model/effect.dart';
import '../model/fill.dart';

/// Photoshop adjustment layers (Curves, Levels, Hue/Saturation, …) ⇄
/// Pixora adjustment effects, from and to their binary PSD blocks.
abstract final class PsdAdjust {
  /// Block keys this module reads and writes.
  static const keys = {
    'curv': 'curves',
    'levl': 'levels',
    'brit': 'brightnessContrast',
    'hue2': 'hueSaturation',
    'expA': 'exposure',
    'nvrt': 'invert',
    'post': 'posterize',
    'thrs': 'threshold',
    'grdm': 'gradientMap',
  };

  /// The adjustment in block [key] (null: not one Pixora has). [info]
  /// holds the layer's other blocks (Brightness/Contrast keeps its
  /// current settings in `CgEd`).
  static LayerEffect? read(String key, Map<String, Uint8List> info) {
    final data = info[key];
    if (data == null) return null;
    final r = PsdReader(data);
    Map<String, Object>? params;
    switch (key) {
      case 'curv':
        params = _curves(r);
      case 'levl':
        params = _levels(r);
      case 'brit':
        params = _brightness(r, info['CgEd']);
      case 'hue2':
        params = _hueSat(r);
      case 'expA':
        r.u16();
        params = {
          'exposure': _finite(r.f32()),
          'offset': _finite(r.f32()),
          'gamma': _finite(r.f32(), 1),
        };
      case 'nvrt':
        params = const {};
      case 'post':
        params = {'levels': r.u16().clamp(2, 255)};
      case 'thrs':
        params = {'level': r.u16().clamp(1, 255)};
      case 'grdm':
        params = _gradientMap(r);
    }
    if (params == null) return null;
    return LayerEffect(type: keys[key]!, params: params);
  }

  static double _finite(double v, [double fallback = 0]) =>
      v.isFinite ? v : fallback;

  // Curves: points are (output, input), 0..255; channel 0 is the
  // composite, 1..3 red, green, blue.
  static Map<String, Object>? _curves(PsdReader r) {
    final isMap = r.u8() != 0;
    final version = r.u16();
    final countMap = r.u32();
    final channels = <int, List<Offset>>{};
    List<Offset> readChannel() {
      if (isMap) {
        final m = r.take(256);
        // A free-drawn curve: sampled at 14 points.
        return [
          for (var i = 0; i < ToneCurves.maxPoints; i++)
            () {
              final x = (i * 255 / (ToneCurves.maxPoints - 1)).round();
              return Offset(x.toDouble(), m[x].toDouble());
            }(),
        ];
      }
      final n = r.u16();
      return [
        for (var i = 0; i < n; i++)
          () {
            final out = r.u16(), inp = r.u16();
            return Offset(inp.toDouble(), out.toDouble());
          }(),
      ];
    }

    if (version == 1) {
      for (var bit = 0; bit < 32; bit++) {
        if (countMap & (1 << bit) == 0) continue;
        channels[bit] = readChannel();
      }
      // Photoshop CS+ follows with the same curves by channel id.
      if (r.remaining >= 10 &&
          String.fromCharCodes(r.bytes, r.offset, r.offset + 4) == 'Crv ') {
        r.skip(4);
        r.u16();
        final count = r.u32();
        final extra = <int, List<Offset>>{};
        for (var i = 0; i < count && r.remaining >= 4; i++) {
          final id = r.u16();
          extra[id] = readChannel();
        }
        if (extra.isNotEmpty) {
          channels
            ..clear()
            ..addAll(extra);
        }
      }
    } else {
      for (var i = 0; i < countMap && r.remaining >= 2; i++) {
        channels[i] = readChannel();
      }
    }
    final curves = ToneCurves({
      for (final e in channels.entries)
        if (e.key <= 3 && e.value.length >= 2)
          ToneChannel.values[e.key]: e.value,
    });
    return {'curves': curves.encode()};
  }

  static Map<String, Object>? _levels(PsdReader r) {
    r.u16();
    final out = <String, Object>{};
    for (var c = 0; c < 4; c++) {
      final inBlack = r.u16(), inWhite = r.u16();
      final outBlack = r.u16(), outWhite = r.u16();
      final gamma = r.u16() / 100;
      final ch = ToneChannel.values[c];
      void put(String f, double v) {
        if (v != ToneLevels.defaultOf(f)) out[ToneLevels.param(ch, f)] = v;
      }

      put('inBlack', inBlack.clamp(0, 253).toDouble());
      put('inWhite', inWhite.clamp(2, 255).toDouble());
      put('outBlack', outBlack.clamp(0, 255).toDouble());
      put('outWhite', outWhite.clamp(0, 255).toDouble());
      put('gamma', gamma.clamp(0.1, 9.99));
    }
    return out;
  }

  static Map<String, Object>? _brightness(PsdReader r, Uint8List? cgEd) {
    final b = r.i16(), c = r.i16();
    if (cgEd != null) {
      try {
        final d = readVersionedDescriptor(PsdReader(cgEd));
        return {
          'brightness': (d.number('Brgh') ?? 0).clamp(-150, 150),
          'contrast': (d.number('Cntr') ?? 0).clamp(-50, 100),
          'legacy': (d.boolean('useLegacy') ?? false) ? 1 : 0,
        };
      } on Object {
        // Fall back to the legacy block.
      }
    }
    return {
      'brightness': b.clamp(-150, 150),
      'contrast': c.clamp(-50, 100),
      'legacy': 1,
    };
  }

  static Map<String, Object>? _hueSat(PsdReader r) {
    r.u16();
    final colorize = r.u8();
    r.u8();
    final ch = r.i16(), cs = r.i16(), cl = r.i16();
    final h = r.i16(), s = r.i16(), l = r.i16();
    final out = <String, Object>{
      'hue': h.clamp(-180, 180),
      'saturation': s.clamp(-100, 100),
      'lightness': l.clamp(-100, 100),
      'colorize': colorize != 0 ? 1 : 0,
      // Stored signed (−180…180).
      'colorHue': (ch % 360 + 360) % 360,
      'colorSaturation': cs.clamp(0, 100),
      'colorLightness': cl.clamp(-100, 100),
    };
    const names = ['reds', 'yellows', 'greens', 'cyans', 'blues', 'magentas'];
    for (var i = 0; i < 6 && r.remaining >= 14; i++) {
      final range = [for (var j = 0; j < 4; j++) r.i16()];
      final rh = r.i16(), rs = r.i16(), rl = r.i16();
      final k = names[i];
      if (rh == 0 && rs == 0 && rl == 0) continue;
      out['${k}Hue'] = rh.clamp(-180, 180);
      out['${k}Sat'] = rs.clamp(-100, 100);
      out['${k}Light'] = rl.clamp(-100, 100);
      for (var j = 0; j < 4; j++) {
        if (range[j] != HueSat.defaultRanges[i][j]) {
          out['${k}R$j'] = range[j];
        }
      }
    }
    return out;
  }

  static Map<String, Object>? _gradientMap(PsdReader r) {
    r.u16();
    final reversed = r.u8() != 0;
    r.u8(); // dither
    r.unicode(); // name
    final n = r.u16();
    final stops = <(double, Color)>[];
    for (var i = 0; i < n; i++) {
      final loc = r.i32();
      r.i32(); // midpoint
      final space = r.u16();
      final v = [for (var j = 0; j < 4; j++) r.u16()];
      r.skip(2);
      final Color c;
      switch (space) {
        case 0:
          c = Color.fromARGB(255, v[0] >> 8, v[1] >> 8, v[2] >> 8);
        case 8:
          final g = (v[0] / 10000 * 255).round().clamp(0, 255);
          c = Color.fromARGB(255, 255 - g, 255 - g, 255 - g);
        case 2:
          // CMYK (inverted 16-bit): naive conversion.
          double k(int x) => 1 - v[x] / 65535;
          final kk = k(3);
          int ch(int x) => (255 * (1 - k(x)) * (1 - kk)).round();
          c = Color.fromARGB(255, ch(0), ch(1), ch(2));
        default:
          c = Color.fromARGB(255, v[0] >> 8, v[1] >> 8, v[2] >> 8);
      }
      stops.add(((loc / 4096).clamp(0.0, 1.0), c));
    }
    if (stops.isEmpty) return null;
    stops.sort((a, b) => a.$1.compareTo(b.$1));
    var fill = PixFill.linear(
      [for (final s in stops) s.$2],
      stops: [for (final s in stops) s.$1],
      angle: 0,
    );
    if (stops.length == 1) {
      fill = PixFill.linear([stops[0].$2, stops[0].$2], angle: 0);
    }
    return {'fill': jsonEncode(fill.toJson()), 'reverse': reversed ? 1 : 0};
  }

  // -------------------------------------------------------------------

  /// The PSD blocks of adjustment [e] (empty when Photoshop has no such
  /// adjustment).
  static List<(String, Uint8List)> write(LayerEffect e) {
    final w = PsdWriter(1024);
    switch (e.type) {
      case 'curves':
        final c = ToneCurves.decode(e.string('curves'));
        final list = [
          for (var i = 0; i < 4; i++)
            if (i == 0 || !_straight(c.points[ToneChannel.values[i]]!)) i,
        ];
        void points(List<Offset> p) {
          w.u16(p.length);
          for (final o in p) {
            w
              ..u16(o.dy.round().clamp(0, 255))
              ..u16(o.dx.round().clamp(0, 255));
          }
        }

        w
          ..u8(0)
          ..u16(1)
          ..u32(list.fold(0, (m, i) => m | (1 << i)));
        for (final i in list) {
          points(c.points[ToneChannel.values[i]]!);
        }
        w
          ..sig('Crv ')
          ..u16(4)
          ..u32(list.length);
        for (final i in list) {
          w.u16(i);
          points(c.points[ToneChannel.values[i]]!);
        }
        return [('curv', w.toBytes())];
      case 'levels':
        w.u16(2);
        double n(String k, double d) => e.number(k, d);
        for (var c = 0; c < 29; c++) {
          if (c < 4) {
            final ch = ToneChannel.values[c];
            String p(String f) => ToneLevels.param(ch, f);
            w
              ..u16(n(p('inBlack'), 0).round())
              ..u16(n(p('inWhite'), 255).round())
              ..u16(n(p('outBlack'), 0).round())
              ..u16(n(p('outWhite'), 255).round())
              ..u16((n(p('gamma'), 1) * 100).round().clamp(10, 999));
          } else {
            w
              ..u16(0)
              ..u16(255)
              ..u16(0)
              ..u16(255)
              ..u16(100);
          }
        }
        return [('levl', w.toBytes())];
      case 'brightnessContrast':
        final b = e.number('brightness', 0).round();
        final c = e.number('contrast', 0).round();
        final legacy = e.number('legacy', 0) >= 1;
        w
          ..i16(legacy ? b : 0)
          ..i16(legacy ? c : 0)
          ..u16(127)
          ..u8(0)
          ..u8(0);
        final d = PsdDescriptor('null', {
          'Vrsn': PsdItem.long(1),
          'Brgh': PsdItem.long(b),
          'Cntr': PsdItem.long(c),
          'means': PsdItem.long(127),
          'Lab ': PsdItem.boolean(false),
          'useLegacy': PsdItem.boolean(legacy),
          'Auto': PsdItem.boolean(false),
        });
        final cg = PsdWriter(256);
        writeVersionedDescriptor(cg, d);
        return [('brit', w.toBytes()), ('CgEd', cg.toBytes())];
      case 'hueSaturation':
        final h = HueSat.of(e);
        w
          ..u16(2)
          ..u8(h.colorize ? 1 : 0)
          ..u8(0)
          ..i16(((h.colorHue.round() + 180) % 360) - 180)
          ..i16(h.colorSaturation.round())
          ..i16(h.colorLightness.round())
          ..i16(h.hue.round())
          ..i16(h.saturation.round())
          ..i16(h.lightness.round());
        const names = [
          'reds',
          'yellows',
          'greens',
          'cyans',
          'blues',
          'magentas',
        ];
        for (var i = 0; i < 6; i++) {
          final k = names[i];
          for (var j = 0; j < 4; j++) {
            w.i16(e.number('${k}R$j', HueSat.defaultRanges[i][j]).round());
          }
          w
            ..i16(e.number('${k}Hue', 0).round())
            ..i16(e.number('${k}Sat', 0).round())
            ..i16(e.number('${k}Light', 0).round());
        }
        return [('hue2', w.toBytes())];
      case 'exposure':
        w
          ..u16(1)
          ..f32(e.number('exposure', 0))
          ..f32(e.number('offset', 0))
          ..f32(e.number('gamma', 1));
        return [('expA', w.toBytes())];
      case 'invert':
        return [('nvrt', Uint8List(0))];
      case 'posterize':
        w
          ..u16(e.number('levels', 4).round().clamp(2, 255))
          ..u16(0);
        return [('post', w.toBytes())];
      case 'threshold':
        w
          ..u16(e.number('level', 128).round().clamp(1, 255))
          ..u16(0);
        return [('thrs', w.toBytes())];
      case 'gradientMap':
        final f = Adjust.gradientOf(e);
        final colors = f.colors;
        final stops =
            f.stops ??
            [
              for (var i = 0; i < colors.length; i++)
                colors.length == 1 ? 0.0 : i / (colors.length - 1),
            ];
        w
          ..u16(1)
          ..u8(e.number('reverse', 0) >= 1 ? 1 : 0)
          ..u8(0)
          ..unicode('Pixora')
          ..u16(colors.length);
        for (var i = 0; i < colors.length; i++) {
          final c = colors[i];
          int ch(double v) => (v * 255).round().clamp(0, 255) * 257;
          w
            ..i32((stops[i] * 4096).round())
            ..i32(50)
            ..u16(0)
            ..u16(ch(c.r))
            ..u16(ch(c.g))
            ..u16(ch(c.b))
            ..u16(0)
            ..zeros(2);
        }
        w
          ..u16(2)
          ..i32(0)
          ..i32(50)
          ..u16(100)
          ..i32(4096)
          ..i32(50)
          ..u16(100)
          // Expansion, smoothness, length, mode.
          ..u16(2)
          ..u16(4096)
          ..u16(32)
          ..u16(0)
          // Random seed, show transparency, vector colour, roughness.
          ..u32(0)
          ..u16(0)
          ..u16(0)
          ..u32(2048)
          // Colour model, min and max colour.
          ..u16(3)
          ..zeros(8);
        for (var i = 0; i < 4; i++) {
          w.u16(32768);
        }
        w.zeros(2);
        return [('grdm', w.toBytes())];
    }
    return const [];
  }

  static bool _straight(List<Offset> p) =>
      p.length == 2 &&
      p.first.dx <= 0.5 &&
      p.first.dy <= 0.5 &&
      p.last.dx >= 254.5 &&
      p.last.dy >= 254.5;

  /// Whether Photoshop has an adjustment for [type].
  static bool canWrite(String type) => keys.containsValue(type);
}
