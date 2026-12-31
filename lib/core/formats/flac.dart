import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../binio.dart';
import '../covers.dart';
import '../encodings.dart';
import '../errors.dart';
import '../model.dart';
import 'id3v2.dart';

/// FLAC：`fLaC` + 元数据块（STREAMINFO/PADDING/VORBIS_COMMENT/PICTURE/...）+ 音频帧。
class FlacCodec {
  FlacCodec._();

  static const int _typeStreamInfo = 0;
  static const int _typePadding = 1;
  static const int _typeVorbisComment = 4;
  static const int _typePicture = 6;

  static Future<MediaFile> read(String path) async {
    final warnings = <String>[];
    final frames = <TagFrame>[];
    final meta = <String, Object?>{'present': false};
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      var pos = 0;
      if (length >= 10) {
        final head10 = await readExactAt(raf, 0, 10);
        final id3Len =
            Id3v2Codec.tagLengthFromHeader(head10, fileLength: length, path: path);
        if (id3Len != null) {
          pos = id3Len;
          warnings.add('FLAC 前存在非标准 ID3v2 标签，已跳过（写回时原样保留）');
        }
      }
      if (pos + 4 > length) throw CorruptFile(path, '文件过短');
      final magic = await readExactAt(raf, pos, 4);
      if (!(magic[0] == 0x66 && magic[1] == 0x4C && magic[2] == 0x61 && magic[3] == 0x43)) {
        throw CorruptFile(path, '缺少 fLaC 标识');
      }
      pos += 4;
      var last = false;
      while (!last) {
        if (pos + 4 > length) throw CorruptFile(path, 'FLAC 元数据块头越界');
        final hdr = await readExactAt(raf, pos, 4);
        last = (hdr[0] & 0x80) != 0;
        final type = hdr[0] & 0x7F;
        final len = (hdr[1] << 16) | (hdr[2] << 8) | hdr[3];
        pos += 4;
        if (pos + len > length) throw CorruptFile(path, 'FLAC 元数据块越界');
        if (type == _typeVorbisComment) {
          final data = await readExactAt(raf, pos, len);
          _parseVorbisComment(data, frames, meta, warnings, path);
          meta['present'] = true;
        } else if (type == _typePicture) {
          final data = await readExactAt(raf, pos, len);
          frames.add(_parsePicture(data, path));
        }
        pos += len;
      }
      return MediaFile(
        path: path,
        container: ContainerKind.flac,
        tags: [TagInstance(kind: TagKind.vorbis, frames: frames, meta: meta)],
        warnings: warnings,
      );
    } finally {
      await raf.close();
    }
  }

  static void _parseVorbisComment(Uint8List data, List<TagFrame> frames,
      Map<String, Object?> meta, List<String> warnings, String path) {
    final r = ByteReader(data);
    try {
      final vendorLen = r.u32le();
      final vendor = utf8.decode(r.view(vendorLen), allowMalformed: true);
      meta['vendor'] = vendor;
      final count = r.u32le();
      for (var i = 0; i < count; i++) {
        final len = r.u32le();
        final line = utf8.decode(r.view(len), allowMalformed: true);
        final eq = line.indexOf('=');
        if (eq <= 0) {
          frames.add(TagFrame('', TextValue([line]), meta: {'rawComment': true}));
          continue;
        }
        final key = line.substring(0, eq);
        final value = line.substring(eq + 1);
        if (key.toUpperCase() == 'METADATA_BLOCK_PICTURE') {
          try {
            final bytes = base64Decode(value.trim());
            final frame = _parsePicture(bytes, path);
            frame.meta['legacy'] = true;
            frames.add(frame);
          } catch (_) {
            warnings.add('忽略无法解码的 METADATA_BLOCK_PICTURE');
          }
          continue;
        }
        frames.add(TagFrame(key.toUpperCase(), TextValue([value])));
      }
    } on RangeError {
      throw CorruptFile(path, 'VORBIS_COMMENT 块数据不完整');
    }
  }

  static TagFrame _parsePicture(Uint8List data, String path) {
    final r = ByteReader(data);
    try {
      final type = r.u32be();
      final mimeLen = r.u32be();
      final mime = latin1.decode(r.view(mimeLen));
      final descLen = r.u32be();
      final desc = utf8.decode(r.view(descLen), allowMalformed: true);
      final w = r.u32be();
      final h = r.u32be();
      r.u32be(); // 色深
      r.u32be(); // 索引色数
      final dataLen = r.u32be();
      final img = Uint8List.fromList(r.view(dataLen));
      final cover = CoverArt(img,
          mime: normalizeImageMime(mime, img),
          pictureType: type,
          description: desc);
      return TagFrame('PICTURE', PictureValue(cover),
          meta: {'width': w, 'height': h, 'mime': mime});
    } on RangeError {
      throw CorruptFile(path, 'PICTURE 块数据不完整');
    }
  }

  static Uint8List _encodePicture(CoverArt cover) {
    final w = ByteWriter();
    w.u32be(cover.pictureType);
    final mime = encodeLatin1Lossy(cover.mime);
    w.u32be(mime.length);
    w.bytes(mime);
    final desc = Uint8List.fromList(utf8.encode(cover.description));
    w.u32be(desc.length);
    w.bytes(desc);
    final size = imageSize(cover.data);
    w.u32be(size?.width ?? 0);
    w.u32be(size?.height ?? 0);
    w.u32be(0); // 色深
    w.u32be(0); // 索引色数
    w.u32be(cover.data.length);
    w.bytes(cover.data);
    return w.toBytes();
  }

  static Uint8List _buildVorbisComment(TagInstance tag) {
    final entries = <String>[];
    for (final f in tag.frames) {
      if (f.value is! TextValue) continue;
      if (f.id == 'PICTURE' || f.meta['legacy'] == true) continue;
      final vals = (f.value as TextValue).values;
      if (f.meta['rawComment'] == true || f.id.isEmpty) {
        for (final v in vals) {
          entries.add(v);
        }
        continue;
      }
      for (final v in vals) {
        entries.add('${f.id.toUpperCase()}=$v');
      }
    }
    final vendor = (tag.meta['vendor'] as String?) ?? 'mp3tag';
    final w = ByteWriter();
    final vb = Uint8List.fromList(utf8.encode(vendor));
    w.u32le(vb.length);
    w.bytes(vb);
    w.u32le(entries.length);
    for (final e in entries) {
      final b = Uint8List.fromList(utf8.encode(e));
      w.u32le(b.length);
      w.bytes(b);
    }
    return w.toBytes();
  }

  static Future<void> write(MediaFile model, WriteOptions options) async {
    final path = model.path;
    final tag = model.tagOfKind(TagKind.vorbis) ?? TagInstance(kind: TagKind.vorbis);
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      var pos = 0;
      var prefixLen = 0;
      if (length >= 10) {
        final head10 = await readExactAt(raf, 0, 10);
        final id3Len =
            Id3v2Codec.tagLengthFromHeader(head10, fileLength: length, path: path);
        if (id3Len != null) {
          pos = id3Len;
          prefixLen = id3Len;
        }
      }
      if (pos + 4 > length) throw CorruptFile(path, '文件过短');
      final magic = await readExactAt(raf, pos, 4);
      if (!(magic[0] == 0x66 && magic[1] == 0x4C && magic[2] == 0x61 && magic[3] == 0x43)) {
        throw CorruptFile(path, '缺少 fLaC 标识');
      }
      pos += 4;

      Uint8List? streamInfo;
      final kept = <({int type, Uint8List data})>[];
      var oldMetadataBytes = 0;
      var last = false;
      while (!last) {
        if (pos + 4 > length) throw CorruptFile(path, 'FLAC 元数据块头越界');
        final hdr = await readExactAt(raf, pos, 4);
        last = (hdr[0] & 0x80) != 0;
        final type = hdr[0] & 0x7F;
        final len = (hdr[1] << 16) | (hdr[2] << 8) | hdr[3];
        pos += 4;
        if (pos + len > length) throw CorruptFile(path, 'FLAC 元数据块越界');
        oldMetadataBytes += 4 + len;
        if (type != _typePadding &&
            type != _typeVorbisComment &&
            type != _typePicture) {
          final data = await readExactAt(raf, pos, len);
          if (type == _typeStreamInfo && streamInfo == null) {
            streamInfo = data;
          } else {
            kept.add((type: type, data: data));
          }
        }
        pos += len;
      }
      final audioStart = pos;
      if (streamInfo == null) throw CorruptFile(path, '缺少 STREAMINFO 块');

      final blocks = <({int type, Uint8List data})>[];
      blocks.add((type: _typeStreamInfo, data: streamInfo));
      blocks.addAll(kept);
      blocks.add((type: _typeVorbisComment, data: _buildVorbisComment(tag)));
      // 旧式写在 Vorbis Comment 里的 base64 METADATA_BLOCK_PICTURE（legacy）在
      // _buildVorbisComment 中被跳过，这里统一升格为原生 PICTURE 块写回，避免丢封面。
      for (final f in tag.frames) {
        if (f.id == 'PICTURE' && f.value is PictureValue) {
          blocks.add(
              (type: _typePicture, data: _encodePicture((f.value as PictureValue).cover)));
        }
      }

      var withoutPadding = 0;
      for (final b in blocks) {
        withoutPadding += 4 + b.data.length;
      }
      var padLen = oldMetadataBytes - withoutPadding;
      if (padLen < 0) padLen = 8192;
      final hasPadding = padLen >= 4;
      if (hasPadding) {
        blocks.add((type: _typePadding, data: Uint8List(padLen - 4)));
      }

      final w = ByteWriter();
      for (var i = 0; i < blocks.length; i++) {
        final lastFlag = i == blocks.length - 1 ? 0x80 : 0;
        final len = blocks[i].data.length;
        if (len > 0xFFFFFF) {
          throw UnsupportedFile(path, 'FLAC 元数据块超过 16MB 上限');
        }
        w.u8(lastFlag | blocks[i].type);
        w.u24be(len);
        w.bytes(blocks[i].data);
      }
      final metadata = w.toBytes();

      await atomicRewrite(path, (out) async {
        if (prefixLen > 0) {
          await copyRange(raf, out, 0, prefixLen);
        }
        await out.writeFrom(const [0x66, 0x4C, 0x61, 0x43]);
        await out.writeFrom(metadata);
        await copyRange(raf, out, audioStart, length - audioStart);
      });
    } finally {
      await raf.close();
    }
  }
}
