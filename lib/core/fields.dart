import 'dart:typed_data';

import 'genres.dart';
import 'model.dart';

export 'model.dart' show CoverArt;

/// 语义字段（对应 kid3 的 Frame::Type）。
enum TagField {
  title,
  artist,
  album,
  date,
  track,
  genre,
  comment,
  albumArtist,
  composer,
  disc,
  compilation,
  cover,
}

const Set<TagField> kMultiValueFields = {
  TagField.artist,
  TagField.composer,
  TagField.genre,
};

List<String> splitMultiValue(String value) => value
    .split(' / ')
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList();

/// 容器对应的主标签类型。
TagKind primaryKindFor(ContainerKind c) {
  switch (c) {
    case ContainerKind.mp3:
    case ContainerKind.aacAdts:
    case ContainerKind.wav:
      return TagKind.id3v2;
    case ContainerKind.mp4:
      return TagKind.mp4Ilst;
    case ContainerKind.flac:
      return TagKind.vorbis;
    case ContainerKind.ape:
      return TagKind.apev2;
  }
}

/// 某标签类型是否承载该字段（用于 ID3v1 / INFO 同步时的过滤）。
bool kindSupportsField(TagKind kind, TagField field) {
  const id3v1Fields = {
    TagField.title,
    TagField.artist,
    TagField.album,
    TagField.date,
    TagField.track,
    TagField.genre,
    TagField.comment,
  };
  switch (kind) {
    case TagKind.id3v1:
    case TagKind.riffInfo:
      return id3v1Fields.contains(field);
    case TagKind.id3v2:
    case TagKind.vorbis:
    case TagKind.mp4Ilst:
    case TagKind.apev2:
      return field != TagField.cover;
  }
}

// ---------------------------------------------------------------------------
// 字段读写
// ---------------------------------------------------------------------------

String? readField(TagInstance tag, TagField field) {
  if (field == TagField.cover) return null;
  switch (tag.kind) {
    case TagKind.id3v2:
      return _id3v2Read(tag, field);
    case TagKind.id3v1:
      return _simpleRead(tag, field, _fourccIds);
    case TagKind.vorbis:
      return _vorbisRead(tag, field);
    case TagKind.mp4Ilst:
      return _mp4Read(tag, field);
    case TagKind.apev2:
      return _apeRead(tag, field);
    case TagKind.riffInfo:
      return _simpleRead(tag, field, _fourccIds);
  }
}

void writeField(TagInstance tag, TagField field, String value) {
  if (field == TagField.cover) return;
  final v = value.trim();
  switch (tag.kind) {
    case TagKind.id3v2:
      _id3v2Write(tag, field, v);
      break;
    case TagKind.id3v1:
      _simpleWrite(tag, field, v, _fourccIds);
      break;
    case TagKind.vorbis:
      _vorbisWrite(tag, field, v);
      break;
    case TagKind.mp4Ilst:
      _mp4Write(tag, field, v);
      break;
    case TagKind.apev2:
      _apeWrite(tag, field, v);
      break;
    case TagKind.riffInfo:
      _simpleWrite(tag, field, v, _fourccIds);
      break;
  }
}

CoverArt? readCover(TagInstance tag) {
  switch (tag.kind) {
    case TagKind.id3v2:
      CoverArt? fallback;
      for (final f in tag.frames) {
        if (f.id == 'APIC' && f.value is PictureValue) {
          final c = (f.value as PictureValue).cover;
          if (c.pictureType == 3) return c;
          fallback ??= c;
        }
      }
      return fallback;
    case TagKind.vorbis:
      CoverArt? fallback;
      for (final f in tag.frames) {
        if (f.id == 'PICTURE' && f.value is PictureValue) {
          final c = (f.value as PictureValue).cover;
          if (c.pictureType == 3) return c;
          fallback ??= c;
        }
      }
      return fallback;
    case TagKind.mp4Ilst:
      for (final f in tag.frames) {
        if (f.id == 'covr' && f.value is PictureValue) {
          return (f.value as PictureValue).cover;
        }
      }
      return null;
    case TagKind.apev2:
      CoverArt? fallback;
      for (final f in tag.frames) {
        if (f.value is PictureValue) {
          final c = (f.value as PictureValue).cover;
          if (f.id.toLowerCase() == 'cover art (front)') return c;
          fallback ??= c;
        }
      }
      return fallback;
    case TagKind.id3v1:
    case TagKind.riffInfo:
      return null;
  }
}

