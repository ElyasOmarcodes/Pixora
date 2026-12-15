import 'dart:math' as math;
import 'dart:typed_data';

import 'engine_data.dart';
import 'psd_bytes.dart';
import 'psd_descriptor.dart';

/// A layer mask to write: 8-bit grey over its rect (document pixels).
class PsdOutMask {
  PsdOutMask({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.data,
    this.defaultColor = 255,
    this.disabled = false,
    this.density,
    this.feather,
  });

  final int left, top, width, height;
  final Uint8List data;
  final int defaultColor;
  final bool disabled;

  /// 0..1 (null = 1).
  final double? density;

  /// Pixels (null = 0).
  final double? feather;
}

/// A layer (or group) to write.
class PsdOutLayer {
  PsdOutLayer(this.name);

  String name;
  int left = 0, top = 0, width = 0, height = 0;

  /// Straight RGBA, width × height (null = an empty layer).
  Uint8List? rgba;

  String blendKey = 'norm';
  int opacity = 255;
  int fillOpacity = 255;
  bool clipping = false;
  bool hidden = false;
  bool locked = false;
  bool blendInterior = false;

  /// Pixels only describe the look; Photoshop redraws the layer from its
  /// vector / fill data (shape layers).
  bool pixelsIrrelevant = false;

  PsdOutMask? mask;

  /// Additional-info blocks, `(key, body)`, written in order.
  final List<(String, Uint8List)> blocks = [];

  /// Group children, top → bottom. Null = not a group.
  List<PsdOutLayer>? children;
  bool open = true;
}

/// An embedded smart-object source.
class PsdOutLinkedFile {
  PsdOutLinkedFile({
    required this.id,
    required this.name,
    required this.fileType,
    required this.data,
  });

  final String id;
  final String name;

  /// 4-char type (`png `, `JPEG`, `8BPB`…).
  final String fileType;
  final Uint8List data;
}

class PsdOutDocument {
  PsdOutDocument({required this.width, required this.height});

  final int width, height;
  double dpi = 72;
  double globalAngle = 120, globalAltitude = 30;

  /// `(vertical, position)`.
  final List<(bool, double)> guides = [];

  /// Top → bottom.
  final List<PsdOutLayer> layers = [];

  /// Flattened image, straight RGBA (the white-matted RGB is stored).
  Uint8List? composite;

  final List<PsdOutLinkedFile> linkedFiles = [];

  /// Over 30 000 px a side needs the large (PSB) format.
  bool get needsPsb => width > 30000 || height > 30000;
}

/// Writes an 8-bit RGB PSD (PSB when [PsdOutDocument.needsPsb] or [psb]).
Uint8List encodePsd(PsdOutDocument doc, {bool? psb}) =>
    _PsdEncoder(doc, psb ?? doc.needsPsb).encode();

class _PsdEncoder {
  _PsdEncoder(this.doc, this.psb);

  final PsdOutDocument doc;
  final bool psb;
  final w = PsdWriter(1 << 20);
  int _nextId = 1;

  static const _largeKeys = {
    'LMsk', 'Lr16', 'Lr32', 'Layr', 'Mt16', 'Mt32', 'Mtrn', 'Alph', //
    'FMsk', 'lnk2', 'FEid', 'FXid', 'PxSD',
  };

  // Blocks padded to 4 bytes (as Photoshop writes them).
  static const _pad4 = {
    'luni', 'vmsk', 'vsms', 'vscg', 'SoLd', 'SoLE', 'lnk2', 'GdFl', //
    'lmfx', 'PlLd', 'vogk', 'Txt2',
  };

  Uint8List encode() {
    // Header.
    w.sig('8BPS');
    w.u16(psb ? 2 : 1);
    w.zeros(6);
    w.u16(3); // RGB
    w.u32(doc.height);
    w.u32(doc.width);
    w.u16(8);
    w.u16(3); // RGB colour mode
    // Colour mode data.
    w.u32(0);
    _resources();
    _layerAndMask();
    _composite();
    return w.toBytes();
  }

