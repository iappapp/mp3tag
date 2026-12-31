import 'dart:io';
import 'dart:typed_data';

import 'binio.dart';
import 'covers.dart';
import 'encodings.dart';
import 'errors.dart';
import 'fields.dart';
import 'formats/apev2.dart';
import 'formats/flac.dart';
import 'formats/mp3.dart';
import 'formats/mp4.dart';
import 'formats/riff_wav.dart';
import 'model.dart';

/// 扫描目录得到的音频文件条目（纯数据，可跨 isolate 传递）。
class ScanEntry {
  final String path;
  final String relPath;
  final String name;
  const ScanEntry(this.path, this.relPath, this.name);

  Map<String, String> toMap() => {'path': path, 'relPath': relPath, 'name': name};
}

const Set<String> kAudioExtensions = {
  '.mp3', '.mp4', '.m4a', '.flac', '.ape', '.wav', '.aac',
};

/// 顶层函数：在后台 isolate 中递归扫描目录，返回 [ScanEntry.toMap] 列表。
List<Map<String, String>> scanDirectoryInIsolate(String root) {  final out = <Map<String, String>>[];
  final rootDir = Directory(root);
  if (!rootDir.existsSync()) return out;

  void walk(Directory dir, String rel) {
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    entries.sort((a, b) => baseName(a.path).toLowerCase().compareTo(baseName(b.path).toLowerCase()));
    for (final e in entries) {
      final name = baseName(e.path);
      if (e is Directory) {
        walk(e, rel.isEmpty ? name : '$rel/$name');
      } else if (e is File) {
        if (kAudioExtensions.contains(extensionLower(e.path))) {
          var size = 0;
          try {
            size = e.statSync().size;
          } catch (_) {}
          out.add({'path': e.path, 'relPath': rel, 'name': name, 'size': '$size'});
        }
      }
    }
  }

  walk(rootDir, '');
  return out;
}

String tagKindShortLabel(TagKind k) {
  switch (k) {
    case TagKind.id3v2:
      return 'ID3v2';
    case TagKind.id3v1:
      return 'ID3v1';
    case TagKind.vorbis:
      return 'Vorbis';
    case TagKind.mp4Ilst:
      return 'MP4';
    case TagKind.apev2:
      return 'APEv2';
    case TagKind.riffInfo:
      return 'INFO';
  }
}

/// 文件列表摘要：标签类型 + 三个常用字段（用于表格列展示）。
class FileSummary {
  final String tagLabel;
  final String title;
  final String track;
  final String artist;
  final String error;

  const FileSummary({
    this.tagLabel = '',
    this.title = '',
    this.track = '',
    this.artist = '',
    this.error = '',
  });
}

FileSummary summarizeModel(MediaFile file) {
  final pk = primaryKindFor(file.container);
  final primary = file.tagOfKind(pk);
  String label;
  final primaryAbsent = primary == null || primary.meta['present'] == false;
  if (!primaryAbsent) {
    switch (primary.kind) {
      case TagKind.id3v2:
        label = primary.version.isEmpty ? 'ID3v2' : 'ID3v${primary.version}';
        break;
      case TagKind.apev2:
        label = primary.version == '1000' ? 'APEv1' : 'APEv2';
        break;
      default:
        label = tagKindShortLabel(primary.kind);
    }
  } else if (file.container == ContainerKind.wav &&
      (file.tagOfKind(TagKind.riffInfo)?.frames.isNotEmpty ?? false)) {
    label = 'INFO';
  } else if (file.tagOfKind(TagKind.id3v1)?.frames.isNotEmpty ?? false) {
    label = 'ID3v1';
  } else if (file.container == ContainerKind.mp3 &&
      (file.tagOfKind(TagKind.apev2)?.frames.isNotEmpty ?? false)) {
    // MP3 尾部只有 APEv2 时，表单显示的是它的只读视图
    label = file.tagOfKind(TagKind.apev2)!.version == '1000' ? 'APEv1' : 'APEv2';
  } else {
    label = '无标签';
  }
  return FileSummary(
    tagLabel: label,
    title: readFieldFromFile(file, TagField.title) ?? '',
    track: readFieldFromFile(file, TagField.track) ?? '',
    artist: readFieldFromFile(file, TagField.artist) ?? '',
  );
}

