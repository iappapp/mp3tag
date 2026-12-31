import 'dart:typed_data';

import 'encodings.dart';

/// 根据魔数判断图片 MIME，不认识返回 null。
String? sniffImageMime(Uint8List d) {
  if (d.length >= 3 && d[0] == 0xFF && d[1] == 0xD8 && d[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (d.length >= 8 &&
      d[0] == 0x89 &&
      d[1] == 0x50 &&
      d[2] == 0x4E &&
      d[3] == 0x47 &&
      d[4] == 0x0D &&
      d[5] == 0x0A &&
      d[6] == 0x1A &&
      d[7] == 0x0A) {
    return 'image/png';
  }
  return null;
}

/// 归一化 MIME：优先信任魔数，其次规范化声明值。
String normalizeImageMime(String declared, Uint8List data) {
  final sniffed = sniffImageMime(data);
  if (sniffed != null) return sniffed;
  final m = declared.trim().toLowerCase();
  if (m == 'image/jpg') return 'image/jpeg';
  if (m.isNotEmpty) return m;
  return 'application/octet-stream';
}

/// 解析 PNG/JPEG 尺寸；失败返回 null。
({int width, int height})? imageSize(Uint8List d) {
  final mime = sniffImageMime(d);
  if (mime == 'image/png') {
    if (d.length < 24) return null;
    if (d[12] != 0x49 || d[13] != 0x48 || d[14] != 0x44 || d[15] != 0x52) {
      return null;
    }
    final bd = ByteData.sublistView(d);
    final w = bd.getUint32(16, Endian.big);
    final h = bd.getUint32(20, Endian.big);
    return (width: w, height: h);
  }
  if (mime == 'image/jpeg') {
    var i = 2;
    while (i + 9 < d.length) {
      if (d[i] != 0xFF) {
        i++;
        continue;
      }
      var marker = d[i + 1];
      while (marker == 0xFF && i + 2 < d.length) {
        i++;
        marker = d[i + 1];
      }
      i += 2;
      if (marker == 0xD8 || marker == 0xD9 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
        continue;
      }
      if (i + 2 > d.length) return null;
      final len = (d[i] << 8) | d[i + 1];
      if (len < 2) return null;
      final isSof = (marker >= 0xC0 && marker <= 0xC3) ||
          (marker >= 0xC5 && marker <= 0xC7) ||
          (marker >= 0xC9 && marker <= 0xCB) ||
          (marker >= 0xCD && marker <= 0xCF);
      if (isSof) {
        if (i + 7 > d.length) return null;
        final h = (d[i + 3] << 8) | d[i + 4];
        final w = (d[i + 5] << 8) | d[i + 6];
        return (width: w, height: h);
      }
      i += len;
    }
  }
  return null;
}

/// 校验封面数据（导入时用）。返回错误原因，null 表示可用。
String? validateCoverBytes(Uint8List data) {
  if (data.isEmpty) return '图片文件为空';
  final mime = sniffImageMime(data);
  if (mime == null) return '仅支持 JPEG / PNG 图片';
  if (data.length > 32 * 1024 * 1024) return '图片超过 32MB 上限';
  return null;
}

const int kCoverWarnBytes = 8 * 1024 * 1024;

/// 供展示：图片描述（MIME + 大小 + 尺寸）。
String describeCover(Uint8List data) {
  final mime = normalizeImageMime('', data);
  final size = imageSize(data);
  final kb = (data.length / 1024).toStringAsFixed(0);
  if (size != null) return '$mime · ${size.width}×${size.height} · $kb KB';
  return '$mime · $kb KB';
}

/// 测试/工具用：判断字节串里是否包含 ASCII 片段。
bool containsAscii(Uint8List data, String token) {
  final needle = encodeLatin1Lossy(token);
  if (needle.isEmpty || data.length < needle.length) return false;
  final first = needle[0];
  for (var i = 0; i <= data.length - needle.length; i++) {
    if (data[i] != first) continue;
    var ok = true;
    for (var j = 1; j < needle.length; j++) {
      if (data[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}
