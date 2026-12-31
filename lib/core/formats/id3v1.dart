import 'dart:convert';
import 'dart:typed_data';

import '../binio.dart';
import '../encodings.dart';
import '../genres.dart';
import '../model.dart';

/// ID3v1 / ID3v1.1：文件末尾 128 字节，Latin-1 固定字段。
class Id3v1Codec {
  Id3v1Codec._();

  static const int tagLength = 128;

  static bool hasTag(Uint8List last128) =>
      last128.length >= 128 &&
      last128[last128.length - 128] == 0x54 && // T
      last128[last128.length - 127] == 0x41 && // A
      last128[last128.length - 126] == 0x47; // G

  static String _field(Uint8List b, int start, int len) {
    var end = start + len;
    while (end > start && b[end - 1] == 0) {
      end--;
    }
    var s = latin1.decode(Uint8List.sublistView(b, start, end));
    s = s.replaceAll('\x00', '').trim();
    return s;
  }

  static TagInstance parse(Uint8List bytes, {String path = '<memory>'}) {
    if (bytes.length < tagLength) {
      throw ArgumentError('ID3v1 需要 128 字节');
    }
    final b = bytes.length == tagLength
        ? bytes
        : Uint8List.sublistView(bytes, bytes.length - tagLength);
    final frames = <TagFrame>[];
    void add(String id, String v) {
      if (v.isNotEmpty) frames.add(TagFrame(id, TextValue([v])));
    }

    add('title', _field(b, 3, 30));
    add('artist', _field(b, 33, 30));
    add('album', _field(b, 63, 30));
    add('year', _field(b, 93, 4));
    final isV11 = b[125] == 0 && b[126] != 0;
    add('comment', _field(b, 97, isV11 ? 28 : 30));
    if (isV11) add('track', '${b[126]}');
    final genre = genreName(b[127]);
    if (genre != null) add('genre', genre);
    return TagInstance(
      kind: TagKind.id3v1,
      version: isV11 ? '1.1' : '1.0',
      frames: frames,
    );
  }

  static String _text(TagInstance tag, String id) {
    final f = tag.firstWhere((f) => f.id == id);
    if (f == null) return '';
    final v = f.value;
    if (v is TextValue && v.values.isNotEmpty) return v.values.first;
    return '';
  }

  static void _put(ByteWriter w, String s, int len) {
    final enc = encodeLatin1Lossy(s);
    for (var i = 0; i < len; i++) {
      w.u8(i < enc.length ? enc[i] : 0);
    }
  }

  static Uint8List serialize(TagInstance tag) {
    final w = ByteWriter();
    w.bytes(const [0x54, 0x41, 0x47]); // TAG
    _put(w, _text(tag, 'title'), 30);
    _put(w, _text(tag, 'artist'), 30);
    _put(w, _text(tag, 'album'), 30);
    final year = _text(tag, 'year');
    _put(w, year.length > 4 ? year.substring(0, 4) : year, 4);
    final track = int.tryParse(_text(tag, 'track'));
    final comment = _text(tag, 'comment');
    if (track != null && track > 0 && track < 256) {
      _put(w, comment, 28);
      w.u8(0);
      w.u8(track);
    } else {
      _put(w, comment, 30);
    }
    final genre = _text(tag, 'genre');
    var idx = 255;
    if (genre.isNotEmpty) {
      idx = genreIndex(genre) ?? int.tryParse(genre) ?? 255;
      if (idx < 0 || idx >= kGenres.length) idx = 255;
    }
    w.u8(idx);
    final out = w.toBytes();
    if (out.length != tagLength) {
      throw StateError('ID3v1 长度错误: ${out.length}');
    }
    return out;
  }
}