  // -------------------------------------------------------------------

  void _resource(int id, void Function(PsdWriter) body) {
    w.sig('8BIM');
    w.u16(id);
    w.u16(0); // empty Pascal name, padded
    final done = w.lengthSlot(round: 2);
    body(w);
    done();
  }

  void _resources() {
    final done = w.lengthSlot();
    _resource(1005, (r) {
      final dpi = (doc.dpi * 65536).round();
      r
        ..i32(dpi)
        ..u16(1)
        ..u16(1)
        ..i32(dpi)
        ..u16(1)
        ..u16(1);
    });
    if (doc.guides.isNotEmpty) {
      _resource(1032, (r) {
        r
          ..u32(1)
          ..u32(576)
          ..u32(576)
          ..u32(doc.guides.length);
        for (final (vertical, pos) in doc.guides) {
          r
            ..i32((pos * 32).round())
            ..u8(vertical ? 0 : 1);
        }
      });
    }
    _resource(1037, (r) => r.i32(doc.globalAngle.round()));
    _resource(1049, (r) => r.i32(doc.globalAltitude.round()));
    done();
  }

  // -------------------------------------------------------------------

  void _layerAndMask() {
    final all = w.lengthSlot(wide: psb, round: 4);
    // Layer info.
    final info = w.lengthSlot(wide: psb, round: 4);
    final records = <(PsdOutLayer, bool)>[]; // (layer, isDivider), bottom-first
    void flatten(List<PsdOutLayer> topFirst) {
      for (final l in topFirst.reversed) {
        if (l.children != null) {
          records.add((l, true));
          flatten(l.children!);
          records.add((l, false));
        } else {
          records.add((l, false));
        }
      }
    }

    flatten(doc.layers);
    if (records.isEmpty) {
      w.i16(0);
    } else {
      w.i16(records.length);
      final channelData = <List<(int, Uint8List)>>[];
      for (final (l, divider) in records) {
        channelData.add(_record(l, divider));
      }
      for (final channels in channelData) {
        for (final (_, data) in channels) {
          w.bytes(data);
        }
      }
    }
    info();
    // Global layer mask info.
    w.u32(0);
    // Document-level additional info: embedded smart-object files.
    if (doc.linkedFiles.isNotEmpty) {
      _block('lnk2', _linkedFiles());
    }
    all();
  }

