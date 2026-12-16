import 'dart:math' as math;
import 'dart:ui';

import '../../core/fonts/font_names.dart';
import '../../core/psd/psd_descriptor.dart';
import '../../core/psd/psd_reader.dart' show CmykToRgb, naiveCmykToRgb;
import '../model/blend.dart';
import '../model/fill.dart';

/// Photoshop ⇄ Pixora vocabulary shared by the PSD importer and writer:
/// blend modes, colours, gradients and font names.
abstract final class PsdMapping {
  /// Layer-record blend keys (4 chars, space padded).
  static const Map<String, PixBlendMode> blendKeys = {
    'norm': PixBlendMode.normal,
    'pass': PixBlendMode.normal,
    'diss': PixBlendMode.dissolve,
    'dark': PixBlendMode.darken,
    'mul ': PixBlendMode.multiply,
    'idiv': PixBlendMode.colorBurn,
    'lbrn': PixBlendMode.linearBurn,
    'dkCl': PixBlendMode.darkerColor,
    'lite': PixBlendMode.lighten,
    'scrn': PixBlendMode.screen,
    'div ': PixBlendMode.colorDodge,
    'lddg': PixBlendMode.linearDodge,
    'lgCl': PixBlendMode.lighterColor,
    'over': PixBlendMode.overlay,
    'sLit': PixBlendMode.softLight,
    'hLit': PixBlendMode.hardLight,
    'vLit': PixBlendMode.vividLight,
    'lLit': PixBlendMode.linearLight,
    'pLit': PixBlendMode.pinLight,
    'hMix': PixBlendMode.hardMix,
    'diff': PixBlendMode.difference,
    'smud': PixBlendMode.exclusion,
    'fsub': PixBlendMode.subtract,
    'fdiv': PixBlendMode.divide,
    'hue ': PixBlendMode.hue,
    'sat ': PixBlendMode.saturation,
    'colr': PixBlendMode.color,
    'lum ': PixBlendMode.luminosity,
  };

  /// Descriptor `BlnM` enum values (layer styles).
  static const Map<String, PixBlendMode> blendEnums = {
    'Nrml': PixBlendMode.normal,
    'Dslv': PixBlendMode.dissolve,
    'Drkn': PixBlendMode.darken,
    'Mltp': PixBlendMode.multiply,
    'CBrn': PixBlendMode.colorBurn,
    'linearBurn': PixBlendMode.linearBurn,
    'darkerColor': PixBlendMode.darkerColor,
    'Lghn': PixBlendMode.lighten,
    'Scrn': PixBlendMode.screen,
    'CDdg': PixBlendMode.colorDodge,
    'linearDodge': PixBlendMode.linearDodge,
    'lighterColor': PixBlendMode.lighterColor,
    'Ovrl': PixBlendMode.overlay,
    'SftL': PixBlendMode.softLight,
    'HrdL': PixBlendMode.hardLight,
    'vividLight': PixBlendMode.vividLight,
    'linearLight': PixBlendMode.linearLight,
    'pinLight': PixBlendMode.pinLight,
    'hardMix': PixBlendMode.hardMix,
    'Dfrn': PixBlendMode.difference,
    'Xclu': PixBlendMode.exclusion,
    'blendSubtraction': PixBlendMode.subtract,
    'blendDivide': PixBlendMode.divide,
    'H   ': PixBlendMode.hue,
    'Strt': PixBlendMode.saturation,
    'Clr ': PixBlendMode.color,
    'Lmns': PixBlendMode.luminosity,
  };

  static PixBlendMode blendOfKey(String key) =>
      blendKeys[key] ?? PixBlendMode.normal;

  static String keyOfBlend(PixBlendMode m) => blendKeys.entries
      .firstWhere(
        (e) => e.value == m && e.key != 'pass',
        orElse: () => const MapEntry('norm', PixBlendMode.normal),
      )
      .key;

  static PixBlendMode blendOfEnum(String? v) =>
      blendEnums[v] ?? _blendLongNames[v] ?? PixBlendMode.normal;

