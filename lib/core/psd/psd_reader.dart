import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'engine_data.dart';
import 'icc.dart';
import 'psd_bytes.dart';
import 'psd_descriptor.dart';
import 'psd_model.dart';

/// Converts one CMYK pixel (0..255 ink, 255 = full ink) to RGB.
typedef CmykToRgb = (int, int, int) Function(int c, int m, int y, int k);

(int, int, int) naiveCmykToRgb(int c, int m, int y, int k) {
  final kk = 255 - k;
  return ((255 - c) * kk ~/ 255, (255 - m) * kk ~/ 255, (255 - y) * kk ~/ 255);
}

/// Options for [readPsd].
class PsdReadOptions {
  const PsdReadOptions({
    this.layerPixels = true,
    this.composite = true,
    this.cmyk,
    this.maxPixels = 400000000,
  });

  /// Decode layer channel data.
  final bool layerPixels;

  /// Decode the flattened image at the end of the file.
  final bool composite;

  /// CMYK → RGB conversion; a naive formula when null.
  final CmykToRgb? cmyk;

  /// Refuses documents with more pixels than this (memory guard).
  final int maxPixels;
}

/// Reads only the header: `(width, height, depth, colorMode, isPsb)`.
(int, int, int, int, bool) readPsdHeader(Uint8List bytes) {
  final r = PsdReader(bytes);
  r.expectSig('8BPS');
  final version = r.u16();
  if (version != 1 && version != 2) {
    throw PsdFormatException('unsupported PSD version $version');
  }
  r.skip(6);
  r.u16();
  final h = r.u32();
  final w = r.u32();
  final depth = r.u16();
  final mode = r.u16();
  return (w, h, depth, mode, version == 2);
}

/// Parses a PSD or PSB file. Pixels end up as 8-bit RGBA whatever the
/// document's depth and colour mode.
PsdFile readPsd(
  Uint8List bytes, [
  PsdReadOptions options = const PsdReadOptions(),
]) => _PsdParser(bytes, options).parse();

class _Channel {
  _Channel(this.id, this.length);
  final int id;
  final int length;
  int compression = 0;
  Uint8List? data;
}

class _PsdParser {
  _PsdParser(this.bytes, this.opt) : r = PsdReader(bytes);

  final Uint8List bytes;
  final PsdReadOptions opt;
  final PsdReader r;
  late final PsdFile psd;
  bool get large => psd.isPsb;
  bool globalAlpha = false;
  List<(int, int, int)>? palette;

  late final IccProfile? icc = IccProfile.parse(psd.iccProfile);

  /// Device gray → sRGB gray, from the document's ICC gray curve. 32-bit
  /// documents are linear and already encoded by [_to8].
  late final Uint8List? grayToSrgb = psd.depth == 32 ? null : icc?.grayTable();

  /// Non-sRGB RGB profiles (Adobe RGB...) → sRGB.
  late final RgbConverter? rgbToSrgb =
      psd.colorMode == PsdColorMode.rgb && psd.depth != 32
      ? icc?.rgbConverter()
      : null;

  PsdFile parse() {
    r.expectSig('8BPS');
    final version = r.u16();
    if (version != 1 && version != 2) {
      throw PsdFormatException('unsupported PSD version $version');
    }
    r.skip(6);
    final channels = r.u16();
    final height = r.u32();
    final width = r.u32();
    final depth = r.u16();
    final mode = r.u16();
    if (![1, 8, 16, 32].contains(depth)) {
      throw PsdFormatException('unsupported bit depth $depth');
    }
    if (width <= 0 || height <= 0 || width * height > opt.maxPixels) {
      throw PsdFormatException('unsupported size ${width}x$height');
    }
    psd = PsdFile(
      version: version,
      width: width,
      height: height,
      channels: channels,
      depth: depth,
      colorMode: mode,
    );

    // Colour mode data.
    final cmLen = r.u32();
    final cm = r.sub(cmLen);
    if (mode == PsdColorMode.indexed && cmLen >= 768) {
      final p = cm.take(768);
      palette = [for (var i = 0; i < 256; i++) (p[i], p[256 + i], p[512 + i])];
    }

    _readResources(r.sub(r.u32()));

    // Layer and mask information.
    final lmLen = large ? r.u64() : r.u32();
    final lmEnd = r.offset + lmLen;
    if (lmLen > 0 && lmEnd <= bytes.length) {
      final lm = r.sub(lmLen);
      try {
        _readLayerAndMask(lm);
      } on PsdFormatException catch (e) {
        psd.warnings.add('layers: ${e.message}');
      } on RangeError catch (e) {
        psd.warnings.add('layers: $e');
      }
    } else if (lmEnd > bytes.length) {
      psd.warnings.add('layer section truncated');
      r.offset = bytes.length;
    }

    if (opt.composite && r.remaining > 2) {
      try {
        _readComposite();
      } on Object catch (e) {
        psd.warnings.add('composite: $e');
      }
    }
    return psd;
  }

  // ---------------------------------------------------------------------
  // Image resources

