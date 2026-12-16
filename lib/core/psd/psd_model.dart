import 'dart:typed_data';

import 'engine_data.dart';
import 'psd_descriptor.dart';

/// PSD colour modes (header field).
abstract final class PsdColorMode {
  static const bitmap = 0;
  static const grayscale = 1;
  static const indexed = 2;
  static const rgb = 3;
  static const cmyk = 4;
  static const multichannel = 7;
  static const duotone = 8;
  static const lab = 9;

  static String name(int mode) => switch (mode) {
    bitmap => 'Bitmap',
    grayscale => 'Grayscale',
    indexed => 'Indexed',
    rgb => 'RGB',
    cmyk => 'CMYK',
    multichannel => 'Multichannel',
    duotone => 'Duotone',
    lab => 'Lab',
    _ => 'Unknown ($mode)',
  };
}

/// A parsed PSD / PSB file with every pixel converted to 8-bit RGBA.
class PsdFile {
  PsdFile({
    required this.version,
    required this.width,
    required this.height,
    required this.channels,
    required this.depth,
    required this.colorMode,
  });

  /// 1 = PSD, 2 = PSB.
  final int version;
  final int width, height, channels, depth, colorMode;

  bool get isPsb => version == 2;

  double dpi = 72;

  /// Global light for layer styles (resources 1037 / 1049), degrees.
  double globalAngle = 120;
  double globalAltitude = 30;

  /// Guides: `(vertical, position in px)`.
  final List<(bool, double)> guides = [];
  Uint8List? iccProfile;

  /// Top-level layers, topmost first (the order of a layers panel).
  final List<PsdLayer> layers = [];

  /// Embedded / linked smart-object sources keyed by their unique id.
  final Map<String, PsdLinkedFile> linkedFiles = {};

  /// Patterns saved in the file (Pattern Overlay, pattern fills and
  /// strokes) keyed by their id.
  final Map<String, PsdPattern> patterns = {};

  /// Flattened image as RGBA (null if absent or not decoded).
  Uint8List? composite;

  /// True when the composite has real transparency.
  bool compositeHasAlpha = false;

  /// Things the reader skipped or approximated (for the import report).
  final List<String> warnings = [];

  Iterable<PsdLayer> get allLayers sync* {
    Iterable<PsdLayer> walk(List<PsdLayer> list) sync* {
      for (final l in list) {
        yield l;
        yield* walk(l.children);
      }
    }

    yield* walk(layers);
  }
}

/// Group marker of a layer record (`lsct`).
enum PsdSection { none, openFolder, closedFolder, divider }

/// What a layer is, judged from its additional info blocks.
enum PsdLayerKind { pixel, group, text, smartObject, shape, fill, adjustment }

class PsdLayer {
  PsdLayer();

  String name = '';
  int top = 0, left = 0, bottom = 0, right = 0;
  int get width => (right - left).clamp(0, 1 << 30);
  int get height => (bottom - top).clamp(0, 1 << 30);

  String blendKey = 'norm';

  /// 0..255
  int opacity = 255;

  /// 0..255 (`iOpa`).
  int fillOpacity = 255;
  bool clipping = false;
  bool hidden = false;
  bool transparencyProtected = false;

  /// `lspf` bits: 1 transparency, 2 pixels, 4 position, 0x80000000 all.
  int locks = 0;
  int? id;

  PsdSection section = PsdSection.none;
  String? sectionBlendKey;
  final List<PsdLayer> children = [];

  /// RGBA pixels, [width] × [height]; null for empty layers.
  Uint8List? rgba;

  PsdMask? mask;
  PsdVectorMask? vectorMask;
  PsdText? text;
  PsdPlaced? placed;

  /// `lfx2` / `lmfx` object-based effects.
  PsdDescriptor? effects;

  /// Fill layer content (`SoCo` / `GdFl` / `PtFl`): key and descriptor.
  (String, PsdDescriptor)? fill;

  /// Vector stroke of a shape layer (`vstk`).
  PsdDescriptor? vectorStroke;

  /// Adjustment layer key (`levl`, `curv`, `hue2`, ...), if any.
  String? adjustmentKey;

  bool blendClipped = true;
  bool blendInterior = false;

  /// Raw additional-info blocks by key, for diagnostics and passthrough.
  final Map<String, Uint8List> info = {};

  bool get isGroup =>
      section == PsdSection.openFolder || section == PsdSection.closedFolder;

  PsdLayerKind get kind {
    if (isGroup) return PsdLayerKind.group;
    if (text != null) return PsdLayerKind.text;
    if (placed != null) return PsdLayerKind.smartObject;
    if (adjustmentKey != null) return PsdLayerKind.adjustment;
    if (fill != null) {
      return vectorMask != null ? PsdLayerKind.shape : PsdLayerKind.fill;
    }
    return PsdLayerKind.pixel;
  }