void writeCover(TagInstance tag, CoverArt? cover) {
  switch (tag.kind) {
    case TagKind.id3v2:
      tag.frames.removeWhere((f) =>
          f.id == 'APIC' &&
          f.value is PictureValue &&
          (f.value as PictureValue).cover.pictureType == 3);
      if (cover == null) {
        // 删除封面时把其它类型的 APIC（作为兜底显示的封面）一并清掉
        tag.frames.removeWhere((f) => f.id == 'APIC' && f.value is PictureValue);
      }
      if (cover != null) {
        tag.frames.add(TagFrame('APIC', PictureValue(cover), meta: {
          'mime': cover.mime,
          'pictureType': cover.pictureType,
          'description': cover.description,
        }));
      }
      break;
    case TagKind.vorbis:
      tag.frames.removeWhere((f) {
        if (f.id != 'PICTURE' || f.value is! PictureValue) return false;
        if (cover == null) return true; // 删除：所有 PICTURE 都清掉
        return (f.value as PictureValue).cover.pictureType == 3 ||
            f.meta['legacy'] == true;
      });
      if (cover != null) {
        tag.frames.add(TagFrame('PICTURE', PictureValue(cover)));
      }
      break;
    case TagKind.mp4Ilst:
      tag.frames.removeWhere((f) => f.id == 'covr');
      if (cover != null) {
        tag.frames.add(TagFrame('covr', PictureValue(cover), meta: {
          'mp4Type': cover.mime == 'image/png' ? 14 : 13,
        }));
      }
      break;
    case TagKind.apev2:
      tag.frames.removeWhere((f) =>
          f.value is PictureValue &&
          (cover == null || f.id.toLowerCase() == 'cover art (front)'));
      if (cover != null) {
        tag.frames.add(TagFrame('Cover Art (Front)', PictureValue(cover), meta: {
          'filename': cover.mime == 'image/png' ? 'cover.png' : 'cover.jpg',
        }));
      }
      break;
    case TagKind.id3v1:
    case TagKind.riffInfo:
      break;
  }
}

// ---------------------------------------------------------------------------
// 通用辅助
// ---------------------------------------------------------------------------

String? _textOf(TagInstance tag, Iterable<String> ids,
    {bool caseInsensitive = false}) {
  final wanted = caseInsensitive
      ? ids.map((e) => e.toUpperCase()).toSet()
      : ids.toSet();
  final values = <String>[];
  for (final f in tag.frames) {
    if (f.value is! TextValue) continue;
    final key = caseInsensitive ? f.id.toUpperCase() : f.id;
    if (wanted.contains(key)) {
      values.addAll((f.value as TextValue).values);
    }
  }
  if (values.isEmpty) return null;
  final joined = values.join(' / ');
  return joined.isEmpty ? null : joined;
}

void _removeTextFrames(TagInstance tag, Iterable<String> ids,
    {bool caseInsensitive = false}) {
  final wanted = caseInsensitive
      ? ids.map((e) => e.toUpperCase()).toSet()
      : ids.toSet();
  tag.frames.removeWhere((f) {
    if (f.value is! TextValue) return false;
    final key = caseInsensitive ? f.id.toUpperCase() : f.id;
    return wanted.contains(key);
  });
}

void _setText(TagInstance tag, Iterable<String> ids, String canonicalId,
    List<String>? values,
    {bool caseInsensitive = false}) {
  _removeTextFrames(tag, ids, caseInsensitive: caseInsensitive);
  if (values != null && values.isNotEmpty) {
    tag.frames.add(TagFrame(canonicalId, TextValue(values)));
  }
}

/// "3/12" 形式的编号字段解析。
({int number, int? total})? parseIndexPair(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final parts = s.split('/');
  final n = int.tryParse(parts[0].trim());
  if (n == null || n < 0) return null;
  int? t;
  if (parts.length > 1 && parts[1].trim().isNotEmpty) {
    t = int.tryParse(parts[1].trim());
    if (t == null || t < 0) return null;
  }
  return (number: n, total: t);
}

String formatIndexPair(int number, int? total) =>
    (total != null && total > 0) ? '$number/$total' : '$number';

// ---------------------------------------------------------------------------
// ID3v1 / RIFF INFO 共用的简单键值映射（ID 即帧 id）
// ---------------------------------------------------------------------------

const Map<TagField, String> _fourccIds = {
  TagField.title: 'INAM',
  TagField.artist: 'IART',
  TagField.album: 'IPRD',
  TagField.date: 'ICRD',
  TagField.track: 'ITRK',
  TagField.genre: 'IGNR',
  TagField.comment: 'ICMT',
};

