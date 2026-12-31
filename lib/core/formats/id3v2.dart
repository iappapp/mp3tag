import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../binio.dart';
import '../covers.dart';
import '../encodings.dart';
import '../errors.dart';
import '../model.dart';

class Id3v2ParseResult {
  final TagInstance tag;
  final int totalLength;
  Id3v2ParseResult(this.tag, this.totalLength);
}

/// ID3v2.2 / v2.3 / v2.4 标签的解析与序列化（纯字节操作）。
class Id3v2Codec {
  Id3v2Codec._();

  /// 会被解码为结构化/文本帧的 ID，其余帧一律以原始字节透传。
  static const Set<String> editableTextIds = {
    'TIT2', 'TPE1', 'TALB', 'TYER', 'TDRC', 'TRCK',
    'TCON', 'TPE2', 'TCOM', 'TPOS', 'TCMP',
  };

  static const Map<String, String> _v22Map = {
    'TT2': 'TIT2',
    'TP1': 'TPE1',
    'TAL': 'TALB',
    'TYE': 'TYER',
    'TRK': 'TRCK',
    'TCO': 'TCON',
    'COM': 'COMM',
    'TP2': 'TPE2',
    'TCM': 'TCOM',
    'TPA': 'TPOS',
    'TCP': 'TCMP',
    'PIC': 'APIC',
  };

  /// 由 10 字节头推算整个 ID3v2 标签的字节长度（含头与 footer）。
  /// 不是 ID3v2 头返回 null；头部非法抛异常。
  static int? tagLengthFromHeader(Uint8List head, {int? fileLength, String path = '<memory>'}) {
    if (head.length < 10 || head[0] != 0x49 || head[1] != 0x44 || head[2] != 0x33) {
      return null;
    }
    final major = head[3];
    if (major < 2 || major > 4) {
      throw UnsupportedFile(path, '不支持的 ID3v2 版本 2.$major');
    }
    if (!isValidSyncsafe(head, 6)) {
      throw CorruptFile(path, 'ID3v2 大小字段非法');
    }
    final size = decodeSyncsafe(head, 6);
    final hasFooter = major == 4 && (head[5] & 0x10) != 0;
    final total = 10 + size + (hasFooter ? 10 : 0);
    if (fileLength != null && total > fileLength) {
      throw CorruptFile(path, 'ID3v2 标签超出文件长度');
    }
    return total;
  }

