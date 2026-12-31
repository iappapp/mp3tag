import 'dart:io';
import 'dart:typed_data';

import '../binio.dart';
import '../errors.dart';
import '../model.dart';
import 'apev2.dart';
import 'id3v1.dart';
import 'id3v2.dart';

/// MP3 容器：可选前置 ID3v2 + 音频 + 可选尾部 APEv2/ID3v1。
class Mp3Codec {
  Mp3Codec._();

  static Future<MediaFile> read(String path) async {
    final warnings = <String>[];
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      TagInstance? id3v2;
      var audioStart = 0;
      if (length >= 10) {
        final head = await readExactAt(raf, 0, 10);
        final tagLen =
            Id3v2Codec.tagLengthFromHeader(head, fileLength: length, path: path);
        if (tagLen != null) {
          final bytes = await readExactAt(raf, 0, tagLen);
          id3v2 = Id3v2Codec.parse(bytes, path: path).tag;
          id3v2.meta['present'] = true;
          audioStart = tagLen;
          final dropped = id3v2.meta['droppedV22Frames'] as int? ?? 0;
          if (dropped > 0) {
            warnings.add('ID3v2.2 标签中 $dropped 个无法映射的帧将在写回时丢弃');
          }
        }
      }
      var end = length;
      TagInstance? id3v1;
      if (end - 128 >= audioStart) {
        final tail = await readExactAt(raf, end - 128, 128);
        if (Id3v1Codec.hasTag(tail)) {
          id3v1 = Id3v1Codec.parse(tail, path: path);
          end -= 128;
        }
      }
      ApeTagLocation? ape;
      if (end - 32 >= audioStart) {
        try {
          ape = await Apev2Codec.readFooter(raf, end - 32, path);
        } on TagException {
          ape = null; // 损坏的 APE 尾部：忽略，写回时原样保留字节
        }
      }
      final tags = <TagInstance>[
        id3v2 ?? TagInstance(kind: TagKind.id3v2, version: '2.3', meta: {'present': false}),
      ];
      if (id3v1 != null) tags.add(id3v1);
      if (ape != null) {
        final t = ape.tag;
        t.meta['readOnlyView'] = true;
        tags.add(t);
        warnings.add('文件尾部存在 APEv2 标签，本程序只读并原样保留');
      }
      return MediaFile(path: path, container: ContainerKind.mp3, tags: tags, warnings: warnings);
    } finally {
      await raf.close();
    }
  }

  static Future<void> write(MediaFile model, WriteOptions options) async {
    final path = model.path;
    final id3v2 = model.tagOfKind(TagKind.id3v2);
    final id3v1Model = model.tagOfKind(TagKind.id3v1);
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      var oldAudioStart = 0;
      if (length >= 10) {
        final head = await readExactAt(raf, 0, 10);
        final tagLen =
            Id3v2Codec.tagLengthFromHeader(head, fileLength: length, path: path);
        if (tagLen != null) oldAudioStart = tagLen;
      }
      var end = length;
      var oldId3v1Len = 0;
      if (end - 128 >= oldAudioStart) {
        final tail = await readExactAt(raf, end - 128, 128);
        if (Id3v1Codec.hasTag(tail)) {
          oldId3v1Len = 128;
          end -= 128;
        }
      }
      ApeTagLocation? oldApe;
      if (end - 32 >= oldAudioStart) {
        try {
          oldApe = await Apev2Codec.readFooter(raf, end - 32, path);
        } on TagException {
          oldApe = null;
        }
      }
      final apeStart = oldApe?.start ?? end;

      final Uint8List? newId3v2 = (id3v2 != null && id3v2.frames.isNotEmpty)
          ? Id3v2Codec.serialize(id3v2, padding: options.padding)
          : null;
      Uint8List? newId3v1;
      if (id3v1Model != null) {
        if (id3v1Model.frames.isNotEmpty) {
          newId3v1 = Id3v1Codec.serialize(id3v1Model);
        }
      } else if (oldId3v1Len > 0) {
        // 模型里没有 ID3v1 实例：保留原文件的 ID3v1 字节
        newId3v1 = await readExactAt(raf, length - 128, 128);
      }

      await atomicRewrite(path, (out) async {
        if (newId3v2 != null) await out.writeFrom(newId3v2);
        await copyRange(raf, out, oldAudioStart, apeStart - oldAudioStart);
        if (oldApe != null) {
          await copyRange(raf, out, oldApe.start, oldApe.end - oldApe.start);
        }
        if (newId3v1 != null) await out.writeFrom(newId3v1);
      });
    } finally {
      await raf.close();
    }
  }
}

/// ADTS AAC：仅支持文件头部的 ID3v2 标签（尽力而为）。
class AacCodec {
  AacCodec._();

  static Future<MediaFile> read(String path) async {
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      TagInstance? id3v2;
      if (length >= 10) {
        final head = await readExactAt(raf, 0, 10);
        final tagLen =
            Id3v2Codec.tagLengthFromHeader(head, fileLength: length, path: path);
        if (tagLen != null) {
          final bytes = await readExactAt(raf, 0, tagLen);
          id3v2 = Id3v2Codec.parse(bytes, path: path).tag;
          id3v2.meta['present'] = true;
        }
      }
      return MediaFile(
        path: path,
        container: ContainerKind.aacAdts,
        tags: [
          id3v2 ??
              TagInstance(kind: TagKind.id3v2, version: '2.3', meta: {'present': false}),
        ],
      );
    } finally {
      await raf.close();
    }
  }

  static Future<void> write(MediaFile model, WriteOptions options) async {
    final path = model.path;
    final id3v2 = model.tagOfKind(TagKind.id3v2);
    final raf = await File(path).open(mode: FileMode.read);
    try {
      final length = await raf.length();
      var oldAudioStart = 0;
      if (length >= 10) {
        final head = await readExactAt(raf, 0, 10);
        final tagLen =
            Id3v2Codec.tagLengthFromHeader(head, fileLength: length, path: path);
        if (tagLen != null) oldAudioStart = tagLen;
      }
      final Uint8List? newId3v2 = (id3v2 != null && id3v2.frames.isNotEmpty)
          ? Id3v2Codec.serialize(id3v2, padding: options.padding)
          : null;
      await atomicRewrite(path, (out) async {
        if (newId3v2 != null) await out.writeFrom(newId3v2);
        await copyRange(raf, out, oldAudioStart, length - oldAudioStart);
      });
    } finally {
      await raf.close();
    }
  }
}
