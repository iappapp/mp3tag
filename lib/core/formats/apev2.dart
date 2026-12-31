import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../binio.dart';
import '../covers.dart';
import '../encodings.dart';
import '../errors.dart';
import '../model.dart';
import 'id3v1.dart';

class ApeTagLocation {
  final TagInstance tag;
  final int start; // 标签起点（含可选 header）
  final int end; // footer 之后的位置
  ApeTagLocation(this.tag, this.start, this.end);
}

/// APEv2（及 v1.0 读取）：位于文件尾部的 tag + footer（可选 header）。
class Apev2Codec {
  Apev2Codec._();

  static const int footerSize = 32;
  static const List<int> _magic = [
    0x41, 0x50, 0x45, 0x54, 0x41, 0x47, 0x45, 0x58, // APETAGEX
  ];

  static String _readCString(ByteReader r) {
    final start = r.offset;
    while (r.offset < r.length && r.bytes[r.offset] != 0) {
      r.offset++;
    }
    final s = latin1.decode(r.viewAt(start, r.offset - start));
    if (r.offset < r.length) r.offset++;
    return s;
  }

  static TagFrame _itemToFrame(String key, int itemFlags, Uint8List value) {
    final type = itemFlags & 7;
    final lower = key.toLowerCase();
    if (type == 1) {
      if (lower == 'cover art (front)' || lower == 'cover art (back)') {
        var sep = -1;
        for (var i = 0; i < value.length; i++) {
          if (value[i] == 0) {
            sep = i;
            break;
          }
        }
        final filename = sep >= 0 ? latin1.decode(Uint8List.sublistView(value, 0, sep)) : '';
        final img = sep >= 0
            ? Uint8List.fromList(Uint8List.sublistView(value, sep + 1))
            : Uint8List.fromList(value);
        final cover = CoverArt(
          img,
          mime: normalizeImageMime('', img),
          pictureType: lower == 'cover art (front)' ? 3 : 4,
          description: filename,
        );
        return TagFrame(key, PictureValue(cover),
            meta: {'itemFlags': itemFlags, 'filename': filename});
      }
      return TagFrame(key, BinaryValue(Uint8List.fromList(value), dataType: 1),
          meta: {'itemFlags': itemFlags});
    }
    final s = utf8.decode(value, allowMalformed: true);
    return TagFrame(key, TextValue([s]), meta: {'itemFlags': itemFlags});
  }

  /// 在 [footerPos, footerPos+32) 处尝试解析 APEv2 标签。
  /// 不是 APE footer 返回 null；结构损坏抛 CorruptFile。
  static Future<ApeTagLocation?> readFooter(
      RandomAccessFile raf, int footerPos, String path) async {
    if (footerPos < 0) return null;
    final foot = await readExactAt(raf, footerPos, footerSize);
    for (var i = 0; i < 8; i++) {
      if (foot[i] != _magic[i]) return null;
    }
    final r = ByteReader(foot, 8);
    final version = r.u32le();
    final tagSize = r.u32le();
    final itemCount = r.u32le();
    final flags = r.u32le();
    final isHeader = (flags & 0x20000000) != 0;
    if (isHeader) return null; // 这是 header 不是 footer
    final hasHeader = (flags & 0x80000000) != 0;
    if (tagSize < footerSize || tagSize > footerPos + footerSize) {
      throw CorruptFile(path, 'APEv2 tag_size 非法');
    }
    // tag_size = items + footer（不含 header）
    final itemsStart = footerPos - (tagSize - footerSize);
    final totalStart = itemsStart - (hasHeader ? footerSize : 0);
    if (totalStart < 0) throw CorruptFile(path, 'APEv2 标签起点非法');
    final itemsLen = tagSize - footerSize;
    final itemsBytes =
        itemsLen > 0 ? await readExactAt(raf, itemsStart, itemsLen) : Uint8List(0);
    final frames = <TagFrame>[];
    if (version == 2000) {
      final ir = ByteReader(itemsBytes);
      try {
        for (var i = 0; i < itemCount; i++) {
          final len = ir.u32le();
          final itemFlags = ir.u32le();
          final key = _readCString(ir);
          final value = ir.view(len);
          frames.add(_itemToFrame(key, itemFlags, value));
        }
      } on RangeError {
        throw CorruptFile(path, 'APEv2 items 数据不完整');
      }
    } else if (version == 1000) {
      final ir = ByteReader(itemsBytes);
      for (var i = 0; i < itemCount; i++) {
        if (ir.atEnd) break;
        final k = _readCString(ir);
        final v = _readCString(ir);
        if (k.isEmpty) continue;
        frames.add(TagFrame(k, TextValue([v])));
      }
    } else {
      throw UnsupportedFile(path, '不支持的 APE 标签版本 $version');
    }
    final tag = TagInstance(
      kind: TagKind.apev2,
      version: '$version',
      frames: frames,
      meta: {'hasHeader': hasHeader, 'present': true},
    );
    return ApeTagLocation(tag, totalStart, footerPos + footerSize);
  }