  /// Some files (newer Photoshop, scripts) spell `BlnM` values out in full.
  static final Map<String, PixBlendMode> _blendLongNames = {
    for (final m in PixBlendMode.values) m.name: m,
    'subtract': PixBlendMode.subtract,
    'divide': PixBlendMode.divide,
    'blendSubtraction': PixBlendMode.subtract,
    'blendDivide': PixBlendMode.divide,
  };

  static String enumOfBlend(PixBlendMode m) => blendEnums.entries
      .firstWhere(
        (e) => e.value == m,
        orElse: () => const MapEntry('Nrml', PixBlendMode.normal),
      )
      .key;

  /// Layer-style blend params only index the first 17 modes; the newer
  /// ones fall back to the closest of those.
  static int styleBlendIndex(PixBlendMode m) {
    if (m.index <= 16) return m.index;
    return switch (m) {
      PixBlendMode.dissolve => PixBlendMode.normal.index,
      PixBlendMode.linearBurn => PixBlendMode.colorBurn.index,
      PixBlendMode.darkerColor => PixBlendMode.darken.index,
      PixBlendMode.lighterColor => PixBlendMode.lighten.index,
      PixBlendMode.subtract ||
      PixBlendMode.divide => PixBlendMode.difference.index,
      _ => PixBlendMode.hardLight.index,
    };
  }

  // ---------------------------------------------------------------------
  // Colours

  /// A descriptor colour (`RGBC`, `HSBC`, `CMYC`, `Grsc`, `LbCl`).
  static Color? color(PsdDescriptor? c, {CmykToRgb? cmyk, double alpha = 1}) {
    if (c == null) return null;
    int b(double v) => v.round().clamp(0, 255);
    final a = (alpha * 255).round().clamp(0, 255);
    double n(String k) => c.number(k) ?? 0;
    switch (c.classId) {
      case 'RGBC':
        if (c.has('redFloat')) {
          return Color.fromARGB(
            a,
            b(n('redFloat') * 255),
            b(n('greenFloat') * 255),
            b(n('blueFloat') * 255),
          );
        }
        return Color.fromARGB(a, b(n('Rd  ')), b(n('Grn ')), b(n('Bl  ')));
      case 'HSBC':
        final hh = (n('H   ') % 360 + 360) % 360 / 60;
        final ss = (n('Strt') / 100).clamp(0.0, 1.0);
        final vv = (n('Brgh') / 100).clamp(0.0, 1.0);
        final ch = vv * ss, x = ch * (1 - (hh % 2 - 1).abs()), m0 = vv - ch;
        final (r1, g1, b1) = switch (hh.floor()) {
          0 => (ch, x, 0.0),
          1 => (x, ch, 0.0),
          2 => (0.0, ch, x),
          3 => (0.0, x, ch),
          4 => (x, 0.0, ch),
          _ => (ch, 0.0, x),
        };
        return Color.fromARGB(
          a,
          b((r1 + m0) * 255),
          b((g1 + m0) * 255),
          b((b1 + m0) * 255),
        );
      case 'CMYC':
        final f = cmyk ?? naiveCmykToRgb;
        int p(String k) => (n(k) / 100 * 255).round().clamp(0, 255);
        final (r, g, bb) = f(p('Cyn '), p('Mgnt'), p('Ylw '), p('Blck'));
        return Color.fromARGB(a, r, g, bb);
      case 'Grsc':
        final v = b(255 - n('Gry ') / 100 * 255);
        return Color.fromARGB(a, v, v, v);
      case 'LbCl':
        final (r, g, bb) = _lab(n('Lmnc'), n('A   '), n('B   '));
        return Color.fromARGB(a, r, g, bb);
    }
    return null;
  }

  static PsdDescriptor colorDescriptor(Color c) => PsdDescriptor('RGBC', {
    'Rd  ': PsdItem.doub(c.r * 255),
    'Grn ': PsdItem.doub(c.g * 255),
    'Bl  ': PsdItem.doub(c.b * 255),
  });

