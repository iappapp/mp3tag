import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../binio.dart';
import '../covers.dart';
import '../encodings.dart';
import '../errors.dart';
import '../model.dart';

class _TopBox {
  final String type;
  final int offset;
  final int size;
  _TopBox({required this.type, required this.offset, required this.size});
}

/// 内存中的 box 树节点：容器递归解析，其余为原始叶子。
class _Box {
  String type;
  Uint8List? payload;
  List<_Box>? children;
  Uint8List? prefix; // 仅 meta(fullbox) 使用：4 字节 version/flags

  _Box.leaf(this.type, Uint8List this.payload)
      : children = null,
        prefix = null;

  _Box.container(this.type, List<_Box> this.children, {this.prefix})
      : payload = null;

  int get size {
    if (children != null) {
      var s = 8 + (prefix?.length ?? 0);
      for (final c in children!) {
        s += c.size;
      }
      return s;
    }
    return 8 + payload!.length;
  }

  Uint8List serialize() {
    final w = ByteWriter();
    w.u32be(size);
    w.bytes(encodeLatin1Lossy(type));
    if (children != null) {
      if (prefix != null) w.bytes(prefix!);
      for (final c in children!) {
        w.bytes(c.serialize());
      }
    } else {
      w.bytes(payload!);
    }
    return w.toBytes();
  }
}

/// MP4 / M4A：ISO BMFF 容器，标签位于 moov/udta/meta/ilst。
class Mp4Codec {
  Mp4Codec._();

  static const Set<String> _containerTypes = {
    'moov', 'trak', 'mdia', 'minf', 'stbl', 'udta', 'edts', 'dinf',
  };

  static const Set<String> _editableTextAtoms = {
    '\u00A9nam', '\u00A9ART', '\u00A9alb', '\u00A9day',
    '\u00A9gen', '\u00A9cmt', '\u00A9wrt', 'aART',
  };

  static const Set<String> _structuredAtoms = {
    'trkn', 'disk', 'cpil', 'gnre', 'covr',
  };

  // -------------------------------------------------------------------------
  // 读取
  // -------------------------------------------------------------------------

