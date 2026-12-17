import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../document/model/document.dart';
import '../document/model/layer.dart';

/// How an exported project carries the fonts its text uses.
enum FontEmbedding {
  /// Not included: the text falls back to another font where it's missing.
  none,

  /// Included as font files: whoever opens the project gets the fonts too.
  files,

  /// Included encoded: the project shows them, but they are never added
  /// to the recipient's fonts nor written out as font files again.
  locked,
}

/// Fonts embedded in a project travel with its assets under reserved ids
/// (`font:p:<family>` plain, `font:l:<family>` locked), so every save and
/// export path keeps them without special handling. In the `.pixora` file
/// they live in `fonts/`, every one of them encoded ([seal]) so it can't
/// simply be unzipped and installed: only Pixora reads them back. Locked
/// ones are never handed on as font files, even by Pixora.
///
/// The encoding is ChaCha20 under a key built into Pixora: it stops anyone
/// copying the fonts out of a project, but a determined attacker who takes
/// the app apart could find the key.
abstract final class ProjectFonts {
  static const _prefix = 'font:';

  static bool isKey(String assetId) => assetId.startsWith(_prefix);

  static String key(String family, {required bool locked}) =>
      '$_prefix${locked ? 'l' : 'p'}:$family';

  /// (family, locked) of a font asset id.
  static (String, bool)? parse(String assetId) {
    if (!isKey(assetId) || assetId.length < 7) return null;
    return (assetId.substring(7), assetId[5] == 'l');
  }

  /// Font families the document's text uses, also inside its smart
  /// objects (nested ones included).
  static Set<String> usedFamilies(PixDocument doc) => {
    for (final d in [doc, for (final c in doc.smartContents.values) c.$1])
      for (final l in d.allLayers)
        if (l is TextLayer) ...[
          l.fontFamily,
          for (final s in l.spans) ?s.fontFamily,
        ],
  };

  /// Whether the asset [assetId] is worth keeping with [doc]: a font its
  /// text still uses (other assets are kept by their own rules).
  static bool keepsFont(PixDocument doc, String assetId) {
    final p = parse(assetId);
    if (p == null) return false;
    final used = _used[doc] ??= usedFamilies(doc);
    return used.contains(p.$1);
  }

  static final _used = Expando<Set<String>>();

  /// Scrambles (or unscrambles — it is symmetric) a locked font's bytes
  /// with a key stream derived from its family name.
  static Uint8List scramble(Uint8List bytes, String family) {
    var s = 0x9E3779B9;
    for (final c in utf8.encode('pixora-font:$family')) {
      s = ((s ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    if (s == 0) s = 0x2545F491;
    final out = Uint8List(bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      // xorshift32
      s ^= (s << 13) & 0xFFFFFFFF;
      s ^= s >> 17;
      s ^= (s << 5) & 0xFFFFFFFF;
      out[i] = bytes[i] ^ (s & 0xFF);
    }
    return out;
  }

  static const _magic = [0x50, 0x58, 0x46, 0x32]; // "PXF2"

  /// Whether [bytes] are a font encoded by [seal].
  static bool isSealed(Uint8List bytes) =>
      bytes.length >= 16 &&
      bytes[0] == _magic[0] &&
      bytes[1] == _magic[1] &&
      bytes[2] == _magic[2] &&
      bytes[3] == _magic[3];

  /// Encodes a font for a project file: "PXF2", a random 12-byte nonce,
  /// then the font under ChaCha20 (key: Pixora's own, mixed with [family]).
  static Uint8List seal(Uint8List font, String family, {math.Random? random}) {
    final r = random ?? math.Random.secure();
    final nonce = Uint8List.fromList(List.generate(12, (_) => r.nextInt(256)));
    final out = Uint8List(16 + font.length)
      ..setAll(0, _magic)
      ..setAll(4, nonce);
    out.setAll(16, _chacha(font, _keyFor(family), nonce));
    return out;
  }

  /// Decodes [seal]ed bytes; null when they aren't sealed.
  static Uint8List? open(Uint8List bytes, String family) {
    if (!isSealed(bytes)) return null;
    final nonce = Uint8List.sublistView(bytes, 4, 16);
    return _chacha(Uint8List.sublistView(bytes, 16), _keyFor(family), nonce);
  }

  // Pixora's key, spread out so it isn't one readable constant.
  static const _k = [
    0x6b1f3a92, 0xd4c08e51, 0x29e7b6f3, 0x8a5d1c07, //
    0xf3926e4d, 0x17ab58c9, 0xc06d2fe8, 0x5e84b13a,
  ];

  static List<int> _keyFor(String family) {
    final key = List<int>.of(_k);
    var h = 0x811C9DC5;
    final bytes = utf8.encode('pixora-font-key:$family');
    for (var round = 0; round < 8; round++) {
      for (final c in bytes) {
        h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
      }
      h = ((h ^ round) * 0x01000193) & 0xFFFFFFFF;
      key[round] = (key[round] ^ h) & 0xFFFFFFFF;
    }
    return key;
  }

  static int _rotl(int v, int n) => ((v << n) | (v >> (32 - n))) & 0xFFFFFFFF;

  /// ChaCha20 (RFC 8439) keystream XOR, counter from 0.
  static Uint8List _chacha(Uint8List data, List<int> key, Uint8List nonce) {
    final nd = ByteData.sublistView(nonce);
    final init = Uint32List(16)
      ..[0] = 0x61707865
      ..[1] = 0x3320646e
      ..[2] = 0x79622d32
      ..[3] = 0x6b206574;
    for (var i = 0; i < 8; i++) {
      init[4 + i] = key[i];
    }
    init[13] = nd.getUint32(0, Endian.little);
    init[14] = nd.getUint32(4, Endian.little);
    init[15] = nd.getUint32(8, Endian.little);
    final x = List<int>.filled(16, 0);
    final block = Uint8List(64);
    final bd = ByteData.sublistView(block);
    final out = Uint8List(data.length);
    void qr(int a, int b, int c, int d) {
      x[a] = (x[a] + x[b]) & 0xFFFFFFFF;
      x[d] = _rotl(x[d] ^ x[a], 16);
      x[c] = (x[c] + x[d]) & 0xFFFFFFFF;
      x[b] = _rotl(x[b] ^ x[c], 12);
      x[a] = (x[a] + x[b]) & 0xFFFFFFFF;
      x[d] = _rotl(x[d] ^ x[a], 8);
      x[c] = (x[c] + x[d]) & 0xFFFFFFFF;
      x[b] = _rotl(x[b] ^ x[c], 7);
    }

    for (var pos = 0, counter = 0; pos < data.length; pos += 64, counter++) {
      init[12] = counter & 0xFFFFFFFF;
      for (var i = 0; i < 16; i++) {
        x[i] = init[i];
      }
      for (var i = 0; i < 10; i++) {
        qr(0, 4, 8, 12);
        qr(1, 5, 9, 13);
        qr(2, 6, 10, 14);
        qr(3, 7, 11, 15);
        qr(0, 5, 10, 15);
        qr(1, 6, 11, 12);
        qr(2, 7, 8, 13);
        qr(3, 4, 9, 14);
      }
      for (var i = 0; i < 16; i++) {
        bd.setUint32(i * 4, (x[i] + init[i]) & 0xFFFFFFFF, Endian.little);
      }
      final n = math.min(64, data.length - pos);
      for (var i = 0; i < n; i++) {
        out[pos + i] = data[pos + i] ^ block[i];
      }
    }
    return out;
  }
}