/// 扫描目录并读取每个文件的标签摘要（供后台 isolate 调用，保持同步读写的简单性：
/// 每个文件只读元数据区）。
Future<List<Map<String, String>>> scanDirectoryWithTags(String root) async {
  final entries = scanDirectoryInIsolate(root);
  final out = <Map<String, String>>[];
  for (final e in entries) {
    final m = await _summarizePath(e['path']!);
    m['relPath'] = e['relPath'] ?? '';
    m['name'] = e['name'] ?? baseName(e['path']!);
    out.add(m);
  }
  return out;
}

/// 读取单个文件的大小与标签摘要，返回列表行（path/name/relPath/size/tag/title/track/artist/error）。
Future<Map<String, String>> _summarizePath(String path) async {
  const svc = TagService();
  final m = <String, String>{
    'path': path,
    'name': baseName(path),
    'relPath': '',
    'size': '0',
    'tag': '',
    'title': '',
    'track': '',
    'artist': '',
    'error': '',
  };
  try {
    m['size'] = '${File(path).lengthSync()}';
  } catch (_) {}
  try {
    final file = await svc.read(path);
    final s = summarizeModel(file);
    m['tag'] = s.tagLabel;
    m['title'] = s.title;
    m['track'] = s.track;
    m['artist'] = s.artist;
  } on TagException catch (err) {
    m['tag'] = '损坏';
    m['error'] = err.message;
  } catch (err) {
    m['tag'] = '失败';
    m['error'] = '$err';
  }
  return m;
}

/// 扫描一组混合路径（文件或目录）并读取标签摘要：
/// - 目录：递归列出其中的音频文件，relPath 以目录名开头（如 `Music/周杰伦`）；
/// - 文件：只接受受支持的音频扩展名，relPath 为其所在目录（家目录缩写为 `~`）。
/// 结果按传入顺序排列；不存在的路径与不支持的扩展名跳过。
Future<List<Map<String, String>>> scanPathsWithTags(List<String> paths) async {
  final home = Platform.environment['HOME'] ?? '';
  final out = <Map<String, String>>[];
  for (final path in paths) {
    FileSystemEntityType type;
    try {
      type = FileSystemEntity.typeSync(path);
    } catch (_) {
      continue;
    }
    if (type == FileSystemEntityType.directory) {
      final rootName = baseName(path);
      for (final row in await scanDirectoryWithTags(path)) {
        final rel = row['relPath'] ?? '';
        row['relPath'] = rel.isEmpty ? rootName : '$rootName/$rel';
        out.add(row);
      }
    } else if (type == FileSystemEntityType.file) {
      if (!kAudioExtensions.contains(extensionLower(path))) continue;
      final m = await _summarizePath(path);
      var dir = dirName(path);
      if (home.isNotEmpty && dir == home) {
        dir = '~';
      } else if (home.isNotEmpty && dir.startsWith('$home/')) {
        dir = '~${dir.substring(home.length)}';
      }
      m['relPath'] = dir;
      out.add(m);
    }
  }
  return out;
}

class WriteReport {
  final String path;
  final bool ok;
  final String? error;
  final List<String> warnings;
  final FileSummary? summary;
  const WriteReport({
    required this.path,
    required this.ok,
    this.error,
    this.warnings = const [],
    this.summary,
  });
}

class TagService {
  const TagService();

  Future<MediaFile> read(String path) async {
    final container = await _detectContainer(path);
    switch (container) {
      case ContainerKind.mp3:
        return Mp3Codec.read(path);
      case ContainerKind.aacAdts:
        return AacCodec.read(path);
      case ContainerKind.mp4:
        return Mp4Codec.read(path);
      case ContainerKind.flac:
        return FlacCodec.read(path);
      case ContainerKind.ape:
        return ApeCodec.read(path);
      case ContainerKind.wav:
        return RiffWavCodec.read(path);
    }
  }

