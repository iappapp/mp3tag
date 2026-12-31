import 'dart:typed_data';

/// 标签类型（对应 kid3 的 TaggedFile::TagType）。
enum TagKind { id3v1, id3v2, vorbis, mp4Ilst, apev2, riffInfo }

/// 容器类型。
enum ContainerKind { mp3, mp4, flac, ape, wav, aacAdts }

sealed class FrameValue {
  const FrameValue();
}

/// 文本帧（多值用列表保存，不预先拼接）。
class TextValue extends FrameValue {
  final List<String> values;
  const TextValue(this.values);
}

/// ID3v2 COMM 帧：语言 + 短描述 + 正文。
class CommentValue extends FrameValue {
  final String lang;
  final String desc;
  final String text;
  const CommentValue(this.lang, this.desc, this.text);
}

class CoverArt {
  final Uint8List data;
  final String mime;
  final int pictureType; // 3 = 封面（正面）
  final String description;
  const CoverArt(
    this.data, {
    this.mime = 'image/jpeg',
    this.pictureType = 3,
    this.description = '',
  });
}

class PictureValue extends FrameValue {
  final CoverArt cover;
  const PictureValue(this.cover);
}

/// 不透明的二进制帧：codec 原样透传（meta 里可带原始 flags / data type）。
class BinaryValue extends FrameValue {
  final Uint8List data;
  final int dataType;
  const BinaryValue(this.data, {this.dataType = 0});
}

/// 通用帧：id 为各格式的原始标识，meta 携带透传所需的附加属性。
class TagFrame {
  String id;
  FrameValue value;
  Map<String, Object?> meta;
  TagFrame(this.id, this.value, {Map<String, Object?>? meta})
      : meta = meta ?? {};

  bool get isRawPassthrough => meta['raw'] == true;
}

class TagInstance {
  final TagKind kind;
  String version;
  final List<TagFrame> frames;
  Map<String, Object?> meta;

  TagInstance({
    required this.kind,
    this.version = '',
    List<TagFrame>? frames,
    Map<String, Object?>? meta,
  })  : frames = frames ?? <TagFrame>[],
        meta = meta ?? <String, Object?>{};

  TagFrame? firstWhere(bool Function(TagFrame) test) {
    for (final f in frames) {
      if (test(f)) return f;
    }
    return null;
  }
}

class MediaFile {
  final String path;
  final ContainerKind container;
  final List<TagInstance> tags;
  final List<String> warnings;

  MediaFile({
    required this.path,
    required this.container,
    List<TagInstance>? tags,
    List<String>? warnings,
  })  : tags = tags ?? <TagInstance>[],
        warnings = warnings ?? <String>[];

  TagInstance? tagOfKind(TagKind kind) {
    for (final t in tags) {
      if (t.kind == kind) return t;
    }
    return null;
  }
}

/// 写回选项。
class WriteOptions {
  /// ID3v2 标签末尾保留的 padding 字节数。
  final int padding;

  /// MP3 写回时是否把可表示的字段同步到 ID3v1。
  final bool syncId3v1;

  const WriteOptions({this.padding = 2048, this.syncId3v1 = false});
}