  /// Writes a layer record; returns its channels' encoded data.
  List<(int, Uint8List)> _record(PsdOutLayer l, bool divider) {
    final group = l.children != null;
    final hasPixels = !group && l.rgba != null && l.width > 0 && l.height > 0;
    final left = hasPixels ? l.left : 0, top = hasPixels ? l.top : 0;
    final width = hasPixels ? l.width : 0, height = hasPixels ? l.height : 0;
    w
      ..i32(top)
      ..i32(left)
      ..i32(top + height)
      ..i32(left + width);

    final channels = <(int, Uint8List)>[];
    for (final (id, c) in const [(-1, 3), (0, 0), (1, 1), (2, 2)]) {
      channels.add((
        id,
        hasPixels ? _rleChannel(l.rgba!, width, height, c, 4) : _emptyChannel(),
      ));
    }
    final mask = divider ? null : l.mask;
    if (mask != null && mask.width > 0 && mask.height > 0) {
      channels.add((-2, _rleChannel(mask.data, mask.width, mask.height, 0, 1)));
    }
    w.u16(channels.length);
    for (final (id, data) in channels) {
      w.i16(id);
      if (psb) {
        w.u64(data.length);
      } else {
        w.u32(data.length);
      }
    }
    w.sig('8BIM');
    w.sig(divider ? 'norm' : (group ? 'pass' : l.blendKey).padRight(4));
    w.u8(divider ? 255 : l.opacity.clamp(0, 255));
    w.u8(!divider && l.clipping ? 1 : 0);
    var flags = 0x08;
    if (!divider && l.hidden) flags |= 0x02;
    if (divider || group || l.pixelsIrrelevant) flags |= 0x10;
    w.u8(flags);
    w.u8(0);

    final extra = w.lengthSlot();
    // Mask data.
    if (mask != null && mask.width > 0 && mask.height > 0) {
      final params =
          (mask.density != null && mask.density! < 1) ||
          (mask.feather != null && mask.feather! > 0);
      final start = w.length;
      w.u32(0); // size, patched below
      final body = w.length;
      w
        ..i32(mask.top)
        ..i32(mask.left)
        ..i32(mask.top + mask.height)
        ..i32(mask.left + mask.width)
        ..u8(mask.defaultColor)
        ..u8((mask.disabled ? 0x02 : 0) | (params ? 0x10 : 0));
      if (params) {
        final hasD = mask.density != null && mask.density! < 1;
        final hasF = mask.feather != null && mask.feather! > 0;
        w.u8((hasD ? 0x01 : 0) | (hasF ? 0x02 : 0));
        if (hasD) w.u8((mask.density!.clamp(0.0, 1.0) * 255).round());
        if (hasF) w.f64(mask.feather!);
      }
      while ((w.length - body) < 20 || (w.length - body).isOdd) {
        w.u8(0);
      }
      final size = w.length - body;
      final v = ByteData.sublistView(w.toBytes());
      v.setUint32(start, size);
    } else {
      w.u32(0);
    }
    // Blending ranges: everything blends (grey + R, G, B, A).
    w.u32(40);
    for (var i = 0; i < 5; i++) {
      w
        ..u16(0x0000)
        ..u16(0xffff)
        ..u16(0x0000)
        ..u16(0xffff);
    }
    final name = divider ? '</Layer group>' : l.name;
    _pascalName(name);

    // Additional info.
    _block('luni', _unicodeName(name));
    if (divider) {
      _block('lsct', _u32(3));
    } else {
      _block('lyid', _u32(_nextId++));
      if (group) {
        final b = PsdWriter(16)
          ..u32(l.open ? 1 : 2)
          ..sig('8BIM')
          ..sig(l.blendKey.padRight(4));
        _block('lsct', b.toBytes());
      }
      if (l.fillOpacity < 255) {
        _block('iOpa', Uint8List.fromList([l.fillOpacity, 0, 0, 0]));
      }
      if (l.blendInterior) _block('infx', Uint8List.fromList([1, 0, 0, 0]));
      if (l.locked) _block('lspf', _u32(0x80000000));
      for (final (key, body) in l.blocks) {
        _block(key, body);
      }
    }
    extra();
    return channels;
  }

  void _pascalName(String name) {
    final bytes = <int>[
      for (final c in name.codeUnits.take(255)) c < 128 ? c : 0x3f,
    ];
    final start = w.length;
    w.u8(bytes.length);
    w.bytes(bytes);
    w.padTo(4, start);
  }

  static Uint8List _u32(int v) => (PsdWriter(4)..u32(v)).toBytes();

  static Uint8List _unicodeName(String name) =>
      (PsdWriter(name.length * 2 + 8)..unicode(name, nul: false)).toBytes();

  void _block(String key, Uint8List body) {
    final large = psb && _largeKeys.contains(key);
    w.sig('8BIM');
    w.sig(key);
    final done = w.lengthSlot(wide: large, round: _pad4.contains(key) ? 4 : 2);
    w.bytes(body);
    done();
  }

  Uint8List _linkedFiles() {
    final b = PsdWriter(1 << 16);
    for (final f in doc.linkedFiles) {
      // The length excludes the padding to 4 that follows the item.
      final size = b.lengthSlot(wide: true);
      final start = b.length;
      b
        ..sig('liFD')
        ..i32(2)
        ..pascal(f.id, 1)
        ..unicode(f.name)
        ..sig(f.fileType.padRight(4).substring(0, 4))
        ..sig('\u0000\u0000\u0000\u0000')
        ..u64(f.data.length)
        ..u8(0) // no file-open descriptor
        ..bytes(f.data);
      size();
      b.padTo(4, start);
    }
    return b.toBytes();
  }

