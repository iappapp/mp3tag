import 'package:flutter/services.dart';

/// 原生平台通道封装（不引入第三方插件）。
///
/// - `mp3tag/folder`：macOS(NSOpenPanel) / Windows(IFileOpenDialog) 的目录与文件选择；
/// - `mp3tag/storage`：Android SAF（ACTION_OPEN_DOCUMENT_TREE / 文档拷贝与写回）。
class NativeBridge {
  NativeBridge._();

  static const MethodChannel folderChannel = MethodChannel('mp3tag/folder');
  static const MethodChannel storageChannel = MethodChannel('mp3tag/storage');
  static const MethodChannel windowChannel = MethodChannel('mp3tag/window');

  /// 桌面端：选择文件夹，返回本地路径；取消返回 null。
  static Future<String?> pickFolder() =>
      folderChannel.invokeMethod<String>('pickFolder');

  /// 桌面端：选择多个文件/文件夹（“添加文件和文件夹”），返回本地路径列表；取消返回 null。
  /// 注意：Windows 的原生对话框不支持同时选择文件和文件夹，只返回所选文件。
  static Future<List<String>?> pickItems() async {
    final res = await folderChannel.invokeMethod<List<Object?>>('pickItems');
    if (res == null) return null;
    return res.map((e) => '$e').toList();
  }

  /// macOS 无标题栏窗口：从当前鼠标事件开始拖动窗口（其它平台忽略）。
  static Future<void> dragWindow() async {
    try {
      await windowChannel.invokeMethod<void>('drag');
    } catch (_) {}
  }

  /// 桌面端：选择单张图片文件，返回本地路径；取消返回 null。
  static Future<String?> pickImage() =>
      folderChannel.invokeMethod<String>('pickImage');

  /// Android：选择目录树，返回 tree uri 字符串；取消返回 null。
  static Future<String?> androidPickFolder() =>
      storageChannel.invokeMethod<String>('pickFolder');

  /// Android：多选音频文档（“添加文件和文件夹”），返回 `[{uri, name, size}]`；取消返回 null。
  static Future<List<Map<String, String>>?> androidPickDocuments() async {
    final res =
        await storageChannel.invokeMethod<List<Object?>>('pickDocuments');
    if (res == null) return null;
    final out = <Map<String, String>>[];
    for (final item in res) {
      if (item is Map) {
        final m = <String, String>{};
        item.forEach((k, v) => m['$k'] = '$v');
        out.add(m);
      }
    }
    return out;
  }

  /// Android：选择一张图片并返回其字节；取消返回 null。
  static Future<Uint8List?> androidPickImage() =>
      storageChannel.invokeMethod<Uint8List>('pickImage');

  /// Android：递归列出 tree 下的音频文件：`[{uri, name, relPath}]`。
  static Future<List<Map<String, String>>> androidScanTree(String treeUri) async {
    final res = await storageChannel.invokeMethod<List<Object?>>('scanTree', treeUri);
    final out = <Map<String, String>>[];
    for (final item in res ?? const <Object?>[]) {
      if (item is Map) {
        final m = <String, String>{};
        item.forEach((k, v) => m['$k'] = '$v');
        out.add(m);
      }
    }
    return out;
  }

  /// Android：把 SAF 文档拷入应用缓存，返回本地缓存路径。
  static Future<String> androidCopyToCache(String uri, String name) async {
    final path = await storageChannel.invokeMethod<String>(
        'copyToCache', <String, String>{'uri': uri, 'name': name});
    if (path == null || path.isEmpty) {
      throw StateError('copyToCache 未返回本地路径');
    }
    return path;
  }

  /// Android：把编辑后的本地文件写回原 SAF 文档。
  static Future<void> androidWriteBack(String uri, String localPath) =>
      storageChannel.invokeMethod<void>(
          'writeBack', <String, String>{'uri': uri, 'path': localPath});
}
