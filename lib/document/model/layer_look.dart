import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../core/utils/json.dart';
import 'layer.dart';
import 'layer_transform.dart';

/// What another program (Photoshop) drew for a layer the app can't draw
/// exactly — warped or vertical text, a missing font, smart filters —
/// kept so the layer looks the same while it stays editable. Only the
/// layer's own pixels: its styles (stroke, shadows…) are still drawn on
/// top. Once the layer's content changes (new words, font, colour,
/// contents…) the app draws it itself; moving, scaling or styling it
/// keeps the look.
@immutable
class LayerLook {
  const LayerLook({
    required this.assetId,
    required this.rect,
    required this.at,
    required this.signature,
    this.raw = const {},
  });

  /// The pixels (an image asset).
  final String assetId;

  /// Where they were, in document space, when the layer had transform [at].
  final Rect rect;
  final LayerTransform at;

  /// [signatureOf] the layer's content the pixels show.
  final String signature;

  /// The other program's own data for the layer (Photoshop's `TySh` text
  /// block…), written back unchanged while the layer is untouched, so a
  /// round trip loses nothing (warps, vertical text, every style run).
  final Map<String, Uint8List> raw;

  /// [raw] data still true for [layer]: same content, same place.
  Uint8List? rawFor(Layer layer, String key) =>
      layer.props.transform == at && fits(layer) ? raw[key] : null;

  /// Whether the look still shows [layer] as it is.
  bool fits(Layer layer) => signatureOf(layer) == signature;

  /// The look's bounds in layer-local space.
  Rect get localRect {
    final pts = [
      at.toLocal(rect.topLeft),
      at.toLocal(rect.topRight),
      at.toLocal(rect.bottomLeft),
      at.toLocal(rect.bottomRight),
    ];
    var l = pts.first.dx, t = pts.first.dy, r = l, b = t;
    for (final p in pts) {
      if (p.dx < l) l = p.dx;
      if (p.dx > r) r = p.dx;
      if (p.dy < t) t = p.dy;
      if (p.dy > b) b = p.dy;
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// Maps document space as it was at [at] into layer space: draw [rect]
  /// after this to put the pixels where they belong on the layer.
  void applyInverse(Canvas canvas) {
    canvas
      ..scale(
        at.scaleX == 0 ? 1 : 1 / at.scaleX,
        at.scaleY == 0 ? 1 : 1 / at.scaleY,
      )
      ..rotate(-at.rotation)
      ..translate(-at.x, -at.y);
  }

  Json toJson() => {
    'a': assetId,
    'r': [rect.left, rect.top, rect.width, rect.height],
    't': at.toJson(),
    's': signature,
    if (raw.isNotEmpty)
      'raw': {for (final e in raw.entries) e.key: base64Encode(e.value)},
  };

  static LayerLook? fromJson(Object? v) {
    if (v is! Map) return null;
    final m = readMap(v);
    final r = readList(m['r']);
    final a = m['a'], s = m['s'];
    if (a is! String || s is! String || r.length != 4) return null;
    double n(int i) => readDouble(r[i]);
    return LayerLook(
      assetId: a,
      rect: Rect.fromLTWH(n(0), n(1), n(2), n(3)),
      at: LayerTransform.fromJson(m['t']),
      signature: s,
      raw: {
        if (m['raw'] is Map)
          for (final e in readMap(m['raw']).entries)
            if (e.value is String) e.key: base64Decode(e.value as String),
      },
    );
  }

  /// x × the FNV prime (16777619), modulo 2³².
  static int _mul(int x) {
    const p = 0x01000193;
    final lo = (x & 0xFFFF) * p;
    final hi = (((x >>> 16) & 0xFFFF) * p) & 0xFFFF;
    return (lo + (hi << 16)) & 0xFFFFFFFF;
  }

  @override
  bool operator ==(Object other) =>
      other is LayerLook &&
      other.assetId == assetId &&
      other.rect == rect &&
      other.at == at &&
      other.signature == signature &&
      mapEquals(
        {for (final e in other.raw.entries) e.key: e.value.length},
        {for (final e in raw.entries) e.key: e.value.length},
      );

  @override
  int get hashCode => Object.hash(assetId, rect, at, signature);

  static final Expando<String> _layerSigs = Expando();
  static final Expando<String> _docSigs = Expando();

  /// A stable fingerprint of what [layer] draws, leaving out its
  /// properties (position, opacity, styles…): the same across sessions,
  /// so a saved look stays valid.
  static String signatureOf(Layer layer) =>
      _layerSigs[layer] ??= switch (layer) {
        SmartObjectLayer s => _hash(
          'so|${s.contentId}|${s.width}|${s.height}|'
          '${_docSigs[s.content] ??= _hash(jsonEncode(s.content.toJson()))}',
        ),
        _ => _hash(jsonEncode(layer.contentToJson())),
      };

  /// Two FNV-1a hashes, with 32-bit maths that gives the same result on
  /// the web (where a plain multiply would lose bits).
  static String _hash(String s) {
    var h1 = 0x811C9DC5, h2 = 0x01000193;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      h1 = _mul(h1 ^ c);
      h2 = _mul(h2 ^ ((c + i) & 0xFFFF));
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }
}
