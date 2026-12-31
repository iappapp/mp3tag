import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mp3tag/app/platform/store.dart';
import 'package:mp3tag/app/state/tag_editor_state.dart';
import 'package:mp3tag/app/ui/dialogs.dart';
import 'package:mp3tag/app/ui/home_page.dart';
import 'package:mp3tag/core/fields.dart';
import 'package:mp3tag/core/tag_service.dart';
import 'package:mp3tag/main.dart';

class _TestStore implements MediaStore {
  final List<MediaEntry> entries;
  _TestStore(this.entries);

  @override
  Future<List<MediaEntry>?> pickItems() async => null;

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
  testWidgets('空状态显示添加文件夹入口', (tester) async {
    await tester.pumpWidget(const Mp3TagApp());
    await tester.pump();
    expect(find.text('尚未打开文件夹'), findsOneWidget);
    expect(find.text('添加文件夹'), findsWidgets); // 空状态按钮 + 工具条按钮
    expect(find.text('保存'), findsOneWidget);
    expect(find.text('添加文件和文件夹'), findsOneWidget);
    expect(find.text('mp3tag'), findsNothing); // 宽屏不显示标题
  });

  testWidgets('加载文件 → 编辑字段 → 应用写回 → 回读验证', (tester) async {
    final dir = Directory.systemTemp.createTempSync('mp3tag_widget_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final mp3 = File('${dir.path}/a.mp3')
      ..writeAsBytesSync([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3, 4, 5, 6, 7, 8]);
    final store = _TestStore([
      MediaEntry(
        id: mp3.path,
        name: 'a.mp3',
        relPath: '',
        localPath: mp3.path,
        ready: true,
        size: 12,
      ),
    ]);
    final state = TagEditorState(store: store);
    addTearDown(state.dispose);

    await tester.runAsync(() async {
      await state.loadFolder('root');
      await state.selectOnly(mp3.path);
    });
    await tester.pumpWidget(MaterialApp(home: HomePage(state: state)));
    await tester.pump();

    // 文件列表：列头 + 行内容（对照参考图：文件名/路径/标签/标题/音轨/艺术家）
    expect(find.text('文件名'), findsOneWidget);
    expect(find.text('路径'), findsOneWidget);
    expect(find.text('标签'), findsOneWidget);
    expect(find.text('标题'), findsOneWidget);
    expect(find.text('音轨'), findsOneWidget);
    expect(find.text('艺术家'), findsOneWidget);
    expect(find.text('a.mp3'), findsOneWidget);
    expect(find.text('无标签'), findsOneWidget); // 标签列（载入后由 summarizeModel 更新）

    // 未修改时“保存”按钮不可用
    OutlinedButton saveBtn() =>
        tester.widget<OutlinedButton>(find.byKey(const ValueKey('btn-save')));
    expect(saveBtn().onPressed, isNull);

    // 表单：按 key 定位“标题”输入框
    final titleField = find.byKey(const ValueKey('field-title'));
    expect(titleField, findsOneWidget);
    await tester.enterText(titleField, '新标题');
    await tester.pump();
    expect(state.dirtyFields, contains(TagField.title));
    expect(saveBtn().onPressed, isNotNull); // 有修改后“保存”可用

    ApplySummary? summary;
    await tester.runAsync(() async {
      summary = await state.applyChanges();
    });
    expect(summary!.ok, 1);
    expect(summary!.failed, 0);
    await tester.pump();
    expect(state.hasDirty, isFalse);
    expect(saveBtn().onPressed, isNull);

    // 列表摘要随写回更新
    expect(find.text('ID3v2.3'), findsOneWidget);

    final model = await tester.runAsync(() => const TagService().read(mp3.path));
    expect(readFieldFromFile(model!, TagField.title), '新标题');
  });

  testWidgets('widget 已挂载后再选中文件，表单应同步显示标签值', (tester) async {
    final dir = Directory.systemTemp.createTempSync('mp3tag_widget_late_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final mp3 = File('${dir.path}/c.mp3')
      ..writeAsBytesSync([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3, 4, 5, 6, 7, 8]);
    await tester.runAsync(() async {
      await const TagService().apply(
        mp3.path,
        changes: {TagField.title: '夜曲', TagField.artist: '周杰伦'},
      );
    });
    final store = _TestStore([
      MediaEntry(id: mp3.path, name: 'c.mp3', relPath: '', localPath: mp3.path, ready: true),
    ]);
    final state = TagEditorState(store: store);
    addTearDown(state.dispose);

    await tester.runAsync(() => state.loadFolder('root'));
    await tester.pumpWidget(MaterialApp(home: HomePage(state: state)));
    await tester.pump();
    // 尚未选中任何文件：表单字段可见但为空
    expect(find.byKey(const ValueKey('field-title')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('field-title'))).controller!.text,
      '',
    );

    // widget 已挂载后再选中文件（异步读取 isolate）
    await tester.runAsync(() => state.selectOnly(mp3.path));
    await tester.pump();
    final titleField = find.byKey(const ValueKey('field-title'));
    expect(tester.widget<TextField>(titleField).controller!.text, '夜曲');
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('field-artist')))
          .controller!
          .text,
      '周杰伦',
    );
  });

  testWidgets('窄屏：列表进入详情页', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dir = Directory.systemTemp.createTempSync('mp3tag_widget_narrow_');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final mp3 = File('${dir.path}/b.mp3')
      ..writeAsBytesSync([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3, 4]);
    final store = _TestStore([
      MediaEntry(id: mp3.path, name: 'b.mp3', relPath: '', localPath: mp3.path, ready: true),
    ]);
    final state = TagEditorState(store: store);
    addTearDown(state.dispose);

    await tester.runAsync(() async {
      await state.loadFolder('root');
    });
    await tester.pumpWidget(MaterialApp(home: HomePage(state: state)));
    await tester.pump();

    // 窄屏顶部栏 + 紧凑列表
    expect(find.text('mp3tag'), findsOneWidget);
    expect(find.text('b.mp3'), findsOneWidget);
    expect(find.text('路径'), findsNothing); // 紧凑模式不显示“路径”列

    await tester.tap(find.text('b.mp3'));
    await tester.pump();
    // 进入详情页后再等待 isolate 读取完成
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('field-title')), findsOneWidget);
  });

  testWidgets('平台风格对话框：保存结果与未保存询问', (tester) async {
    String? dirtyResult;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Column(
            children: [
              TextButton(
                onPressed: () => showSummaryDialog(
                  ctx,
                  const ApplySummary(ok: 2, failed: 1, errors: ['a.mp3：写入失败']),
                ),
                child: const Text('open-summary'),
              ),
              TextButton(
                onPressed: () async {
                  dirtyResult = await showDirtyDialog(ctx);
                },
                child: const Text('open-dirty'),
              ),
            ],
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open-summary'));
    await tester.pumpAndSettle();
    expect(find.text('写入完成（有失败）'), findsOneWidget);
    expect(find.text('成功 2 个，失败 1 个'), findsOneWidget);
    expect(find.textContaining('a.mp3：写入失败'), findsOneWidget);
    final confirm = Platform.isMacOS ? '好' : (Platform.isWindows ? '确定' : '好的');
    await tester.tap(find.text(confirm));
    await tester.pumpAndSettle();
    expect(find.text('写入完成（有失败）'), findsNothing);

    await tester.tap(find.text('open-dirty'));
    await tester.pumpAndSettle();
    expect(find.text('有未应用的修改'), findsOneWidget);
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(dirtyResult, 'discard');
    expect(find.text('有未应用的修改'), findsNothing);
  });
}