  Future<ContainerKind> _detectContainer(String path) async {
    final ext = extensionLower(path);
    final file = File(path);
    if (!file.existsSync()) {
      throw CorruptFile(path, '文件不存在');
    }
    final length = await file.length();
    final raf = await file.open(mode: FileMode.read);
    Uint8List head;
    try {
      head = await raf.read(length < 12 ? length : 12);
    } finally {
      await raf.close();
    }
    bool startsWith(List<int> sig, [int at = 0]) {
      if (head.length < at + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (head[at + i] != sig[i]) return false;
      }
      return true;
    }

    if (startsWith(const [0x66, 0x4C, 0x61, 0x43])) return ContainerKind.flac; // fLaC
    if (startsWith(const [0x52, 0x49, 0x46, 0x46]) && startsWith(const [0x57, 0x41, 0x56, 0x45], 8)) {
      return ContainerKind.wav;
    }
    if (startsWith(const [0x4D, 0x41, 0x43, 0x20])) return ContainerKind.ape; // 'MAC '
    if (startsWith(const [0x66, 0x74, 0x79, 0x70], 4)) return ContainerKind.mp4; // ftyp
    if (startsWith(const [0x49, 0x44, 0x33])) {
      // 头部是 ID3v2：按扩展名区分 MP3 / FLAC(非标准) / WAV / AAC
      if (ext == '.flac') return ContainerKind.flac;
      if (ext == '.aac') return ContainerKind.aacAdts;
      if (ext == '.wav') return ContainerKind.wav;
      return ContainerKind.mp3;
    }
    if (head.length >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0) {
      return ext == '.aac' ? ContainerKind.aacAdts : ContainerKind.mp3;
    }
    switch (ext) {
      case '.mp3':
        return ContainerKind.mp3;
      case '.aac':
        return ContainerKind.aacAdts;
      case '.mp4':
      case '.m4a':
        return ContainerKind.mp4;
      case '.flac':
        return ContainerKind.flac;
      case '.ape':
        return ContainerKind.ape;
      case '.wav':
        return ContainerKind.wav;
    }
    throw UnsupportedFile(path, '无法识别的文件格式');
  }