  static Id3v2ParseResult parse(Uint8List bytes, {String path = '<memory>'}) {
    if (bytes.length < 10) throw CorruptFile(path, 'ID3v2 头部不完整');
    if (bytes[0] != 0x49 || bytes[1] != 0x44 || bytes[2] != 0x33) {
      throw CorruptFile(path, '缺少 ID3v2 头');
    }
    final major = bytes[3];
    final flags = bytes[5];
    if (major < 2 || major > 4) {
      throw UnsupportedFile(path, '不支持的 ID3v2 版本 2.$major');
    }
    if (!isValidSyncsafe(bytes, 6)) {
      throw CorruptFile(path, 'ID3v2 大小字段非法');
    }
    final size = decodeSyncsafe(bytes, 6);
    final hasFooter = major == 4 && (flags & 0x10) != 0;
    final totalLength = 10 + size + (hasFooter ? 10 : 0);
    if (totalLength > bytes.length) {
      throw CorruptFile(path, 'ID3v2 标签超出文件范围');
    }

    final frames = <TagFrame>[];
    final meta = <String, Object?>{};
    String outVersion;

    var body = Uint8List.sublistView(bytes, 10, 10 + size);
    final frameBytes = body;
    var start = 0;

    if (major == 2) {
      if (flags & 0x40 != 0) {
        throw UnsupportedFile(path, 'ID3v2.2 压缩标签不支持');
      }
      outVersion = '2.3';
      meta['convertedFrom22'] = true;
      var off = 0;
      var dropped = 0;
      while (off + 6 <= frameBytes.length) {
        if (frameBytes[off] == 0) break;
        final id3 = latin1.decode(frameBytes.sublist(off, off + 3));
        final fsize = (frameBytes[off + 3] << 16) | (frameBytes[off + 4] << 8) | frameBytes[off + 5];
        final dataStart = off + 6;
        final dataEnd = dataStart + fsize;
        if (dataEnd > frameBytes.length) {
          throw CorruptFile(path, 'ID3v2.2 帧 $id3 超出标签范围');
        }
        final payload = Uint8List.sublistView(frameBytes, dataStart, dataEnd);
        final mapped = _v22Map[id3];
        if (mapped == null) {
          dropped++;
        } else if (mapped == 'APIC') {
          frames.add(_decodePicV22(payload, path));
        } else if (mapped == 'COMM') {
          frames.add(_decodeComment(mapped, payload, path));
        } else if (editableTextIds.contains(mapped)) {
          frames.add(TagFrame(mapped, TextValue(_decodeTextPayload(payload, 2))));
        } else {
          dropped++;
        }
        off = dataEnd;
        if (fsize == 0 && id3 == '\x00\x00\x00') break;
      }
      if (dropped > 0) {
        meta['droppedV22Frames'] = dropped;
      }
      return Id3v2ParseResult(
        TagInstance(kind: TagKind.id3v2, version: outVersion, frames: frames, meta: meta),
        totalLength,
      );
    }

    // 扩展头
    if (flags & 0x40 != 0) {
      if (frameBytes.length < 4) throw CorruptFile(path, 'ID3v2 扩展头不完整');
      if (major == 3) {
        final extSize = ByteData.sublistView(frameBytes).getUint32(0, Endian.big);
        final skip = 4 + extSize;
        if (skip > frameBytes.length) throw CorruptFile(path, 'ID3v2.3 扩展头越界');
        start = skip;
      } else {
        final extSize = decodeSyncsafe(frameBytes, 0);
        if (extSize < 4 || extSize > frameBytes.length) {
          throw CorruptFile(path, 'ID3v2.4 扩展头越界');
        }
        start = extSize;
      }
    }

    outVersion = major == 4 ? '2.4' : '2.3';
    final defaultUnsync = major == 4 && (flags & 0x80) != 0;
    final unsyncV3 = major == 3 && (flags & 0x80) != 0;

    var off = start;
    final end = frameBytes.length;
    final bd = ByteData.sublistView(frameBytes);
    while (off + 10 <= end) {
      if (frameBytes[off] == 0) break; // padding
      final idBytes = Uint8List.sublistView(frameBytes, off, off + 4);
      if (!_validFrameId(idBytes)) break; // 非法帧 ID，视为 padding 起点
      final id = latin1.decode(idBytes);
      int fsize;
      if (major == 4) {
        if (isValidSyncsafe(frameBytes, off + 4)) {
          fsize = decodeSyncsafe(frameBytes, off + 4);
        } else {
          // 部分旧编码器（旧 iTunes 等）写 v2.4 帧长时没用 syncsafe，
          // 按普通大端解析；若尺寸仍越界会在下面抛 CorruptFile。
          fsize = bd.getUint32(off + 4, Endian.big);
        }
      } else {
        fsize = bd.getUint32(off + 4, Endian.big);
      }
      final fflags = bd.getUint16(off + 8, Endian.big);
      final dataStart = off + 10;
      final dataEnd = dataStart + fsize;
      if (dataEnd > end) {
        throw CorruptFile(path, '帧 $id 超出标签范围');
      }
      var payload = Uint8List.sublistView(frameBytes, dataStart, dataEnd);

      var opaque = false;
      if (major == 3) {
        final format = fflags & 0xFF;
        if (format & 0x40 != 0) {
          opaque = true; // 加密帧：原样透传
        } else {
          var p = payload;
          if (unsyncV3) p = _deUnsync(p);
          if (format & 0x80 != 0) {
            if (p.length < 4) throw CorruptFile(path, '帧 $id 压缩数据不完整');
            p = _zInflate(Uint8List.sublistView(p, 4), id, path);
          }
          if (format & 0x20 != 0) {
            if (p.isEmpty) throw CorruptFile(path, '帧 $id 分组数据不完整');
            p = Uint8List.sublistView(p, 1);
          }
          payload = p;
        }
      } else {
        final format = fflags & 0xFF;
        if (format & 0x04 != 0) {
          opaque = true; // 加密帧：原样透传
        } else {
          var p = payload;
          if (format & 0x40 != 0) {
            if (p.isEmpty) throw CorruptFile(path, '帧 $id 分组数据不完整');
            p = Uint8List.sublistView(p, 1);
          }
          if (format & 0x01 != 0) {
            if (p.length < 4) throw CorruptFile(path, '帧 $id 数据长度指示不完整');
            p = Uint8List.sublistView(p, 4);
          }
          if (format & 0x02 != 0 || defaultUnsync) {
            p = _deUnsync(p);
          }
          if (format & 0x08 != 0) {
            p = _zInflate(p, id, path);
          }
          payload = p;
        }
      }

      if (opaque) {
        frames.add(TagFrame(id, BinaryValue(payload),
            meta: {'raw': true, 'flags': fflags}));
      } else {
        frames.add(_decodeFrame(id, payload, path: path, major: major));
      }
      off = dataEnd;
    }

    return Id3v2ParseResult(
      TagInstance(kind: TagKind.id3v2, version: outVersion, frames: frames, meta: meta),
      totalLength,
    );
  }