  static (int, int, int) _lab(double l, double a, double bb) {
    double f(double t) => t > 0.206893 ? t * t * t : (t - 16 / 116) / 7.787;
    final fy = (l + 16) / 116;
    final x = 0.95047 * f(fy + a / 500);
    final y = 1.0 * f(fy);
    final z = 1.08883 * f(fy - bb / 200);
    double g(double v) {
      final c = v <= 0.0031308
          ? 12.92 * v
          : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
      return (c * 255).clamp(0, 255);
    }

    return (
      g(3.2406 * x - 1.5372 * y - 0.4986 * z).round(),
      g(-0.9689 * x + 1.8758 * y + 0.0415 * z).round(),
      g(0.0557 * x - 0.2040 * y + 1.0570 * z).round(),
    );
  }

  // ---------------------------------------------------------------------
  // Gradients

  /// A gradient fill/overlay descriptor (with `Grad`, `Type`, `Angl`…) as a
  /// [PixFill]. Midpoints are ignored; noise gradients become their
  /// end colours.
  static PixFill? gradient(PsdDescriptor? d, {CmykToRgb? cmyk}) {
    final g = d?.obj('Grad');
    if (d == null || g == null) return null;
    final colorStops = <(double, Color)>[];
    for (final it in g.list('Clrs') ?? const <PsdItem>[]) {
      final s = it.value;
      if (s is! PsdDescriptor) continue;
      final type = s.enumValue('Type');
      final c = type == 'BckC'
          ? const Color(0xFFFFFFFF)
          : type == 'FrgC'
          ? const Color(0xFF000000)
          : color(s.obj('Clr '), cmyk: cmyk) ?? const Color(0xFF000000);
      colorStops.add(((s.number('Lctn') ?? 0) / 4096, c));
    }
    final alphaStops = <(double, double)>[];
    for (final it in g.list('Trns') ?? const <PsdItem>[]) {
      final s = it.value;
      if (s is! PsdDescriptor) continue;
      alphaStops.add((
        (s.number('Lctn') ?? 0) / 4096,
        ((s.number('Opct') ?? 100) / 100).clamp(0.0, 1.0),
      ));
    }
    if (colorStops.isEmpty) {
      // Noise gradient: approximate with black → white.
      colorStops
        ..add((0, const Color(0xFF000000)))
        ..add((1, const Color(0xFFFFFFFF)));
    }
    colorStops.sort((a, b) => a.$1.compareTo(b.$1));
    alphaStops.sort((a, b) => a.$1.compareTo(b.$1));
    Color colorAt(double t) {
      if (t <= colorStops.first.$1) return colorStops.first.$2;
      for (var i = 1; i < colorStops.length; i++) {
        final (p1, c1) = colorStops[i];
        if (t <= p1) {
          final (p0, c0) = colorStops[i - 1];
          final f = p1 - p0 < 1e-9 ? 1.0 : (t - p0) / (p1 - p0);
          return Color.lerp(c0, c1, f)!;
        }
      }
      return colorStops.last.$2;
    }

    double alphaAt(double t) {
      if (alphaStops.isEmpty) return 1;
      if (t <= alphaStops.first.$1) return alphaStops.first.$2;
      for (var i = 1; i < alphaStops.length; i++) {
        final (p1, a1) = alphaStops[i];
        if (t <= p1) {
          final (p0, a0) = alphaStops[i - 1];
          final f = p1 - p0 < 1e-9 ? 1.0 : (t - p0) / (p1 - p0);
          return a0 + (a1 - a0) * f;
        }
      }
      return alphaStops.last.$2;
    }

    final positions = {
      for (final s in colorStops) s.$1.clamp(0.0, 1.0),
      for (final s in alphaStops) s.$1.clamp(0.0, 1.0),
    }.toList()..sort();
    var stops = positions;
    if (stops.length > 16) {
      stops = [for (var i = 0; i < 16; i++) i / 15];
    }
    if (stops.length == 1) stops = [0, 1];
    final colors = [
      for (final t in stops) colorAt(t).withValues(alpha: alphaAt(t)),
    ];
    final kind = switch (d.enumValue('Type')) {
      'Rdl ' => FillKind.radial,
      'Angl' => FillKind.sweep,
      'Rflc' => FillKind.reflected,
      'Dmnd' => FillKind.diamond,
      _ => FillKind.linear,
    };
    var fill = PixFill.gradient(
      kind,
      colors,
      stops: stops,
      // Photoshop measures angles counter-clockwise; Pixora clockwise.
      angle: -(d.number('Angl') ?? 90),
      scale: ((d.number('Scl ') ?? 100) / 100).clamp(0.1, 10.0),
      // Offset in percent of the box; Pixora's centre in half-sizes.
      center: switch (d.obj('Ofst')) {
        final o? => Offset(
          (o.number('Hrzn') ?? 0) / 50,
          (o.number('Vrtc') ?? 0) / 50,
        ),
        null => Offset.zero,
      },
    );
    if (d.boolean('Rvrs') ?? false) fill = fill.reversed();
    return fill;
  }