// ID3v1 的帧 id 是小写短名，映射到同一套逻辑之外单独处理。
const Map<TagField, String> _id3v1Names = {
  TagField.title: 'title',
  TagField.artist: 'artist',
  TagField.album: 'album',
  TagField.date: 'year',
  TagField.track: 'track',
  TagField.genre: 'genre',
  TagField.comment: 'comment',
};

String? _simpleRead(TagInstance tag, TagField field, Map<TagField, String> ids) {
  final map = tag.kind == TagKind.id3v1 ? _id3v1Names : ids;
  final id = map[field];
  if (id == null) return null;
  if (tag.kind == TagKind.riffInfo && field == TagField.track) {
    final v = _textOf(tag, const ['ITRK']) ?? _textOf(tag, const ['IPRT']);
    return v;
  }
  return _textOf(tag, [id]);
}

void _simpleWrite(
    TagInstance tag, TagField field, String v, Map<TagField, String> ids) {
  final map = tag.kind == TagKind.id3v1 ? _id3v1Names : ids;
  final id = map[field];
  if (id == null) return;
  final alias = (tag.kind == TagKind.riffInfo && field == TagField.track)
      ? const ['ITRK', 'IPRT']
      : [id];
  _removeTextFrames(tag, alias);
  if (v.isNotEmpty) {
    tag.frames.add(TagFrame(id, TextValue([v]), meta: {'dirty': true}));
  }
}

// ---------------------------------------------------------------------------
// ID3v2
// ---------------------------------------------------------------------------

String? _id3v2Read(TagInstance tag, TagField field) {
  switch (field) {
    case TagField.title:
      return _textOf(tag, const ['TIT2']);
    case TagField.artist:
      return _textOf(tag, const ['TPE1']);
    case TagField.album:
      return _textOf(tag, const ['TALB']);
    case TagField.albumArtist:
      return _textOf(tag, const ['TPE2']);
    case TagField.composer:
      return _textOf(tag, const ['TCOM']);
    case TagField.date:
      // 二者并存时不拼接：优先更精确的 TDRC，否则退回 TYER。
      return _textOf(tag, const ['TDRC']) ?? _textOf(tag, const ['TYER']);
    case TagField.track:
      return _textOf(tag, const ['TRCK']);
    case TagField.genre:
      final v = _textOf(tag, const ['TCON']);
      return v == null ? null : normalizeId3Genre(v);
    case TagField.comment:
      final f = tag.firstWhere(
          (f) => f.id == 'COMM' && f.value is CommentValue && (f.value as CommentValue).desc.isEmpty);
      if (f == null) return null;
      final text = (f.value as CommentValue).text;
      return text.isEmpty ? null : text;
    case TagField.compilation:
      final v = _textOf(tag, const ['TCMP']);
      if (v == null) return null;
      final t = v.trim().toLowerCase();
      return (t == '1' || t == 'true' || t == 'yes') ? '1' : null;
    case TagField.disc:
      return _textOf(tag, const ['TPOS']);
    case TagField.cover:
      return null;
  }
}

void _id3v2Write(TagInstance tag, TagField field, String v) {
  switch (field) {
    case TagField.title:
      _setText(tag, const ['TIT2'], 'TIT2', v.isEmpty ? null : [v]);
      break;
    case TagField.artist:
      _setText(tag, const ['TPE1'], 'TPE1', v.isEmpty ? null : splitMultiValue(v));
      break;
    case TagField.album:
      _setText(tag, const ['TALB'], 'TALB', v.isEmpty ? null : [v]);
      break;
    case TagField.albumArtist:
      _setText(tag, const ['TPE2'], 'TPE2', v.isEmpty ? null : [v]);
      break;
    case TagField.composer:
      _setText(tag, const ['TCOM'], 'TCOM', v.isEmpty ? null : splitMultiValue(v));
      break;
    case TagField.date:
      final id = tag.version == '2.4' ? 'TDRC' : 'TYER';
      final other = id == 'TDRC' ? 'TYER' : 'TDRC';
      _removeTextFrames(tag, [other]);
      var out = v;
      if (id == 'TYER' && out.length > 4) out = out.substring(0, 4);
      _setText(tag, [id], id, v.isEmpty ? null : [out]);
      break;
    case TagField.track:
      _setText(tag, const ['TRCK'], 'TRCK', v.isEmpty ? null : [v]);
      break;
    case TagField.disc:
      _setText(tag, const ['TPOS'], 'TPOS', v.isEmpty ? null : [v]);
      break;
    case TagField.genre:
      if (v.isEmpty) {
        _setText(tag, const ['TCON'], 'TCON', null);
      } else {
        final parts = splitMultiValue(v).map(normalizeId3Genre).toList();
        _setText(tag, const ['TCON'], 'TCON', parts.isEmpty ? [v] : parts);
      }
      break;
    case TagField.comment:
      if (v.isEmpty) {
        tag.frames.removeWhere((f) =>
            f.id == 'COMM' && f.value is CommentValue && (f.value as CommentValue).desc.isEmpty);
      } else {
        final f = tag.firstWhere((f) =>
            f.id == 'COMM' && f.value is CommentValue && (f.value as CommentValue).desc.isEmpty);
        if (f != null) {
          final old = f.value as CommentValue;
          f.value = CommentValue(old.lang, '', v);
          f.meta['desc'] = '';
        } else {
          tag.frames.add(TagFrame('COMM', CommentValue('eng', '', v), meta: {'desc': ''}));
        }
      }
      break;
    case TagField.compilation:
      _setText(tag, const ['TCMP'], 'TCMP', v.isEmpty ? null : ['1']);
      break;
    case TagField.cover:
      break;
  }
}

