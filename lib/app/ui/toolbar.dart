import 'package:flutter/material.dart';

import '../platform/native_bridge.dart';
import '../state/tag_editor_state.dart';
import 'palette.dart';

/// 右侧顶部工具条：三个按钮——
/// 保存（保存当前文件的变动修改）、添加文件夹、添加文件和文件夹。
/// macOS 无标题栏，顶部区域留出红绿灯高度，空白处可拖动窗口。
class EditorToolbar extends StatelessWidget {
  final TagEditorState state;
  final VoidCallback onApply;
  final bool topInset;

  const EditorToolbar({
    super.key,
    required this.state,
    required this.onApply,
    this.topInset = false,
  });

  @override
  Widget build(BuildContext context) {
    final canSave = state.hasSelection && state.hasDirty && !state.busy;
    final canAdd = !state.busy;

    Widget pill({
      required Key key,
      required IconData icon,
      required String label,
      VoidCallback? onPressed,
    }) {
      return OutlinedButton.icon(
        key: key,
        onPressed: onPressed,
        icon: Icon(icon, size: 17),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.ink,
          iconColor: AppColors.icon,
          backgroundColor: Colors.white,
          disabledForegroundColor: AppColors.disabled,
          disabledIconColor: AppColors.disabled,
          disabledBackgroundColor: Colors.white,
          side: const BorderSide(color: AppColors.pillBorder),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: const Size(0, 30),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: topInset ? (_) => NativeBridge.dragWindow() : null,
      child: ColoredBox(
        color: Colors.white,
        child: Padding(
          padding: EdgeInsets.only(left: 14, right: 14, top: topInset ? 4 : 10, bottom: 6),
          child: Row(
            children: [
              pill(
                key: const ValueKey('btn-save'),
                icon: Icons.save_outlined,
                label: '保存',
                onPressed: canSave ? onApply : null,
              ),
              const SizedBox(width: 8),
              pill(
                key: const ValueKey('btn-add-folder'),
                icon: Icons.folder_outlined,
                label: '添加文件夹',
                onPressed: canAdd ? state.addFolder : null,
              ),
              const SizedBox(width: 8),
              pill(
                key: const ValueKey('btn-add-items'),
                icon: Icons.create_new_folder_outlined,
                label: '添加文件和文件夹',
                onPressed: canAdd ? state.addItems : null,
              ),
              if (state.busy) ...[
                const SizedBox(width: 12),
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }
}
