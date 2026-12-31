import 'dart:convert';
import 'dart:typed_data';

/// 文本编码辅助：Dart 只自带 utf8/latin1，这里补齐 ID3/RIFF 需要的
/// UTF-16 与 CP1252。

const Map<int, int> _cp1252Map = {
  0x80: 0x20AC,
  0x82: 0x201A,
  0x83: 0x0192,
  0x84: 0x201E,
  0x85: 0x2026,
  0x86: 0x2020,
  0x87: 0x2021,
  0x88: 0x02C6,
  0x89: 0x2030,
  0x8A: 0x0160,
  0x8B: 0x2039,
  0x8C: 0x0152,
  0x8E: 0x017D,
  0x91: 0x2018,
  0x92: 0x2019,
  0x93: 0x201C,
  0x94: 0x201D,
  0x95: 0x2022,
  0x96: 0x2013,
  0x97: 0x2014,
  0x98: 0x02DC,
  0x99: 0x2122,
  0x9A: 0x0161,
  0x9B: 0x203A,
  0x9C: 0x0153,
  0x9E: 0x017E,
  0x9F: 0x0178,
};

final Map<int, int> _cp1252Reverse = {
  for (final e in _cp1252Map.entries) e.value: e.key,
};

String decodeCp1252(List<int> bytes) {
  final units = Uint16List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i] & 0xFF;
    units[i] = _cp1252Map[b] ?? b;
  }
  return String.fromCharCodes(units);
}

String? tryDecodeUtf8(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return null;
  }
}

bool isLatin1(String s) {
  for (final c in s.codeUnits) {
    if (c > 0xFF) return false;
  }
  return true;
}

/// Latin-1 编码，无法表示的字符写成 '?'（仅在明确接受有损编码时使用）。
Uint8List encodeLatin1Lossy(String s) {
  final out = Uint8List(s.length);
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    out[i] = c <= 0xFF ? c : 0x3F;
  }
  return out;
}

/// CP1252 严格编码；遇到无法表示的字符返回 null。
Uint8List? tryEncodeCp1252(String s) {
  final out = BytesBuilder(copy: false);
  for (final c in s.codeUnits) {
    if (c < 0x80 || (c >= 0xA0 && c <= 0xFF)) {
      out.addByte(c);
    } else {
      final entry = _cp1252Reverse[c];
      if (entry == null) return null;
      out.addByte(entry);
    }
  }
  return out.toBytes();
}

bool isCp1252Encodable(String s) => tryEncodeCp1252(s) != null;

String decodeUtf16(Uint8List bytes, {required bool bigEndian}) {
  final n = bytes.length ~/ 2;
  final units = Uint16List(n);
  for (var i = 0; i < n; i++) {
    units[i] = bigEndian
        ? (bytes[i * 2] << 8) | bytes[i * 2 + 1]
        : bytes[i * 2] | (bytes[i * 2 + 1] << 8);
  }
  var start = 0;
  if (n > 0 && units[0] == 0xFEFF) start = 1;
  return String.fromCharCodes(units, start, n);
}

/// 解码 ID3 的 UTF-16（编码 1，可带 BOM；无 BOM 时按小端处理）。
String decodeUtf16WithBom(Uint8List bytes) {
  if (bytes.length >= 2) {
    if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: false);
    }
    if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return decodeUtf16(Uint8List.sublistView(bytes, 2), bigEndian: true);
    }
  }
  return decodeUtf16(bytes, bigEndian: false);
}

Uint8List encodeUtf16(String s, {bool bigEndian = false, bool bom = false}) {
  final units = s.codeUnits;
  final out = Uint8List(units.length * 2 + (bom ? 2 : 0));
  var o = 0;
  if (bom) {
    if (bigEndian) {
      out[o++] = 0xFE;
      out[o++] = 0xFF;
    } else {
      out[o++] = 0xFF;
      out[o++] = 0xFE;
    }
  }
  for (final u in units) {
    if (bigEndian) {
      out[o++] = (u >> 8) & 0xFF;
      out[o++] = u & 0xFF;
    } else {
      out[o++] = u & 0xFF;
      out[o++] = (u >> 8) & 0xFF;
    }
  }
  return out;
}