// ---------------------------------------------------------------------------
// Vorbis Comment (FLAC)
// ---------------------------------------------------------------------------

const Map<TagField, List<String>> _vorbisAliases = {
  TagField.title: ['TITLE'],
  TagField.artist: ['ARTIST'],
  TagField.album: ['ALBUM'],
  TagField.date: ['DATE', 'YEAR'],
  TagField.genre: ['GENRE'],
  TagField.comment: ['COMMENT', 'DESCRIPTION'],
  TagField.albumArtist: ['ALBUMARTIST', 'ALBUM ARTIST', 'ALBUM_ARTIST'],
  TagField.composer: ['COMPOSER'],
  TagField.compilation: ['COMPILATION'],
};

const Map<TagField, String> _vorbisCanonical = {
  TagField.title: 'TITLE',
  TagField.artist: 'ARTIST',
  TagField.album: 'ALBUM',
  TagField.date: 'DATE',
  TagField.genre: 'GENRE',
  TagField.comment: 'COMMENT',
  TagField.albumArtist: 'ALBUMARTIST',
  TagField.composer: 'COMPOSER',
  TagField.compilation: 'COMPILATION',
};

String? _vorbisFirstUpper(TagInstance tag, List<String> keys) {
  final wanted = keys.map((e) => e.toUpperCase()).toSet();
  for (final f in tag.frames) {
    if (f.value is! TextValue) continue;
    if (f.meta['legacy'] == true) continue;
    if (wanted.contains(f.id.toUpperCase())) {
      final vals = (f.value as TextValue).values;
      if (vals.isNotEmpty && vals.first.isNotEmpty) return vals.first;
    }
  }
  return null;
}

String? _vorbisRead(TagInstance tag, TagField field) {
  if (field == TagField.track || field == TagField.disc) {
    final numKey = field == TagField.track ? 'TRACKNUMBER' : 'DISCNUMBER';
    final totalKeys = field == TagField.track
        ? const ['TRACKTOTAL', 'TOTALTRACKS']
        : const ['DISCTOTAL', 'TOTALDISCS'];
    final raw = _vorbisFirstUpper(tag, [numKey]);
    final total = _vorbisFirstUpper(tag, totalKeys);
    if (raw == null && total == null) return null;
    var number = raw ?? '';
    var totalStr = total ?? '';
    if (raw != null && raw.contains('/')) {
      final pair = parseIndexPair(raw);
      if (pair != null) {
        number = '${pair.number}';
        if (pair.total != null) totalStr = '${pair.total}';
      }
    }
    final n = int.tryParse(number);
    if (n == null) {
      return raw ?? (totalStr.isEmpty ? null : '/$totalStr');
    }
    int? t = int.tryParse(totalStr);
    return formatIndexPair(n, t);
  }
  if (field == TagField.compilation) {
    final v = _vorbisFirstUpper(tag, const ['COMPILATION']);
    if (v == null) return null;
    final t = v.trim().toLowerCase();
    return (t == '1' || t == 'true' || t == 'yes') ? '1' : null;
  }
  final aliases = _vorbisAliases[field];
  if (aliases == null) return null;
  final wanted = aliases.map((e) => e.toUpperCase()).toSet();
  final values = <String>[];
  for (final f in tag.frames) {
    if (f.value is! TextValue) continue;
    if (f.meta['legacy'] == true) continue;
    if (wanted.contains(f.id.toUpperCase())) {
      values.addAll((f.value as TextValue).values);
    }
  }
  if (values.isEmpty) return null;
  final joined = values.join(' / ');
  return joined.isEmpty ? null : joined;
}