  // -------------------------------------------------------------------
  // Pixel data

  static Uint8List _emptyChannel() => Uint8List(2); // raw, no data

  /// RLE (PackBits) channel: compression + row byte counts + rows.
  Uint8List _rleChannel(
    Uint8List src,
    int width,
    int height,
    int channel,
    int stride,
  ) {
    final rows = <Uint8List>[];
    final row = Uint8List(width);
    for (var y = 0; y < height; y++) {
      final base = y * width * stride + channel;
      for (var x = 0; x < width; x++) {
        row[x] = src[base + x * stride];
      }
      rows.add(packBits(row));
    }
    final countSize = psb ? 4 : 2;
    var total = 2 + height * countSize;
    for (final r in rows) {
      total += r.length;
    }
    final out = PsdWriter(total)..u16(1);
    for (final r in rows) {
      if (psb) {
        out.u32(r.length);
      } else {
        out.u16(r.length);
      }
    }
    for (final r in rows) {
      out.bytes(r);
    }
    return out.toBytes();
  }

  void _composite() {
    final c = doc.composite;
    final n = doc.width * doc.height;
    final rgb = Uint8List(n * 3);
    if (c != null && c.length >= n * 4) {
      for (var i = 0; i < n; i++) {
        final a = c[i * 4 + 3];
        for (var k = 0; k < 3; k++) {
          // Matted on white, as Photoshop shows transparency in previews.
          rgb[i * 3 + k] = (c[i * 4 + k] * a + 255 * (255 - a)) ~/ 255;
        }
      }
    } else {
      rgb.fillRange(0, rgb.length, 255);
    }
    w.u16(1);
    final planes = [
      for (var k = 0; k < 3; k++)
        [
          for (var y = 0; y < doc.height; y++)
            packBits(_row(rgb, y, doc.width, k)),
        ],
    ];
    for (final p in planes) {
      for (final r in p) {
        if (psb) {
          w.u32(r.length);
        } else {
          w.u16(r.length);
        }
      }
    }
    for (final p in planes) {
      for (final r in p) {
        w.bytes(r);
      }
    }
  }

  static Uint8List _row(Uint8List rgb, int y, int width, int k) {
    final row = Uint8List(width);
    final base = y * width * 3 + k;
    for (var x = 0; x < width; x++) {
      row[x] = rgb[base + x * 3];
    }
    return row;
  }
}

/// PackBits (Apple RLE) as Photoshop uses it.
Uint8List packBits(Uint8List row) {
  final out = BytesBuilder(copy: false);
  final n = row.length;
  var i = 0;
  final lit = Uint8List(128);
  while (i < n) {
    // A run of 3+ equal bytes?
    var run = 1;
    while (i + run < n && run < 128 && row[i + run] == row[i]) {
      run++;
    }
    if (run >= 3) {
      out
        ..addByte(257 - run)
        ..addByte(row[i]);
      i += run;
      continue;
    }
    // Literals until the next run of 3.
    var len = 0;
    while (i < n && len < 128) {
      if (i + 2 < n && row[i] == row[i + 1] && row[i] == row[i + 2]) break;
      lit[len++] = row[i++];
    }
    out
      ..addByte(len - 1)
      ..add(Uint8List.fromList(lit.sublist(0, len)));
  }
  return out.toBytes();
}

// ---------------------------------------------------------------------
// Additional-info block bodies

abstract final class PsdBlocks {
  /// `lfx2`: object-based layer effects.
  static Uint8List effects(PsdDescriptor d) {
    final w = PsdWriter(1024)..u32(0);
    writeVersionedDescriptor(w, d);
    return w.toBytes();
  }

