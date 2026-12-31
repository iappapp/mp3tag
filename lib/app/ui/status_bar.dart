import 'package:flutter/material.dart';

import '../state/tag_editor_state.dart';

/// 底部单行状态条。
class StatusBar extends StatelessWidget {
  final TagEditorState state;
  const StatusBar({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final parts = <String>[];
    if (state.rootPath != null) parts.add('${state.files.length} 个文件');
    if (state.hasSelection) parts.add('已选 ${state.selectedIds.length}');
    final style = TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              state.statusMessage.isEmpty ? '就绪' : state.statusMessage,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          if (state.hasDirty) ...[
            Text('未应用修改 ${state.dirtyCount}',
                style: TextStyle(fontSize: 11.5, color: cs.primary)),
            const SizedBox(width: 12),
          ],
          if (parts.isNotEmpty) Text(parts.join(' · '), style: style),
        ],
      ),
    );
  }
}