void _vorbisWrite(TagInstance tag, TagField field, String v) {
  if (field == TagField.track || field == TagField.disc) {
    final numKey = field == TagField.track ? 'TRACKNUMBER' : 'DISCNUMBER';
    final totalKeys = field == TagField.track
        ? const ['TRACKTOTAL', 'TOTALTRACKS']
        : const ['DISCTOTAL', 'TOTALDISCS'];
    final allKeys = [numKey, ...totalKeys];
    final existingTotal = _vorbisFirstUpper(tag, totalKeys);
    _removeTextFrames(tag, allKeys, caseInsensitive: true);
    if (v.isEmpty) return;
    final pair = parseIndexPair(v);
    if (pair == null) return;
    tag.frames.add(TagFrame(numKey, TextValue(['${pair.number}'])));
    final total = pair.total != null ? '${pair.total}' : existingTotal;
    if (total != null && total.isNotEmpty) {
      tag.frames.add(TagFrame(totalKeys.first, TextValue([total])));
    }
    return;
  }
  if (field == TagField.compilation) {
    _removeTextFrames(tag, const ['COMPILATION'], caseInsensitive: true);
    if (v.isNotEmpty) {
      tag.frames.add(TagFrame('COMPILATION', TextValue(['1'])));
    }
    return;
  }
  final aliases = _vorbisAliases[field];
  final canonical = _vorbisCanonical[field];
  if (aliases == null || canonical == null) return;
  _removeTextFrames(tag, aliases, caseInsensitive: true);
  if (v.isEmpty) return;
  final values = kMultiValueFields.contains(field) ? splitMultiValue(v) : [v];
  if (values.isEmpty) return;
  tag.frames.add(TagFrame(canonical, TextValue(values)));
}

// ---------------------------------------------------------------------------
// MP4 ilst
// ---------------------------------------------------------------------------

const Map<TagField, String> _mp4Ids = {
  TagField.title: '\u00A9nam',
  TagField.artist: '\u00A9ART',
  TagField.album: '\u00A9alb',
  TagField.date: '\u00A9day',
  TagField.genre: '\u00A9gen',
  TagField.comment: '\u00A9cmt',
  TagField.albumArtist: 'aART',
  TagField.composer: '\u00A9wrt',
};

String? _mp4Read(TagInstance tag, TagField field) {
  if (field == TagField.track || field == TagField.disc) {
    final id = field == TagField.track ? 'trkn' : 'disk';
    final f = tag.firstWhere((f) => f.id == id);
    if (f == null || f.value is! BinaryValue) return null;
    final d = (f.value as BinaryValue).data;
    if (d.length < 6) return null;
    final n = (d[2] << 8) | d[3];
    final t = (d[4] << 8) | d[5];
    if (n == 0 && t == 0) return null;
    return formatIndexPair(n, t > 0 ? t : null);
  }
  if (field == TagField.compilation) {
    final f = tag.firstWhere((f) => f.id == 'cpil');
    if (f == null || f.value is! BinaryValue) return null;
    final d = (f.value as BinaryValue).data;
    if (d.isEmpty) return null;
    return d.last != 0 ? '1' : null;
  }
  if (field == TagField.genre) {
    final text = _textOf(tag, const ['\u00A9gen']);
    if (text != null) return text;
    final g = tag.firstWhere((f) => f.id == 'gnre');
    if (g != null && g.value is BinaryValue) {
      final d = (g.value as BinaryValue).data;
      if (d.length >= 2) {
        final v = (d[d.length - 2] << 8) | d[d.length - 1];
        return genreName(v - 1);
      }
    }
    return null;
  }
  final id = _mp4Ids[field];
  if (id == null) return null;
  return _textOf(tag, [id]);
}