  /// `SoCo` / `GdFl` / `vstk` / `vscg`-style "version 16 + descriptor".
  static Uint8List descriptor(PsdDescriptor d, {String? prefixKey}) {
    final w = PsdWriter(512);
    if (prefixKey != null) w.sig(prefixKey);
    writeVersionedDescriptor(w, d);
    return w.toBytes();
  }

  /// `TySh`: a text layer.
  static Uint8List text({
    required List<double> transform,
    required PsdDescriptor textDescriptor,
    required List<double> bounds,
  }) {
    final w = PsdWriter(4096)..u16(1);
    for (final v in transform) {
      w.f64(v);
    }
    w.u16(50);
    writeVersionedDescriptor(w, textDescriptor);
    w.u16(1);
    writeVersionedDescriptor(w, warpNone());
    for (final v in bounds) {
      w.f32(v);
    }
    return w.toBytes();
  }

  static PsdDescriptor warpNone({List<double>? bounds}) =>
      PsdDescriptor('warp', {
        'warpStyle': PsdItem.enumv('warpStyle', 'warpNone'),
        'warpValue': PsdItem.doub(0),
        'warpPerspective': PsdItem.doub(0),
        'warpPerspectiveOther': PsdItem.doub(0),
        'warpRotate': PsdItem.enumv('Ornt', 'Hrzn'),
        if (bounds != null) ...{
          'bounds': PsdItem.obj(
            PsdDescriptor('Rctn', {
              'Top ': PsdItem.unit('#Pxl', bounds[1]),
              'Left': PsdItem.unit('#Pxl', bounds[0]),
              'Btom': PsdItem.unit('#Pxl', bounds[3]),
              'Rght': PsdItem.unit('#Pxl', bounds[2]),
            }),
          ),
          'uOrder': PsdItem.long(4),
          'vOrder': PsdItem.long(4),
        },
      });

  /// A custom 4×4 Bézier warp over [bounds] (`[l, t, r, b]`); [mesh] in
  /// pixels, row by row.
  static PsdDescriptor warpCustom(
    List<double> bounds,
    List<(double, double)> mesh,
  ) {
    final d = warpNone(bounds: bounds);
    d.items['warpStyle'] = PsdItem.enumv('warpStyle', 'warpCustom');
    final arr = PsdWriter(512)
      ..i32(16)
      ..unicode('')
      ..u32(13)
      ..bytes('rationalPoint'.codeUnits)
      ..i32(2);
    for (final (key, pick) in [('Hrzn', 0), ('Vrtc', 1)]) {
      arr
        ..u32(0)
        ..sig(key)
        ..sig('UnFl')
        ..sig('#Pxl')
        ..i32(16);
      for (final p in mesh) {
        arr.f64(pick == 0 ? p.$1 : p.$2);
      }
    }
    d.items['customEnvelopeWarp'] = PsdItem.obj(
      PsdDescriptor('customEnvelopeWarp', {
        'meshPoints': PsdItem('ObAr', arr.toBytes()),
      }),
    );
    return d;
  }

  /// `SoLd`: a placed (smart object) layer.
  static Uint8List placed({
    required String id,
    required String placedId,
    required List<double> corners,
    required double width,
    required double height,
    required double dpi,
    PsdDescriptor? warp,
    List<double>? nonAffine,
  }) {
    PsdDescriptor frac() => PsdDescriptor('null', {
      'numerator': PsdItem.long(0),
      'denominator': PsdItem.long(600),
    });
    final desc = PsdDescriptor('null', {
      'Idnt': PsdItem.text(id),
      'placed': PsdItem.text(placedId),
      'PgNm': PsdItem.long(1),
      'totalPages': PsdItem.long(1),
      'frameStep': PsdItem.obj(frac()),
      'duration': PsdItem.obj(frac()),
      'frameCount': PsdItem.long(1),
      'Annt': PsdItem.long(16),
      'Type': PsdItem.long(2),
      'Trnf': PsdItem.list([for (final v in corners) PsdItem.doub(v)]),
      'nonAffineTransform': PsdItem.list([
        for (final v in nonAffine ?? corners) PsdItem.doub(v),
      ]),
      'warp': PsdItem.obj(warp ?? warpNone(bounds: [0, 0, width, height])),
      'Sz  ': PsdItem.obj(
        PsdDescriptor('Pnt ', {
          'Wdth': PsdItem.doub(width),
          'Hght': PsdItem.doub(height),
        }),
      ),
      'Rslt': PsdItem.unit('#Rsl', dpi),
    });
    final w = PsdWriter(1024)
      ..sig('soLD')
      ..i32(4);
    writeVersionedDescriptor(w, desc);
    return w.toBytes();
  }