  /// The effective blend key (groups store theirs in `lsct`).
  String get effectiveBlendKey => sectionBlendKey ?? blendKey;

  @override
  String toString() => 'PsdLayer($name, $kind, [$left,$top,$right,$bottom])';
}

class PsdMask {
  int top = 0, left = 0, bottom = 0, right = 0;
  int get width => (right - left).clamp(0, 1 << 30);
  int get height => (bottom - top).clamp(0, 1 << 30);

  /// Value outside the rectangle (0 or 255).
  int defaultColor = 255;
  bool disabled = false;
  bool relative = false;
  bool fromVector = false;

  /// 8-bit gray, [width] × [height]; null = only [defaultColor].
  Uint8List? data;

  /// 0..1 / pixels, when set in the mask properties.
  double? density;
  double? feather;
}

/// One bezier knot: control point before, anchor, control point after, in
/// document pixels.
class PsdKnot {
  PsdKnot(this.before, this.anchor, this.after, {this.linked = true});
  final (double, double) before, anchor, after;
  final bool linked;
}

class PsdSubpath {
  PsdSubpath({required this.closed, this.operation = -1, this.nonZero = false});
  final bool closed;

  /// Boolean operation that starts a new path component: -1 = same component
  /// as the previous subpath, 0 exclude (xor), 1 combine, 2 subtract,
  /// 3 intersect.
  final int operation;
  final bool nonZero;
  final List<PsdKnot> knots = [];
}

class PsdVectorMask {
  bool invert = false, notLinked = false, disabled = false;
  bool fillStartsWithAllPixels = false;
  final List<PsdSubpath> paths = [];
}

/// A style run of a text layer.
class PsdStyleRun {
  PsdStyleRun(this.length);
  int length;
  String? font;
  double? size;
  bool fauxBold = false, fauxItalic = false;
  bool underline = false, strike = false;
  bool autoLeading = true;
  double? leading;

  /// 1/1000 em.
  double tracking = 0;

  /// ARGB.
  int? color;
}

class PsdParagraphRun {
  PsdParagraphRun(this.length, this.justification);
  int length;

  /// 0 left, 1 right, 2 center, 3 justify-left, 4 justify-right,
  /// 5 justify-center, 6 justify-all.
  int justification;
}

class PsdText {
  PsdText({
    required this.transform,
    required this.textDescriptor,
    required this.warpDescriptor,
    required this.engine,
    required this.bounds,
  });

  /// `[xx, xy, yx, yy, tx, ty]`.
  final List<double> transform;
  final PsdDescriptor textDescriptor;
  final PsdDescriptor warpDescriptor;
  final Map<String, Object?> engine;

  /// left, top, right, bottom (f32 at the end of `TySh`).
  final List<double> bounds;

  String text = '';
  final List<String> fonts = [];
  final List<PsdStyleRun> styles = [];
  final List<PsdParagraphRun> paragraphs = [];

  /// Paragraph (box) text when non-null: left, top, right, bottom in text
  /// space.
  List<double>? box;

  /// Warp style enum value (`warpNone`, `warpArc`, ...).
  String warpStyle = 'warpNone';

  /// Writing direction from the engine (0 horizontal, 2 vertical).
  int orientation = 0;
}

/// Smart object placement (`SoLd` / `SoLE` / `PlLd`).
class PsdPlaced {
  PsdPlaced({required this.id, required this.corners});

  /// Unique id of the source in [PsdFile.linkedFiles].
  String id;

  /// Instance id (`placed`); differs between independent copies.
  String? placedId;

  /// 0 unknown, 1 vector, 2 raster, 3 image stack.
  int type = 2;

  /// TL, TR, BR, BL corners in document pixels: x0,y0,x1,y1,...
  List<double> corners;

  /// Size of the source content in its own pixels (`Sz  `).
  double? width, height;

  /// True for a `SoLE` (externally linked) layer.
  bool external = false;

  bool hasWarp = false;
  bool hasPerspective = false;
  bool hasFilters = false;
  PsdDescriptor? descriptor;
}

/// A pattern tile from the file's `Patt` / `Pat2` / `Pat3` block.
class PsdPattern {
  PsdPattern(this.id, this.name, this.width, this.height, this.rgba);
  final String id, name;
  final int width, height;

  /// 8-bit straight RGBA, `width × height`.
  final Uint8List rgba;
}

class PsdLinkedFile {
  PsdLinkedFile({required this.id, required this.name});
  final String id;
  final String name;

  /// `liFD` embedded, `liFE` external, `liFA` alias.
  String kind = 'liFD';

  /// File type 4cc, e.g. `png `, `8BPS`, `JPEG`.
  String fileType = '';
  Uint8List? data;
}

/// Parsed EngineData helpers.
extension PsdTextEngine on PsdText {
  Object? at(List<Object> path) => edGet(engine, path);
}