  static bool _validFrameId(Uint8List b) {
    for (var i = 0; i < 4; i++) {
      final c = b[i];
      final ok = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A);
      if (!ok) return false;
    }
    return true;
  }

  static Uint8List _zInflate(Uint8List data, String id, String path) {
    try {
      return Uint8List.fromList(ZLibCodec().decode(data));
    } catch (_) {
      throw CorruptFile(path, '帧 $id 解压失败');
    }
  }

  static Uint8List _deUnsync(Uint8List data) {
    final out = BytesBuilder(copy: false);
    var i = 0;
    while (i < data.length) {
      final b = data[i];
      out.addByte(b);
      if (b == 0xFF && i + 1 < data.length && data[i + 1] == 0x00) {
        i += 2;
      } else {
        i++;
      }
    }
    return out.toBytes();
  }

  static TagFrame _decodeFrame(String id, Uint8List payload,
      {required String path, required int major}) {
    if (editableTextIds.contains(id)) {
      return TagFrame(id, TextValue(_decodeTextPayload(payload, major)));
    }
    if (id == 'COMM') return _decodeComment(id, payload, path);
    if (id == 'APIC') return _decodeApic(payload, path);
    return TagFrame(id, BinaryValue(payload), meta: {'raw': true, 'flags': 0});
  }

  static String _decodeTextBytes(int enc, Uint8List data) {
    switch (enc) {
      case 0:
        return latin1.decode(data);
      case 1:
        return decodeUtf16WithBom(data);
      case 2:
        return decodeUtf16(data, bigEndian: true);
      case 3:
        return utf8.decode(data, allowMalformed: true);
      default:
        return latin1.decode(data);
    }
  }

  static List<String> _decodeTextPayload(Uint8List payload, int major) {
    if (payload.isEmpty) return const [];
    final enc = payload[0];
    final data = Uint8List.sublistView(payload, 1);
    var s = _decodeTextBytes(enc, data);
    while (s.endsWith('\x00')) {
      s = s.substring(0, s.length - 1);
    }
    if (major == 4) {
      final parts = s.split('\x00').where((e) => e.isNotEmpty).toList();
      return parts.isEmpty ? [s] : parts;
    }
    return [s];
  }

  /// 读取以空字符结尾的编码字符串，返回 (字符串, 终止符之后的偏移)。
  static (String, int) _readEncodedZString(int enc, Uint8List data) {
    if (enc == 1 || enc == 2) {
      var i = 0;
      while (i + 1 < data.length) {
        if (data[i] == 0 && data[i + 1] == 0) {
          final s = _decodeTextBytes(enc, Uint8List.sublistView(data, 0, i));
          return (s, i + 2);
        }
        i += 2;
      }
      return (_decodeTextBytes(enc, data), data.length);
    }
    var i = 0;
    while (i < data.length && data[i] != 0) {
      i++;
    }
    final s = _decodeTextBytes(enc, Uint8List.sublistView(data, 0, i));
    return (s, i < data.length ? i + 1 : data.length);
  }

  static TagFrame _decodeComment(String id, Uint8List payload, String path) {
    if (payload.length < 4) throw CorruptFile(path, 'COMM 帧不完整');
    final enc = payload[0];
    final lang = latin1.decode(Uint8List.sublistView(payload, 1, 4));
    final rest = Uint8List.sublistView(payload, 4);
    final (desc, next) = _readEncodedZString(enc, rest);
    var text = _decodeTextBytes(enc, Uint8List.sublistView(rest, next));
    while (text.endsWith('\x00')) {
      text = text.substring(0, text.length - 1);
    }
    return TagFrame(id, CommentValue(lang, desc, text), meta: {'desc': desc});
  }

  static TagFrame _decodeApic(Uint8List payload, String path) {
    if (payload.length < 4) throw CorruptFile(path, 'APIC 帧不完整');
    final enc = payload[0];
    var i = 1;
    while (i < payload.length && payload[i] != 0) {
      i++;
    }
    final mime = latin1.decode(Uint8List.sublistView(payload, 1, i));
    i++;
    if (i >= payload.length) throw CorruptFile(path, 'APIC 帧缺少图片类型');
    final picType = payload[i++];
    final (desc, next) = _readEncodedZString(enc, Uint8List.sublistView(payload, i));
    final imgData = Uint8List.fromList(
        Uint8List.sublistView(payload, (i + next).clamp(0, payload.length), payload.length));
    final cover = CoverArt(imgData,
        mime: normalizeImageMime(mime, imgData),
        pictureType: picType,
        description: desc);
    return TagFrame('APIC', PictureValue(cover),
        meta: {'mime': mime, 'pictureType': picType, 'description': desc});
  }

  static TagFrame _decodePicV22(Uint8List payload, String path) {
    if (payload.length < 6) throw CorruptFile(path, 'PIC 帧不完整');
    final enc = payload[0];
    final fmt = latin1.decode(Uint8List.sublistView(payload, 1, 4)).toUpperCase();
    final picType = payload[4];
    final (desc, next) = _readEncodedZString(enc, Uint8List.sublistView(payload, 5));
    final imgData = Uint8List.fromList(
        Uint8List.sublistView(payload, (5 + next).clamp(0, payload.length), payload.length));
    final mime = fmt == 'PNG'
        ? 'image/png'
        : (fmt == 'JPG' ? 'image/jpeg' : 'image/${fmt.toLowerCase()}');
    final cover = CoverArt(imgData,
        mime: normalizeImageMime(mime, imgData),
        pictureType: picType,
        description: desc);
    return TagFrame('APIC', PictureValue(cover),
        meta: {'mime': mime, 'pictureType': picType, 'description': desc});
  }

  // -------------------------------------------------------------------------
  // 序列化
  // -------------------------------------------------------------------------

  static Uint8List serialize(TagInstance tag, {int padding = 2048}) {
    final version = tag.version == '2.4' ? '2.4' : '2.3';
    final majorByte = version == '2.4' ? 4 : 3;
    final w = ByteWriter();
    for (final f in tag.frames) {
      final idBytes = encodeLatin1Lossy(f.id);
      if (idBytes.length != 4) {
        throw StateError('非法的 ID3v2 帧 ID: ${f.id}');
      }
      Uint8List payload;
      var flags = 0;
      if (f.isRawPassthrough) {
        payload = (f.value as BinaryValue).data;
        flags = (f.meta['flags'] as int?) ?? 0;
      } else if (f.value is TextValue && (f.value as TextValue).values.isEmpty) {
        continue;
      } else {
        payload = _encodeFramePayload(f, version);
      }
      w.bytes(idBytes);
      if (version == '2.4') {
        writeSyncsafe(w, payload.length);
      } else {
        w.u32be(payload.length);
      }
      w.u16be(flags);
      w.bytes(payload);
    }
    final framesLen = w.length;
    final total = framesLen + padding;
    if (total > 0x0FFFFFFF) {
      throw StateError('ID3v2 标签超过 256MB 上限');
    }
    final out = ByteWriter();
    out.bytes(const [0x49, 0x44, 0x33]);
    out.u8(majorByte);
    out.u8(0x00);
    out.u8(0x00);
    writeSyncsafe(out, total);
    out.bytes(w.toBytes());
    out.zeros(padding);
    return out.toBytes();
  }

  static int _chooseEncoding(List<String> strings, String version) {
    for (final s in strings) {
      if (!isLatin1(s)) {
        return version == '2.4' ? 3 : 1;
      }
    }
    return 0;
  }

  static Uint8List _encodeWithEnc(int enc, String s) {
    switch (enc) {
      case 0:
        return encodeLatin1Lossy(s);
      case 1:
        return encodeUtf16(s, bigEndian: true, bom: true);
      case 2:
        return encodeUtf16(s, bigEndian: true, bom: false);
      case 3:
        return Uint8List.fromList(utf8.encode(s));
      default:
        return encodeLatin1Lossy(s);
    }
  }

  static int _terminatorLength(int enc) => (enc == 1 || enc == 2) ? 2 : 1;

  static Uint8List _encodeFramePayload(TagFrame f, String version) {
    final v = f.value;
    if (v is TextValue) {
      var joined = version == '2.4' ? v.values.join('\x00') : v.values.join(' / ');
      final enc = _chooseEncoding(v.values, version);
      final enc2 = version == '2.3' && enc == 1 ? 1 : enc;
      final bytes = _encodeWithEnc(enc2, joined);
      final w = ByteWriter();
      w.u8(enc2);
      w.bytes(bytes);
      return w.toBytes();
    }
    if (v is CommentValue) {
      final enc = _chooseEncoding([v.desc, v.text], version);
      final w = ByteWriter();
      w.u8(enc);
      final lang = encodeLatin1Lossy(v.lang.padRight(3, ' ').substring(0, 3));
      w.bytes(lang);
      w.bytes(_encodeWithEnc(enc, v.desc));
      w.zeros(_terminatorLength(enc));
      w.bytes(_encodeWithEnc(enc, v.text));
      return w.toBytes();
    }
    if (v is PictureValue) {
      final c = v.cover;
      const enc = 0;
      final w = ByteWriter();
      w.u8(enc);
      w.bytes(encodeLatin1Lossy(c.mime));
      w.u8(0);
      w.u8(c.pictureType & 0xFF);
      w.bytes(_encodeWithEnc(enc, c.description));
      w.zeros(_terminatorLength(enc));
      w.bytes(c.data);
      return w.toBytes();
    }
    if (v is BinaryValue) {
      return v.data;
    }
    throw StateError('未知的帧值类型: $v');
  }
}