  /// `PlLd`: the legacy placed-layer record Photoshop still writes.
  static Uint8List placedLegacy({
    required String id,
    required List<double> corners,
    required double width,
    required double height,
  }) {
    final w = PsdWriter(512)
      ..sig('plcL')
      ..i32(3)
      ..pascal(id, 1)
      ..i32(1)
      ..i32(1)
      ..i32(16)
      ..i32(2);
    for (final v in corners) {
      w.f64(v);
    }
    w.i32(0);
    writeVersionedDescriptor(w, warpNone(bounds: [0, 0, width, height]));
    return w.toBytes();
  }

  /// `vmsk`: vector path records. [subpaths]: `(closed, operation,
  /// knots)`, knots as (before, anchor, after) points in document pixels.
  static Uint8List vectorMask(
    List<
      (bool, int, List<((double, double), (double, double), (double, double))>)
    >
    subpaths, {
    required int width,
    required int height,
  }) {
    final w = PsdWriter(1024)
      ..u32(3)
      ..u32(0);
    void rec(int type, void Function() body) {
      final start = w.length;
      w.u16(type);
      body();
      while (w.length - start < 26) {
        w.u8(0);
      }
    }

    void pt((double, double) p) {
      w.fixed824(p.$2 / height);
      w.fixed824(p.$1 / width);
    }

    rec(6, () {}); // path fill rule
    rec(8, () => w.u16(0)); // initial fill: empty
    for (final (closed, op, knots) in subpaths) {
      rec(closed ? 0 : 3, () {
        w.u16(knots.length);
        w.u16(op < 0 ? 1 : op);
        w.u16(1);
        w.u16(0);
      });
      for (final (before, anchor, after) in knots) {
        rec(closed ? 1 : 4, () {
          pt(before);
          pt(anchor);
          pt(after);
        });
      }
    }
    return w.toBytes();
  }