  /// [f] (a gradient) as the items of a Photoshop gradient descriptor
  /// (Gradient Overlay, gradient fill or stroke) — the inverse of
  /// [gradient]. Square, elliptical and conic go out as their nearest
  /// Photoshop type.
  static Map<String, PsdItem> gradientItems(PixFill f) {
    final stops = f.effectiveStops;
    var angle = (-f.angle) % 360;
    if (angle > 180) angle -= 360;
    PsdItem loc(double t) => PsdItem.long((t.clamp(0.0, 1.0) * 4096).round());
    return {
      'Grad': PsdItem.obj(
        PsdDescriptor('Grdn', {
          'Nm  ': PsdItem.text('Custom'),
          'GrdF': PsdItem.enumv('GrdF', 'CstS'),
          'Intr': PsdItem.doub(4096),
          'Clrs': PsdItem.list([
            for (var i = 0; i < f.colors.length; i++)
              PsdItem.obj(
                PsdDescriptor('Clrt', {
                  'Clr ': PsdItem.obj(
                    colorDescriptor(f.colors[i].withValues(alpha: 1)),
                  ),
                  'Type': PsdItem.enumv('Clry', 'UsrS'),
                  'Lctn': loc(stops[i]),
                  'Mdpn': PsdItem.long(50),
                }),
              ),
          ]),
          'Trns': PsdItem.list([
            for (var i = 0; i < f.colors.length; i++)
              PsdItem.obj(
                PsdDescriptor('TrnS', {
                  'Opct': PsdItem.unit('#Prc', f.colors[i].a * 100),
                  'Lctn': loc(stops[i]),
                  'Mdpn': PsdItem.long(50),
                }),
              ),
          ]),
        }),
      ),
      'Angl': PsdItem.unit('#Ang', angle),
      'Type': PsdItem.enumv('GrdT', switch (f.kind) {
        FillKind.radial || FillKind.elliptical || FillKind.square => 'Rdl ',
        FillKind.sweep || FillKind.conic => 'Angl',
        FillKind.reflected => 'Rflc',
        FillKind.diamond => 'Dmnd',
        _ => 'Lnr ',
      }),
      'Rvrs': PsdItem.boolean(false),
      'Dthr': PsdItem.boolean(false),
      'Algn': PsdItem.boolean(true),
      'Scl ': PsdItem.unit('#Prc', f.scale * 100),
      'Ofst': PsdItem.obj(
        PsdDescriptor('Pnt ', {
          'Hrzn': PsdItem.unit('#Prc', f.center.dx * 50),
          'Vrtc': PsdItem.unit('#Prc', f.center.dy * 50),
        }),
      ),
    };
  }

  // ---------------------------------------------------------------------
  // Fonts

  static const _weights = <String, int>{
    'hairline': 100,
    'thin': 100,
    'extralight': 200,
    'ultralight': 200,
    'light': 300,
    'book': 400,
    'regular': 400,
    'roman': 400,
    'normal': 400,
    'medium': 500,
    'semibold': 600,
    'demibold': 600,
    'demi': 600,
    'bold': 700,
    'extrabold': 800,
    'ultrabold': 800,
    'heavy': 800,
    'black': 900,
    'ultra': 900,
  };

