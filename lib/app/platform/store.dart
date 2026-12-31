import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../../core/binio.dart';
import '../../core/tag_service.dart';
import 'native_bridge.dart';

/// 文件条目：桌面端 localPath 即真实路径；Android 端先拷入缓存再编辑。
/// [size]/[tagLabel]/[title]/... 为文件列表展示用的摘要。
class MediaEntry {
  final String id; // 唯一键：桌面=路径，Android=SAF uri
  final String name;
  final String relPath;
  String localPath;
  bool ready;
  final int size;
  String tagLabel;
  String title;
  String track;
  String artist;
  String errorMessage;

  MediaEntry({
    required this.id,
    required this.name,
    required this.relPath,
    required this.localPath,
    required this.ready,
    this.size = 0,
    this.tagLabel = '',
    this.title = '',
    this.track = '',
    this.artist = '',
    this.errorMessage = '',
  });
}

/// 存储适配层：屏蔽桌面（dart:io 直读直写）与 Android SAF 的差异，
/// 让标签引擎永远只面对普通本地文件路径。
abstract class MediaStore {
  Future<String?> pickRoot();
  Future<List<MediaEntry>> scan(String root);

  /// 弹出“添加文件和文件夹”选择框，返回扫描好的条目；取消返回 null。
  Future<List<MediaEntry>?> pickItems();
  Future<void> materialize(MediaEntry entry);
  Future<void> commit(MediaEntry entry);
  Future<Uint8List?> pickImageBytes();
}

MediaStore createMediaStore() =>
    Platform.isAndroid ? SafStore() : FileSystemStore();

class FileSystemStore implements MediaStore {
  @override
  Future<String?> pickRoot() => NativeBridge.pickFolder();

  static List<MediaEntry> _fromRaw(List<Map<String, String>> raw) => raw
      .map((m) => MediaEntry(
            id: m['path']!,
            name: m['name']!,
            relPath: m['relPath'] ?? '',
            localPath: m['path']!,
            ready: true,
            size: int.tryParse(m['size'] ?? '') ?? 0,
            tagLabel: m['tag'] ?? '',
            title: m['title'] ?? '',
            track: m['track'] ?? '',
            artist: m['artist'] ?? '',
            errorMessage: m['error'] ?? '',
          ))
      .toList();

  @override
  Future<List<MediaEntry>> scan(String root) async {
    final raw = await Isolate.run(() => scanDirectoryWithTags(root));
    // 路径列显示“根目录名/子目录”形式，便于多目录混合添加时区分来源。
    final rootName = baseName(root);
    for (final m in raw) {
      final rel = m['relPath'] ?? '';
      m['relPath'] = rel.isEmpty ? rootName : '$rootName/$rel';
    }
    return _fromRaw(raw);
  }

  @override
  Future<List<MediaEntry>?> pickItems() async {
    final paths = await NativeBridge.pickItems();
    if (paths == null || paths.isEmpty) return null;
    final raw = await Isolate.run(() => scanPathsWithTags(paths));
    return _fromRaw(raw);
  }

  @override
  Future<void> materialize(MediaEntry entry) async {}

  @override
  Future<void> commit(MediaEntry entry) async {}

  @override
  Future<Uint8List?> pickImageBytes() async {
    final path = await NativeBridge.pickImage();
    if (path == null) return null;
    return File(path).readAsBytes();
  }
}

class SafStore implements MediaStore {
  @override
  Future<String?> pickRoot() => NativeBridge.androidPickFolder();

  @override
  Future<List<MediaEntry>> scan(String root) async {
    final list = await NativeBridge.androidScanTree(root);
    return list
        .map((m) => MediaEntry(
              id: m['uri']!,
              name: m['name'] ?? '',
              relPath: m['relPath'] ?? '',
              localPath: '',
              ready: false,
              size: int.tryParse(m['size'] ?? '') ?? 0,
            ))
        .toList();
  }

  @override
  Future<List<MediaEntry>?> pickItems() async {
    final list = await NativeBridge.androidPickDocuments();
    if (list == null || list.isEmpty) return null;
    return list
        .map((m) => MediaEntry(
              id: m['uri']!,
              name: m['name'] ?? '',
              relPath: m['relPath'] ?? '',
              localPath: '',
              ready: false,
              size: int.tryParse(m['size'] ?? '') ?? 0,
            ))
        .toList();
  }

  @override
  Future<void> materialize(MediaEntry entry) async {
    // 缓存副本可能在写回后被原生删除，或被系统清理缓存；不存在就重新从 SAF 文档拷入。
    if (entry.ready && entry.localPath.isNotEmpty && File(entry.localPath).existsSync()) {
      return;
    }
    final local = await NativeBridge.androidCopyToCache(entry.id, entry.name);
    entry.localPath = local;
    entry.ready = true;
  }

  @override
  Future<void> commit(MediaEntry entry) async {
    await NativeBridge.androidWriteBack(entry.id, entry.localPath);
    // MainActivity.writeBack 成功后已删除缓存副本：标记为未就绪，
    // 下次读取/编辑前 materialize 会重新从 SAF 文档拷一份最新的。
    entry.ready = false;
    entry.localPath = '';
  }

  @override
  Future<Uint8List?> pickImageBytes() => NativeBridge.androidPickImage();
}