  /// Builds a text layer's EngineData (Photoshop's layout of it).
  static Uint8List engineData({
    required String text,
    required List<PsdTextRun> runs,
    required int justification,
    List<double>? boxBounds,
    bool rtl = false,
  }) {
    // Box (paragraph) text wraps inside [l, t, r, b] around the layer
    // origin; point text grows from its baseline origin.
    final shape = boxBounds == null ? 0 : 1;
    final t = '${text.replaceAll('\r\n', '\r').replaceAll('\n', '\r')}\r';
    final fonts = <String>['AdobeInvisFont'];
    int font(String ps) {
      var i = fonts.indexOf(ps);
      if (i < 0) {
        fonts.add(ps);
        i = fonts.length - 1;
      }
      return i;
    }

    Map<String, Object?> color(int argb) => {
      'Type': 1,
      'Values': [
        ((argb >> 24) & 0xff) / 255,
        ((argb >> 16) & 0xff) / 255,
        ((argb >> 8) & 0xff) / 255,
        (argb & 0xff) / 255,
      ],
    };

    Map<String, Object?> style(PsdTextRun r) => {
      'Font': font(r.font),
      'FontSize': r.size,
      'FauxBold': r.fauxBold,
      'FauxItalic': r.fauxItalic,
      'AutoLeading': r.leading == null,
      'Leading': r.leading ?? 0.0,
      'HorizontalScale': 1.0,
      'VerticalScale': 1.0,
      'Tracking': r.tracking.round(),
      'AutoKerning': true,
      'Kerning': 0,
      'BaselineShift': 0.0,
      'FontCaps': 0,
      'FontBaseline': 0,
      'Underline': r.underline,
      'Strikethrough': r.strike,
      'Ligatures': true,
      'DLigatures': false,
      'BaselineDirection': 2,
      'Tsume': 0.0,
      'StyleRunAlignment': 2,
      'Language': 0,
      'NoBreak': false,
      'FillColor': color(r.color),
      'StrokeColor': color(0xff000000),
      'FillFlag': true,
      'StrokeFlag': false,
      'FillFirst': true,
      'YUnderline': 1,
      'OutlineWidth': 1.0,
      'CharacterDirection': rtl ? 2 : 0,
      'HindiNumbers': false,
      'Kashida': 1,
      'DiacriticPos': 2,
    };

    Map<String, Object?> paragraph() => {
      'Justification': justification,
      'FirstLineIndent': 0.0,
      'StartIndent': 0.0,
      'EndIndent': 0.0,
      'SpaceBefore': 0.0,
      'SpaceAfter': 0.0,
      'AutoHyphenate': false,
      'HyphenatedWordSize': 6,
      'PreHyphen': 2,
      'PostHyphen': 2,
      'ConsecutiveHyphens': 8,
      'Zone': 36.0,
      'WordSpacing': [0.8, 1.0, 1.33],
      'LetterSpacing': [0.0, 0.0, 0.0],
      'GlyphSpacing': [1.0, 1.0, 1.0],
      'AutoLeading': 1.2,
      'LeadingType': 0,
      'Hanging': false,
      'Burasagari': false,
      'KinsokuOrder': 0,
      'EveryLineComposer': false,
    };

    // Style runs (the last one also covers the closing \r).
    final styleRuns = <Object?>[];
    final styleLens = <Object?>[];
    var used = 0;
    for (final r in runs) {
      final len = math.min(r.length, t.length - used);
      if (len <= 0) continue;
      used += len;
      styleRuns.add({
        'StyleSheet': {'StyleSheetData': style(r)},
      });
      styleLens.add(len);
    }
    if (used < t.length) {
      if (styleLens.isEmpty) {
        styleRuns.add({
          'StyleSheet': {'StyleSheetData': style(runs.first)},
        });
        styleLens.add(t.length);
      } else {
        styleLens[styleLens.length - 1] =
            (styleLens.last! as int) + t.length - used;
      }
    }
    // One paragraph run per paragraph.
    final paraRuns = <Object?>[];
    final paraLens = <Object?>[];
    var last = 0;
    for (var i = 0; i < t.length; i++) {
      if (t.codeUnitAt(i) == 13) {
        paraLens.add(i - last + 1);
        paraRuns.add({
          'ParagraphSheet': {'DefaultStyleSheet': 0, 'Properties': paragraph()},
          'Adjustments': {
            'Axis': [1.0, 0.0, 1.0],
            'XY': [0.0, 0.0],
          },
        });
        last = i + 1;
      }
    }
    final defaultStyle = style(runs.first);
    Map<String, Object?> resources() => {
      'KinsokuSet': [
        {
          'Name': 'PhotoshopKinsokuHard',
          'NoStart': '、。，．・：；？！ー―’”）〕］｝〉》」』】ヽヾゝゞ々ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ゛゜?!)]},.:;℃℉¢％‰',
          'NoEnd': '‘“（〔［｛〈《「『【([{￥＄£＠§〒＃',
          'Keep': '―‥',
          'Hanging': '、。.,',
        },
        {
          'Name': 'PhotoshopKinsokuSoft',
          'NoStart': '、。，．・：；？！’”）〕］｝〉》」』】ヽヾゝゞ々',
          'NoEnd': '‘“（〔［｛〈《「『【',
          'Keep': '―‥',
          'Hanging': '、。.,',
        },
      ],
      'MojiKumiSet': [
        {'InternalName': 'Photoshop6MojiKumiSet1'},
        {'InternalName': 'Photoshop6MojiKumiSet2'},
        {'InternalName': 'Photoshop6MojiKumiSet3'},
        {'InternalName': 'Photoshop6MojiKumiSet4'},
      ],
      'TheNormalStyleSheet': 0,
      'TheNormalParagraphSheet': 0,
      'ParagraphSheetSet': [
        {
          'Name': 'Normal RGB',
          'DefaultStyleSheet': 0,
          'Properties': paragraph(),
        },
      ],
      'StyleSheetSet': [
        {'Name': 'Normal RGB', 'StyleSheetData': defaultStyle},
      ],
      'FontSet': [
        for (final f in fonts)
          {'Name': f, 'Script': 0, 'FontType': 0, 'Synthetic': 0},
      ],
      'SuperscriptSize': 0.583,
      'SuperscriptPosition': 0.333,
      'SubscriptSize': 0.583,
      'SubscriptPosition': 0.333,
      'SmallCapSize': 0.7,
    };
    final engine = <String, Object?>{
      'EngineDict': {
        'Editor': {'Text': t},
        'ParagraphRun': {
          'DefaultRunData': {
            'ParagraphSheet': {
              'DefaultStyleSheet': 0,
              'Properties': <String, Object?>{},
            },
            'Adjustments': {
              'Axis': [1.0, 0.0, 1.0],
              'XY': [0.0, 0.0],
            },
          },
          'RunArray': paraRuns,
          'RunLengthArray': paraLens,
          'IsJoinable': 1,
        },
        'StyleRun': {
          'DefaultRunData': {
            'StyleSheet': {'StyleSheetData': <String, Object?>{}},
          },
          'RunArray': styleRuns,
          'RunLengthArray': styleLens,
          'IsJoinable': 2,
        },
        'GridInfo': {
          'GridIsOn': false,
          'ShowGrid': false,
          'GridSize': 18.0,
          'GridLeading': 22.0,
          'GridColor': color(0xff0000ff),
          'GridLeadingFillColor': color(0xff0000ff),
          'AlignLineHeightToGridFlags': false,
        },
        'AntiAlias': 4,
        'UseFractionalGlyphWidths': true,
        'Rendered': {
          'Version': 1,
          'Shapes': {
            'WritingDirection': 0,
            'Children': [
              {
                'ShapeType': shape,
                'Procession': 0,
                'Lines': {'WritingDirection': 0, 'Children': <Object?>[]},
                'Cookie': {
                  'Photoshop': {
                    'ShapeType': shape,
                    if (boxBounds == null)
                      'PointBase': [0.0, 0.0]
                    else
                      'BoxBounds': boxBounds,
                    'Base': {
                      'ShapeType': shape,
                      'TransformPoint0': [1.0, 0.0],
                      'TransformPoint1': [0.0, 1.0],
                      'TransformPoint2': [0.0, 0.0],
                    },
                  },
                },
              },
            ],
          },
        },
      },
      'ResourceDict': resources(),
      'DocumentResources': resources(),
    };
    return serializeEngineData(engine);
  }
}

/// One style run of an exported text layer.
class PsdTextRun {
  PsdTextRun({
    required this.length,
    required this.font,
    required this.size,
    required this.color,
    this.tracking = 0,
    this.leading,
    this.fauxBold = false,
    this.fauxItalic = false,
    this.underline = false,
    this.strike = false,
  });

  final int length;

  /// PostScript name.
  final String font;
  final double size;

  /// ARGB.
  final int color;

  /// 1/1000 em.
  final double tracking;

  /// Points (null = auto).
  final double? leading;
  final bool fauxBold, fauxItalic, underline, strike;
}