  /// 把 [changes]（只含改动过的字段）与可选封面写入文件；写后回读校验。
  Future<WriteReport> apply(
    String path, {
    Map<TagField, String> changes = const {},
    bool applyCover = false,
    CoverArt? cover,
    WriteOptions options = const WriteOptions(),
  }) async {
    try {
      final model = await read(path);
      final primaryKind = primaryKindFor(model.container);
      TagInstance? primary = model.tagOfKind(primaryKind);
      final primaryAbsent = primary == null || primary.meta['present'] == false;
      if (primary == null) {
        primary = _newPrimary(model.container);
        model.tags.insert(0, primary);
      } else if (primaryAbsent) {
        // 迁移：主标签原本不存在、界面靠次要标签（ID3v1 / RIFF INFO / MP3 尾部
        // APEv2 只读视图）兜底显示时，先把次要标签里已有的字段复制进新主标签，
        // 再叠加本次改动；否则首次保存后主标签会遮住次要标签，未改动的字段会“消失”。
        for (final t in model.tags) {
          if (identical(t, primary)) continue;
          if (t.kind != TagKind.id3v1 &&
              t.kind != TagKind.riffInfo &&
              t.kind != TagKind.apev2) {
            continue;
          }
          for (final f in TagField.values) {
            if (f == TagField.cover) continue;
            if (!kindSupportsField(t.kind, f)) continue;
            final v = readField(t, f);
            if (v != null && v.isNotEmpty) writeField(primary, f, v);
          }
        }
        primary.meta['present'] = true;
      }
      final p = primary;
      for (final e in changes.entries) {
        writeField(p, e.key, e.value);
      }
      if (applyCover) writeCover(p, cover);

      if (model.container == ContainerKind.mp3 && options.syncId3v1) {
        var id3v1 = model.tagOfKind(TagKind.id3v1);
        if (id3v1 == null) {
          id3v1 = TagInstance(kind: TagKind.id3v1, version: '1.1');
          model.tags.add(id3v1);
        }
        for (final e in changes.entries) {
          if (!kindSupportsField(TagKind.id3v1, e.key)) continue;
          final v = e.value.trim();
          if (v.isNotEmpty && isLatin1(v)) {
            writeField(id3v1, e.key, v);
          } else {
            writeField(id3v1, e.key, '');
          }
        }
      }

      if (model.container == ContainerKind.wav) {
        var info = model.tagOfKind(TagKind.riffInfo);
        if (info == null) {
          info = TagInstance(kind: TagKind.riffInfo);
          model.tags.add(info);
        }
        for (final e in changes.entries) {
          if (!kindSupportsField(TagKind.riffInfo, e.key)) continue;
          final v = e.value.trim();
          if (v.isNotEmpty && isCp1252Encodable(v)) {
            writeField(info, e.key, v);
          } else {
            writeField(info, e.key, '');
          }
        }
      }

      await _write(model, options);

      // 回读校验
      final after = await read(path);
      final problems = <String>[];
      for (final f in changes.keys) {
        final expected = readFieldFromFile(model, f) ?? '';
        final actual = readFieldFromFile(after, f) ?? '';
        if (expected != actual) {
          problems.add('字段 $f 回读不一致（期望 "$expected"，实际 "$actual"）');
        }
      }
      if (applyCover) {
        final exp = readCoverFromFile(model);
        final act = readCoverFromFile(after);
        var same = (exp == null) == (act == null);
        if (same && exp != null && act != null) {
          same = exp.data.length == act.data.length &&
              exp.data.isNotEmpty == act.data.isNotEmpty &&
              (exp.data.isEmpty ||
                  (exp.data.first == act.data.first && exp.data.last == act.data.last));
        }
        if (!same) problems.add('封面回读不一致');
      }
      if (problems.isNotEmpty) {
        return WriteReport(path: path, ok: false, error: '回读校验失败：${problems.join('；')}');
      }
      return WriteReport(
          path: path, ok: true, warnings: after.warnings, summary: summarizeModel(after));
    } on TagException catch (e) {
      return WriteReport(path: path, ok: false, error: e.message);
    } on FileSystemException catch (e) {
      final os = e.osError?.message;
      return WriteReport(path: path, ok: false, error: os == null ? e.message : '${e.message}（$os）');
    } on StateError catch (e) {
      return WriteReport(path: path, ok: false, error: e.message);
    } on RangeError catch (e) {
      return WriteReport(path: path, ok: false, error: '数据越界：${e.message}');
    }
  }

  TagInstance _newPrimary(ContainerKind c) {
    final kind = primaryKindFor(c);
    final version = switch (kind) {
      TagKind.id3v2 => '2.3',
      TagKind.apev2 => '2000',
      _ => '',
    };
    return TagInstance(kind: kind, version: version);
  }

  Future<void> _write(MediaFile model, WriteOptions options) async {
    switch (model.container) {
      case ContainerKind.mp3:
        await Mp3Codec.write(model, options);
        break;
      case ContainerKind.aacAdts:
        await AacCodec.write(model, options);
        break;
      case ContainerKind.mp4:
        await Mp4Codec.write(model, options);
        break;
      case ContainerKind.flac:
        await FlacCodec.write(model, options);
        break;
      case ContainerKind.ape:
        await ApeCodec.write(model, options);
        break;
      case ContainerKind.wav:
        await RiffWavCodec.write(model, options);
        break;
    }
  }
}

/// 由图片字节构造前封面；非法图片返回 null。
CoverArt? coverFromBytes(Uint8List bytes) {
  if (validateCoverBytes(bytes) != null) return null;
  return CoverArt(bytes, mime: sniffImageMime(bytes) ?? 'image/jpeg', pictureType: 3);
}