  void _readResources(PsdReader s) {
    while (s.remaining >= 12) {
      final sig = s.sig();
      if (sig != '8BIM' &&
          sig != 'MeSa' &&
          sig != 'AgHg' &&
          sig != 'PHUT' &&
          sig != 'DCSR') {
        break;
      }
      final id = s.u16();
      s.pascal(2);
      final len = s.u32();
      if (len > s.remaining) break;
      final data = s.sub(len);
      if (len.isOdd && s.remaining > 0) s.skip(1);
      try {
        switch (id) {
          case 1005: // ResolutionInfo: 16.16 hRes, unit, widthUnit, vRes...
            final h = data.fixed1616();
            final unit = data.u16();
            psd.dpi = unit == 2 ? h * 2.54 : h;
          case 1032: // Grid and guides
            data.u32();
            data.u32();
            data.u32();
            final n = data.u32();
            for (var i = 0; i < n; i++) {
              final pos = data.i32() / 32;
              final dir = data.u8();
              psd.guides.add((dir == 0, pos));
            }
          case 1037: // Global light angle
            psd.globalAngle = data.i32().toDouble();
          case 1049: // Global altitude
            psd.globalAltitude = data.i32().toDouble();
          case 1039:
            psd.iccProfile = Uint8List.fromList(data.take(data.remaining));
        }
      } on PsdFormatException {
        // Ignore a malformed resource.
      }
    }
  }

  // ---------------------------------------------------------------------
  // Layers

  void _readLayerAndMask(PsdReader s) {
    final infoLen = large ? s.u64() : s.u32();
    if (infoLen > 0) {
      final info = s.sub(math.min(infoLen, s.remaining));
      _readLayerInfo(info);
    }
    if (s.remaining >= 4) {
      final gLen = s.u32();
      s.skip(math.min(gLen, s.remaining));
    }
    // Document-level additional info (Lr16/Lr32 layers, linked files...).
    while (s.remaining >= 12) {
      while (s.remaining > 0 && s.bytes[s.offset] == 0) {
        s.skip(1);
      }
      if (s.remaining < 12) break;
      final block = _readInfoBlock(s);
      if (block == null) break;
      final (key, data) = block;
      switch (key) {
        case 'Lr16':
        case 'Lr32':
        case 'Layr':
          if (psd.layers.isEmpty) _readLayerInfo(data);
        case 'Mtrn':
        case 'Mt16':
        case 'Mt32':
          // "Saving merged transparency": the composite has an alpha channel.
          globalAlpha = true;
        case 'lnk2':
        case 'lnkD':
        case 'lnk3':
        case 'lnkE':
          _readLinkedFiles(data);
        case 'Patt':
        case 'Pat2':
        case 'Pat3':
          _readPatterns(data);
      }
    }
  }

  /// A list of patterns: each a length (padded to 4) and a pattern record
  /// (version, image mode, size, name, id, colour table, then its channels
  /// as a virtual memory array list).
  void _readPatterns(PsdReader s) {
    while (s.remaining >= 4) {
      final len = s.u32();
      if (len == 0 || len > s.remaining) break;
      final body = s.sub(len);
      s.skip(math.min((4 - len % 4) % 4, s.remaining));
      try {
        final p = _readPattern(body);
        if (p != null) psd.patterns[p.id] = p;
      } on Object {
        psd.warnings.add('pattern');
      }
    }
  }