void _mp4Write(TagInstance tag, TagField field, String v) {
  if (field == TagField.track || field == TagField.disc) {
    final id = field == TagField.track ? 'trkn' : 'disk';
    tag.frames.removeWhere((f) => f.id == id);
    if (v.isEmpty) return;
    final pair = parseIndexPair(v);
    if (pair == null) return;
    final total = pair.total ?? 0;
    final n = pair.number & 0xFFFF;
    final t = total & 0xFFFF;
    final list = field == TagField.track
        ? Uint8List.fromList([0, 0, (n >> 8) & 0xFF, n & 0xFF, (t >> 8) & 0xFF, t & 0xFF, 0, 0])
        : Uint8List.fromList([0, 0, (n >> 8) & 0xFF, n & 0xFF, (t >> 8) & 0xFF, t & 0xFF]);
    tag.frames.add(TagFrame(id, BinaryValue(list, dataType: 0)));
    return;
  }
  if (field == TagField.compilation) {
    tag.frames.removeWhere((f) => f.id == 'cpil');
    if (v.isNotEmpty) {
      tag.frames.add(TagFrame('cpil', BinaryValue(Uint8List.fromList([1]), dataType: 21)));
    }
    return;
  }
  final id = _mp4Ids[field];
  if (id == null) return;
  if (field == TagField.genre) {
    tag.frames.removeWhere((f) => f.id == 'gnre' || f.id == '\u00A9gen');
    if (v.isNotEmpty) {
      tag.frames.add(TagFrame('\u00A9gen', TextValue([v])));
    }
    return;
  }
  _removeTextFrames(tag, [id]);
  if (v.isNotEmpty) {
    tag.frames.add(TagFrame(id, TextValue([v])));
  }
}

// ---------------------------------------------------------------------------
// APEv2
// ---------------------------------------------------------------------------

const Map<TagField, List<String>> _apeAliases = {
  TagField.title: ['Title'],
  TagField.artist: ['Artist'],
  TagField.album: ['Album'],
  TagField.date: ['Year', 'Date'],
  TagField.genre: ['Genre'],
  TagField.comment: ['Comment'],
  TagField.albumArtist: ['Album Artist', 'AlbumArtist', 'ALBUMARTIST', 'ALBUM ARTIST', 'ALBUM_ARTIST'],
  TagField.composer: ['Composer'],
  TagField.track: ['Track'],
  TagField.disc: ['Disc'],
  TagField.compilation: ['Compilation'],
};

const Map<TagField, String> _apeCanonical = {
  TagField.title: 'Title',
  TagField.artist: 'Artist',
  TagField.album: 'Album',
  TagField.date: 'Year',
  TagField.genre: 'Genre',
  TagField.comment: 'Comment',
  TagField.albumArtist: 'Album Artist',
  TagField.composer: 'Composer',
  TagField.track: 'Track',
  TagField.disc: 'Disc',
  TagField.compilation: 'Compilation',
};

String? _apeRead(TagInstance tag, TagField field) {
  final aliases = _apeAliases[field];
  if (aliases == null) return null;
  final v = _textOf(tag, aliases, caseInsensitive: true);
  if (v == null) return null;
  if (field == TagField.compilation) {
    final t = v.trim().toLowerCase();
    return (t == '1' || t == 'true' || t == 'yes') ? '1' : null;
  }
  return v;
}

void _apeWrite(TagInstance tag, TagField field, String v) {
  final aliases = _apeAliases[field];
  final canonical = _apeCanonical[field];
  if (aliases == null || canonical == null) return;
  _removeTextFrames(tag, aliases, caseInsensitive: true);
  if (v.isEmpty) return;
  if (field == TagField.compilation) {
    tag.frames.add(TagFrame(canonical, TextValue(['1'])));
    return;
  }
  final values = kMultiValueFields.contains(field) ? splitMultiValue(v) : [v];
  if (values.isEmpty) return;
  tag.frames.add(TagFrame(canonical, TextValue(values)));
}

// ---------------------------------------------------------------------------
// 文件级读取（含兜底）
// ---------------------------------------------------------------------------

/// 读取文件级字段：主标签存在（或已有内容）时只看主标签；
/// 主标签整体缺失时回退到次要标签（WAV 的 INFO、MP3 的 ID3v1）。
String? readFieldFromFile(MediaFile file, TagField field) {
  final pk = primaryKindFor(file.container);
  final primary = file.tagOfKind(pk);
  final usePrimary =
      primary != null && (primary.meta['present'] != false || primary.frames.isNotEmpty);
  if (usePrimary) return readField(primary, field);
  for (final t in file.tags) {
    if (t.kind == pk) continue;
    final v = readField(t, field);
    if (v != null && v.isNotEmpty) return v;
  }
  return null;
}

CoverArt? readCoverFromFile(MediaFile file) {
  final primary = file.tagOfKind(primaryKindFor(file.container));
  if (primary == null) return null;
  return readCover(primary);
}
