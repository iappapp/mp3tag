import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mp3tag/app/platform/store.dart';
import 'package:mp3tag/app/state/tag_editor_state.dart';
import 'package:mp3tag/core/fields.dart';
import 'package:mp3tag/core/tag_service.dart';

import 'core/test_helpers.dart';

/// 用内存里的 SAF 文档 + 临时缓存目录模拟 MainActivity.kt 的
/// `mp3tag/storage` 通道（scanTree / copyToCache / writeBack）。
class _FakeSaf {
  final Map<String, Uint8List> docs = {};
  final Directory cacheDir;

  _FakeSaf(this.cacheDir);

  static const MethodChannel channel = MethodChannel('mp3tag/storage');

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final args = (call.arguments is Map)
          ? (call.arguments as Map).cast<String, dynamic>()
          : <String, dynamic>{};
      switch (call.method) {
        case 'scanTree':
          return [
            {'uri': 'content://tree/doc/a.flac', 'name': 'a.flac', 'relPath': ''},
          ];
        case 'copyToCache':
          final uri = args['uri'] as String;
          final name = args['name'] as String;
          final dir = Directory('${cacheDir.path}/tag_edit/${uri.hashCode}')
            ..createSync(recursive: true);
          final target = File('${dir.path}/${name.replaceAll('/', '_')}');
          target.writeAsBytesSync(docs[uri]!);
          return target.path;
        case 'writeBack':
          final uri = args['uri'] as String;
          final path = args['path'] as String;
          final src = File(path);
          docs[uri] = src.readAsBytesSync();
          src.deleteSync(); // 与 MainActivity.writeBack 一致：写回后删除缓存副本
          return null;
      }
      return null;
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late _FakeSaf saf;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mp3tag_saf_');
    saf = _FakeSaf(Directory('${tmp.path}/cache')..createSync());
    saf.install();
    // 一个只有 STREAMINFO+PADDING 的无标签 FLAC，外加一个真的 Vorbis Comment 供编辑
    saf.docs['content://tree/doc/a.flac'] = makeFlac();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_FakeSaf.channel, null);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('Android SAF：编辑保存后再次读取仍能显示新值（缓存副本被写回删除后重新拷入）', () async {
    final state = TagEditorState(store: SafStore());
    addTearDown(state.dispose);

    await state.loadFolder('content://tree');
    expect(state.files.length, 1);
    final id = state.files.first.media.id;
    expect(state.files.first.media.ready, isFalse);

    await state.selectOnly(id);
    expect(state.loadError, isNull);
    expect(state.current, isNotNull);

    state.setField(TagField.title, 'Android 标题');
    state.setField(TagField.artist, '歌手');
    final r = await state.applyChanges();
    expect(r.ok, 1, reason: r.errors.join('; '));
    expect(r.failed, 0);

    // 关键回归：写回后 _loadEntry 重新读取，表单与列表必须显示新值而不是报错
    expect(state.loadError, isNull);
    expect(state.current, isNotNull);
    expect(state.formValues[TagField.title], 'Android 标题');
    expect(state.formValues[TagField.artist], '歌手');
    expect(state.files.first.status, isNot(EntryStatus.failed));
    expect(state.files.first.media.tagLabel, 'Vorbis');
    expect(state.files.first.media.title, 'Android 标题');
    expect(state.files.first.media.artist, '歌手');

    // 再改一次（此时缓存又已被删除，需要重新从文档拷入）
    state.setField(TagField.artist, '新歌手');
    final r2 = await state.applyChanges();
    expect(r2.ok, 1, reason: r2.errors.join('; '));
    expect(state.loadError, isNull);
    expect(state.formValues[TagField.artist], '新歌手');
    expect(state.formValues[TagField.title], 'Android 标题');

    // SAF 文档里确实是更新后的内容
    final doc = File('${tmp.path}/doc.flac')
      ..writeAsBytesSync(saf.docs['content://tree/doc/a.flac']!);
    final m = await const TagService().read(doc.path);
    expect(readFieldFromFile(m, TagField.title), 'Android 标题');
    expect(readFieldFromFile(m, TagField.artist), '新歌手');
  });

  test('Android SAF：缓存副本被系统清理后 materialize 自动重新拷入', () async {
    final store = SafStore();
    final e = MediaEntry(
      id: 'content://tree/doc/a.flac',
      name: 'a.flac',
      relPath: '',
      localPath: '',
      ready: false,
    );
    await store.materialize(e);
    expect(e.ready, isTrue);
    expect(File(e.localPath).existsSync(), isTrue);
    final first = e.localPath;

    File(e.localPath).deleteSync(); // 模拟系统清理应用缓存
    await store.materialize(e);
    expect(e.ready, isTrue);
    expect(File(e.localPath).existsSync(), isTrue);
    expect(e.localPath, first);
  });
}