  PsdPattern? _readPattern(PsdReader s) {
    if (s.u32() != 1) return null;
    final mode = s.u32();
    s.skip(4); // size (point), repeated in the array's rectangle
    final name = s.unicode();
    final id = s.pascal(1);
    List<int>? table;
    if (mode == PsdColorMode.indexed) {
      table = s.take(768).toList();
      s.skip(4);
    }
    if (s.u32() != 3) return null;
    final list = s.sub(s.u32());
    final top = list.u32(), left = list.u32();
    final bottom = list.u32(), right = list.u32();
    final w = right - left, h = bottom - top;
    if (w <= 0 || h <= 0 || w * h > 4096 * 4096) return null;
    final count = list.u32();
    final planes = <Uint8List>[];
    for (var i = 0; i < count + 2 && list.remaining >= 4; i++) {
      if (list.u32() == 0) continue; // not written
      final clen = list.u32();
      if (clen == 0) continue;
      final c = list.sub(clen);
      final depth = c.u32();
      final ct = c.u32(), cl = c.u32(), cb = c.u32(), cr = c.u32();
      c.skip(2); // pixel depth
      final compression = c.u8();
      final cw = cr - cl, ch = cb - ct;
      final data = c.take(c.remaining);
      if (cw != w || ch != h || (depth != 8 && depth != 16)) continue;
      final bpv = depth ~/ 8;
      final raw = Uint8List(w * h * bpv);
      if (compression == 1) {
        final r = PsdReader(data);
        final counts = [for (var y = 0; y < h; y++) r.u16()];
        var pos = r.offset;
        for (var y = 0; y < h; y++) {
          _unpackBits(
            data,
            pos,
            math.min(pos + counts[y], data.length),
            raw,
            y * w * bpv,
            w * bpv,
          );
          pos += counts[y];
        }
      } else if (compression == 0) {
        raw.setRange(0, math.min(raw.length, data.length), data);
      } else {
        final z = const ZLibDecoder().decodeBytes(data);
        raw.setRange(0, math.min(raw.length, z.length), z);
      }
      if (bpv == 1) {
        planes.add(raw);
      } else {
        planes.add(
          Uint8List.fromList([for (var j = 0; j < w * h; j++) raw[j * 2]]),
        );
      }
    }
    final colours = switch (mode) {
      PsdColorMode.grayscale || PsdColorMode.indexed => 1,
      PsdColorMode.cmyk => 4,
      _ => 3,
    };
    if (planes.length < colours) return null;
    final n = w * h;
    final out = Uint8List(n * 4);
    final alpha = planes.length > colours ? planes[colours] : null;
    final conv = opt.cmyk ?? naiveCmykToRgb;
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      int r, g, b;
      switch (mode) {
        case PsdColorMode.grayscale:
          r = g = b = planes[0][i];
        case PsdColorMode.indexed:
          final k = planes[0][i] * 3;
          r = table![k];
          g = table[k + 1];
          b = table[k + 2];
        case PsdColorMode.cmyk:
          (r, g, b) = conv(
            255 - planes[0][i],
            255 - planes[1][i],
            255 - planes[2][i],
            255 - planes[3][i],
          );
        default:
          r = planes[0][i];
          g = planes[1][i];
          b = planes[2][i];
      }
      out[o] = r;
      out[o + 1] = g;
      out[o + 2] = b;
      out[o + 3] = alpha?[i] ?? 255;
    }
    return PsdPattern(id, name, w, h, out);
  }

  static const _largeKeys = {
    'LMsk',
    'Lr16',
    'Lr32',
    'Layr',
    'Mt16',
    'Mt32',
    'Mtrn',
    'Alph',
    'FMsk',
    'lnk2',
    'FEid',
    'FXid',
    'PxSD',
    'cinf',
    'lnk3',
    'lnkE',
    'pths',
    'extd',
    'extn',
    'FELS',
    'artd',
  };

  /// Reads `8BIM key length data`; returns null when no signature is found.
  (String, PsdReader)? _readInfoBlock(PsdReader s) {
    var sig = s.sig();
    if (sig != '8BIM' && sig != '8B64') {
      // Some writers misalign by a byte or two: look around.
      final at = s.offset - 4;
      var found = false;
      for (final d in const [1, -1, 2, -2, 3, -3]) {
        final o = at + d;
        if (o < 0 || o + 4 > s.end) continue;
        final t = String.fromCharCodes(s.bytes, o, o + 4);
        if (t == '8BIM' || t == '8B64') {
          s.offset = o + 4;
          sig = t;
          found = true;
          break;
        }
      }
      if (!found) return null;
    }
    final key = s.sig();
    var wide = sig == '8B64' || (large && _largeKeys.contains(key));
    if (large &&
        sig == '8BIM' &&
        const {
          'lnk3',
          'lnkE',
          'pths',
          'extd',
          'extn',
          'FELS',
          'artd',
        }.contains(key) &&
        s.remaining >= 8) {
      final hi = ByteData.sublistView(s.bytes).getUint32(s.offset);
      final next = ByteData.sublistView(s.bytes).getUint32(s.offset + 4);
      final nextIsSig = next == 0x3842494d || next == 0x38423634;
      wide = hi == 0 && !nextIsSig;
    }
    var len = wide ? s.u64() : s.u32();
    if (len > s.remaining) len = s.remaining;
    final data = s.sub(len);
    if (len.isOdd && s.remaining > 0) s.skip(1);
    return (key, data);
  }

  void _readLayerInfo(PsdReader s) {
    var count = s.i16();
    if (count < 0) {
      globalAlpha = true;
      count = -count;
    }
    final records = <(PsdLayer, List<_Channel>, PsdMask?)>[];
    for (var i = 0; i < count; i++) {
      records.add(_readLayerRecord(s));
    }
    for (final (layer, channels, realMask) in records) {
      for (final c in channels) {
        final start = s.offset;
        if (c.length >= 2 && start + c.length <= s.end) {
          c.compression = s.u16();
          if (c.length > 2) c.data = s.take(c.length - 2);
        }
        s.offset = math.min(start + c.length, s.end);
      }
      // Groups have no pixels but may have a mask.
      if (opt.layerPixels && layer.section != PsdSection.divider) {
        try {
          _decodeLayer(layer, channels, realMask);
        } on Object catch (e) {
          psd.warnings.add('pixels of "${layer.name}": $e');
        }
      }
    }

    // Build the tree. Records go bottom → top; a divider opens a group (read
    // from the top it closes one).
    final root = <PsdLayer>[];
    final stack = <List<PsdLayer>>[root];
    for (var i = records.length - 1; i >= 0; i--) {
      final l = records[i].$1;
      if (l.isGroup) {
        stack.last.add(l);
        stack.add(l.children);
      } else if (l.section == PsdSection.divider) {
        if (stack.length > 1) stack.removeLast();
      } else {
        stack.last.add(l);
      }
    }
    psd.layers
      ..clear()
      ..addAll(root);
  }

  (PsdLayer, List<_Channel>, PsdMask?) _readLayerRecord(PsdReader s) {
    final l = PsdLayer()
      ..top = s.i32()
      ..left = s.i32()
      ..bottom = s.i32()
      ..right = s.i32();
    final nch = s.u16();
    final channels = <_Channel>[];
    for (var i = 0; i < nch; i++) {
      final id = s.i16();
      final len = large ? s.u64() : s.u32();
      channels.add(_Channel(id, len));
    }
    s.expectSig('8BIM');
    l.blendKey = s.sig();
    l.opacity = s.u8();
    l.clipping = s.u8() == 1;
    final flags = s.u8();
    l.transparencyProtected = flags & 1 != 0;
    l.hidden = flags & 2 != 0;
    s.skip(1);
    final extra = s.sub(s.u32());
    PsdMask? realMask;
    // Mask data.
    final maskLen = extra.u32();
    if (maskLen > 0) {
      final m = extra.sub(maskLen);
      realMask = _readMask(m, l);
    }
    // Blending ranges.
    extra.skip(math.min(extra.u32(), extra.remaining));
    l.name = extra.pascal(1);
    // Names are supposed to be padded to 4; some files aren't.
    while (extra.remaining > 4) {
      final t = String.fromCharCodes(
        extra.bytes,
        extra.offset,
        extra.offset + 4,
      );
      if (t == '8BIM' || t == '8B64') break;
      extra.skip(1);
    }
    while (extra.remaining >= 12) {
      final block = _readInfoBlock(extra);
      if (block == null) break;
      final (key, data) = block;
      l.info[key] = Uint8List.fromList(
        data.bytes.sublist(data.offset, data.end),
      );
      try {
        _readLayerInfoBlock(l, key, data);
      } on Object catch (e) {
        psd.warnings.add('"${l.name}" $key: $e');
      }
    }
    return (l, channels, realMask);
  }

  PsdMask? _readMask(PsdReader m, PsdLayer l) {
    final mask = PsdMask()
      ..top = m.i32()
      ..left = m.i32()
      ..bottom = m.i32()
      ..right = m.i32()
      ..defaultColor = m.u8();
    final flags = m.u8();
    mask
      ..relative = flags & 1 != 0
      ..disabled = flags & 2 != 0
      ..fromVector = flags & 8 != 0;
    l.mask = mask;
    PsdMask? real;
    bool paramsLayout(int at, int left) {
      if (left < 1) return false;
      final p = m.bytes[at];
      if (p & 0xf0 != 0) return false;
      final size =
          1 +
          (p & 1 != 0 ? 1 : 0) +
          (p & 2 != 0 ? 8 : 0) +
          (p & 4 != 0 ? 1 : 0) +
          (p & 8 != 0 ? 8 : 0);
      return left >= size && left - size <= 3;
    }

    var hasReal = m.remaining >= 18;
    if (hasReal && flags & 16 != 0) {
      if (paramsLayout(m.offset, m.remaining)) {
        hasReal = false;
      }
    }
    if (hasReal) {
      final rf = m.u8();
      real = PsdMask()
        ..relative = rf & 1 != 0
        ..disabled = rf & 2 != 0
        ..defaultColor = m.u8()
        ..top = m.i32()
        ..left = m.i32()
        ..bottom = m.i32()
        ..right = m.i32();
    }
    if (flags & 16 != 0 && m.remaining >= 1) {
      final p = m.u8();
      if (p & 1 != 0) mask.density = m.u8() / 255;
      if (p & 2 != 0) mask.feather = m.f64();
      if (p & 4 != 0) m.u8();
      if (p & 8 != 0) m.f64();
    }
    return real;
  }

  void _readLayerInfoBlock(PsdLayer l, String key, PsdReader d) {
    switch (key) {
      case 'luni':
        final n = d.unicode();
        if (n.isNotEmpty) l.name = n;
      case 'lsct':
      case 'lsdk':
        final t = d.u32();
        l.section = switch (t) {
          1 => PsdSection.openFolder,
          2 => PsdSection.closedFolder,
          3 => PsdSection.divider,
          _ => PsdSection.none,
        };
        if (d.remaining >= 8) {
          d.sig();
          l.sectionBlendKey = d.sig();
        }
      case 'iOpa':
        l.fillOpacity = d.u8();
      case 'lspf':
        l.locks = d.u32();
      case 'lyid':
        l.id = d.u32();
      case 'clbl':
        l.blendClipped = d.u8() != 0;
      case 'infx':
        l.blendInterior = d.u8() != 0;
      case 'TySh':
        l.text = _readText(d);
      case 'SoLd':
      case 'SoLE':
        _readSoLd(l, d, external: key == 'SoLE');
      case 'PlLd':
        _readPlLd(l, d);
      case 'lfx2':
      case 'lmfx':
        d.u32();
        final desc = readVersionedDescriptor(d);
        if (key == 'lfx2' || l.effects == null) l.effects = desc;
      case 'SoCo':
      case 'GdFl':
      case 'PtFl':
        l.fill = (key, readVersionedDescriptor(d));
      case 'vscg':
        final k = d.sig();
        l.fill = (k, readVersionedDescriptor(d));
      case 'vstk':
        l.vectorStroke = readVersionedDescriptor(d);
      case 'vmsk':
      case 'vsms':
        l.vectorMask = _readVectorMask(d);
      case 'levl' ||
          'curv' ||
          'hue2' ||
          'hue ' ||
          'brit' ||
          'blnc' ||
          'blwh' ||
          'phfl' ||
          'mixr' ||
          'clrL' ||
          'nvrt' ||
          'post' ||
          'thrs' ||
          'grdm' ||
          'selc' ||
          'expA' ||
          'vibA':
        l.adjustmentKey = key;
    }
  }

  PsdVectorMask _readVectorMask(PsdReader d) {
    d.u32(); // version 3
    final flags = d.u32();
    final vm = PsdVectorMask()
      ..invert = flags & 1 != 0
      ..notLinked = flags & 2 != 0
      ..disabled = flags & 4 != 0;
    PsdSubpath? cur;
    final w = psd.width.toDouble(), h = psd.height.toDouble();
    while (d.remaining >= 26) {
      final sel = d.u16();
      switch (sel) {
        case 0:
        case 3:
          d.u16();
          final op = d.i16();
          final f = d.u16();
          d.skip(18);
          cur = PsdSubpath(closed: sel == 0, operation: op, nonZero: f == 2);
          vm.paths.add(cur);
        case 1:
        case 2:
        case 4:
        case 5:
          (double, double) pt() {
            final y = d.fixed824() * h;
            final x = d.fixed824() * w;
            return (x, y);
          }
          final a = pt(), b = pt(), c = pt();
          cur?.knots.add(PsdKnot(a, b, c, linked: sel == 1 || sel == 4));
        case 8:
          vm.fillStartsWithAllPixels = d.u16() != 0;
          d.skip(22);
        default:
          d.skip(24);
      }
    }
    return vm;
  }

  PsdText _readText(PsdReader d) {
    d.i16();
    final transform = [for (var i = 0; i < 6; i++) d.f64()];
    d.i16();
    final textDesc = readVersionedDescriptor(d);
    d.i16();
    final warp = readVersionedDescriptor(d);
    final bounds = <double>[];
    for (var i = 0; i < 4 && d.remaining >= 4; i++) {
      bounds.add(d.f32());
    }
    final raw = textDesc.raw('EngineData');
    final engine = raw == null ? <String, Object?>{} : parseEngineData(raw);
    final t = PsdText(
      transform: transform,
      textDescriptor: textDesc,
      warpDescriptor: warp,
      engine: engine,
      bounds: bounds,
    );
    t.warpStyle = warp.enumValue('warpStyle') ?? 'warpNone';
    _decodeEngine(t, textDesc.text('Txt '));
    return t;
  }

  void _decodeEngine(PsdText t, String? descText) {
    final e = t.engine;
    var text =
        (edGet(e, ['EngineDict', 'Editor', 'Text']) as String?) ??
        descText ??
        '';
    // The engine text ends with a paragraph break that isn't part of the
    // layer's text.
    if (text.endsWith('\r')) text = text.substring(0, text.length - 1);
    t.text = text.replaceAll('\r', '\n').replaceAll('\u0003', '\n');

    final fontSet = edGet(e, ['ResourceDict', 'FontSet']);
    if (fontSet is List) {
      for (final f in fontSet) {
        t.fonts.add((edGet(f, ['Name']) as String?) ?? '');
      }
    }
    final runs = edGet(e, ['EngineDict', 'StyleRun', 'RunArray']);
    final lens = edGet(e, ['EngineDict', 'StyleRun', 'RunLengthArray']);
    final defStyle = edGet(e, [
      'ResourceDict',
      'StyleSheetSet',
      0,
      'StyleSheetData',
    ]);
    if (runs is List && lens is List) {
      for (var i = 0; i < runs.length && i < lens.length; i++) {
        final s = PsdStyleRun((lens[i] as num).toInt());
        final data = edGet(runs[i], ['StyleSheet', 'StyleSheetData']);
        Object? get(String k) =>
            (data is Map ? data[k] : null) ??
            (defStyle is Map ? defStyle[k] : null);
        final font = get('Font');
        if (font is num && font.toInt() < t.fonts.length) {
          s.font = t.fonts[font.toInt()];
        }
        s.size = (get('FontSize') as num?)?.toDouble();
        s.fauxBold = get('FauxBold') == true;
        s.fauxItalic = get('FauxItalic') == true;
        s.underline = get('Underline') == true;
        s.strike = get('Strikethrough') == true;
        s.autoLeading = get('AutoLeading') != false;
        s.leading = (get('Leading') as num?)?.toDouble();
        s.tracking = (get('Tracking') as num?)?.toDouble() ?? 0;
        final fc = get('FillColor');
        final vals = fc is Map ? fc['Values'] : null;
        if (vals is List && vals.length >= 4) {
          int ch(Object? v) =>
              (((v as num?)?.toDouble() ?? 0) * 255).round().clamp(0, 255);
          s.color =
              (ch(vals[0]) << 24) |
              (ch(vals[1]) << 16) |
              (ch(vals[2]) << 8) |
              ch(vals[3]);
        }
        t.styles.add(s);
      }
    }
    final pruns = edGet(e, ['EngineDict', 'ParagraphRun', 'RunArray']);
    final plens = edGet(e, ['EngineDict', 'ParagraphRun', 'RunLengthArray']);
    if (pruns is List && plens is List) {
      for (var i = 0; i < pruns.length && i < plens.length; i++) {
        final j = edGet(pruns[i], [
          'ParagraphSheet',
          'Properties',
          'Justification',
        ]);
        t.paragraphs.add(
          PsdParagraphRun((plens[i] as num).toInt(), (j as num?)?.toInt() ?? 0),
        );
      }
    }
    final shape = edGet(e, [
      'EngineDict',
      'Rendered',
      'Shapes',
      'Children',
      0,
      'Cookie',
      'Photoshop',
    ]);
    if (shape is Map && shape['ShapeType'] == 1) {
      final bb = shape['BoxBounds'];
      if (bb is List && bb.length == 4) {
        t.box = [for (final v in bb) (v as num).toDouble()];
      }
    }
    final dir = edGet(e, [
      'EngineDict',
      'Rendered',
      'Shapes',
      'WritingDirection',
    ]);
    if (dir is num) t.orientation = dir.toInt();
  }

  void _readSoLd(PsdLayer l, PsdReader d, {required bool external}) {
    d.sig(); // soLD
    d.u32(); // version
    final desc = readVersionedDescriptor(d);
    final trnf = desc.list('Trnf');
    final corners = [for (final v in trnf ?? const <PsdItem>[]) v.number ?? 0];
    final p =
        PsdPlaced(
            id: desc.text('Idnt') ?? '',
            corners: corners.length == 8 ? corners : _boundsCorners(l),
          )
          ..placedId = desc.text('placed')
          ..type = desc.integer('Type') ?? 2
          ..external = external
          ..descriptor = desc;
    final size = desc.obj('Sz  ');
    if (size != null) {
      p.width = size.number('Wdth');
      p.height = size.number('Hght');
    }
    final warp = desc.obj('warp');
    final style = warp?.enumValue('warpStyle');
    p.hasWarp =
        (style != null && style != 'warpNone' && !_identityWarp(warp!)) ||
        desc.has('quiltWarp');
    final na = desc.list('nonAffineTransform');
    if (na != null && na.length == 8 && corners.length == 8) {
      for (var i = 0; i < 8; i++) {
        if (((na[i].number ?? 0) - corners[i]).abs() > 0.01) {
          p.hasPerspective = true;
          break;
        }
      }
    }
    final fx = desc.obj('filterFX');
    p.hasFilters = (fx?.list('filterFXList')?.isNotEmpty ?? false);
    l.placed = p;
  }

  /// A custom warp whose mesh was never moved.
  static bool _identityWarp(PsdDescriptor warp) {
    if (warp.enumValue('warpStyle') != 'warpCustom') return false;
    final raw = warp.obj('customEnvelopeWarp')?.raw('meshPoints');
    if (raw == null) return true;
    final pts = readObjectArray(raw);
    final hs = pts['Hrzn'], vs = pts['Vrtc'];
    final b = warp.obj('bounds');
    if (hs == null || vs == null || hs.length != 16 || vs.length != 16) {
      return true;
    }
    final l = b?.number('Left') ?? 0, t = b?.number('Top ') ?? 0;
    final w = (b?.number('Rght') ?? 1) - l, h = (b?.number('Btom') ?? 1) - t;
    for (var i = 0; i < 16; i++) {
      final ex = l + w * (i % 4) / 3, ey = t + h * (i ~/ 4) / 3;
      if ((hs[i] - ex).abs() > 0.01 || (vs[i] - ey).abs() > 0.01) return false;
    }
    return true;
  }

  void _readPlLd(PsdLayer l, PsdReader d) {
    if (l.placed != null) return; // SoLd has the richer data
    d.sig();
    d.i32();
    final id = d.pascal(1);
    d.i32();
    d.i32();
    d.i32();
    final type = d.i32();
    final corners = [for (var i = 0; i < 8; i++) d.f64()];
    l.placed = PsdPlaced(id: id, corners: corners)..type = type;
  }

  List<double> _boundsCorners(PsdLayer l) => [
    l.left.toDouble(),
    l.top.toDouble(),
    l.right.toDouble(),
    l.top.toDouble(),
    l.right.toDouble(),
    l.bottom.toDouble(),
    l.left.toDouble(),
    l.bottom.toDouble(),
  ];

  void _readLinkedFiles(PsdReader d) {
    while (d.remaining > 8) {
      var size = d.u64();
      final start = d.offset;
      if (size > d.remaining) break;
      try {
        final type = d.sig();
        final version = d.i32();
        final id = d.pascal(1);
        final name = d.unicode();
        final fileType = d.sig();
        d.sig(); // creator
        final dataSize = d.u64();
        if (d.u8() != 0) readVersionedDescriptor(d);
        if (type == 'liFE') readVersionedDescriptor(d);
        final f = PsdLinkedFile(id: id, name: name)
          ..kind = type
          ..fileType = fileType;
        if (type == 'liFE' && version > 3) {
          d.skip(4 + 4 + 8);
        }
        final fileSize = type == 'liFE' ? d.u64() : 0;
        if (type == 'liFD' && dataSize <= d.remaining) {
          f.data = Uint8List.fromList(d.take(dataSize));
        } else if (type == 'liFE' && version == 2 && fileSize <= d.remaining) {
          // Version-2 external links still carry a copy of the file.
          if (version >= 5) d.unicode();
          f.data = Uint8List.fromList(d.take(fileSize));
        }
        psd.linkedFiles[id] = f;
      } on Object catch (e) {
        psd.warnings.add('linked file: $e');
      }
      while (size % 4 != 0) {
        size++;
      }
      d.offset = math.min(start + size, d.end);
    }
  }

  // ---------------------------------------------------------------------
  // Pixels

  int get _bpv => psd.depth == 16 ? 2 : (psd.depth == 32 ? 4 : 1);

  /// Decompresses one channel into big-endian raw samples (w × h × bpv).
  Uint8List _decompress(
    Uint8List data,
    int compression,
    int w,
    int h, {
    int? rowBytesOverride,
  }) {
    final bpv = _bpv;
    final rowBytes = rowBytesOverride ?? w * bpv;
    final out = Uint8List(rowBytes * h);
    switch (compression) {
      case 0:
        out.setRange(0, math.min(out.length, data.length), data);
      case 1:
        final s = PsdReader(data);
        final counts = [for (var y = 0; y < h; y++) large ? s.u32() : s.u16()];
        var pos = s.offset;
        for (var y = 0; y < h; y++) {
          _unpackBits(
            data,
            pos,
            math.min(pos + counts[y], data.length),
            out,
            y * rowBytes,
            rowBytes,
          );
          pos += counts[y];
        }
      case 2:
      case 3:
        final raw = const ZLibDecoder().decodeBytes(data);
        if (compression == 2) {
          out.setRange(0, math.min(out.length, raw.length), raw);
        } else {
          _unpredict(raw, out, w, h, bpv);
        }
      default:
        throw PsdFormatException('compression $compression');
    }
    return out;
  }

  void _unpredict(Uint8List raw, Uint8List out, int w, int h, int bpv) {
    if (bpv == 1) {
      for (var y = 0; y < h; y++) {
        var prev = 0;
        final o = y * w;
        for (var x = 0; x < w && o + x < raw.length; x++) {
          prev = (prev + raw[o + x]) & 0xff;
          out[o + x] = prev;
        }
      }
    } else if (bpv == 2) {
      for (var y = 0; y < h; y++) {
        var prev = 0;
        final o = y * w * 2;
        for (var x = 0; x < w && o + x * 2 + 1 < raw.length; x++) {
          final v = (raw[o + x * 2] << 8) | raw[o + x * 2 + 1];
          prev = (prev + v) & 0xffff;
          out[o + x * 2] = prev >> 8;
          out[o + x * 2 + 1] = prev & 0xff;
        }
      }
    } else {
      final rb = w * 4;
      for (var y = 0; y < h; y++) {
        final o = y * rb;
        if (o + rb > raw.length) break;
        for (var x = 1; x < rb; x++) {
          raw[o + x] = (raw[o + x] + raw[o + x - 1]) & 0xff;
        }
        for (var x = 0; x < w; x++) {
          out[o + x * 4] = raw[o + x];
          out[o + x * 4 + 1] = raw[o + w + x];
          out[o + x * 4 + 2] = raw[o + 2 * w + x];
          out[o + x * 4 + 3] = raw[o + 3 * w + x];
        }
      }
    }
  }

  static void _unpackBits(
    Uint8List src,
    int pos,
    int end,
    Uint8List out,
    int o,
    int len,
  ) {
    final stop = o + len;
    while (pos < end && o < stop) {
      var n = src[pos++];
      if (n > 127) n -= 256;
      if (n >= 0) {
        final c = math.min(n + 1, math.min(end - pos, stop - o));
        out.setRange(o, o + c, src, pos);
        pos += n + 1;
        o += c;
      } else if (n != -128) {
        if (pos >= end) break;
        final v = src[pos++];
        final c = math.min(1 - n, stop - o);
        out.fillRange(o, o + c, v);
        o += c;
      }
    }
  }

  static final Uint8List _linToSrgb = () {
    final t = Uint8List(4097);
    for (var i = 0; i <= 4096; i++) {
      final v = i / 4096;
      final s = v <= 0.0031308
          ? v * 12.92
          : 1.055 * math.pow(v, 1 / 2.4) - 0.055;
      t[i] = (s * 255).round().clamp(0, 255);
    }
    return t;
  }();

  /// Converts raw samples to 8 bits; [color] applies linear→sRGB for 32-bit.
  Uint8List _to8(Uint8List raw, int count, {bool color = true}) {
    switch (psd.depth) {
      case 8:
        return raw.length == count ? raw : Uint8List.sublistView(raw, 0, count);
      case 16:
        final out = Uint8List(count);
        for (var i = 0; i < count; i++) {
          out[i] = raw[i * 2];
        }
        return out;
      case 32:
        final out = Uint8List(count);
        final v = ByteData.sublistView(raw);
        for (var i = 0; i < count; i++) {
          final f = v.getFloat32(i * 4);
          final c = f.isNaN ? 0.0 : f.clamp(0.0, 1.0);
          out[i] = color ? _linToSrgb[(c * 4096).round()] : (c * 255).round();
        }
        return out;
      default:
        return raw;
    }
  }

  void _decodeLayer(PsdLayer l, List<_Channel> channels, PsdMask? realMask) {
    final w = l.width, h = l.height;
    final planes = <int, Uint8List>{};
    for (final c in channels) {
      final data = c.data;
      if (data == null) continue;
      int cw = w, ch = h;
      if (c.id == -2) {
        final m = l.mask;
        if (m == null) continue;
        cw = m.width;
        ch = m.height;
      } else if (c.id == -3) {
        if (realMask == null) continue;
        cw = realMask.width;
        ch = realMask.height;
      }
      if (cw <= 0 || ch <= 0) continue;
      final raw = _decompress(data, c.compression, cw, ch);
      planes[c.id] = _to8(raw, cw * ch, color: c.id >= 0);
    }
    // Prefer the user mask; fall back to the real mask (vector + user).
    final m = l.mask;
    if (m != null) {
      if (planes[-2] != null) {
        m.data = planes[-2];
      } else if (realMask != null && planes[-3] != null) {
        m
          ..top = realMask.top
          ..left = realMask.left
          ..bottom = realMask.bottom
          ..right = realMask.right
          ..defaultColor = realMask.defaultColor
          ..data = planes[-3];
      }
      if (m.width == 0 || m.height == 0) {
        // An empty user mask with default 255 hides nothing.
        if (m.defaultColor == 255) l.mask = null;
      }
    }
    if (w <= 0 || h <= 0) return;
    final hasColor = planes.keys.any((k) => k >= 0);
    if (!hasColor && planes[-1] == null) return;
    l.rgba = _compose(w, h, planes, planes[-1]);
  }

  /// Builds RGBA from colour planes (by channel id) and an alpha plane.
  Uint8List _compose(
    int w,
    int h,
    Map<int, Uint8List> planes,
    Uint8List? alpha,
  ) {
    final n = w * h;
    final out = Uint8List(n * 4);
    Uint8List plane(int id) => planes[id] ?? Uint8List(n);
    switch (psd.colorMode) {
      case PsdColorMode.rgb:
        final r = plane(0), g = plane(1), b = plane(2);
        for (var i = 0, o = 0; i < n; i++, o += 4) {
          out[o] = r[i];
          out[o + 1] = g[i];
          out[o + 2] = b[i];
        }
      case PsdColorMode.cmyk:
        final conv = opt.cmyk ?? naiveCmykToRgb;
        final c = plane(0), m = plane(1), y = plane(2);
        final k = planes[3] ?? (Uint8List(n)..fillRange(0, n, 255));
        final cache = <int, (int, int, int)>{};
        for (var i = 0, o = 0; i < n; i++, o += 4) {
          // PSD stores CMYK inverted (255 = no ink).
          final cc = 255 - c[i],
              mm = 255 - m[i],
              yy = 255 - y[i],
              kk = 255 - k[i];
          final key = (cc << 24) | (mm << 16) | (yy << 8) | kk;
          final rgb = cache[key] ??= conv(cc, mm, yy, kk);
          out[o] = rgb.$1;
          out[o + 1] = rgb.$2;
          out[o + 2] = rgb.$3;
          if (cache.length > 65536) cache.clear();
        }
      case PsdColorMode.lab:
        final lp = plane(0), ap = plane(1), bp = plane(2);
        for (var i = 0, o = 0; i < n; i++, o += 4) {
          final (r, g, b) = _labToRgb(
            lp[i] * 100 / 255,
            ap[i] - 128.0,
            bp[i] - 128.0,
          );
          out[o] = r;
          out[o + 1] = g;
          out[o + 2] = b;
        }
      case PsdColorMode.indexed:
        final p = plane(0);
        final pal = palette;
        for (var i = 0, o = 0; i < n; i++, o += 4) {
          final c = pal != null ? pal[p[i]] : (p[i], p[i], p[i]);
          out[o] = c.$1;
          out[o + 1] = c.$2;
          out[o + 2] = c.$3;
        }
      default: // grayscale, duotone, multichannel, bitmap
        final p = plane(0);
        final t = psd.colorMode == PsdColorMode.bitmap ? null : grayToSrgb;
        for (var i = 0, o = 0; i < n; i++, o += 4) {
          out[o] = out[o + 1] = out[o + 2] = t == null ? p[i] : t[p[i]];
        }
    }
    for (var i = 0, o = 3; i < n; i++, o += 4) {
      out[o] = alpha == null ? 255 : alpha[i];
    }
    rgbToSrgb?.convert(out);
    return out;
  }

  static (int, int, int) _labToRgb(double l, double a, double b) {
    var y = (l + 16) / 116;
    var x = a / 500 + y;
    var z = y - b / 200;
    double f(double t) =>
        t * t * t > 0.008856 ? t * t * t : (t - 16 / 116) / 7.787;
    // D50 reference white, then Bradford-adapted D50 → sRGB matrix.
    x = 0.96422 * f(x);
    y = 1.0 * f(y);
    z = 0.82521 * f(z);
    var r = 3.1338561 * x - 1.6168667 * y - 0.4906146 * z;
    var g = -0.9787684 * x + 1.9161415 * y + 0.0334540 * z;
    var bl = 0.0719453 * x - 0.2289914 * y + 1.4052427 * z;
    int enc(double c) {
      final v = c <= 0.0031308
          ? 12.92 * c
          : 1.055 * math.pow(c, 1 / 2.4) - 0.055;
      return (v * 255).round().clamp(0, 255);
    }

    return (enc(r), enc(g), enc(bl));
  }

  void _readComposite() {
    final compression = r.u16();
    final w = psd.width, h = psd.height;
    final colorCount = switch (psd.colorMode) {
      PsdColorMode.rgb || PsdColorMode.lab => 3,
      PsdColorMode.cmyk => 4,
      _ => 1,
    };
    final hasAlpha = globalAlpha && psd.channels > colorCount;
    final use = math.min(psd.channels, colorCount + (hasAlpha ? 1 : 0));
    final bitmap = psd.colorMode == PsdColorMode.bitmap;
    final rowBytes = bitmap ? (w + 7) >> 3 : w * _bpv;
    final planes = <int, Uint8List>{};
    if (compression == 1) {
      final counts = <int>[];
      for (var i = 0; i < psd.channels * h; i++) {
        counts.add(large ? r.u32() : r.u16());
      }
      var pos = r.offset;
      for (var c = 0; c < use; c++) {
        final raw = Uint8List(rowBytes * h);
        for (var y = 0; y < h; y++) {
          final len = counts[c * h + y];
          _unpackBits(
            bytes,
            pos,
            math.min(pos + len, bytes.length),
            raw,
            y * rowBytes,
            rowBytes,
          );
          pos += len;
        }
        planes[c] = raw;
      }
    } else if (compression == 0) {
      for (var c = 0; c < use; c++) {
        final size = rowBytes * h;
        final raw = Uint8List(size);
        final avail = math.max(0, math.min(size, bytes.length - r.offset));
        raw.setRange(0, avail, bytes, r.offset);
        r.offset += size;
        planes[c] = raw;
      }
    } else {
      // ZIP composites are rare; inflate the whole block channel by channel.
      final raw = const ZLibDecoder().decodeBytes(r.take(r.remaining));
      final size = rowBytes * h;
      for (var c = 0; c < use && (c + 1) * size <= raw.length; c++) {
        final plane = Uint8List.sublistView(raw, c * size, (c + 1) * size);
        if (compression == 3) {
          final o = Uint8List(size);
          _unpredict(Uint8List.fromList(plane), o, w, h, _bpv);
          planes[c] = o;
        } else {
          planes[c] = plane;
        }
      }
    }
    if (bitmap) {
      final p = planes[0];
      if (p == null) return;
      final gray = Uint8List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final bit = (p[y * rowBytes + (x >> 3)] >> (7 - (x & 7))) & 1;
          gray[y * w + x] = bit == 1 ? 0 : 255;
        }
      }
      psd.composite = _compose(w, h, {0: gray}, null);
      return;
    }
    final n = w * h;
    final conv = <int, Uint8List>{};
    for (var c = 0; c < colorCount; c++) {
      final p = planes[c];
      if (p != null) conv[c] = _to8(p, n);
    }
    final alpha = hasAlpha && planes[colorCount] != null
        ? _to8(planes[colorCount]!, n, color: false)
        : null;
    final rgba = _compose(w, h, conv, alpha);
    if (alpha != null) {
      // The composite is matted with white; undo that.
      for (var i = 0; i < rgba.length; i += 4) {
        final a = rgba[i + 3];
        if (a > 0 && a < 255) {
          for (var j = 0; j < 3; j++) {
            final v = ((rgba[i + j] - 255 + a) * 255 / a).round();
            rgba[i + j] = v.clamp(0, 255);
          }
        }
      }
      psd.compositeHasAlpha = true;
    }
    psd.composite = rgba;
  }
}