  /// Splits a PostScript font name (`Montserrat-SemiBoldItalic`,
  /// `TimesNewRomanPS-BoldMT`, `ArialMT`) into a family, a CSS weight and
  /// italic.
  static ({String family, int weight, bool italic}) parseFontName(
    String postScript,
  ) {
    var name = postScript.trim();
    var style = '';
    final dash = name.indexOf('-');
    if (dash > 0) {
      style = name.substring(dash + 1);
      name = name.substring(0, dash);
    }
    for (final suffix in const ['PSMT', 'MT', 'PS', 'Std']) {
      if (name.length > suffix.length + 2 && name.endsWith(suffix)) {
        name = name.substring(0, name.length - suffix.length);
        break;
      }
    }
    if (style.endsWith('MT')) style = style.substring(0, style.length - 2);
    // Styles glued to the family (`ArialBold`, `Vazirmatn-Bold`).
    final s = style.toLowerCase();
    var italic =
        s.contains('italic') ||
        s.contains('oblique') ||
        RegExp(r'(^|[a-z])it$').hasMatch(s);
    var weight = 400;
    var best = 0;
    for (final e in _weights.entries) {
      if (s.contains(e.key) && e.key.length > best) {
        best = e.key.length;
        weight = e.value;
      }
    }
    if (dash <= 0) {
      final m = RegExp(
        r'(Thin|ExtraLight|Light|Regular|Medium|SemiBold|DemiBold|Bold|'
        r'ExtraBold|Heavy|Black)?(Italic|Oblique)?$',
      ).firstMatch(name);
      if (m != null && m.group(0)!.isNotEmpty && m.start > 2) {
        final w = m.group(1)?.toLowerCase();
        if (w != null) weight = _weights[w] ?? weight;
        if (m.group(2) != null) italic = true;
        name = name.substring(0, m.start);
      }
    }
    // CamelCase → words: `TimesNewRoman` → `Times New Roman`.
    final family = name
        .replaceAllMapped(
          RegExp(r'([a-z])([A-Z])'),
          (m) => '${m.group(1)} ${m.group(2)}',
        )
        .replaceAll('_', ' ')
        .trim();
    return (
      family: family.isEmpty ? postScript : family,
      weight: weight,
      italic: italic,
    );
  }

  static String _key(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9؀-ۿ]'), '');

  /// The installed family [family] / [postScript] refers to, or null.
  static String? matchFont(
    String family,
    String postScript,
    Iterable<String> available,
  ) {
    final want = {_key(family), _key(postScript)};
    for (final f in available) {
      if (want.contains(_key(f))) return f;
    }
    return null;
  }

  /// The font a PSD should name for [family] at [weight] / [italic]: the
  /// real PostScript name of the face that draws it, and Photoshop's Faux
  /// Bold / Faux Italic where the app synthesises them (a Regular-only
  /// font drawn bold), so Photoshop shows the same thing.
  static ({String name, bool fauxBold, bool fauxItalic}) psFont(
    String family,
    int weight,
    bool italic,
  ) {
    final face = FontRegistry.face(family, weight: weight, italic: italic);
    if (face == null || face.postScript.isEmpty) {
      return (
        name: postScriptName(family, weight, italic),
        fauxBold: false,
        fauxItalic: false,
      );
    }
    if (face.variable) {
      // Every weight is a named instance of the variable font.
      final base = face.postScript.split('-').first;
      final name = postScriptName(base, weight, italic);
      return (name: name, fauxBold: false, fauxItalic: false);
    }
    return (
      name: face.postScript,
      fauxBold: weight >= 600 && face.weight < 600,
      fauxItalic: italic && !face.italic,
    );
  }

  /// A PostScript name for a family/weight/italic by the usual
  /// `Family-Style` convention (fonts the app can't look up).
  static String postScriptName(String family, int weight, bool italic) {
    final w = switch (weight) {
      <= 0 => 'Regular',
      < 150 => 'Thin',
      < 250 => 'ExtraLight',
      < 350 => 'Light',
      < 450 => 'Regular',
      < 550 => 'Medium',
      < 650 => 'SemiBold',
      < 750 => 'Bold',
      < 850 => 'ExtraBold',
      _ => 'Black',
    };
    final style = italic ? (w == 'Regular' ? 'Italic' : '${w}Italic') : w;
    return '${family.replaceAll(' ', '')}-$style';
  }
}