  static Uint8List serialize(TagInstance tag) {
    final items = ByteWriter();
    var count = 0;
    for (final f in tag.frames) {
      final v = f.value;
      final origFlags = f.meta['itemFlags'] as int?;
      int type;
      Uint8List valueBytes;
      if (v is TextValue) {
        final s = v.values.join(' / ');
        valueBytes = Uint8List.fromList(utf8.encode(s));
        type = 0;
      } else if (v is PictureValue) {
        final c = v.cover;
        final fname = (f.meta['filename'] as String?) ??
            (c.mime == 'image/png' ? 'cover.png' : 'cover.jpg');
        final b = BytesBuilder(copy: false)
          ..add(encodeLatin1Lossy(fname))
          ..addByte(0)
          ..add(c.data);
        valueBytes = b.toBytes();
        type = 1;
      } else if (v is BinaryValue) {
        valueBytes = v.data;
        type = 1;
      } else {
        continue;
      }
      final keyBytes = encodeLatin1Lossy(f.id);
      if (keyBytes.isEmpty || keyBytes.length > 255) continue;
      final flags = ((origFlags ?? 0) & ~7) | type;
      items.u32le(valueBytes.length);
      items.u32le(flags);
      items.bytes(keyBytes);
      items.u8(0);
      items.bytes(valueBytes);
      count++;
    }
    final itemsBytes = items.toBytes();
    final tagSize = itemsBytes.length + footerSize;
    final w = ByteWriter();
    // header：含 header 标志 + 本块是 header
    w.bytes(_magic);
    w.u32le(2000);
    w.u32le(tagSize);
    w.u32le(count);
    w.u32le(0x80000000 | 0x20000000);
    w.zeros(8);
    w.bytes(itemsBytes);
    // footer
    w.bytes(_magic);
    w.u32le(2000);
    w.u32le(tagSize);
    w.u32le(count);
    w.u32le(0x80000000);
    w.zeros(8);
    return w.toBytes();
  }
}

/// Monkey's Audio (.ape) 容器：文件尾 APEv2（主标签）+ 可选 ID3v1（保留原文）。
class ApeCodec {
  ApeCodec._();

  static Future<MediaFile> read(String path) async {
    final warnings = <String>[];
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      if (length < 4) throw CorruptFile(path, '文件过短');
      final magic = await readExactAt(raf, 0, 4);
      if (!(magic[0] == 0x4D && magic[1] == 0x41 && magic[2] == 0x43 && magic[3] == 0x20)) {
        throw CorruptFile(path, '缺少 MAC 标识');
      }
      var end = length;
      TagInstance? id3v1;
      if (end >= 128) {
        final tail = await readExactAt(raf, end - 128, 128);
        if (Id3v1Codec.hasTag(tail)) {
          id3v1 = Id3v1Codec.parse(tail, path: path);
          end -= 128;
        }
      }
      ApeTagLocation? ape;
      if (end >= Apev2Codec.footerSize) {
        ape = await Apev2Codec.readFooter(raf, end - Apev2Codec.footerSize, path);
      }
      final tags = <TagInstance>[
        ape?.tag ?? TagInstance(kind: TagKind.apev2, version: '2000', meta: {'present': false}),
      ];
      if (id3v1 != null) tags.add(id3v1);
      if (ape == null) warnings.add('未发现 APEv2 标签（保存时会新建）');
      return MediaFile(path: path, container: ContainerKind.ape, tags: tags, warnings: warnings);
    } finally {
      await raf.close();
    }
  }

  static Future<void> write(MediaFile model, WriteOptions options) async {
    final path = model.path;
    final tag = model.tagOfKind(TagKind.apev2) ?? TagInstance(kind: TagKind.apev2, version: '2000');
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      var end = length;
      if (end >= 128) {
        final tail = await readExactAt(raf, end - 128, 128);
        if (Id3v1Codec.hasTag(tail)) end -= 128;
      }
      final id3v1Len = length - end;
      ApeTagLocation? oldApe;
      if (end >= Apev2Codec.footerSize) {
        oldApe = await Apev2Codec.readFooter(raf, end - Apev2Codec.footerSize, path);
      }
      final audioEnd = oldApe?.start ?? end;
      final newBytes = tag.frames.isNotEmpty ? Apev2Codec.serialize(tag) : null;
      await atomicRewrite(path, (out) async {
        await copyRange(raf, out, 0, audioEnd);
        if (newBytes != null) await out.writeFrom(newBytes);
        if (id3v1Len > 0) await copyRange(raf, out, end, id3v1Len);
      });
    } finally {
      await raf.close();
    }
  }
}
