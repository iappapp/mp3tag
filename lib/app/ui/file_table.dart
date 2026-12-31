import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/tag_editor_state.dart';
import 'palette.dart';

enum _ListStyle { mac, windows, material }

_ListStyle _platformStyle() {
  if (Platform.isMacOS) return _ListStyle.mac;
  if (Platform.isWindows) return _ListStyle.windows;
  return _ListStyle.material;
}

/// 列定义：width > 0 为固定宽（标签/音轨这类短内容，避免被挤成 "…"），
/// width == 0 时按 flex 分配剩余宽度。
typedef _Col = ({String label, String key, double width, int flex});

const List<_Col> _wideCols = [
  (label: '文件名', key: 'name', width: 0, flex: 22),
  (label: '路径', key: 'path', width: 0, flex: 20),
  (label: '标签', key: 'tag', width: 76, flex: 0),
  (label: '标题', key: 'title', width: 0, flex: 18),
  (label: '音轨', key: 'track', width: 46, flex: 0),
  (label: '艺术家', key: 'artist', width: 0, flex: 16),
];

const List<_Col> _compactCols = [
  (label: '文件名', key: 'name', width: 0, flex: 5),
  (label: '标题', key: 'title', width: 0, flex: 4),
  (label: '艺术家', key: 'artist', width: 0, flex: 3),
];

/// 宽度不够时依次隐藏路径/标签/音轨，保证主列不被压扁。
List<_Col> _resolveWideCols(double width) {
  final cols = List<_Col>.of(_wideCols);
  const dropOrder = ['path', 'tag', 'track'];
  for (final key in dropOrder) {
    final fixed = cols.where((c) => c.width > 0).fold<double>(0, (s, c) => s + c.width);
    final flexCount = cols.where((c) => c.width == 0).length;
    if (width - fixed >= flexCount * 84) break;
    final i = cols.indexWhere((c) => c.key == key);
    if (i >= 0) cols.removeAt(i);
  }
  return cols;
}

/// 右侧文件列表：仿系统文件浏览器的详细信息视图（对照 kid3 参考图）。
/// - macOS：Finder 列表样式——白底、交替浅灰行、系统强调蓝选中、细列头分隔线 + 排序箭头；
/// - Windows：资源管理器「详细信息」样式（浅蓝选中 + 细边框、悬停高亮）；
/// - 窄屏（Android）：紧凑行，点按进入详情页。
/// 单击选中，Cmd/Ctrl 单击追加或取消多选。
class FileTable extends StatelessWidget {
  final TagEditorState state;
  final void Function(FileEntry entry, {required bool toggle})? onTap;
  final void Function(FileEntry entry)? onOpenDetail;
  final bool compact;

