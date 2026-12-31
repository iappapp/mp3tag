import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../binio.dart';
import '../encodings.dart';
import '../errors.dart';
import '../model.dart';
import 'id3v2.dart';

class _Chunk {
  final String id;
  final int offset; // chunk 头起点
  final int size; // payload 长度
  final int dataOffset; // payload 起点
  _Chunk(this.id, this.offset, this.size, this.dataOffset);
}

/// WAV（RIFF）：主标签存放在 `ID3 ` chunk（完整 ID3v2），
/// LIST/INFO 作为读取兜底与写入镜像。
class RiffWavCodec {
  RiffWavCodec._();

  static Future<MediaFile> read(String path) async {
    final warnings = <String>[];
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      if (length < 12) throw CorruptFile(path, 'RIFF 头不完整');
      final head = await readExactAt(raf, 0, 12);
      if (!(head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x46)) {
        throw CorruptFile(path, '缺少 RIFF 标识');
      }
      if (!(head[8] == 0x57 && head[9] == 0x41 && head[10] == 0x56 && head[11] == 0x45)) {
        throw CorruptFile(path, '不是 WAVE 文件');
      }
      final chunks = await _walkChunks(raf, length, path);
      TagInstance? id3;
      final infoFrames = <TagFrame>[];
      for (final c in chunks) {
        final upper = c.id.toUpperCase();
        if (upper == 'ID3 ') {
          final data = await readExactAt(raf, c.dataOffset, c.size);
          if (data.length >= 10 &&
              data[0] == 0x49 &&
              data[1] == 0x44 &&
              data[2] == 0x33) {
            try {
              final res = Id3v2Codec.parse(data, path: path);
              if (id3 == null) {
                res.tag.meta['present'] = true;
                id3 = res.tag;
              }
            } on TagException catch (e) {
              warnings.add('RIFF 内 ID3 块解析失败：${e.message}');
            }
          } else {
            warnings.add('ID3 块内容不是 ID3v2 标签，已忽略');
          }
        } else if (c.id == 'LIST' && c.size >= 4) {
          final hdr = await readExactAt(raf, c.dataOffset, 4);
          if (latin1.decode(hdr) == 'INFO') {
            final payload = await readExactAt(raf, c.dataOffset + 4, c.size - 4);
            _parseInfo(payload, infoFrames);
          }
        }
      }
      return MediaFile(
        path: path,
        container: ContainerKind.wav,
        tags: [
          id3 ?? TagInstance(kind: TagKind.id3v2, version: '2.3', meta: {'present': false}),
          TagInstance(
            kind: TagKind.riffInfo,
            frames: infoFrames,
            meta: {'present': infoFrames.isNotEmpty},
          ),
        ],
        warnings: warnings,
      );
    } finally {
      await raf.close();
    }
  }

  static Future<List<_Chunk>> _walkChunks(
      RandomAccessFile raf, int length, String path) async {
    final chunks = <_Chunk>[];
    var off = 12;
    while (off + 8 <= length) {
      final h = await readExactAt(raf, off, 8);
      final id = latin1.decode(Uint8List.sublistView(h, 0, 4));
      final size = ByteData.sublistView(h).getUint32(4, Endian.little);
      if (off + 8 + size > length) {
        throw CorruptFile(path, 'RIFF 块 $id 尺寸越界');
      }
      chunks.add(_Chunk(id, off, size, off + 8));
      off += 8 + size + (size & 1);
    }
    return chunks;
  }

  static void _parseInfo(Uint8List payload, List<TagFrame> frames) {
    var off = 0;
    final bd = ByteData.sublistView(payload);
    while (off + 8 <= payload.length) {
      final id = latin1.decode(Uint8List.sublistView(payload, off, off + 4));
      final size = bd.getUint32(off + 4, Endian.little);
      if (off + 8 + size > payload.length) break;
      final raw = Uint8List.fromList(
          Uint8List.sublistView(payload, off + 8, off + 8 + size));
      var end = raw.length;
      while (end > 0 && raw[end - 1] == 0) {
        end--;
      }
      final trimmed = Uint8List.sublistView(raw, 0, end);
      final text = tryDecodeUtf8(trimmed) ?? decodeCp1252(trimmed);
      frames.add(TagFrame(id, TextValue([text]),
          meta: {'rawBytes': raw, 'dirty': false}));
      off += 8 + size + (size & 1);
    }
  }

  static Uint8List _wrapChunk(String id, Uint8List payload) {
    final w = ByteWriter();
    w.bytes(encodeLatin1Lossy(id));
    w.u32le(payload.length);
    w.bytes(payload);
    if (payload.length & 1 == 1) w.u8(0);
    return w.toBytes();
  }

  static Uint8List? _buildInfoPayload(TagInstance info) {
    final w = ByteWriter();
    w.bytes(const [0x49, 0x4E, 0x46, 0x4F]); // INFO
    var any = false;
    for (final f in info.frames) {
      if (f.value is! TextValue) continue;
      if (f.id.length != 4) continue;
      Uint8List? bytes;
      if (f.meta['dirty'] != true && f.meta['rawBytes'] is Uint8List) {
        bytes = f.meta['rawBytes'] as Uint8List;
      } else {
        final vals = (f.value as TextValue).values;
        final s = vals.isEmpty ? '' : vals.join(' / ');
        if (s.isEmpty) continue;
        bytes = tryEncodeCp1252(s);
        if (bytes == null) continue; // 无法用 CP1252 表示：不镜像
      }
      w.bytes(encodeLatin1Lossy(f.id));
      w.u32le(bytes.length);
      w.bytes(bytes);
      if (bytes.length & 1 == 1) w.u8(0);
      any = true;
    }
    if (!any) return null;
    return w.toBytes();
  }

  static Future<void> write(MediaFile model, WriteOptions options) async {
    final path = model.path;
    final id3 = model.tagOfKind(TagKind.id3v2) ??
        TagInstance(kind: TagKind.id3v2, version: '2.3');
    final info = model.tagOfKind(TagKind.riffInfo);
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      if (length < 12) throw CorruptFile(path, 'RIFF 头不完整');
      final head = await readExactAt(raf, 0, 12);
      if (!(head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x46)) {
        throw CorruptFile(path, '缺少 RIFF 标识');
      }
      if (!(head[8] == 0x57 && head[9] == 0x41 && head[10] == 0x56 && head[11] == 0x45)) {
        throw CorruptFile(path, '不是 WAVE 文件');
      }
      final chunks = await _walkChunks(raf, length, path);

      final Uint8List? newId3Chunk = id3.frames.isNotEmpty
          ? _wrapChunk('ID3 ', Id3v2Codec.serialize(id3, padding: 0))
          : null;
      final infoPayload = info == null ? null : _buildInfoPayload(info);
      final Uint8List? newInfoChunk =
          infoPayload != null ? _wrapChunk('LIST', infoPayload) : null;

      final outs = <({Uint8List? bytes, int srcOffset, int srcSize})>[];
      var hasId3 = false;
      var hasInfo = false;
      for (final c in chunks) {
        final upper = c.id.toUpperCase();
        if (upper == 'ID3 ') {
          if (!hasId3 && newId3Chunk != null) {
            outs.add((bytes: newId3Chunk, srcOffset: 0, srcSize: 0));
          }
          hasId3 = true;
          continue;
        }
        if (c.id == 'LIST' && c.size >= 4) {
          final hdr = await readExactAt(raf, c.dataOffset, 4);
          if (latin1.decode(hdr) == 'INFO') {
            if (!hasInfo && newInfoChunk != null) {
              outs.add((bytes: newInfoChunk, srcOffset: 0, srcSize: 0));
            }
            hasInfo = true;
            continue;
          }
        }
        var full = 8 + c.size + (c.size & 1);
        final avail = length - c.offset;
        if (full > avail) full = avail;
        outs.add((bytes: null, srcOffset: c.offset, srcSize: full));
      }
      if (!hasId3 && newId3Chunk != null) {
        outs.add((bytes: newId3Chunk, srcOffset: 0, srcSize: 0));
      }
      if (!hasInfo && newInfoChunk != null) {
        outs.add((bytes: newInfoChunk, srcOffset: 0, srcSize: 0));
      }

      var total = 12;
      for (final o in outs) {
        total += o.bytes != null ? o.bytes!.length : o.srcSize;
      }
      if (total - 8 > 0xFFFFFFFF) {
        throw UnsupportedFile(path, 'WAV 超过 4GB（RIFF 上限）');
      }
      final riffSize = total - 8;
      await atomicRewrite(path, (out) async {
        final header = ByteWriter();
        header.bytes(const [0x52, 0x49, 0x46, 0x46]);
        header.u32le(riffSize);
        header.bytes(const [0x57, 0x41, 0x56, 0x45]);
        await out.writeFrom(header.toBytes());
        for (final o in outs) {
          if (o.bytes != null) {
            await out.writeFrom(o.bytes!);
          } else {
            await copyRange(raf, out, o.srcOffset, o.srcSize);
          }
        }
      });
    } finally {
      await raf.close();
    }
  }
}
