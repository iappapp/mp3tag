import 'package:flutter/material.dart';

import '../state/tag_editor_state.dart';
import 'cover_panel.dart';
import 'dialogs.dart';
import 'status_bar.dart';
import 'tag_form.dart';

/// 窄屏（手机）详情页：表单 + 封面 + 底部状态栏；返回前处理未应用修改。
class TagDetailPage extends StatelessWidget {
  final TagEditorState state;
  const TagDetailPage({super.key, required this.state});

  Future<void> _apply(BuildContext context) async {
    final summary = await state.applyChanges();
    if (!context.mounted) return;
    if (summary.ok + summary.failed > 0) {
      await showSummaryDialog(context, summary);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final entry = state.firstSelectedEntry;
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) async {
            if (didPop) return;
            if (state.hasDirty) {
              final action = await showDirtyDialog(context);
              if (!context.mounted) return;
              if (action == null || action == 'cancel') return;
              if (action == 'apply') {
                await _apply(context);
              } else {
                state.discardChanges();
              }
            }
            if (context.mounted) Navigator.of(context).pop();
          },
          child: Scaffold(
            appBar: AppBar(
              title: Text(entry?.media.name ?? '标签', overflow: TextOverflow.ellipsis),
              actions: [
                if (state.busy)
                  const Padding(
                    padding: EdgeInsets.all(14),
                    child: SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else if (state.hasDirty)
                  TextButton.icon(
                    onPressed: () => _apply(context),
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('保存'),
                  ),
              ],
            ),
            body: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                          child: TagForm(state: state),
                        ),
                        CoverPanel(state: state),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                StatusBar(state: state),
              ],
            ),
          ),
        );
      },
    );
  }
}
