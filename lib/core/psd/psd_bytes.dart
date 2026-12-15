import 'dart:convert';
import 'dart:typed_data';

/// Thrown when a PSD file is malformed or uses something Pixora can't read.
class PsdFormatException implements Exception {
  PsdFormatException(this.message);
  final String message;
  @override
  String toString() => 'PsdFormatException: $message';
}

/// Big-endian cursor over PSD bytes.
class PsdReader {
  PsdReader(this.bytes, [this.offset = 0, int? end])
    : end = end ?? bytes.length,
      _view = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData _view;
  int offset;

  /// Exclusive end of the readable window.
  final int end;

  int get remaining => end - offset;

  void _need(int n) {
    if (n < 0 || offset + n > end) {
      throw PsdFormatException('unexpected end of data at $offset (+$n)');
    }
  }

  int u8() {
    _need(1);
    return bytes[offset++];
  }

  int i8() {
    final v = u8();
    return v > 127 ? v - 256 : v;
  }

  int u16() {
    _need(2);
    final v = _view.getUint16(offset);
    offset += 2;
    return v;
  }

  int i16() {
    _need(2);
    final v = _view.getInt16(offset);
    offset += 2;
    return v;
  }

  int u32() {
    _need(4);
    final v = _view.getUint32(offset);
    offset += 4;
    return v;
  }

  int i32() {
    _need(4);
    final v = _view.getInt32(offset);
    offset += 4;
    return v;
  }

  /// 64-bit unsigned length (PSB). Values past 2⁵³ are not realistic.
  int u64() {
    final hi = u32();
    final lo = u32();
    return hi * 0x100000000 + lo;
  }

  double f32() {
    _need(4);
    final v = _view.getFloat32(offset);
    offset += 4;
    return v;
  }

  double f64() {
    _need(8);
    final v = _view.getFloat64(offset);
    offset += 8;
    return v;
  }

  /// Signed 8.24 fixed point (path points).
  double fixed824() => i32() / (1 << 24);

  /// Signed 16.16 fixed point.
  double fixed1616() => i32() / 65536;

  Uint8List take(int n) {
    _need(n);
    final out = Uint8List.sublistView(bytes, offset, offset + n);
    offset += n;
    return out;
  }

  void skip(int n) {
    _need(n);
    offset += n;
  }

  String sig() => String.fromCharCodes(take(4));

  void expectSig(String s) {
    final got = sig();
    if (got != s) throw PsdFormatException('expected "$s", found "$got"');
  }

  /// Pascal string padded so the whole field (length byte included) is a
  /// multiple of [pad].
  String pascal([int pad = 2]) {
    final len = u8();
    final s = latin1.decode(take(len), allowInvalid: true);
    var total = len + 1;
    while (total % pad != 0) {
      skip(1);
      total++;
    }
    return s;
  }

  /// u32 character count followed by UTF-16BE code units; a trailing NUL is
  /// dropped.
  String unicode() {
    final len = u32();
    _need(len * 2);
    final units = List<int>.generate(len, (_) => u16());
    if (units.isNotEmpty && units.last == 0) units.removeLast();
    return String.fromCharCodes(units);
  }

  PsdReader sub(int length) {
    _need(length);
    final r = PsdReader(bytes, offset, offset + length);
    offset += length;
    return r;
  }
}

/// Growable big-endian writer.
class PsdWriter {
  PsdWriter([int capacity = 1 << 16]) : _buf = Uint8List(capacity);

  Uint8List _buf;
  int length = 0;

  void _ensure(int n) {
    if (length + n <= _buf.length) return;
    var cap = _buf.length * 2;
    while (cap < length + n) {
      cap *= 2;
    }
    final next = Uint8List(cap)..setRange(0, length, _buf);
    _buf = next;
  }

  Uint8List toBytes() => Uint8List.sublistView(_buf, 0, length);

  void u8(int v) {
    _ensure(1);
    _buf[length++] = v & 0xff;
  }

  void u16(int v) {
    _ensure(2);
    _buf[length++] = (v >> 8) & 0xff;
    _buf[length++] = v & 0xff;
  }

  void i16(int v) => u16(v & 0xffff);

  void u32(int v) {
    _ensure(4);
    _buf[length++] = (v >> 24) & 0xff;
    _buf[length++] = (v >> 16) & 0xff;
    _buf[length++] = (v >> 8) & 0xff;
    _buf[length++] = v & 0xff;
  }

  void i32(int v) => u32(v & 0xffffffff);

  void u64(int v) {
    u32(v ~/ 0x100000000);
    u32(v % 0x100000000);
  }

  void f32(double v) {
    _ensure(4);
    ByteData.sublistView(_buf).setFloat32(length, v);
    length += 4;
  }

  void f64(double v) {
    _ensure(8);
    ByteData.sublistView(_buf).setFloat64(length, v);
    length += 8;
  }

  void fixed824(double v) => i32((v * (1 << 24)).round());

  void bytes(List<int> data) {
    _ensure(data.length);
    _buf.setRange(length, length + data.length, data);
    length += data.length;
  }

  void zeros(int n) {
    _ensure(n);
    _buf.fillRange(length, length + n, 0);
    length += n;
  }

  void sig(String s) {
    assert(s.length == 4);
    bytes(latin1.encode(s));
  }

  void pascal(String s, [int pad = 2]) {
    var data = latin1.encode(
      String.fromCharCodes(s.codeUnits.map((c) => c > 255 ? 0x3f : c)),
    );
    if (data.length > 255) data = data.sublist(0, 255);
    u8(data.length);
    bytes(data);
    var total = data.length + 1;
    while (total % pad != 0) {
      u8(0);
      total++;
    }
  }

  void unicode(String s, {bool nul = true}) {
    final units = s.codeUnits;
    u32(units.length + (nul ? 1 : 0));
    for (final c in units) {
      u16(c);
    }
    if (nul) u16(0);
  }

  void padTo(int multiple, [int from = 0]) {
    while ((length - from) % multiple != 0) {
      u8(0);
    }
  }

  /// Reserves a u32 (or u64 when [wide]) length slot; call the returned
  /// function after writing the body to fill it in. [round] pads the body to
  /// that multiple first.
  void Function() lengthSlot({bool wide = false, int round = 1}) {
    final at = length;
    if (wide) {
      u64(0);
    } else {
      u32(0);
    }
    final start = length;
    return () {
      padTo(round, start);
      final len = length - start;
      final view = ByteData.sublistView(_buf);
      if (wide) {
        view.setUint32(at, len ~/ 0x100000000);
        view.setUint32(at + 4, len % 0x100000000);
      } else {
        view.setUint32(at, len);
      }
    };
  }
}
