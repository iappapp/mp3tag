import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mp3tag/app/platform/store.dart';
import 'package:mp3tag/app/state/tag_editor_state.dart';
import 'package:mp3tag/core/fields.dart';
import 'package:mp3tag/core/tag_service.dart';

class _FakeStore implements MediaStore {
  final List<MediaEntry> entries;
  List<MediaEntry>? pickedItems;
  _FakeStore(this.entries, {this.pickedItems});

  @override
  Future<List<MediaEntry>?> pickItems() async => pickedItems;

  @override
  Future<String?> pickRoot() async => 'root';

  @override
  Future<List<MediaEntry>> scan(String root) async => entries;

  @override
  Future<void> materialize(MediaEntry entry) async {}

  @override
  Future<void> commit(MediaEntry entry) async {}

  @override
  Future<Uint8List?> pickImageBytes() async => null;
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mp3tag_state_');
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  MediaEntry makeFile(String name, [List<int>? bytes]) {
    final f = File('${dir.path}/$name')
      ..writeAsBytesSync(bytes ?? [0xFF, 0xFB, 0x90, 0x64, 1, 2, 3, 4, 5, 6]);
    return MediaEntry(id: f.path, name: name, relPath: '', localPath: f.path, ready: true);
  }

  test('多选应用：改动字段写入全部选中文件，表单仍显示首个选中', () async {
    final a = makeFile('a.mp3');
    final b = makeFile('b.mp3');
    final state = TagEditorState(store: _FakeStore([a, b]));
    await state.loadFolder('root');
    await state.selectOnly(a.id);
    state.setField(TagField.title, '共享标题');
    state.setField(TagField.album, '只改专辑');
    await state.toggleSelected(b.id, true);

    expect(state.selectedEntries.length, 2);
    expect(state.current?.path, a.localPath); // 添加多选不切换当前表单
    expect(state.dirtyFields, {TagField.title, TagField.album});

    final summary = await state.applyChanges();
    expect(summary.ok, 2, reason: summary.errors.join('; '));
    expect(summary.failed, 0);
    expect(state.hasDirty, isFalse);

    for (final e in [a, b]) {
      final m = await const TagService().read(e.localPath);
      expect(readFieldFromFile(m, TagField.title), '共享标题');
      expect(readFieldFromFile(m, TagField.album), '只改专辑');
      expect(readFieldFromFile(m, TagField.artist), isNull);
    }
    // 原来的 b.mp3 没改过 artist；再验证未改动字段没有凭空出现
    expect(state.files.every((f) => f.status == EntryStatus.edited || f.status == EntryStatus.ok),
        isTrue);
  });

  test('添加文件和文件夹：并入列表并去重', () async {
    final a = makeFile('a.mp3');
    final b = makeFile('b.mp3');
    final store = _FakeStore([a], pickedItems: [b, a]);
    final state = TagEditorState(store: store);
    await state.loadFolder('root');
    expect(state.files.length, 1);

    await state.addItems();
    expect(state.files.map((f) => f.media.id).toList(), [a.id, b.id]);

    // 再添加同一个文件夹再次出现也不重复
    store.pickedItems = [a, b];
    await state.addItems();
    expect(state.files.length, 2);
  });

  test('自动编号按列表顺序写入 1..N', () async {
    final a = makeFile('a.mp3');
    final b = makeFile('b.mp3');
    final c = makeFile('c.mp3');
    final state = TagEditorState(store: _FakeStore([a, b, c]));
    await state.loadFolder('root');
    for (final e in [a, b, c]) {
      await state.toggleSelected(e.id, true);
    }
    final s = await state.autoNumberTracks();
    expect(s.ok, 3, reason: s.errors.join('; '));
    expect(readFieldFromFile(await const TagService().read(a.localPath), TagField.track), '1');
    expect(readFieldFromFile(await const TagService().read(b.localPath), TagField.track), '2');
    expect(readFieldFromFile(await const TagService().read(c.localPath), TagField.track), '3');
  });

  test('放弃修改恢复载入值并清除脏标记', () async {
    final a = makeFile('a.mp3');
    final state = TagEditorState(store: _FakeStore([a]));
    await state.loadFolder('root');
    await state.selectOnly(a.id);
    state.setField(TagField.title, '临时');
    expect(state.hasDirty, isTrue);
    expect(state.dirtyFields, {TagField.title});
    state.discardChanges();
    expect(state.hasDirty, isFalse);
    expect(state.formValues[TagField.title], '');
  });

  test('损坏文件读取失败：记录错误，不崩溃，可继续选其它文件', () async {
    final bad = makeFile('bad.flac', [0x00, 0x01, 0x02, 0x03]);
    final good = makeFile('good.mp3');
    final state = TagEditorState(store: _FakeStore([bad, good]));
    await state.loadFolder('root');
    await state.selectOnly(bad.id);
    expect(state.current, isNull);
    expect(state.loadError, isNotNull);
    expect(state.files.first.status, EntryStatus.corrupt);

    await state.selectOnly(good.id);
    expect(state.current, isNotNull);
    expect(state.loadError, isNull);
    state.setField(TagField.title, 'OK');
    final summary = await state.applyChanges();
    expect(summary.ok, 1);
    expect(summary.failed, 0);
  });

  test('封面编辑：导入字节校验、设置与删除标记', () async {
    final a = makeFile('a.mp3');
    final state = TagEditorState(store: _FakeStore([a]));
    await state.loadFolder('root');
    await state.selectOnly(a.id);

    expect(state.importCoverBytes(Uint8List.fromList([1, 2, 3])), isNotNull);
    expect(state.coverChanged, isFalse);

    final png = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      ...List.filled(32, 0),
    ]);
    expect(state.importCoverBytes(png), isNull);
    expect(state.coverChanged, isTrue);
    expect(state.cover?.mime, 'image/png');
    final summary = await state.applyChanges();
    expect(summary.ok, 1, reason: summary.errors.join('; '));
    expect(state.coverChanged, isFalse);
    expect(state.hasDirty, isFalse);

    // 写回后磁盘上确实有封面
    final m = await const TagService().read(a.localPath);
    expect(readCoverFromFile(m), isNotNull);
  });
}