  static Future<MediaFile> read(String path) async {
    final warnings = <String>[];
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      final top = await _scanTopLevel(raf, length, path, warnings: warnings);
      _TopBox? moovInfo;
      for (final b in top) {
        if (b.type == 'moov') {
          moovInfo = b;
          break;
        }
      }
      if (moovInfo == null) throw CorruptFile(path, '缺少 moov box');
      final moovBytes = await readExactAt(raf, moovInfo.offset, moovInfo.size);
      final moov = _moovFromBytes(moovBytes, path);
      final udta = _findChild(moov, 'udta');
      final meta = udta == null ? null : _findChild(udta, 'meta');
      final ilst = meta == null ? null : _findChild(meta, 'ilst');
      final frames = <TagFrame>[];
      if (ilst != null && ilst.payload != null && ilst.payload!.isNotEmpty) {
        frames.addAll(_parseIlst(ilst.payload!, path));
      }
      return MediaFile(
        path: path,
        container: ContainerKind.mp4,
        tags: [
          TagInstance(
            kind: TagKind.mp4Ilst,
            frames: frames,
            meta: {'present': frames.isNotEmpty},
          ),
        ],
        warnings: warnings,
      );
    } finally {
      await raf.close();
    }
  }

  static Future<List<_TopBox>> _scanTopLevel(
      RandomAccessFile raf, int length, String path,
      {List<String>? warnings, bool strict = false}) async {
    final boxes = <_TopBox>[];
    var off = 0;
    while (off + 8 <= length) {
      final want = (length - off) < 16 ? (length - off) : 16;
      final head = await readExactAt(raf, off, want);
      final bd = ByteData.sublistView(head);
      var size = bd.getUint32(0, Endian.big);
      final type = latin1.decode(Uint8List.sublistView(head, 4, 8));
      var hdr = 8;
      if (size == 1) {
        if (head.length < 16) throw CorruptFile(path, 'MP4 顶层 box 头不完整');
        size = bd.getUint64(8, Endian.big);
        hdr = 16;
      } else if (size == 0) {
        size = length - off;
      }
      if (size < hdr || off + size > length) {
        throw CorruptFile(path, 'MP4 顶层 box $type 尺寸非法');
      }
      boxes.add(_TopBox(type: type, offset: off, size: size));
      off += size;
    }
    if (off != length) {
      if (strict) {
        throw UnsupportedFile(path, 'MP4 文件尾部存在 $length 字节无法解释的数据');
      }
      warnings?.add('MP4 文件尾部有 ${length - off} 字节未解析数据');
    }
    return boxes;
  }

  static _Box _moovFromBytes(Uint8List moovBytes, String path) {
    final boxes = _parseBoxes(moovBytes, path);
    if (boxes.length != 1 || boxes.first.type != 'moov') {
      throw CorruptFile(path, 'moov 解析失败');
    }
    return boxes.first;
  }

  static List<_Box> _parseBoxes(Uint8List data, String path) {
    final boxes = <_Box>[];
    var off = 0;
    final bd = ByteData.sublistView(data);
    while (off + 8 <= data.length) {
      var size = bd.getUint32(off, Endian.big);
      final type = latin1.decode(Uint8List.sublistView(data, off + 4, off + 8));
      var hdr = 8;
      if (size == 1) {
        if (off + 16 > data.length) throw CorruptFile(path, 'MP4 box 头不完整($type)');
        size = bd.getUint64(off + 8, Endian.big);
        hdr = 16;
      } else if (size == 0) {
        size = data.length - off;
      }
      if (size < hdr || off + size > data.length) {
        throw CorruptFile(path, 'MP4 box $type 尺寸非法');
      }
      final payload = Uint8List.sublistView(data, off + hdr, off + size);
      if (_containerTypes.contains(type)) {
        boxes.add(_Box.container(type, _parseBoxes(payload, path)));
      } else if (type == 'meta') {
        var childStart = 0;
        var prefix;
        if (payload.length >= 4 && ByteData.sublistView(payload).getUint32(0, Endian.big) == 0) {
          childStart = 4;
          prefix = Uint8List.fromList([0, 0, 0, 0]);
        }
        final childData = childStart == 0 ? payload : Uint8List.sublistView(payload, childStart);
        boxes.add(_Box.container('meta', _parseBoxes(childData, path), prefix: prefix));
      } else {
        boxes.add(_Box.leaf(type, payload));
      }
      off += size;
    }
    if (off != data.length) {
      throw CorruptFile(path, 'MP4 box 序列末尾有 ${data.length - off} 字节残留');
    }
    return boxes;
  }

  static _Box? _findChild(_Box parent, String type) {
    final ch = parent.children;
    if (ch == null) return null;
    for (final c in ch) {
      if (c.type == type) return c;
    }
    return null;
  }

  static List<TagFrame> _parseIlst(Uint8List payload, String path) {
    final frames = <TagFrame>[];
    var off = 0;
    final bd = ByteData.sublistView(payload);
    while (off + 8 <= payload.length) {
      final size = bd.getUint32(off, Endian.big);
      final type = latin1.decode(Uint8List.sublistView(payload, off + 4, off + 8));
      if (size < 8 || off + size > payload.length) {
        throw CorruptFile(path, 'ilst 子项 $type 尺寸非法');
      }
      final itemEnd = off + size;
      var inner = off + 8;
      // 窥探第一个 data atom 的类型
      int? firstDataType;
      if (inner + 16 <= itemEnd) {
        final dsize = bd.getUint32(inner, Endian.big);
        final dtype = latin1.decode(Uint8List.sublistView(payload, inner + 4, inner + 8));
        if (dtype == 'data' && dsize >= 16 && inner + dsize <= itemEnd) {
          firstDataType = bd.getUint32(inner + 8, Endian.big) & 0xFFFFFF;
        }
      }
      final isText = _editableTextAtoms.contains(type);
      final isStructured = _structuredAtoms.contains(type) &&
          (type != 'gnre' || firstDataType != null);
      if (isText || isStructured) {
        final startCount = frames.length;
        var raw = false;
        while (inner + 8 <= itemEnd) {
          final dsize = bd.getUint32(inner, Endian.big);
          final dtype = latin1.decode(Uint8List.sublistView(payload, inner + 4, inner + 8));
          if (dtype != 'data' || dsize < 16 || inner + dsize > itemEnd) {
            raw = true;
            break;
          }
          final dataType = bd.getUint32(inner + 8, Endian.big) & 0xFFFFFF;
          final data = Uint8List.fromList(
              Uint8List.sublistView(payload, inner + 16, inner + dsize));
          frames.add(_frameFromData(type, dataType, data));
          inner += dsize;
        }
        if (!raw && frames.length > startCount) {
          off = itemEnd;
          continue;
        }
        // 回退：整项原样透传（丢弃已解析的半成品）
        frames.removeRange(startCount, frames.length);
        frames.add(_rawItem(type, Uint8List.sublistView(payload, off, itemEnd)));
        off = itemEnd;
        continue;
      }
      frames.add(_rawItem(type, Uint8List.sublistView(payload, off, itemEnd)));
      off = itemEnd;
    }
    return frames;
  }

  static TagFrame _rawItem(String type, Uint8List view) => TagFrame(
        type,
        BinaryValue(Uint8List.fromList(view)),
        meta: {'raw': true, 'rawItem': true},
      );

  static TagFrame _frameFromData(String name, int dataType, Uint8List data) {
    if (name == 'covr') {
      final declared = dataType == 14
          ? 'image/png'
          : (dataType == 13 ? 'image/jpeg' : '');
      final mime = normalizeImageMime(declared, data);
      return TagFrame('covr', PictureValue(CoverArt(data, mime: mime, pictureType: 3)),
          meta: {'mp4Type': dataType});
    }
    if (_structuredAtoms.contains(name)) {
      return TagFrame(name, BinaryValue(data, dataType: dataType));
    }
    String value;
    if (dataType == 1) {
      value = utf8.decode(data, allowMalformed: true);
    } else if (dataType == 2) {
      // UTF-16：有 BOM 按 BOM，否则按大端
      final hasBom = data.length >= 2 &&
          ((data[0] == 0xFE && data[1] == 0xFF) || (data[0] == 0xFF && data[1] == 0xFE));
      value = hasBom
          ? decodeUtf16WithBom(data)
          : decodeUtf16(data, bigEndian: true);
    } else {
      value = tryDecodeUtf8(data) ?? latin1.decode(data);
    }
    return TagFrame(name, TextValue([value]), meta: {'mp4Type': dataType});
  }

  // -------------------------------------------------------------------------
  // 序列化
  // -------------------------------------------------------------------------

  static Uint8List _itemAtom(String name, Uint8List body) {
    final w = ByteWriter();
    w.u32be(8 + body.length);
    w.bytes(encodeLatin1Lossy(name));
    w.bytes(body);
    return w.toBytes();
  }

  static Uint8List _dataAtom(int type, List<int> data) {
    final w = ByteWriter();
    w.u32be(16 + data.length);
    w.bytes(const [0x64, 0x61, 0x74, 0x61]); // data
    w.u32be(type & 0xFFFFFF);
    w.u32be(0); // locale
    w.bytes(data);
    return w.toBytes();
  }

  static Uint8List? _itemBody(TagFrame f) {
    final v = f.value;
    if (v is TextValue) {
      final s = v.values.join(' / ');
      return _dataAtom(1, utf8.encode(s));
    }
    if (v is BinaryValue) {
      return _dataAtom(v.dataType, v.data);
    }
    return null;
  }

  static Uint8List _serializeIlst(List<TagFrame> frames) {
    final w = ByteWriter();
    var covrEmitted = false;
    for (final f in frames) {
      if (f.meta['rawItem'] == true && f.value is BinaryValue) {
        w.bytes((f.value as BinaryValue).data);
        continue;
      }
      if (f.id == 'covr') {
        if (covrEmitted) continue;
        covrEmitted = true;
        final inner = ByteWriter();
        var any = false;
        for (final c in frames) {
          if (c.id != 'covr' || c.value is! PictureValue) continue;
          any = true;
          final cover = (c.value as PictureValue).cover;
          final type = (c.meta['mp4Type'] as int?) ??
              (cover.mime == 'image/png' ? 14 : 13);
          inner.bytes(_dataAtom(type, cover.data));
        }
        if (any) {
          w.bytes(_itemAtom('covr', inner.toBytes()));
        }
        continue;
      }
      final body = _itemBody(f);
      if (body == null) continue;
      w.bytes(_itemAtom(f.id, body));
    }
    return w.toBytes();
  }

  static Uint8List _minimalHdlr() {
    final w = ByteWriter();
    w.u32be(0); // version/flags
    w.u32be(0); // pre_defined
    w.bytes(const [0x6D, 0x64, 0x69, 0x72]); // 'mdir'
    w.bytes(const [0x61, 0x70, 0x70, 0x6C]); // 'appl'
    w.zeros(8); // reserved[1..2]
    w.u8(0); // 空名称
    return w.toBytes();
  }

  static _Box _ensureIlst(_Box moov) {
    var udta = _findChild(moov, 'udta');
    if (udta == null) {
      udta = _Box.container('udta', []);
      moov.children!.add(udta);
    }
    var meta = _findChild(udta, 'meta');
    if (meta == null) {
      meta = _Box.container('meta', [_Box.leaf('hdlr', _minimalHdlr())],
          prefix: Uint8List.fromList([0, 0, 0, 0]));
      udta.children!.add(meta);
    }
    var ilst = _findChild(meta, 'ilst');
    if (ilst == null) {
      ilst = _Box.leaf('ilst', Uint8List(0));
      meta.children!.add(ilst);
    }
    return ilst;
  }

  static bool _hasBox(_Box box, String type) {
    if (box.type == type) return true;
    final ch = box.children;
    if (ch == null) return false;
    for (final c in ch) {
      if (_hasBox(c, type)) return true;
    }
    return false;
  }

  static bool _hasEncryptedSampleEntry(_Box box) {
    final ch = box.children;
    if (ch == null) {
      if (box.type == 'stsd' && box.payload != null) {
        return containsAscii(box.payload!, 'sinf') ||
            containsAscii(box.payload!, 'encv') ||
            containsAscii(box.payload!, 'enca');
      }
      return false;
    }
    for (final c in ch) {
      if (_hasEncryptedSampleEntry(c)) return true;
    }
    return false;
  }

  static void _patchChunkOffsets(_Box box, int oldMoovEnd, int delta, String path) {
    final ch = box.children;
    if (ch == null) {
      if (box.type == 'stco' || box.type == 'co64') {
        final p = box.payload!;
        if (p.length < 8) throw CorruptFile(path, '${box.type} 数据不完整');
        final bd = ByteData.sublistView(p);
        final count = bd.getUint32(4, Endian.big);
        final entrySize = box.type == 'stco' ? 4 : 8;
        if (8 + count * entrySize > p.length) {
          throw CorruptFile(path, '${box.type} 条目越界');
        }
        for (var i = 0; i < count; i++) {
          final at = 8 + i * entrySize;
          if (box.type == 'stco') {
            final v = bd.getUint32(at, Endian.big);
            if (v >= oldMoovEnd) {
              final nv = v + delta;
              if (nv < 0 || nv > 0xFFFFFFFF) {
                throw UnsupportedFile(path, 'stco 偏移溢出（文件超过 4GB 且未使用 co64）');
              }
              bd.setUint32(at, nv, Endian.big);
            }
          } else {
            final v = bd.getUint64(at, Endian.big);
            if (v >= oldMoovEnd) {
              final nv = v + delta;
              if (nv < 0) throw UnsupportedFile(path, 'co64 偏移非法');
              bd.setUint64(at, nv, Endian.big);
            }
          }
        }
      }
      return;
    }
    for (final c in ch) {
      _patchChunkOffsets(c, oldMoovEnd, delta, path);
    }
  }

  // -------------------------------------------------------------------------
  // 写回
  // -------------------------------------------------------------------------

  static Future<void> write(MediaFile model, WriteOptions options) async {
    final path = model.path;
    final tag = model.tagOfKind(TagKind.mp4Ilst) ?? TagInstance(kind: TagKind.mp4Ilst);
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      final top = await _scanTopLevel(raf, length, path, strict: true);
      _TopBox? moovInfo;
      for (final b in top) {
        if (b.type == 'moof' || b.type == 'sidx' || b.type == 'mfra' || b.type == 'styp') {
          throw UnsupportedFile(path, '分片 MP4 不支持写入');
        }
        if (b.type == 'moov' && moovInfo == null) moovInfo = b;
      }
      if (moovInfo == null) throw CorruptFile(path, '缺少 moov box');
      final oldMoovBytes = await readExactAt(raf, moovInfo.offset, moovInfo.size);
      final moov = _moovFromBytes(oldMoovBytes, path);
      if (_hasBox(moov, 'mvex')) throw UnsupportedFile(path, '分片 MP4 不支持写入');
      if (_hasEncryptedSampleEntry(moov)) throw UnsupportedFile(path, '加密 MP4 不支持写入');

      final ilst = _ensureIlst(moov);
      ilst.payload = _serializeIlst(tag.frames);

      final oldMoovEnd = moovInfo.offset + moovInfo.size;
      final delta = moov.size - moovInfo.size;
      if (delta != 0) {
        _patchChunkOffsets(moov, oldMoovEnd, delta, path);
      }
      final newMoov = moov.serialize();

      await atomicRewrite(path, (out) async {
        for (final b in top) {
          if (b.offset == moovInfo!.offset) {
            await out.writeFrom(newMoov);
          } else {
            await copyRange(raf, out, b.offset, b.size);
          }
        }
      });
    } finally {
      await raf.close();
    }
  }
}
