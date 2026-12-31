import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/native_bridge.dart';
import '../state/tag_editor_state.dart';
import 'cover_panel.dart';
import 'dialogs.dart';
import 'file_table.dart';
import 'palette.dart';
import 'tag_detail_page.dart';
import 'tag_form.dart';
import 'toolbar.dart';

/// 主界面（对照 kid3 参考图）：
/// - 宽屏：左侧浅灰边栏（元信息表单 + 底部与边栏等宽的方形封面区），
///   右侧白色内容区（三按钮工具条 + 仿系统文件浏览器的文件列表）；
/// - macOS 无标题栏，内容延伸到红绿灯区域；
/// - 窄屏（Android 手机）：列表 + 详情页。
class HomePage extends StatefulWidget {
  const HomePage({super.key, this.state});

  /// 允许测试注入自定义状态。
  final TagEditorState? state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final TagEditorState _state;
  late final bool _ownsState;
  late final bool _isMac;

  @override
  void initState() {
    super.initState();
    _ownsState = widget.state == null;
    _state = widget.state ?? TagEditorState();
    _isMac = Platform.isMacOS;
    // 桌面端快捷入口：设置 MP3TAG_OPEN_DIR=<目录> 启动时自动打开该目录。
    final openDir = Platform.environment['MP3TAG_OPEN_DIR'];
    if (openDir != null && openDir.isNotEmpty && widget.state == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _state.loadFolder(openDir);
      });
    }
  }

  @override
  void dispose() {
    if (_ownsState) _state.dispose();
    super.dispose();
  }

  Future<void> _applyWithSummary() async {
    final summary = await _state.applyChanges();
    if (!mounted) return;
    if (summary.ok + summary.failed == 0) return;
    await showSummaryDialog(context, summary);
  }

  Future<bool> _promptDirty() async {
    final action = await showDirtyDialog(context);
    if (!mounted) return false;
    if (action == null || action == 'cancel') return false;
    if (action == 'apply') {
      await _applyWithSummary();
    } else {
      _state.discardChanges();
    }
    return mounted;
  }

  /// 列表点按：toggle=false 为普通单击（只选中该文件），
  /// toggle=true 为 Cmd/Ctrl 追加或取消多选。
  Future<void> _handleRowTap(FileEntry e, {required bool toggle}) async {
    if (_state.busy) return;
    if (toggle) {
      final wasSelected = _state.selectedIds.contains(e.media.id);
      final nextSet = Set<String>.from(_state.selectedIds);
      if (wasSelected) {
        nextSet.remove(e.media.id);
      } else {
        nextSet.add(e.media.id);
      }
      String? nextFirst;
      for (final f in _state.files) {
        if (nextSet.contains(f.media.id)) {
          nextFirst = f.media.id;
          break;
        }
      }
      final curFirst = _state.firstSelectedEntry?.media.id;
      if (nextFirst != curFirst && _state.hasDirty) {
        final ok = await _promptDirty();
        if (!ok) return;
      }
      await _state.toggleSelected(e.media.id, !wasSelected);
      return;
    }
    if (_state.selectedIds.length == 1 && _state.selectedIds.contains(e.media.id)) {
      return;
    }
    if (_state.hasDirty && _state.firstSelectedEntry?.media.id != e.media.id) {
      final ok = await _promptDirty();
      if (!ok) return;
    }
    await _state.selectOnly(e.media.id);
  }

  Future<void> _openDetailNarrow(FileEntry e) async {
    if (_state.busy) return;
    final curFirst = _state.firstSelectedEntry?.media.id;
    if (_state.hasDirty && curFirst != e.media.id) {
      final ok = await _promptDirty();
      if (!ok) return;
    }
    await _state.selectOnly(e.media.id);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TagDetailPage(state: _state)),
    );
  }

  @override
  Widget build(BuildContext context) {
    void applyShortcut() {
      if (_state.hasDirty && !_state.busy) _applyWithSummary();
    }

    return Scaffold(
      backgroundColor: Colors.white,
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): applyShortcut,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): applyShortcut,
          const SingleActivator(LogicalKeyboardKey.keyO, meta: true): () => _state.addFolder(),
          const SingleActivator(LogicalKeyboardKey.keyO, control: true): () => _state.addFolder(),
        },
        child: Focus(
          autofocus: true,
          child: ListenableBuilder(
            listenable: _state,
            builder: (context, _) {
              return LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 720) return _buildWide(context);
                  return _buildNarrow(context);
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildWide(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 300, child: _Sidebar(state: _state, topInset: _isMac)),
        const VerticalDivider(width: 1, thickness: 1, color: AppColors.divider),
        Expanded(
          child: ColoredBox(
            color: Colors.white,
            child: Column(
              children: [
                EditorToolbar(
                  state: _state,
                  onApply: _applyWithSummary,
                  topInset: _isMac,
                ),
                Expanded(
                  child: FileTable(state: _state, onTap: _handleRowTap),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNarrow(BuildContext context) {
    return ColoredBox(
      color: Colors.white,
      child: Column(
        children: [
          _NarrowTopBar(state: _state, onApply: _applyWithSummary),
          const Divider(height: 1, color: AppColors.headerBorder),
          Expanded(
            child: FileTable(
              state: _state,
              compact: true,
              onOpenDetail: _openDetailNarrow,
            ),
          ),
        ],
      ),
    );
  }
}

/// 左侧边栏：浅灰背景，顶部留出红绿灯/拖动区，表单与方形封面区整体滚动。
class _Sidebar extends StatelessWidget {
  final TagEditorState state;
  final bool topInset;
  const _Sidebar({required this.state, required this.topInset});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.sidebar,
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: topInset ? (_) => NativeBridge.dragWindow() : null,
            child: SizedBox(height: topInset ? 38 : 12, width: double.infinity),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: TagForm(state: state),
                  ),
                  const SizedBox(height: 6),
                  CoverPanel(state: state),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NarrowTopBar extends StatelessWidget {
  final TagEditorState state;
  final VoidCallback onApply;
  const _NarrowTopBar({required this.state, required this.onApply});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            const SizedBox(width: 12),
            const Text(
              'mp3tag',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: AppColors.ink),
            ),
            const Spacer(),
            if (state.busy)
              const Padding(
                padding: EdgeInsets.only(right: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            IconButton(
              tooltip: '保存',
              onPressed:
                  state.hasSelection && state.hasDirty && !state.busy ? onApply : null,
              icon: const Icon(Icons.save_outlined),
            ),
            IconButton(
              tooltip: '添加文件夹',
              onPressed: state.busy ? null : state.addFolder,
              icon: const Icon(Icons.folder_outlined),
            ),
            IconButton(
              tooltip: '添加文件和文件夹',
              onPressed: state.busy ? null : state.addItems,
              icon: const Icon(Icons.create_new_folder_outlined),
            ),
          ],
        ),
      ),
    );
  }
}