  const FileTable({
    super.key,
    required this.state,
    this.onTap,
    this.onOpenDetail,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (state.files.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.library_music_outlined, size: 44, color: AppColors.divider),
            const SizedBox(height: 8),
            const Text('尚未打开文件夹', style: TextStyle(fontSize: 13, color: AppColors.inkSecondary)),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: state.busy ? null : state.addFolder,
              icon: const Icon(Icons.folder_outlined, size: 18),
              label: const Text('添加文件夹'),
            ),
          ],
        ),
      );
    }
    final style = _platformStyle();
    const lineColor = AppColors.headerBorder;
    const headerStyle = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.ink);

    void handleTap(FileEntry e) {
      if (state.busy) return;
      if (onOpenDetail != null) {
        onOpenDetail!(e);
        return;
      }
      final kb = HardwareKeyboard.instance;
      final toggle = kb.isMetaPressed || kb.isControlPressed || kb.isShiftPressed;
      onTap?.call(e, toggle: toggle);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = compact ? _compactCols : _resolveWideCols(constraints.maxWidth);
        return Column(
          children: [
            Container(
              height: compact ? 32 : 32,
              decoration: const BoxDecoration(
                color: Colors.white,
                border: Border(bottom: BorderSide(color: lineColor)),
              ),
              child: Row(
                children: [
                  for (var i = 0; i < cols.length; i++)
                    _cellSlot(
                      cols[i],
                      _HeaderCell(
                        col: cols[i],
                        isFirst: i == 0,
                        isLast: i == cols.length - 1,
                        style: style,
                        headerStyle: headerStyle,
                        lineColor: lineColor,
                        sortAsc: state.sortByNameAscending,
                        onSort: state.toggleNameSort,
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: state.files.length,
                itemExtent: compact ? 40 : (style == _ListStyle.mac ? 25 : 26),
                itemBuilder: (context, i) {
                  final e = state.files[i];
                  return _FileRow(
                    key: ValueKey('row-${e.media.id}'),
                    entry: e,
                    index: i,
                    cols: cols,
                    style: style,
                    compact: compact,
                    selected: state.selectedIds.contains(e.media.id),
                    onTap: () => handleTap(e),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

Widget _cellSlot(_Col col, Widget child) {
  if (col.width > 0) return SizedBox(width: col.width, child: child);
  return Expanded(flex: col.flex, child: child);
}

class _HeaderCell extends StatelessWidget {
  final _Col col;
  final bool isFirst;
  final bool isLast;
  final _ListStyle style;
  final TextStyle headerStyle;
  final Color lineColor;
  final bool sortAsc;
  final VoidCallback onSort;

  const _HeaderCell({
    required this.col,
    required this.isFirst,
    required this.isLast,
    required this.style,
    required this.headerStyle,
    required this.lineColor,
    required this.sortAsc,
    required this.onSort,
  });

  @override
  Widget build(BuildContext context) {
    final sortable = col.key == 'name';
    final child = Row(
      children: [
        Expanded(
          child: Text(col.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: headerStyle),
        ),
        if (sortable)
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Icon(
              sortAsc ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
              size: 15,
              color: headerStyle.color,
            ),
          ),
      ],
    );
    return MouseRegion(
      cursor: sortable ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: sortable ? onSort : null,
        child: Container(
          padding: EdgeInsets.only(left: isFirst ? 12 : 8, right: 8),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            border: (isLast || style == _ListStyle.material)
                ? null
                : Border(right: BorderSide(color: lineColor)),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _FileRow extends StatefulWidget {
  final FileEntry entry;
  final int index;
  final List<_Col> cols;
  final _ListStyle style;
  final bool compact;
  final bool selected;
  final VoidCallback onTap;

  const _FileRow({
    super.key,
    required this.entry,
    required this.index,
    required this.cols,
    required this.style,
    required this.compact,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_FileRow> createState() => _FileRowState();
}

class _FileRowState extends State<_FileRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final e = widget.entry;
    final m = e.media;
    final corrupt = e.status == EntryStatus.corrupt || e.status == EntryStatus.failed;
    final selected = widget.selected;
    final style = widget.style;
    final isMac = style == _ListStyle.mac;

    Color? bg;
    switch (style) {
      case _ListStyle.mac:
        if (selected) {
          bg = AppColors.accent;
        } else if (_hover) {
          bg = const Color(0xFFECECEC);
        } else if (widget.index.isOdd) {
          bg = AppColors.stripe;
        }
        break;
      case _ListStyle.windows:
        if (selected) {
          bg = const Color(0xFFCCE8FF);
        } else if (_hover) {
          bg = const Color(0xFFF0F0F0);
        } else if (widget.index.isOdd) {
          bg = AppColors.stripe;
        }
        break;
      case _ListStyle.material:
        if (selected) {
          bg = cs.secondaryContainer;
        } else if (_hover) {
          bg = const Color(0xFFF2F2F2);
        }
        break;
    }

    final fg = (selected && isMac)
        ? Colors.white
        : (corrupt ? const Color(0xFFC62828) : AppColors.ink);
    final fgDim = (selected && isMac) ? Colors.white70 : AppColors.inkSecondary;
    final base = TextStyle(fontSize: 12.5, color: fg);
    final dim = TextStyle(fontSize: 12.5, color: fgDim);

    Widget text(String s, {TextStyle? st}) =>
        Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: st ?? base);

    Widget buildCell(_Col col) {
      switch (col.key) {
        case 'name':
          return Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Row(
              children: [
                Icon(Icons.music_note, size: 14, color: fgDim),
                const SizedBox(width: 4),
                Expanded(child: text(m.name)),
              ],
            ),
          );
        case 'path':
          return Padding(
            padding: const EdgeInsets.only(right: 10),
            child: text(m.relPath.isEmpty ? '/' : m.relPath, st: dim),
          );
        case 'tag':
          return Padding(
            padding: const EdgeInsets.only(right: 10),
            child: text(m.tagLabel, st: corrupt ? base : dim),
          );
        case 'title':
          return Padding(
            padding: const EdgeInsets.only(right: 10),
            child: text(m.title),
          );
        case 'track':
          return Padding(
            padding: const EdgeInsets.only(right: 10),
            child: text(m.track),
          );
        case 'artist':
          return Padding(
            padding: const EdgeInsets.only(right: 10),
            child: text(m.artist),
          );
        default:
          return const SizedBox.shrink();
      }
    }

    final inner = Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Row(children: [for (final c in widget.cols) _cellSlot(c, buildCell(c))]),
    );

    final Widget row;
    if (style == _ListStyle.windows && selected) {
      row = Container(
        decoration: BoxDecoration(
          color: bg,
          border: Border.all(color: const Color(0xFF7DA2CE)),
        ),
        child: inner,
      );
    } else if (style == _ListStyle.material && selected) {
      final radius = widget.compact ? const BorderRadius.all(Radius.circular(8)) : null;
      row = DecoratedBox(decoration: BoxDecoration(color: bg, borderRadius: radius), child: inner);
    } else {
      row = ColoredBox(color: bg ?? Colors.white, child: inner);
    }

    Widget result = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.onTap, child: row),
    );
    if (corrupt && (e.errorMessage ?? '').isNotEmpty) {
      result = Tooltip(
        message: e.errorMessage!,
        waitDuration: const Duration(milliseconds: 400),
        child: result,
      );
    }
    return result;
  }
}
